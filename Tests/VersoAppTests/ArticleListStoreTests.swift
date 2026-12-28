// Mac 端文章列表：文末上一篇 / 下一篇跟着列表走，「读到 40%」，缩略图，加载途中的改动不丢。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct ArticleListStoreTests {
  let app = AppStore(env: AppEnvironment())
  private let articles = PagedArticles()
  private let positions = FakePositions()
  let list: ArticleListStore

  init() {
    list = ArticleListStore(articles: articles, translation: nil, positions: positions)
    list.app = app
  }

  private func wait(_ cond: () -> Bool) async throws {
    for _ in 0..<400 where !cond() { try await Task.sleep(for: .milliseconds(5)) }
    #expect(cond())
  }

  /// 源 1 有 id 1...count 的文章，id 越大越新
  private func open(count: Int64) async throws {
    await articles.set((1...count).map { item($0) })
    app.select(.feed(1))
    list.reload()
    try await wait { !list.loading && !list.rows.isEmpty }
  }

  @Test func neighborsFollowTheList() async throws {
    try await open(count: 60)
    #expect(list.nav(for: 60)?.prev == nil && list.nav(for: 60)?.next?.id == 59)
    #expect(list.nav(for: 30)?.prev?.id == 31 && list.nav(for: 30)?.next?.id == 29)
    // 标为已读后顺序不变
    list.patch(30, read: true)
    #expect(list.nav(for: 31)?.next?.id == 30 && list.nav(for: 30)?.next?.id == 29)
    // 第一页的最后一行：取到下一页后才有下一篇
    #expect(list.nav(for: 11)?.next == nil)
    list.loadMore()
    try await wait { list.rows.count == 60 }
    #expect(list.nav(for: 11)?.next?.id == 10 && list.nav(for: 1)?.next == nil)
    #expect(list.nav(for: 999) == nil)
  }

  @Test func neighborsUpdateAfterARefresh() async throws {
    try await open(count: 5)
    #expect(list.nav(for: 5)?.prev == nil)
    await articles.set((1...6).map { item($0) })
    await positions.set([6: 40])
    list.mergeNewArticles()
    try await wait { list.rows.count == 6 }
    #expect(list.rows[0].progressText == "读到 40%", "并进来的文章也标出读到哪")
    #expect(list.nav(for: 5)?.prev?.id == 6)
  }

  /// 在书架上待久了，新文章不止一页：只并最新一页会漏掉中间的
  @Test func returningFromShelfLeavesNoGap() async throws {
    try await open(count: 5)
    await articles.set((1...180).map { item($0) })
    list.mergeNewArticles(afterAway: true)
    try await wait { list.rows.first?.id == 180 && !list.loading }
    let ids = list.rows.map(\.id)
    #expect(ids == Array((180 - Int64(ids.count) + 1...180).reversed()))
  }

  @Test func otherScopesHaveNoNeighbors() async throws {
    try await open(count: 5)
    app.select(.all)
    #expect(list.nav(for: 3) == nil)
    list.reload()
    try await wait { !list.loading }
    #expect(list.nav(for: 3) == nil)
    // 刚切到单个源、手里还是上一个范围的文章：不能拿来当前后篇
    app.select(.feed(1))
    #expect(list.nav(for: 3) == nil)
  }

  @Test func focusShowsNeighborsInEveryList() async throws {
    await articles.set((1...5).map { item($0) })
    list.feedsChanged([1: feed(1, "夜读")])
    app.select(.unread)
    list.reload()
    try await wait { !list.loading && !list.rows.isEmpty }
    #expect(list.nav(for: 3) == nil, "平时只有单个源才有")
    app.reader.open(3)
    app.focus.enter()
    let nav = list.nav(for: 3)
    #expect(nav?.prev?.id == 4 && nav?.next?.id == 2 && nav?.lastOf == nil)
    #expect(nav?.next?.feedTitle == "夜读" && nav?.next?.feedIcon == "https://x.test/i.png")
    #expect(list.nav(for: 1) == .init(lastOf: "未读"), "真的是最后一篇")
    app.focus.exit()
    #expect(list.nav(for: 3) == nil)
  }

  @Test func focusLoadsMoreBeforeSayingItIsTheLast() async throws {
    try await open(count: 60)
    app.reader.open(11)
    app.focus.enter()
    // 第一页的最后一行：后面还有，只是没取到
    #expect(list.nav(for: 11)?.lastOf == nil && list.nav(for: 11)?.next == nil && list.nav(for: 11)?.prev?.id == 12)
    list.loadAhead(of: 40)
    #expect(!list.loading, "离末尾还远")
    list.loadAhead(of: 15)
    try await wait { list.rows.count == 60 && !list.loading }
    #expect(list.nav(for: 11)?.next?.id == 10)
    #expect(list.nav(for: 1)?.lastOf == "订阅")
  }

  @Test func outsideFocusNothingIsLoadedAhead() async throws {
    try await open(count: 60)
    list.loadAhead(of: 11)
    #expect(!list.loading)
  }

  @Test func changesWhileLoadingAreNotLost() async throws {
    await articles.set((1...5).map { item($0) })
    await articles.hold()
    app.select(.feed(1))
    list.reload()
    #expect(list.loading)
    list.patch(3, read: true)
    list.progressChanged(2, ReadingProgress(percent: 33))
    await articles.release()
    try await wait { !list.loading }
    #expect(list.item(3)?.isRead == true)
    #expect(list.rows.first { $0.id == 2 }?.progressText == "读到 33%")
  }

  @Test func showsProgressFetchedWithEachPage() async throws {
    await positions.set([60: 40, 59: 5, 58: 95, 5: 62.4])
    try await open(count: 60)
    #expect(list.rows[0].progressText == "读到 40%")
    #expect(list.rows[1].progressText == nil && list.rows[2].progressText == nil, "10%–85% 以外不显示")
    #expect(await positions.calls == 1, "一页取一次，不逐篇取")
    list.loadMore()
    try await wait { list.rows.count == 60 }
    #expect(list.rows[55].progressText == "读到 62%")
  }

  @Test func progressChangesUpdateTheRow() async throws {
    try await open(count: 2)
    list.progressChanged(1, ReadingProgress(percent: 33))
    list.patch(1, read: true)
    #expect(list.rows[1].progressText == "读到 33%", "改别的状态不丢进度")
    list.progressChanged(1, ReadingProgress(percent: 98))
    #expect(list.rows[1].progressText == nil)
    list.progressChanged(1, ReadingProgress(percent: 50))
    list.progressChanged(1, nil)
    #expect(list.rows[1].progressText == nil)
  }

  // MARK: - 搜索

  @Test func searchReplacesAndRestoresTheList() async throws {
    try await open(count: 30)
    list.startSearch()
    list.typeSearch(" 第 2 ")
    try await wait { list.search == "第 2" && !list.loading }
    #expect(list.rows.map(\.id) == [29, 28, 27, 26, 25, 24, 23, 22, 21, 20, 2])
    let q = await articles.last
    #expect(q?.scope == .feed(1) && q?.unreadOnly == false, "只看未读开着也搜读过的")
    #expect(list.nav(for: 20)?.next?.id == 2, "文末的下一篇跟着搜索结果走")
    #expect(!list.isShowing(.feed(1)), "搜索结果不当成这个范围的列表")
    list.endSearch()
    try await wait { !list.loading && list.rows.count == 30 }
    #expect(!list.searchOpen && list.searchText.isEmpty)
  }

  @Test func searchScope() async throws {
    try await open(count: 3)
    app.select(.unread)
    list.startSearch()
    list.typeSearch("第")
    try await wait { list.search == "第" && !list.loading }
    var scope = await articles.last?.scope
    #expect(scope == .all && list.searchesAll)
    app.select(.starred)
    list.endSearch(reloading: false)
    list.startSearch()
    list.typeSearch("第 9")
    try await wait { list.search == "第 9" && !list.loading }
    scope = await articles.last?.scope
    #expect(scope == .starred && list.rows.isEmpty)
    list.searchAll()
    try await wait { !list.loading }
    scope = await articles.last?.scope
    #expect(scope == .all)
  }

  @Test func enterOpensTheFirstHit() async throws {
    try await open(count: 9)
    list.startSearch()
    list.typeSearch("第 4")
    list.submitSearch()
    try await wait { list.selectedId == 4 }
  }

  /// 回车时只是在取下一页，或之后又改了字：不能留到下一次搜索再自动打开
  @Test func enterDoesNotLeakIntoTheNextSearch() async throws {
    try await open(count: 120)
    list.startSearch()
    list.typeSearch("第")
    try await wait { list.search == "第" && !list.loading }
    await articles.hold()
    list.loadMore()
    list.submitSearch()
    #expect(list.selectedId == 120, "已经有结果：马上打开")
    await articles.release()
    try await wait { !list.loading }
    await articles.hold()
    list.typeSearch("第 4")
    list.submitSearch()
    list.typeSearch("第 5")
    await articles.release()
    try await wait { list.search == "第 5" && !list.loading }
    #expect(list.selectedId == 120, "回车之后又改了字：不自动打开")
  }

  @Test func searchDoesNotTranslateTitles() async throws {
    try await open(count: 9)
    list.toggleTitles()
    #expect(list.titlesActive)
    list.typeSearch("第")
    list.submitSearch()
    #expect(!list.titlesActive)
  }

  @Test func thumbnailsFollowTheSetting() {
    var plain = item(1)
    plain.imageUrl = "https://x.test/a.jpg"
    var podcast = item(2)
    podcast.audio = AudioInfo(url: "https://x.test/a.mp3", durationSec: nil, coverUrl: "https://x.test/cover.jpg")
    func url(_ it: ArticleListItem, _ show: Bool) -> String? { ArticleListStore.thumbnail(it, show: show)?.absoluteString }
    #expect(url(plain, true) == "https://x.test/a.jpg" && url(podcast, true) == "https://x.test/cover.jpg")
    #expect(url(item(3), true) == nil && url(plain, false) == nil && url(podcast, false) == nil)
  }

  @Test func positionAtTheTopOrTheEndIsCleared() {
    func saved(_ percent: Double, end: Bool = false) -> ReadingProgress? {
      ReaderStore.progress(from: .init(articleId: 1, end: end, percent: percent, blockHash: "h", blockOffset: 0.5))
    }
    #expect(saved(40) == ReadingProgress(percent: 40, blockHash: "h", blockOffset: 0.5))
    #expect(saved(0.5) == nil && saved(99, end: true) == nil)
  }
}

