// 订阅源页的状态：订阅树、计数、笔记数、设置（都用 observe 订阅，写操作后不手动刷新），
// 刷新进度与结果提示、定时刷新，以及订阅源 / 文件夹的写操作。对应 Mac 版 AppStore 里侧栏相关的部分。
import Foundation
import Observation
import VersoFeeds
import VersoModels

@Observable
final class FeedsStore {
  private(set) var tree = FeedTree(folders: [], feeds: [])
  private(set) var treeLoaded = false
  private(set) var counts: Counts?
  private(set) var excerptCount = 0
  private(set) var settings = VersoModels.Settings()
  private(set) var apiKeyConfigured = true
  private(set) var refreshing: (done: Int, total: Int)?
  private(set) var readingScores: [Int64: Int] = [:]
  var expanded: Set<Int64> = []
  /// 底部的短暂提示
  private(set) var toast: String?

  @ObservationIgnored private var kit: FeedsKit?
  @ObservationIgnored private var env: PhoneEnvironment?
  @ObservationIgnored private var scheduler: RefreshScheduler?
  @ObservationIgnored private var manualRefresh = false
  @ObservationIgnored private var toastTask: Task<Void, Never>?

  var rows: [FeedsRow] {
    FeedsMapper.rows(tree: tree, counts: counts, expanded: expanded, sort: settings.feedSortOrder, scores: readingScores)
  }

  var isEmpty: Bool { treeLoaded && tree.feeds.isEmpty && tree.folders.isEmpty }
  var feedsById: [Int64: Feed] { Dictionary(uniqueKeysWithValues: tree.feeds.map { ($0.id, $0) }) }
  var lastUpdated: EpochMillis? { FeedsMapper.lastUpdated(tree) }

  // MARK: - 订阅（FeedsView 的 .task 里启动）

  func observe(_ env: PhoneEnvironment) async {
    guard let kit = env.kit, let settingsService = env.settings else { return }
    self.env = env
    self.kit = kit
    scheduler = RefreshScheduler { _ = await kit.feeds.refresh(.all) }
    await checkApiKey()
    await loadScores()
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
  func checkApiKey() async {
    guard let settingsService = env?.settings, let (_, status) = try? await settingsService.get() else { return }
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
    refreshing = (0, tree.feeds.count)
    _ = await kit.feeds.refresh(.all)
  }

  func retry(_ feedId: Int64) {
    guard let kit, refreshing == nil else { return show("正在更新，稍后再试") }
    manualRefresh = true
    refreshing = (0, 1)
    Task { _ = await kit.feeds.refresh(.feeds([feedId])) }
  }

  /// 定时刷新：距上次更新满一个间隔就刷，之后每隔一个间隔刷一次；App 进后台时停（stopAutoRefresh）
  func scheduleAutoRefresh() {
    guard let scheduler, treeLoaded else { return }
    let minutes = settings.refreshIntervalMin
    let elapsedSec = lastUpdated.map { Int((FeedsTime.nowMillis() - $0) / 1000) } ?? Int.max
    let wait = max(2, minutes * 60 - min(elapsedSec, minutes * 60))
    Task { await scheduler.setInterval(minutes, initialDelay: .seconds(wait)) }
  }

  func stopAutoRefresh() {
    guard let scheduler else { return }
    Task { await scheduler.stop() }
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
