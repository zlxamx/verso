// 文章列表的状态（逻辑参考 Mac 版 Sources/VersoApp/Stores/ArticleListStore.swift）：
// 游标分页、就地改已读/星标（「未读」范围里刚读过的不移除，离开页面前一直留着）、刷新后合并新文章、
// 全部标为已读 + 撤销、速览时翻译列表标题。
import Foundation
import Observation
import VersoModels
import VersoStorage
import VersoTranslation

@MainActor
@Observable
final class ArticleListStore: ReadingSequence {
  let scope: Scope
  @ObservationIgnored private let articles: (any ArticleService)?
  @ObservationIgnored private let feedService: (any FeedService)?
  @ObservationIgnored private let countsService: (any CountsService)?
  @ObservationIgnored private let translation: (any TranslationService)?
  @ObservationIgnored private let events: (any EventBus)?
  @ObservationIgnored private let settingsService: (any SettingsService)?
  @ObservationIgnored var now: () -> Date = { Date() }
  @ObservationIgnored var calendar = Calendar.current
  /// 每页条数（2 万篇的库也只按页取）
  @ObservationIgnored var pageSize = 50
  @ObservationIgnored var toastDuration: Duration = .seconds(10)

  private(set) var items: [ArticleListItem] = []
  private(set) var sections: [ArticleSection] = []
  private(set) var loading = false
  private(set) var loadedOnce = false
  private(set) var error: String?
  private(set) var loadMoreError: String?
  private(set) var skim = false
  /// 速览正在翻译标题
  private(set) var titlesRunning = false
  private(set) var toast: ArticleListToast?
  private(set) var feeds: [Int64: Feed] = [:]
  private var folders: [Int64: Folder] = [:]
  private var counts: Counts?
  private(set) var nextCursor: String?
  /// 设置「列表标题：只看译文」「自动翻译列表标题」
  private var zhTitleOnly = false
  private var autoTitles = false

  @ObservationIgnored private var requestSeq = 0
  @ObservationIgnored private var mutationSeq = 0
  /// 上次核对之后打开过的文章（连着看「下一篇」时有多篇）
  @ObservationIgnored private var openedIds: Set<Int64> = []
  @ObservationIgnored private var visibleIds: Set<Int64> = []
  @ObservationIgnored private var titlesSeq = 0
  @ObservationIgnored private var titlesTask: Task<Void, Never>?
  /// 没 Key、Key 无效等之后不再自动翻译，直到再次进入速览
  @ObservationIgnored private var titlesBlocked = false
  @ObservationIgnored private var titlesAttempted: Set<Int64> = []
  @ObservationIgnored private var toastTask: Task<Void, Never>?
  /// 速览总要译文标题；普通列表看设置
  private var wantsTitles: Bool { skim || autoTitles }
  @ObservationIgnored private let watchers = ArticleTaskBag()

  init(
    scope: Scope, articles: (any ArticleService)?, feeds: (any FeedService)?, counts: (any CountsService)?,
    translation: (any TranslationService)?, events: (any EventBus)?, settings: (any SettingsService)? = nil
  ) {
    self.scope = scope
    self.articles = articles
    self.feedService = feeds
    self.countsService = counts
    self.translation = translation
    self.events = events
    self.settingsService = settings
  }

  convenience init(scope: Scope, env: PhoneEnvironment) {
    self.init(
      scope: scope, articles: env.kit?.articles, feeds: env.kit?.feeds, counts: env.kit?.counts,
      translation: env.translation, events: env.events, settings: env.settings)
  }

  var hasMore: Bool { nextCursor != nil }

  // MARK: - 标题与副标题

  var title: String {
    switch scope {
    case .all: "全部"
    case .unread: "未读"
    case .starred: "星标"
    case .folder(let id): folders[id]?.name ?? "文件夹"
    case .feed(let id): feeds[id]?.title ?? "订阅源"
    }
  }