private func item(_ id: Int64) -> ArticleListItem {
  ArticleListItem(
    id: id, feedId: 1, title: "第 \(id) 篇", titleZh: nil, snippet: "", publishedAt: id, isRead: false, isStarred: false,
    translationState: .none, imageUrl: nil, audio: nil)
}

private actor FakePositions: ReadingProgressService {
  private var percents: [Int64: Double] = [:]
  private(set) var calls = 0
  func set(_ p: [Int64: Double]) { percents = p }
  func progress(_ contents: [ContentID]) async throws(VersoError) -> [ContentID: ReadingProgress] {
    calls += 1
    return Dictionary(uniqueKeysWithValues: percents.map { (.article($0.key), ReadingProgress(percent: $0.value)) }).filter { contents.contains($0.key) }
  }
  func saveProgress(_ content: ContentID, _ progress: ReadingProgress) async throws(VersoError) {}
  func clearProgress(_ content: ContentID) async throws(VersoError) {}
}

/// 会分页（游标 = 上一页最后一篇的 id）；hold 之后的查询等到 release 才返回
private actor PagedArticles: ArticleService {
  private var items: [ArticleListItem] = []
  private var held = false
  private(set) var last: ListQuery?
  private var waiting: [CheckedContinuation<Void, Never>] = []
  func set(_ i: [ArticleListItem]) { items = i.sorted { $0.id > $1.id } }
  func hold() { held = true }
  func release() {
    held = false
    waiting.forEach { $0.resume() }
    waiting = []
  }
  func list(_ q: ListQuery) async throws(VersoError) -> Page<ArticleListItem> {
    if held { await withCheckedContinuation { waiting.append($0) } }
    let after = q.cursor.flatMap(Int64.init) ?? .max
    last = q
    let all = items.filter { $0.id < after && (q.search.isEmpty || $0.title.contains(q.search)) }
    let page = Array(all.prefix(q.limit))
    return Page(items: page, nextCursor: all.count > page.count ? page.last.map { String($0.id) } : nil)
  }
  func get(_ id: Int64) async throws(VersoError) -> Article { throw VersoError(.internal, "没用到") }
  func markRead(_ ids: [Int64], _ read: Bool) async throws(VersoError) {}
  func markAllRead(_ scope: Scope) async throws(VersoError) -> (count: Int, undoToken: String) { (0, "") }
  func undo(_ token: String) async throws(VersoError) {}
  func star(_ id: Int64, _ starred: Bool) async throws(VersoError) {}
  func fetchFullText(_ id: Int64) async throws(VersoError) -> Article { throw VersoError(.internal, "没用到") }
  func recordOpen(_ id: Int64) async throws(VersoError) {}
  func readingScores(days: Int) async throws(VersoError) -> [Int64: Int] { [:] }
}

private func feed(_ id: Int64, _ title: String) -> Feed {
  Feed(
    id: id, folderId: nil, title: title, feedUrl: "https://x.test/feed", siteUrl: nil, iconUrl: "https://x.test/i.png", alwaysFullText: false,
    lastFetchedAt: nil, lastError: nil, unread: 0)
}
