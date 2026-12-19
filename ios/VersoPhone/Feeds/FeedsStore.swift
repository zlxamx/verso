// 订阅源页的状态：订阅树、计数、笔记数、设置（都用 observe 订阅，写操作后不手动刷新），
// 刷新进度与结果提示、定时刷新，以及订阅源 / 文件夹的写操作。对应 Mac 版 AppStore 里侧栏相关的部分。
import Foundation
import Observation
import VersoFeeds
import VersoModels

@Observable
final class FeedsStore {
  private(set) var tree = FeedTree(folders: [], feeds: [])
  private(set) var feedsById: [Int64: Feed] = [:]
  private(set) var treeLoaded = false
  private(set) var counts: Counts?
  private(set) var excerptCount = 0
  private(set) var settings = VersoModels.Settings()
  private(set) var apiKeyConfigured = true
  private(set) var refreshing: (done: Int, total: Int)?
  private(set) var readingScores: [Int64: Int] = [:]
  /// 展开的文件夹，重开 App 后保持
  private(set) var expanded = Set(UserDefaults.standard.array(forKey: FeedsStore.expandedKey) as? [Int64] ?? [])
  private static let expandedKey = "feeds.expandedFolders"
  /// 底部的短暂提示
  private(set) var toast: String?

  @ObservationIgnored private var kit: FeedsKit?
  @ObservationIgnored private var env: PhoneEnvironment?
  @ObservationIgnored private var scheduler: RefreshScheduler?
  @ObservationIgnored private var schedulerTask: Task<Void, Never>?
  @ObservationIgnored private let makeScheduler: (@escaping @Sendable () async -> Void) -> RefreshScheduler
  @ObservationIgnored private let nowMillis: () -> EpochMillis
  @ObservationIgnored private var observing = false
  @ObservationIgnored private var observeSeq = 0
  @ObservationIgnored private var manualRefresh = false
  @ObservationIgnored private var manualRefreshCount = 0
  @ObservationIgnored private var toastTask: Task<Void, Never>?

  init(
    makeScheduler: @escaping (@escaping @Sendable () async -> Void) -> RefreshScheduler = { RefreshScheduler(refresh: $0) },
    nowMillis: @escaping () -> EpochMillis = { PhoneTime.nowMillis() }
  ) {
    self.makeScheduler = makeScheduler
    self.nowMillis = nowMillis
  }

  var rows: [FeedsRow] {
    FeedsMapper.rows(tree: tree, counts: counts, expanded: expanded, sort: settings.feedSortOrder, scores: readingScores)
  }

  var isEmpty: Bool { treeLoaded && tree.feeds.isEmpty && tree.folders.isEmpty }
  var lastUpdated: EpochMillis? { FeedsMapper.lastUpdated(tree) }

  // MARK: - 订阅（FeedsView 的 .task 里启动）

  func observe(_ env: PhoneEnvironment) async {
    guard let kit = env.kit, let settingsService = env.settings else { return }
    self.env = env
    self.kit = kit
    if scheduler == nil {
      scheduler = makeScheduler { _ = await kit.feeds.refresh(.all) }
    }
    observeSeq += 1
    let seq = observeSeq
    observing = true
    defer {
      if observeSeq == seq {
        observing = false
        // 定时刷新不随页面停：scheduler 只建一次、复用，进子页面阅读时也要按间隔刷新；只在 App 进后台时停
        if manualRefreshCount == 0 {
          refreshing = nil
          manualRefresh = false
        }
      }
    }
    if let (s, status) = try? await settingsService.get() {
      settings = s
      apiKeyConfigured = status.configured
    }
    await loadScores()
    guard !Task.isCancelled else { return }
    if treeLoaded { scheduleAutoRefresh() }
    await withTaskGroup(of: Void.self) { group in
      group.addTask { for await t in kit.feeds.observeTree() { await self.apply(tree: t) } }
      group.addTask { for await c in kit.counts.observe() { await self.apply(counts: c) } }
      group.addTask { for await s in settingsService.observe() { await self.apply(settings: s) } }
      group.addTask { for await e in env.events.stream() { await self.handle(e) } }
      if let notes = env.notes {
        group.addTask { for await t in notes.observe() { await self.apply(excerpts: t.excerpts) } }
      }
    }
  }

