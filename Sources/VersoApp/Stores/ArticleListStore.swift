// 文章列表：游标分页、只看未读、就地修改已读/星标、刷新后合并新文章（不打乱已有行，选中不变）。
// 行数据在这里预先算好（ArticleRowModel），列表视图只接收值。

import Foundation
import VersoModels
import VersoTranslation

@MainActor
@Observable
final class ArticleListStore {
  weak var app: AppStore?
  private let articles: (any ArticleService)?
  private let translation: (any TranslationService)?
  private let positions: (any ReadingProgressService)?

  private(set) var items: [ArticleListItem] = []
  private(set) var rows: [ArticleRowModel] = [] {
    didSet { app?.reader.navChanged() }
  }
  private(set) var selectedId: Int64?
  private(set) var loading = false
  private(set) var loadedOnce = false
  private(set) var error: String?
  /// items 是哪个范围、哪次搜索的；换范围后新的一页取到之前，仍是上一个范围
  @ObservationIgnored private var loadedScope: Scope?
  @ObservationIgnored private var loadedSearch = ""

  // MARK: 搜索
  /// 搜索框开着
  private(set) var searchOpen = false
  private(set) var searchText = ""
  /// 列表正在按它搜；空 = 没在搜
  private(set) var search = ""
  /// 不限当前范围，搜全部文章
  private(set) var searchEverywhere = false
  /// 递增 = 把键盘焦点放进搜索框
  private(set) var searchFocusSeq = 0
  @ObservationIgnored private var searchTask: Task<Void, Never>?
  @ObservationIgnored private var openFirstWhenLoaded = false
  /// 停在哪了（列表里已加载的文章）
  @ObservationIgnored private var progress: [Int64: ReadingProgress] = [:]
  /// 从头加载途中改的已读、阅读位置：查询可能早于写库，取到后补上
  @ObservationIgnored private var readWhileLoading: [Int64: Bool] = [:]
  @ObservationIgnored private var progressWhileLoading: [Int64: ReadingProgress?] = [:]
  /// 每次从头加载（换范围、换筛选）加一，列表据此滚回顶部
  private(set) var generation = 0
  /// 最近一次换范围的耗时（S2-07 / S2-16 记录）
  private(set) var lastSwitchMs: Double?
  @ObservationIgnored private var reloadStartedAt: ContinuousClock.Instant?

  private var nextCursor: String?
  private var requestSeq = 0
  private var feeds: [Int64: Feed] = [:]

  // MARK: 列表标题翻译（一次流式请求，严格按从上到下顺序上屏）
  /// 工具栏「翻译列表标题」开关（非速览模式下手动开关）
  private(set) var titlesOn = false
  /// 速览模式下用户手动暂停标志（退出再进入速览会重置为 false）
  private(set) var skimTitlesPaused = false
  /// 正在翻译时为 1（> 0 时顶部按钮与速览表头显示进度转圈）
  private(set) var titlesPending = 0
  /// 发生致命错误（没 Key、Key 无效、余额不足）后停止自动翻译，直到切换范围或手动再点
  private var titlesBlocked = false
  @ObservationIgnored private var titlesRunId = 0
  @ObservationIgnored private var titlesTask: Task<Void, Never>?
  /// 按序显示：这一轮的顺序、已显示到第几条、还没显示的、已到但前面还空着的
  @ObservationIgnored private var revealOrder: [Int64] = []
  @ObservationIgnored private var revealIndex = 0
  @ObservationIgnored private var revealWaiting: Set<Int64> = []
  @ObservationIgnored private var revealBuffer: [Int64: String] = [:]

  init(articles: (any ArticleService)?, translation: (any TranslationService)?, positions: (any ReadingProgressService)? = nil) {
    self.articles = articles
    self.translation = translation
    self.positions = positions
  }

  private var query: ListQuery? {
    guard let app, let scope = app.selection.scope else { return nil }
    if !search.isEmpty { return ListQuery(scope: searchScope ?? scope, unreadOnly: false, search: search) }
    return ListQuery(scope: scope, unreadOnly: app.effectiveUnreadOnly)
  }

  // MARK: - 搜索

  /// 搜哪个范围：要找的多半是读过的，所以「未读」和「只看未读」时也搜全部
  private var searchScope: Scope? {
    guard let scope = app?.selection.scope else { return nil }
    return searchEverywhere || scope == .unread ? .all : scope
  }
  var searchesAll: Bool { searchScope == .all }

