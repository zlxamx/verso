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

  private(set) var items: [ArticleListItem] = []
  private(set) var rows: [ArticleRowModel] = []
  private(set) var selectedId: Int64?
  private(set) var loading = false
  private(set) var loadedOnce = false
  private(set) var error: String?
  /// 每次从头加载（换范围、换筛选）加一，列表据此滚回顶部
  private(set) var generation = 0
  /// 最近一次换范围的耗时（S2-07 / S2-16 记录）
  private(set) var lastSwitchMs: Double?
  @ObservationIgnored private var reloadStartedAt: ContinuousClock.Instant?

  private var nextCursor: String?
  private var requestSeq = 0
  private var feeds: [Int64: Feed] = [:]

  // MARK: 列表标题翻译（ArticleList.tsx：只翻屏幕上的行，滚动到哪翻到哪）
  /// 工具栏「翻译列表标题」开关（设置里打开了自动翻译时不显示这个按钮）
  private(set) var titlesOn = false
  private(set) var titlesPending = 0
  /// 出错（没有 Key、Key 无效等）后停止自动请求，直到用户再点一次开关
  private var titlesBlocked = false
  @ObservationIgnored private var titlesRequested = Set<Int64>()
  @ObservationIgnored private var visibleIds: [Int64] = []
  @ObservationIgnored private var titlesTimer: Task<Void, Never>?

  init(articles: (any ArticleService)?, translation: (any TranslationService)?) {
    self.articles = articles
    self.translation = translation
  }

  private var query: ListQuery? {
    guard let app else { return nil }
    return ListQuery(scope: app.selection.scope, unreadOnly: app.effectiveUnreadOnly)
  }

  // MARK: - 加载

  func reload() {
    guard let articles, let q = query else { return }
    requestSeq += 1
    let seq = requestSeq
    let t0 = ContinuousClock.now
    reloadStartedAt = t0
    loading = true
    // immediate：在当前调用里就发出查询，不等 SwiftUI 先把侧栏、标题这一轮更新画完
    Task.immediate {
      do throws(VersoError) {
        let page = try await articles.list(q)
        let queryMs = millis(since: t0)
        guard seq == requestSeq else { return }
        items = page.items
        nextCursor = page.nextCursor
        error = nil
        generation += 1
        rebuildRows()
        Log.info(String(format: "列表「%@」：%d 篇，查询 %.1f ms，映射 %.1f ms", app?.title(for: app?.selection ?? .all) ?? "", items.count, queryMs, millis(since: t0) - queryMs))
      } catch {
        guard seq == requestSeq else { return }
        self.error = error.message
        items = []
        rows = []
      }
      loading = false
      loadedOnce = true
    }
  }

  func loadMore() {
    guard let articles, var q = query, let cursor = nextCursor, !loading else { return }
    q.cursor = cursor
    let seq = requestSeq
    loading = true
    Task {
      defer { if seq == requestSeq { loading = false } }
      guard let page = try? await articles.list(q), seq == requestSeq else { return }
      let known = Set(items.map(\.id))
      let fresh = page.items.filter { !known.contains($0.id) }
      items += fresh
      rows += fresh.map(makeRow)
      nextCursor = page.nextCursor
    }
  }

  /// 刷新完成后：重新取第一页，只把新文章插进去，已有的行（含刚读过的）原样保留
  func mergeNewArticles() {
    guard let articles, let q = query else { return }
    let seq = requestSeq
    Task {
      guard let page = try? await articles.list(q), seq == requestSeq else { return }
      let known = Set(items.map(\.id))
      let fresh = page.items.filter { !known.contains($0.id) }
      guard !fresh.isEmpty else { return }
      let merged = (items + fresh).sorted { ($0.publishedAt, $0.id) > ($1.publishedAt, $1.id) }
      // 第一页之外的旧文章不受影响；合并后若新文章排在已加载范围之后，交给下一页加载
      items = merged
      rebuildRows()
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
      thumbnailURL: (it.audio != nil ? it.audio?.coverUrl ?? it.imageUrl : it.imageUrl).flatMap(URL.init(string:)))
  }

  static func isUntitled(_ title: String) -> Bool {
    let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty || t == "(无标题)"
  }

  func item(_ id: Int64) -> ArticleListItem? { items.first { $0.id == id } }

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
    guard let app else { return false }
    return (app.settings.autoTranslateTitles || titlesOn || app.skimMode) && !titlesBlocked
  }

  func toggleTitles() {
    titlesBlocked = false
    titlesOn.toggle()
    requestTitles()
  }

  /// 表格滚动或换数据后报告屏幕上的行
  func visibleChanged(_ ids: [Int64]) {
    visibleIds = ids
    requestTitles()
  }

  /// 屏幕上还没译的标题，停 300 ms 后一次请求（服务端每 30 条一批）
  func requestTitles() {
    titlesTimer?.cancel()
    guard titlesActive, let translation else { return }
    let ids = visibleIds.compactMap { item($0) }
      .filter { $0.titleZh == nil && !Self.isUntitled($0.title) && !TitleFilter.isMostlyChinese($0.title) && !titlesRequested.contains($0.id) }
      .map(\.id)
    guard !ids.isEmpty else { return }
    titlesTimer = Task {
      try? await Task.sleep(for: .milliseconds(300))
      guard !Task.isCancelled else { return }
      titlesRequested.formUnion(ids)
      titlesPending += 1
      defer { titlesPending -= 1 }
      do throws(VersoError) {
        let res = try await translation.translateTitles(ids)
        for (id, zh) in res { patchTranslation(id, titleZh: .some(zh), counts: nil) }
      } catch {
        titlesRequested.subtract(ids)
        titlesOn = false
        titlesBlocked = true
        app?.show("翻译标题失败：\(error.message)")
      }
    }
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
    guard let articles else { return }
    Task {
      do throws(VersoError) { try await articles.star(id, starred) } catch { app?.show(error.message) }
    }
  }

  func toggleRead(_ id: Int64) {
    guard let it = item(id) ?? app?.reader.article?.item else { return }
    setRead(id, !it.isRead)
  }

  func toggleStar(_ id: Int64) {
    guard let it = item(id) ?? app?.reader.article?.item else { return }
    setStarred(id, !it.isStarred)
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
    }
  }
}