  private func apply(tree t: FeedTree) {
    let firstLoad = !treeLoaded
    tree = t
    feedsById = Dictionary(t.feeds.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    treeLoaded = true
    if firstLoad { scheduleAutoRefresh() }
  }

  private func apply(counts c: Counts) { counts = c }
  private func apply(excerpts n: Int) { excerptCount = n }

  private func apply(settings s: VersoModels.Settings) {
    let intervalChanged = s.refreshIntervalMin != settings.refreshIntervalMin
    settings = s
    if intervalChanged { scheduleAutoRefresh() }
  }

  /// 「还没填 DeepSeek API Key」提醒：页面出现时重新查一次（Key 在设置页填，M3）
  func checkApiKey(_ env: PhoneEnvironment) async {
    guard let settingsService = env.settings, let (_, status) = try? await settingsService.get() else { return }
    apiKeyConfigured = status.configured
  }

  private func loadScores() async {
    guard let articles = kit?.articles else { return }
    readingScores = (try? await articles.readingScores(days: 60)) ?? [:]
  }

  private func handle(_ e: VersoEvent) {
    switch e {
    case .refreshProgress(let done, let total):
      refreshing = done < total ? (done, total) : nil
    case .refreshDone(let summary):
      refreshing = nil
      let manual = manualRefresh
      manualRefresh = false
      if let text = FeedsMapper.refreshSummary(summary, manual: manual) { show(text) }
      Task { await loadScores() }
    default: break
    }
  }

  // MARK: - 刷新

  /// 下拉刷新：等这一轮刷新结束再返回（系统的下拉转圈跟着停）
  func refreshAll() async {
    guard let kit, !tree.feeds.isEmpty, refreshing == nil else { return }
    manualRefresh = true
    manualRefreshCount += 1
    refreshing = (0, tree.feeds.count)
    defer { finishManualRefresh() }
    _ = await kit.feeds.refresh(.all)
  }

  func retry(_ feedId: Int64) {
    guard let kit, refreshing == nil else { return show("正在更新，稍后再试") }
    manualRefresh = true
    manualRefreshCount += 1
    refreshing = (0, 1)
    Task {
      defer { finishManualRefresh() }
      _ = await kit.feeds.refresh(.feeds([feedId]))
    }
  }

  private func finishManualRefresh() {
    manualRefreshCount = max(0, manualRefreshCount - 1)
    refreshing = nil
    if !observing { manualRefresh = false }
  }

  /// 计算距下一次自动刷新的等待秒数；intervalMin <= 0（只手动刷新）返回 nil
  static func autoRefreshDelaySeconds(intervalMin: Int, lastUpdated: EpochMillis?, now: EpochMillis) -> Int? {
    guard intervalMin > 0 else { return nil }
    let intervalSec = intervalMin * 60
    let elapsedSec = lastUpdated.map { max(0, Int((now - $0) / 1000)) } ?? intervalSec
    return max(2, intervalSec - min(elapsedSec, intervalSec))
  }

  /// 定时刷新：距上次更新满一个间隔就刷，之后每隔一个间隔刷一次；App 进后台时停（stopAutoRefresh）
  func scheduleAutoRefresh() {
    guard scheduler != nil, treeLoaded else { return }
    let minutes = settings.refreshIntervalMin
    guard let wait = Self.autoRefreshDelaySeconds(intervalMin: minutes, lastUpdated: lastUpdated, now: nowMillis()) else {
      stopAutoRefresh()
      return
    }
    enqueueScheduler { await $0.setInterval(minutes, initialDelay: .seconds(wait)) }
  }

  func stopAutoRefresh() {
    enqueueScheduler { await $0.stop() }
  }

  func flushScheduler() async {
    await schedulerTask?.value
  }

  private func enqueueScheduler(_ work: @escaping @Sendable (RefreshScheduler) async -> Void) {
    guard let scheduler else { return }
    let previous = schedulerTask
    schedulerTask = Task {
      await previous?.value
      await work(scheduler)
    }
  }

  // MARK: - 订阅源与文件夹

  func moveFeed(_ feedId: Int64, to folderId: Int64?) {
    guard let kit, let feed = feedsById[feedId], feed.folderId != folderId else { return }
    run { () throws(VersoError) in _ = try await kit.feeds.update(feedId, FeedPatch(folderId: .some(folderId))) }
  }

  func renameFeed(_ feedId: Int64, to title: String) {
    guard let kit else { return }
    run { () throws(VersoError) in _ = try await kit.feeds.update(feedId, FeedPatch(title: title)) }
  }

  func renameFolder(_ id: Int64, to name: String) {
    guard let kit else { return }
    run { () throws(VersoError) in _ = try await kit.folders.rename(id, name) }
  }

  /// feedId 非空时建好后把这个源移进去
  func createFolder(_ name: String, moving feedId: Int64? = nil) {
    guard let kit else { return }
    run { () throws(VersoError) in
      let folder = try await kit.folders.create(name.trimmingCharacters(in: .whitespacesAndNewlines))
      if let feedId {
        _ = try await kit.feeds.update(feedId, FeedPatch(folderId: .some(folder.id)))
        self.show("已移入「\(folder.name)」")
      }
    }
  }

  func unsubscribe(_ feedId: Int64) {
    guard let kit, let feed = feedsById[feedId] else { return }
    run { () throws(VersoError) in
      try await kit.feeds.remove(feedId)
      self.show("已取消订阅「\(feed.title)」")
    }
  }

  func ungroup(_ folderId: Int64) {
    guard let kit, let folder = tree.folders.first(where: { $0.id == folderId }) else { return }
    run { () throws(VersoError) in
      try await kit.folders.remove(folderId)
      self.show("已解散文件夹「\(folder.name)」，里面的订阅已移至顶层")
    }
  }

  func toggle(_ folderId: Int64) {
    if expanded.contains(folderId) { expanded.remove(folderId) } else { expanded.insert(folderId) }
    UserDefaults.standard.set(Array(expanded), forKey: Self.expandedKey)
  }

  private func run(_ work: @escaping () async throws(VersoError) -> Void) {
    Task {
      do throws(VersoError) { try await work() } catch { show(error.message) }
    }
  }

  func show(_ message: String) {
    toast = message
    toastTask?.cancel()
    toastTask = Task {
      try? await Task.sleep(for: .seconds(4))
      if !Task.isCancelled { toast = nil }
    }
  }
}