  /// 「N 篇 · X 分钟前更新」：未读 / 星标范围是总篇数，其余范围是未读篇数
  var subtitle: String {
    var parts: [String] = []
    if let n = scopeCount { parts.append(n) }
    if let t = lastFetchedAt {
      let rel = PhoneTime.relative(t, now: EpochMillis(now().timeIntervalSince1970 * 1000))
      parts.append(rel == "刚刚" ? "刚刚更新" : "\(rel)更新")
    }
    return parts.joined(separator: " · ")
  }

  private var scopeCount: String? {
    guard let c = counts else { return nil }
    switch scope {
    case .unread: return "\(c.unread) 篇"
    case .starred: return "\(c.starred) 篇"
    case .all: return "\(c.unread) 篇未读"
    case .folder(let id): return "\(c.byFolder[id] ?? 0) 篇未读"
    case .feed(let id): return "\(c.byFeed[id] ?? 0) 篇未读"
    }
  }

  private var scopeFeeds: [Feed] {
    switch scope {
    case .feed(let id): feeds[id].map { [$0] } ?? []
    case .folder(let id): feeds.values.filter { $0.folderId == id }
    default: Array(feeds.values)
    }
  }

  private var lastFetchedAt: EpochMillis? { scopeFeeds.compactMap(\.lastFetchedAt).max() }

  // MARK: - 启动与监听

  /// 页面第一次出现时调用一次：取订阅源、计数、第一页，并开始监听事件
  func start() async {
    guard !loadedOnce, !loading else { return }
    watch()
    if let feedService, let tree = try? await feedService.tree() { applyTree(tree) }
    if let countsService { counts = try? await countsService.get() }
    if let (s, _) = try? await settingsService?.get() { apply(settings: s) }
    await reload()
  }

  private func watch() {
    if let feedService {
      let stream = feedService.observeTree()
      watchers.add(Task { [weak self] in
        for await tree in stream { self?.applyTree(tree) }
      })
    }
    if let countsService {
      let stream = countsService.observe()
      watchers.add(Task { [weak self] in
        for await c in stream { self?.counts = c }
      })
    }
    if let settingsService {
      let stream = settingsService.observe()
      watchers.add(Task { [weak self] in
        for await s in stream { self?.apply(settings: s) }
      })
    }
    if let events {
      let stream = events.stream()
      watchers.add(Task { [weak self] in
        for await e in stream { await self?.handle(e) }
      })
    }
  }

  private func apply(settings s: VersoModels.Settings) {
    let zhOnly = s.listTitleMode == .translationOnly
    if zhOnly != zhTitleOnly {
      zhTitleOnly = zhOnly
      rebuild()
    }
    guard s.autoTranslateTitles != autoTitles else { return }
    autoTitles = s.autoTranslateTitles
    if autoTitles {
      titlesBlocked = false
      translateTitles()
    } else if !skim {
      cancelTitles()
    }
  }