  func startSearch() {
    searchOpen = true
    searchFocusSeq += 1
  }

  func typeSearch(_ s: String) {
    guard s != searchText else { return }
    searchText = s
    openFirstWhenLoaded = false
    searchTask?.cancel()
    searchTask = Task {
      try? await Task.sleep(for: .milliseconds(250))
      if !Task.isCancelled { applySearch() }
    }
  }

  private func applySearch() {
    searchTask?.cancel()
    let q = searchText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard q != search else { return }
    search = q
    reload()
  }

  /// 回车：打开第一条，键盘焦点离开搜索框，J / K 接着往下看
  func submitSearch() {
    applySearch()
    guard !search.isEmpty else { return }
    KeyboardShortcuts.shared.mainWindow?.makeFirstResponder(nil)
    // 列表已经是这次搜索的结果就直接打开（可能只是在取下一页）；还在取就等它
    if loadedSearch == search, loadedScope == query?.scope { select(rows.first?.id) } else if loading { openFirstWhenLoaded = true }
  }

  func searchAll() {
    searchEverywhere = true
    reload()
  }

  /// 换范围时由 AppStore 接着重新加载，这里不用（reloading: false）
  func endSearch(reloading: Bool = true) {
    guard searchOpen else { return }
    searchTask?.cancel()
    searchOpen = false
    searchText = ""
    searchEverywhere = false
    openFirstWhenLoaded = false
    guard !search.isEmpty else { return }
    search = ""
    if reloading { reload() }
  }

  /// 列表最上面一行（表格滚动时报来）
  @ObservationIgnored var topRow: (id: Int64, offset: CGFloat)?
  @ObservationIgnored private var returnTop: (id: Int64, offset: CGFloat)?

  /// 从书架回来：表格要重建，滚回离开时的地方
  func keepScroll() { returnTop = topRow }
  func takeReturnTop() -> (id: Int64, offset: CGFloat)? {
    defer { returnTop = nil }
    return returnTop
  }

  /// 列表里就是这个范围的内容，也没有已退订的源留下的文章：从书架回来不用重取
  func isShowing(_ item: SidebarItem) -> Bool {
    loadedOnce && !loading && error == nil && loadedSearch.isEmpty && item.scope != nil && item.scope == loadedScope && items.allSatisfy { feeds[$0.feedId] != nil }
  }

  // MARK: - 加载