  func applyTree(_ tree: FeedTree) {
    feeds = Dictionary(tree.feeds.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    folders = Dictionary(tree.folders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    rebuild()
  }

  private func handle(_ e: VersoEvent) async {
    switch e {
    case .titleTranslated(let id, let zh): update(id) { $0.titleZh = zh }
    case .translationStatus(.article(let id), let status, let c):
      guard status != .running else { return }
      update(id) { $0.translationState = c.done == 0 ? .none : c.done == c.total ? .done : .partial }
    case .refreshDone: await mergeNew()
    default: break
    }
  }

  // MARK: - 加载

  private var query: ListQuery { ListQuery(scope: scope, unreadOnly: scope == .unread, limit: pageSize) }

  func reload() async {
    guard let articles else { return }
    requestSeq += 1
    let seq = requestSeq
    loading = true
    loadMoreError = nil
    defer { if seq == requestSeq { loading = false; loadedOnce = true } }
    do throws(VersoError) {
      let page = try await articles.list(query)
      guard seq == requestSeq else { return }
      items = page.items
      nextCursor = page.nextCursor
      error = nil
      rebuild()
      if wantsTitles { translateTitles() }
    } catch {
      guard seq == requestSeq else { return }
      self.error = error.message
    }
  }

  /// 列表滚到底部附近时调用
  func loadMore() async {
    guard let articles, let cursor = nextCursor, !loading else { return }
    var q = query
    q.cursor = cursor
    let seq = requestSeq
    loading = true
    loadMoreError = nil
    defer { if seq == requestSeq { loading = false } }
    do throws(VersoError) {
      let page = try await articles.list(q)
      guard !Task.isCancelled, seq == requestSeq else { return }
      let known = Set(items.map(\.id))
      items += page.items.filter { !known.contains($0.id) }
      nextCursor = page.nextCursor
      rebuild()
      if wantsTitles { translateTitles() }
    } catch {
      guard !Task.isCancelled, seq == requestSeq else { return }
      loadMoreError = error.message
    }
  }

  /// 下拉刷新：刷新当前范围的订阅源，完成后合并新文章并同步已有行状态
  func refresh() async {
    guard let feedService else { return }
    let target: RefreshTarget
    switch scope {
    case .feed(let id): target = .feeds([id])
    case .folder: target = .feeds(scopeFeeds.map(\.id))
    default: target = .all
    }
    if case .feeds(let ids) = target, ids.isEmpty { return await mergeNew() }
    let summary = await feedService.refresh(target)
    await mergeNew()
    if !summary.failed.isEmpty {
      show("\(summary.failed.count) 个订阅源刷新失败")
    } else {
      show(summary.added > 0 ? "新增 \(summary.added) 篇文章" : "已是最新")
    }
  }

  /// 重新取第一页：插入新文章，同步已有文章的最新状态与摘要/封面
  func mergeNew() async {
    guard let articles else { return }
    let seq = requestSeq
    let mut = mutationSeq
    guard let page = try? await articles.list(query), seq == requestSeq else { return }
    let wasEmpty = items.isEmpty
    let byId = Dictionary(page.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    for i in items.indices {
      guard let latest = byId[items[i].id] else { continue }
      items[i].snippet = latest.snippet
      items[i].imageUrl = latest.imageUrl
      items[i].titleZh = latest.titleZh
      items[i].translationState = latest.translationState
      if mut == mutationSeq {
        items[i].isRead = latest.isRead
        items[i].isStarred = latest.isStarred
      }
    }
    let known = Set(items.map(\.id))
    let fresh = page.items.filter { !known.contains($0.id) }
    if !fresh.isEmpty {
      items = (items + fresh).sorted { ($0.publishedAt, $0.id) > ($1.publishedAt, $1.id) }
    }
    if wasEmpty && !page.items.isEmpty {
      nextCursor = page.nextCursor
      loadMoreError = nil
      error = nil
    }
    rebuild()
    if wantsTitles && !fresh.isEmpty { translateTitles() }
  }

  private func rebuild() {
    sections = ArticleSection.group(items, feeds: feeds, zhTitleOnly: zhTitleOnly, now: now(), calendar: calendar)
  }

  private func update(_ id: Int64, _ change: (inout ArticleListItem) -> Void) {
    guard let i = items.firstIndex(where: { $0.id == id }) else { return }
    change(&items[i])
    rebuild()
  }

  private func update(_ ids: [Int64], read: Bool) {
    let set = Set(ids)
    for i in items.indices where set.contains(items[i].id) { items[i].isRead = read }
    rebuild()
  }

  func item(_ id: Int64) -> ArticleListItem? { items.first { $0.id == id } }

  // MARK: - 打开、已读、星标

  /// 点开一篇：阅读页负责写库（打开即标已读），这里先把行变成已读；返回列表时再按 id 核对库里的最新状态
  func opened(_ id: Int64) {
    mutationSeq += 1
    openedIds.insert(id)
    update(id) { $0.isRead = true }
  }

  /// 「未读」里跳过已读的，其余范围按列表顺序；翻到已加载的末尾就再取一页
  func next(after id: Int64) async -> NextArticle? {
    var from = id
    while let i = items.firstIndex(where: { $0.id == from }) {
      if let it = items[(i + 1)...].first(where: { scope != .unread || !$0.isRead }) {
        let row = ArticleRowModel.make(it, feed: feeds[it.feedId], now: 0)
        return NextArticle(id: it.id, title: row.title, titleZh: row.titleZh, feedTitle: row.feedTitle)
      }
      guard hasMore, let last = items.last?.id else { return nil }
      await loadMore()
      guard items.last?.id != last else { return nil }
      from = last
    }
    return nil
  }

  func returned() { Task { await syncReturned() } }

  func rowAppeared(_ id: Int64) { visibleIds.insert(id) }
  func rowDisappeared(_ id: Int64) { visibleIds.remove(id) }

  /// 从阅读页返回时按 id 查回刚打开那篇及屏幕内各行的最新状态，原地更新（不从「未读」列表移除行）
  func syncReturned() async {
    guard let articles, loadedOnce else { return }
    let seq = requestSeq
    let mut = mutationSeq
    let opened = openedIds
    let ids = opened.union(visibleIds).intersection(items.map(\.id))
    guard !ids.isEmpty else {
      openedIds.subtract(opened)
      return
    }

    var fetched: [Int64: ArticleListItem] = [:]
    for id in ids {
      guard !Task.isCancelled, seq == requestSeq, mut == mutationSeq else { return }
      if let article = try? await articles.get(id) {
        fetched[id] = article.item
      }
    }
    guard !Task.isCancelled, seq == requestSeq, mut == mutationSeq else { return }
    openedIds.subtract(opened)

    var changed = false
    for i in items.indices {
      guard let latest = fetched[items[i].id] else { continue }
      if items[i].isRead != latest.isRead
        || items[i].isStarred != latest.isStarred
        || items[i].translationState != latest.translationState
        || items[i].titleZh != latest.titleZh
        || items[i].snippet != latest.snippet
        || items[i].imageUrl != latest.imageUrl
      {
        items[i].isRead = latest.isRead
        items[i].isStarred = latest.isStarred
        items[i].translationState = latest.translationState
        items[i].titleZh = latest.titleZh
        items[i].snippet = latest.snippet
        items[i].imageUrl = latest.imageUrl
        changed = true
      }
    }
    if changed { rebuild() }
  }

  func toggleRead(_ id: Int64) async {
    guard let it = item(id) else { return }
    let read = !it.isRead
    mutationSeq += 1
    update(id) { $0.isRead = read }
    guard let articles else { return }
    do throws(VersoError) { try await articles.markRead([id], read) } catch {
      mutationSeq += 1
      update(id) { $0.isRead = !read }
      show(error.message)
    }
  }

  func toggleStar(_ id: Int64) async {
    guard let it = item(id) else { return }
    let starred = !it.isStarred
    mutationSeq += 1
    update(id) { $0.isStarred = starred }
    guard let articles else { return }
    do throws(VersoError) { try await articles.star(id, starred) } catch {
      mutationSeq += 1
      update(id) { $0.isStarred = !starred }
      show(error.message)
    }
  }

  // MARK: - 全部标为已读 + 撤销（不弹确认，同 Mac）

  func markAllRead() async {
    guard let articles else { return }
    let cursorBefore = nextCursor
    do throws(VersoError) {
      let r = try await articles.markAllRead(scope)
      // 列表里的行都属于这个范围：未读的就地变成已读，撤销时恢复
      let restore = items.filter { !$0.isRead }.map(\.id)
      let savedCursor = nextCursor ?? cursorBefore
      mutationSeq += 1
      update(restore, read: true)
      guard r.count > 0 else { return show("没有未读的文章") }
      show("已将 \(r.count) 篇标为已读", undo: .init(token: r.undoToken, ids: restore, nextCursor: savedCursor))
    } catch {
      show(error.message)
    }
  }

  func undo() async {
    guard let u = toast?.undo else { return }
    dismissToast()
    do throws(VersoError) {
      try await articles?.undo(u.token)
      mutationSeq += 1
      update(u.ids, read: false)
      if scope == .unread {
        if nextCursor == nil, let saved = u.nextCursor {
          nextCursor = saved
          loadMoreError = nil
        } else if items.isEmpty && nextCursor == nil {
          await reload()
        }
      }
    } catch {
      show(error.message)
    }
  }

  // MARK: - 提示条

  func show(_ message: String, undo: ArticleListToast.Undo? = nil) {
    toastTask?.cancel()
    let t = ArticleListToast(message: message, undo: undo)
    toast = t
    let duration = toastDuration
    toastTask = Task { [weak self] in
      try? await Task.sleep(for: duration)
      if !Task.isCancelled, self?.toast?.id == t.id { self?.toast = nil }
    }
  }

  func dismissToast() {
    toastTask?.cancel()
    toast = nil
  }

  // MARK: - 速览与标题翻译

  func setSkim(_ on: Bool) {
    guard on != skim else { return }
    skim = on
    if on {
      titlesBlocked = false
      titlesAttempted = []
      translateTitles()
    } else if !autoTitles {
      cancelTitles()
    }
  }

  private func cancelTitles() {
    titlesSeq += 1
    titlesTask?.cancel()
    titlesTask = nil
    titlesRunning = false
  }

  /// 已加载、还没译文、不是中文、没试过的标题交给 TranslationService.translateTitles（一次流式请求，
  /// 每译出一条发 `.titleTranslated` → handle 就地更新）。没 Key 时静默停下，显示原标题。
  private func translateTitles() {
    guard wantsTitles, !titlesBlocked, titlesTask == nil, let translation else { return }
    let ids = items
      .filter { $0.titleZh == nil && !titlesAttempted.contains($0.id) && !TitleFilter.isUntitled($0.title) && !TitleFilter.isMostlyChinese($0.title) }
      .map(\.id)
    guard !ids.isEmpty else { return }
    titlesSeq += 1
    let seq = titlesSeq
    titlesAttempted.formUnion(ids)
    titlesRunning = true
    titlesTask = Task { [weak self] in
      let result: Result<[Int64: String], VersoError>
      do throws(VersoError) { result = .success(try await translation.translateTitles(ids)) } catch { result = .failure(error) }
      self?.titlesFinished(result, seq: seq)
    }
  }

  private func titlesFinished(_ result: Result<[Int64: String], VersoError>, seq: Int) {
    guard seq == titlesSeq else { return }
    titlesTask = nil
    titlesRunning = false
    guard wantsTitles else { return }
    switch result {
    case .success(let got):
      for (id, zh) in got where item(id)?.titleZh == nil { update(id) { $0.titleZh = zh } }
      translateTitles()  // 翻译期间又加载了新的一页，接着翻
    case .failure(let error):
      titlesBlocked = true
      VersoLog.info("articles", "列表标题翻译停止：\(error.code) \(error.message)")
      if error.code != .noKey && error.code != .cancelled { show("翻译标题失败：\(error.message)") }
    }
  }
}

/// 存放监听任务，Store 释放时一起取消（Store 是主线程隔离的，deinit 里不方便直接碰属性）
final class ArticleTaskBag: @unchecked Sendable {
  private let lock = NSLock()
  private var tasks: [Task<Void, Never>] = []

  func add(_ task: Task<Void, Never>) { lock.withLock { tasks.append(task) } }

  deinit { for t in tasks { t.cancel() } }
}