  func reload() {
    guard let articles, let q = query else { return }
    stopTitleQueue()
    titlesOn = false
    skimTitlesPaused = false
    titlesBlocked = false
    requestSeq += 1
    let seq = requestSeq
    let t0 = ContinuousClock.now
    reloadStartedAt = t0
    readWhileLoading = [:]
    progressWhileLoading = [:]
    loading = true
    // immediate（macOS 26+）：在当前调用里就发出查询，不等 SwiftUI 先把侧栏、标题这一轮更新画完
    if #available(macOS 26, *) {
      Task.immediate { await self.runReload(articles: articles, query: q, seq: seq, startedAt: t0) }
    } else {
      Task { await self.runReload(articles: articles, query: q, seq: seq, startedAt: t0) }
    }
  }

  private func runReload(articles: any ArticleService, query q: ListQuery, seq: Int, startedAt t0: ContinuousClock.Instant) async {
    do throws(VersoError) {
      let page = try await articles.list(q)
      let read = await fetchProgress(page.items)
      let queryMs = millis(since: t0)
      guard seq == requestSeq else { return }
      progress = read
      for (id, p) in progressWhileLoading { progress[id] = p }
      loadedScope = q.scope
      loadedSearch = q.search
      items = page.items
      for i in items.indices { if let r = readWhileLoading[items[i].id] { items[i].isRead = r } }
      nextCursor = page.nextCursor
      error = nil
      generation += 1
      rebuildRows()
      if titlesActive { startTitleQueue() }
      Log.info(String(format: "列表「%@」：%d 篇，查询 %.1f ms，映射 %.1f ms", app?.title(for: app?.selection ?? .all) ?? "", items.count, queryMs, millis(since: t0) - queryMs))
    } catch {
      guard seq == requestSeq else { return }
      self.error = error.message
      items = []
      rows = []
    }
    loading = false
    loadedOnce = true
    app?.reader.navChanged()
    if openFirstWhenLoaded {
      openFirstWhenLoaded = false
      if let first = rows.first { select(first.id) }
    }
  }

  func loadMore() {
    guard let articles, var q = query, let cursor = nextCursor, !loading else { return }
    q.cursor = cursor
    let seq = requestSeq
    loading = true
    Task {
      guard let page = try? await articles.list(q) else {
        if seq == requestSeq { loading = false }
        return
      }
      let read = await fetchProgress(page.items)
      guard seq == requestSeq else { return }
      // 先记游标：rows 一变，文末就要按它判断后面还有没有
      nextCursor = page.nextCursor
      let known = Set(items.map(\.id))
      let fresh = page.items.filter { !known.contains($0.id) }
      progress.merge(read) { old, _ in old }
      items += fresh
      rows += fresh.map(makeRow)
      loading = false
      // 这一页可能全是已有的：专注时还不知道下一篇就接着取
      app?.reader.navChanged()
      if titlesActive && titlesTask == nil { startTitleQueue() }
    }
  }

  private func fetchProgress(_ items: [ArticleListItem]) async -> [Int64: ReadingProgress] {
    guard let positions, !items.isEmpty else { return [:] }
    return (try? await positions.progress(items.map(\.id))) ?? [:]
  }

  /// 专注时文末要写明下一篇，列表又不在屏幕上：离已加载的末尾不到 10 篇就先取下一页
  func loadAhead(of id: Int64) {
    guard app?.focus.isActive == true, let i = rows.firstIndex(where: { $0.id == id }), i >= rows.count - 10 else { return }
    loadMore()
  }

  /// 刷新完成后：重新取第一页，插入新文章并同步已有文章被 RSS 升级后的摘要/封面，已有的已读与星标状态原样保留。
  /// afterAway：从书架回来，期间可能刷新过很多次
  func mergeNewArticles(afterAway: Bool = false) {
    guard let articles, let q = query else { return }
    let seq = requestSeq
    Task {
      guard let page = try? await articles.list(q) else { return }
      let read = await fetchProgress(page.items)
      guard seq == requestSeq else { return }
      progress.merge(read) { old, _ in old }
      let byId = Dictionary(uniqueKeysWithValues: page.items.map { ($0.id, $0) })
      var updatedExisting = false
      for i in items.indices {
        guard let latest = byId[items[i].id] else { continue }
        if items[i].snippet != latest.snippet || items[i].imageUrl != latest.imageUrl {
          items[i].snippet = latest.snippet
          items[i].imageUrl = latest.imageUrl
          updatedExisting = true
        }
      }
      let known = Set(items.map(\.id))
      let fresh = page.items.filter { !known.contains($0.id) }
      // 整页都是新的、后面还有：中间会缺一段，从头取
      if afterAway, page.nextCursor != nil, fresh.count == page.items.count { return reload() }
      guard !fresh.isEmpty || updatedExisting else { return }
      if !fresh.isEmpty {
        if items.isEmpty { nextCursor = page.nextCursor }
        items = (items + fresh).sorted { ($0.publishedAt, $0.id) > ($1.publishedAt, $1.id) }
      }
      rebuildRows()
      if !fresh.isEmpty, titlesActive, titlesTask == nil { startTitleQueue() }
    }
  }

  /// 列表把新一轮数据画上屏（NSTableView 布局完成后的下一轮主循环）时调用，记下换范围的总耗时
  func rendered(_ gen: Int) {
    guard gen == generation, let t0 = reloadStartedAt else { return }
    reloadStartedAt = nil
    let ms = millis(since: t0)
    lastSwitchMs = ms
    if app?.firstListRenderedMs == nil {
      app?.firstListRenderedMs = msSinceProcessStart()
      // 列表上屏后再把阅读页的 JSContext 建好，第一次打开文章不用等
      if let w = app?.env.readerWorker { Task.detached(priority: .utility) { await w.warmUp() } }
      // 下一轮主循环再建阅读页的 WKWebView（先让列表画出来）
      Task { app?.reader.prepareBridge() }
    }
    Log.info(String(format: "换范围到上屏：%.1f ms", ms))
  }

  // MARK: - 行

  func feedsChanged(_ map: [Int64: Feed]) {
    feeds = map
    rebuildRows()
  }

  private func rebuildRows() {
    rows = items.map(makeRow)
  }

  private func makeRow(_ it: ArticleListItem) -> ArticleRowModel {
    let feed = feeds[it.feedId]
    let untitled = Self.isUntitled(it.title)
    let zhOnly = app?.settings.listTitleMode == .translationOnly && it.titleZh != nil
    let primary = untitled ? (it.snippet.isEmpty ? "（空内容）" : String(it.snippet.prefix(80))) : (zhOnly ? it.titleZh! : it.title)
    return ArticleRowModel(
      id: it.id, feedId: it.feedId, feedTitle: feed?.title ?? "", feedIconURL: feed?.iconUrl.flatMap(URL.init(string:)),
      primaryTitle: primary, secondaryTitle: untitled || zhOnly ? nil : it.titleZh, originalTitle: it.title, titleZh: it.titleZh,
      snippet: untitled ? "" : it.snippet, untitled: untitled,
      timeText: TimeText.relative(it.publishedAt), fullDateText: TimeText.fullDate(it.publishedAt),
      isRead: it.isRead, isStarred: it.isStarred,
      badge: it.translationState == .done ? "已翻译" : it.translationState == .partial ? "部分已译" : nil,
      thumbnailURL: Self.thumbnail(it, show: app?.settings.showThumbnails ?? true),
      progressText: progress[it.id]?.shownPercent.map { "读到 \($0)%" })
  }

  /// 播客用封面，没有封面才用文章配图
  static func thumbnail(_ it: ArticleListItem, show: Bool) -> URL? {
    show ? (it.audio?.coverUrl ?? it.imageUrl).flatMap(URL.init(string:)) : nil
  }

  static func isUntitled(_ title: String) -> Bool {
    let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty || t == "(无标题)"
  }

  func item(_ id: Int64) -> ArticleListItem? { items.first { $0.id == id } }

  /// 文末的上一篇 / 下一篇，顺序就是列表的顺序（下一篇 = 下一行，更早的一篇）。平时只有单个源的列表才有；
  /// 专注时看不到列表，哪种列表都有，并标出订阅。下一页还没取到时先不写下一篇，真的没有了才说「后面没有了」
  func nav(for id: Int64) -> ReaderBridge.Nav? {
    guard let app else { return nil }
    let focus = app.focus.isActive
    if !focus { guard case .feed = app.selection else { return nil } }
    // 刚换范围、手里还是上一个范围的文章时没有
    guard let q = query, loadedScope == q.scope, loadedSearch == q.search, let i = rows.firstIndex(where: { $0.id == id }) else { return nil }
    if focus, i == rows.count - 1, nextCursor == nil { return ReaderBridge.Nav(lastOf: search.isEmpty ? app.title(for: app.selection) : "搜索「\(search)」") }
    func link(_ i: Int) -> ReaderBridge.Nav.Link? {
      guard rows.indices.contains(i) else { return nil }
      let r = rows[i]
      return .init(
        id: r.id, title: r.primaryTitle, time: r.timeText, feedTitle: focus && !r.feedTitle.isEmpty ? r.feedTitle : nil,
        feedIcon: focus ? r.feedIconURL?.absoluteString : nil)
    }
    let nav = ReaderBridge.Nav(prev: link(i - 1), next: link(i + 1))
    return nav.prev == nil && nav.next == nil ? nil : nav
  }

  /// 阅读位置变了（nil = 清掉）：更新行里的「读到 40%」
  func progressChanged(_ id: Int64, _ p: ReadingProgress?) {
    if loading { progressWhileLoading[id] = .some(p) }
    progress[id] = p
    guard let i = items.firstIndex(where: { $0.id == id }) else { return }
    let row = makeRow(items[i])
    if rows[i] != row { rows[i] = row }
  }

  // MARK: - 翻译

  /// 翻译结束、标题译出、清除译文后就地更新行（titleZh 传 .none = 不改；counts 为 nil = 不改角标）
  func patchTranslation(_ id: Int64, titleZh: String??, counts: TranslationCounts?) {
    guard let i = items.firstIndex(where: { $0.id == id }) else { return }
    if let titleZh { items[i].titleZh = titleZh }
    if let c = counts { items[i].translationState = c.done == 0 ? .none : c.done == c.total ? .done : .partial }
    rows[i] = makeRow(items[i])
  }

  /// 抓全文后：正文变了，已翻译（含部分）的降为「部分已译」，与 ArticleRepository.saveManualFullText 相同
  func fullTextSaved(_ id: Int64) {
    guard let i = items.firstIndex(where: { $0.id == id }), items[i].translationState != .none else { return }
    items[i].translationState = .partial
    rows[i] = makeRow(items[i])
  }

  var titlesActive: Bool {
    // 边打字边搜，每次都翻一页标题太费
    guard let app, search.isEmpty else { return false }
    let skimAuto = app.skimMode && !skimTitlesPaused
    return (app.settings.autoTranslateTitles || titlesOn || skimAuto) && !titlesBlocked
  }

  func toggleTitles() {
    if app?.skimMode == true {
      if titlesActive {
        skimTitlesPaused = true
        stopTitleQueue()
      } else {
        titlesBlocked = false
        skimTitlesPaused = false
        startTitleQueue()
      }
      return
    }
    if titlesOn {
      titlesOn = false
      stopTitleQueue()
    } else {
      titlesBlocked = false
      titlesOn = true
      startTitleQueue()
    }
  }

  func syncTitlesForSkim(_ entering: Bool) {
    if entering {
      titlesBlocked = false
      skimTitlesPaused = false
      startTitleQueue()
    } else if !titlesActive {
      stopTitleQueue()
    }
  }

  /// 表格可见行变化回调（标题翻译改为从头到尾顺序流水线，滚动不再打断队列）
  func visibleChanged(_ ids: [Int64]) {}

  func requestTitles() {
    if titlesActive {
      if titlesTask == nil { startTitleQueue() }
    } else {
      stopTitleQueue()
    }
  }

  func stopTitleQueue() {
    flushTitles()
    titlesRunId += 1
    titlesTask?.cancel()
    titlesTask = nil
    titlesPending = 0
  }

  /// 当前列表所有没译的标题放进一次流式请求（TranslationService.translateTitles）。模型每译出一条，
  /// TranslationCoordinator 存库并发 `.titleTranslated` → `titleTranslated(_:_:)` 先放进缓冲，
  /// 只显示「从顶上开始连续已到」的部分，保证从上往下逐条出现。请求结束后漏掉的放回队列再试一次。
  private func startTitleQueue() {
    guard titlesActive, let translation else { return }
    let todoIds = items
      .filter { $0.titleZh == nil && !Self.isUntitled($0.title) && !TitleFilter.isMostlyChinese($0.title) }
      .map(\.id)
    guard !todoIds.isEmpty else { return }

    stopTitleQueue()
    let runId = titlesRunId
    let attempted = Set(todoIds)
    titlesPending = 1

    titlesTask = Task {
      defer {
        if titlesRunId == runId {
          flushTitles()
          titlesPending = 0
          titlesTask = nil
        }
      }
      var ids = todoIds
      for pass in 0..<2 {
        beginRevealing(ids)
        do throws(VersoError) {
          let got = try await translation.translateTitles(ids)
          guard titlesRunId == runId, !Task.isCancelled else { return }
          flushTitles()
          ids = ids.filter { got[$0] == nil && item($0)?.titleZh == nil }
          if ids.isEmpty { break }
          if pass == 0 { Log.info("列表标题：\(todoIds.count) 条里 \(ids.count) 条没译出，放回队列重试一次") }
        } catch {
          guard titlesRunId == runId else { return }
          Log.error("列表标题翻译失败：\(error.code) \(error.message)")
          // cancelled（如钥匙串拒绝）静默停下；没 Key、Key 无效、余额不足提示并停止自动翻译
          if error.code != .cancelled {
            titlesOn = false
            skimTitlesPaused = true
            titlesBlocked = true
            if app?.focus.isActive != true { app?.show("翻译标题失败：\(error.message)") }
          }
          return
        }
      }
      // 跑完期间如果 loadMore / mergeNewArticles 新增了未尝试过的新文章，自动接续翻完
      if titlesRunId == runId, !Task.isCancelled, titlesActive {
        let hasNew = items.contains { !attempted.contains($0.id) && $0.titleZh == nil && !Self.isUntitled($0.title) && !TitleFilter.isMostlyChinese($0.title) }
        if hasNew {
          flushTitles()
          titlesTask = nil
          startTitleQueue()
        }
      }
    }
  }

  /// AppStore 转来的 `.titleTranslated`：属于正在按序显示的这一轮就先缓冲，否则（别处译出、旧一轮迟到的）直接显示
  func titleTranslated(_ id: Int64, _ zh: String) {
    guard revealWaiting.contains(id) else {
      patchTranslation(id, titleZh: .some(zh), counts: nil)
      return
    }
    revealBuffer[id] = zh
    while revealIndex < revealOrder.count, let next = revealBuffer.removeValue(forKey: revealOrder[revealIndex]) {
      revealWaiting.remove(revealOrder[revealIndex])
      patchTranslation(revealOrder[revealIndex], titleZh: .some(next), counts: nil)
      revealIndex += 1
    }
  }

  private func beginRevealing(_ ids: [Int64]) {
    flushTitles()
    revealOrder = ids
    revealWaiting = Set(ids)
  }

  /// 结束按序显示：缓冲里已到的全部显示（前面有漏掉的也不再等）
  private func flushTitles() {
    for id in revealOrder[revealIndex...] {
      if let zh = revealBuffer[id] { patchTranslation(id, titleZh: .some(zh), counts: nil) }
    }
    revealOrder = []
    revealIndex = 0
    revealWaiting = []
    revealBuffer = [:]
  }

  // MARK: - 选中与导航

  func select(_ id: Int64?) {
    guard id != selectedId else { return }
    selectedId = id
    app?.reader.open(id)
  }

  /// J / K：没有选中时 J 选第一篇、K 选最后一篇
  func navigate(_ delta: Int) {
    guard !rows.isEmpty else { return }
    let cur = rows.firstIndex { $0.id == selectedId }
    let next = cur.map { max(0, min(rows.count - 1, $0 + delta)) } ?? (delta > 0 ? 0 : rows.count - 1)
    select(rows[next].id)
    if next >= rows.count - 10 { loadMore() }
  }

  // MARK: - 已读 / 星标（就地修改，不从列表里移除）

  func patch(_ id: Int64, read: Bool? = nil, starred: Bool? = nil) {
    if loading, let read { readWhileLoading[id] = read }
    if let i = items.firstIndex(where: { $0.id == id }) {
      if let read { items[i].isRead = read }
      if let starred { items[i].isStarred = starred }
      rows[i] = makeRow(items[i])
    }
    app?.reader.patch(id, read: read, starred: starred)
  }

  func setRead(_ id: Int64, _ read: Bool) {
    patch(id, read: read)
    guard let articles else { return }
    Task {
      do throws(VersoError) { try await articles.markRead([id], read) } catch { app?.show(error.message) }
    }
  }

  func setStarred(_ id: Int64, _ starred: Bool) {
    patch(id, starred: starred)
    if starred { app?.noteRead(id) }
    guard let articles else { return }
    Task {
      do throws(VersoError) { try await articles.star(id, starred) } catch { app?.show(error.message) }
    }
  }

  func toggleRead(_ id: Int64) {
    guard let it = item(id) ?? app?.reader.article?.item else { return }
    if !it.isRead { app?.reader.clearPosition(id) }
    setRead(id, !it.isRead)
  }

  func toggleStar(_ id: Int64) {
    guard let it = item(id) ?? app?.reader.article?.item else { return }
    setStarred(id, !it.isStarred)
  }

  func remove(_ id: Int64) {
    items.removeAll { $0.id == id }
    rows.removeAll { $0.id == id }
  }

  /// 全部标为已读后把列表里属于该范围的未读行就地变成已读；返回撤销时要恢复的 id
  func markReadLocally(in scope: SidebarItem) -> [Int64] {
    let ids = items.filter { !$0.isRead && matches($0, scope) }.map(\.id)
    for id in ids { patch(id, read: true) }
    return ids
  }

  func restoreRead(_ ids: [Int64]) {
    for id in ids { patch(id, read: false) }
  }

  private func matches(_ it: ArticleListItem, _ scope: SidebarItem) -> Bool {
    switch scope {
    case .all, .unread: true
    case .starred: it.isStarred
    case .feed(let id): it.feedId == id
    case .folder(let id): feeds[it.feedId]?.folderId == id
    case .notes, .shelf: false
    }
  }
}
