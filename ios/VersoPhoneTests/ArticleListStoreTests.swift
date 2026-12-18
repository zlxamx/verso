// M2：文章列表的分组、行数据映射、分页、已读/星标、全部标为已读 + 撤销、速览标题翻译。
// 库是内存库，用真实的 FeedsKit（不联网：不刷新）。
import Foundation
import Testing
import VersoDOM
import VersoFeeds
import VersoModels
import VersoStorage
import VersoTranslation
@testable import VersoPhone

private let day: EpochMillis = 86_400_000

private func ms(_ d: Date) -> EpochMillis { EpochMillis(d.timeIntervalSince1970 * 1000) }

private func item(_ id: Int64, at ts: EpochMillis, title: String = "Title", zh: String? = nil, read: Bool = false) -> ArticleListItem {
  ArticleListItem(
    id: id, feedId: 1, title: title, titleZh: zh, snippet: "Snippet \(id)", publishedAt: ts, isRead: read, isStarred: false,
    translationState: .none, imageUrl: nil, audio: nil)
}

@MainActor
private struct Library {
  let db: LibraryDatabase
  let kit: FeedsKit
  let events = LocalEventBus()
  let feedA: Int64
  let feedB: Int64

  /// feedA：count 篇英文标题；feedB：2 篇中文标题。每篇早 1 分钟，最新一篇是 base
  init(count: Int, base: EpochMillis) throws {
    db = try LibraryDatabase.inMemory()
    kit = FeedsKit(db: db, http: URLSessionHTTPClient(), worker: try DOMWorker(bundle: .main, lazy: true), events: events)
    let feeds = FeedRepository(db)
    feedA = try feeds.insert(folderId: nil, title: "Field Notes", feedUrl: "https://a.example.com/rss", alwaysFullText: false, now: 0)
    feedB = try feeds.insert(folderId: nil, title: "夜航船", feedUrl: "https://b.example.com/rss", alwaysFullText: false, now: 0)
    try Self.seed(db, feedA, count: count, base: base) { "Article \($0)" }
    try Self.seed(db, feedB, count: 2, base: base - 30_000) { "中文标题第\($0)篇" }
  }

  private static func seed(_ db: LibraryDatabase, _ feed: Int64, count: Int, base: EpochMillis, title: (Int) -> String) throws {
    let items = (0..<count).map { i in
      NewArticle(
        guid: "\(feed)#\(i)", title: title(i), url: "https://example.com/\(feed)/\(i)", author: nil, snippet: "Body \(i)",
        contentHtml: "<p>Body \(i)</p>", wordCount: 2, publishedAt: base - EpochMillis(i) * 60_000,
        audioUrl: nil, audioDuration: nil, coverUrl: nil)
    }
    _ = try ArticleRepository(db).storeRefresh(feedId: feed, siteUrl: nil, iconUrl: nil, etag: nil, lastModified: nil, now: 1, items: items)
  }

  func store(_ scope: Scope, translation: (any TranslationService)? = nil) -> ArticleListStore {
    ArticleListStore(scope: scope, articles: kit.articles, feeds: kit.feeds, counts: kit.counts, translation: translation, events: events)
  }
}

@MainActor
struct ArticleListGroupingTests {
  @Test func groupsTodayYesterdayEarlierInOrder() {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 9))!
    let midnight = ms(cal.startOfDay(for: now))
    let items = [
      item(1, at: ms(now) + 60_000),  // 未来时间也算今天
      item(2, at: midnight + 1),
      item(3, at: midnight - 1),
      item(4, at: midnight - day),
      item(5, at: midnight - day - 1),
      item(6, at: midnight - 30 * day),
    ]
    let sections = ArticleSection.group(items, feeds: [:], now: now, calendar: cal)
    #expect(sections.map(\.id) == [.today, .yesterday, .earlier])
    #expect(sections.map { $0.rows.map(\.id) } == [[1, 2], [3, 4], [5, 6]])
    #expect(sections.map(\.id.rawValue) == ["今天", "昨天", "更早"])
  }

  @Test func emptyGroupsAreOmitted() {
    let now = Date()
    let sections = ArticleSection.group([item(1, at: ms(now) - 40 * day)], feeds: [:], now: now, calendar: .current)
    #expect(sections.map(\.id) == [.earlier])
  }

  @Test func rowMapping() {
    let now = Date()
    let feed = Feed(
      id: 1, folderId: nil, title: "field notes", feedUrl: "u", siteUrl: nil, iconUrl: "https://x.example/icon.png",
      alwaysFullText: false, lastFetchedAt: nil, lastError: nil, unread: 0)
    var it = item(7, at: ms(now) - 2 * 3_600_000, title: "The Notes", zh: "笔记", read: true)
    it.isStarred = true
    it.translationState = .done
    it.imageUrl = "https://x.example/a.jpg"
    let row = ArticleRowModel.make(it, feed: feed, now: ms(now))
    #expect(row.title == "The Notes")
    #expect(row.titleZh == "笔记")
    #expect(row.skimTitle == "笔记")
    #expect(row.timeText == "2 小时前")
    #expect(row.feedTitle == "field notes" && row.feedInitial == "F")
    #expect(row.feedIconURL?.absoluteString == "https://x.example/icon.png")
    #expect(row.thumbnailURL?.absoluteString == "https://x.example/a.jpg")
    #expect(row.isRead && row.isStarred && row.translated)

    // 没译文 / 中文源：速览显示原标题；部分已译不算「已翻译」
    it.titleZh = nil
    it.translationState = .partial
    let plain = ArticleRowModel.make(it, feed: nil, now: ms(now))
    #expect(plain.skimTitle == "The Notes" && plain.titleZh == nil && !plain.translated)
    #expect(plain.feedTitle == "" && plain.feedInitial == "·")

    // 无标题：摘要当标题，不显示译文
    let untitled = ArticleRowModel.make(item(8, at: ms(now), title: "  ", zh: "x"), feed: nil, now: ms(now))
    #expect(untitled.title == "Snippet 8" && untitled.skimTitle == "Snippet 8" && untitled.titleZh == nil)

    // 播客封面优先
    it.audio = AudioInfo(url: "https://x.example/a.mp3", durationSec: nil, coverUrl: "https://x.example/cover.jpg")
    #expect(ArticleRowModel.make(it, feed: nil, now: ms(now)).thumbnailURL?.absoluteString == "https://x.example/cover.jpg")
  }
}

@MainActor
struct ArticleListStoreTests {
  private let base = ms(Date()) - 60_000

  @Test func loadsPagesAndTitles() async throws {
    let lib = try Library(count: 70, base: base)
    let store = lib.store(.unread)
    store.pageSize = 30
    await store.start()
    #expect(store.items.count == 30)
    #expect(store.hasMore)
    #expect(store.title == "未读")
    #expect(store.subtitle.hasPrefix("72 篇 · ") && store.subtitle.hasSuffix("更新"))
    await store.loadMore()
    await store.loadMore()
    #expect(store.items.count == 72)
    #expect(!store.hasMore)
    #expect(Set(store.items.map(\.id)).count == 72)
    #expect(store.sections.flatMap(\.rows).count == 72)

    let feed = lib.store(.feed(lib.feedB))
    await feed.start()
    #expect(feed.title == "夜航船")
    #expect(feed.subtitle.hasPrefix("2 篇未读 · "))
    #expect(feed.items.count == 2)
  }

  @Test func unreadScopeKeepsJustReadRows() async throws {
    let lib = try Library(count: 3, base: base)
    let store = lib.store(.unread)
    await store.start()
    let first = try #require(store.items.first?.id)
    store.opened(first)
    await store.toggleRead(store.items[1].id)
    #expect(store.items.count == 5)
    #expect(store.items.filter(\.isRead).count == 2)
    // 库里真的变了（toggleRead 写库；opened 由阅读页写库，这里不写）
    let unread = try await lib.kit.articles.list(ListQuery(scope: .unread, unreadOnly: true)).items
    #expect(unread.count == 4)

    await store.toggleStar(first)
    #expect(store.item(first)?.isStarred == true)
    let starred = try await lib.kit.articles.list(ListQuery(scope: .starred, unreadOnly: false)).items
    #expect(starred.map(\.id) == [first])
  }

  @Test func markAllReadThenUndo() async throws {
    let lib = try Library(count: 4, base: base)
    let store = lib.store(.feed(lib.feedA))
    await store.start()
    await store.toggleRead(store.items[0].id)  // 已读的一篇撤销后仍是已读

    await store.markAllRead()
    let allRead = store.items.allSatisfy { $0.isRead }
    #expect(allRead)
    #expect(store.toast?.message == "已将 3 篇标为已读")
    #expect(store.toast?.undo?.ids.count == 3)
    let after = try await lib.kit.counts.get().byFeed
    #expect((after[lib.feedA] ?? 0) == 0)
    #expect(after[lib.feedB] == 2)  // 另一个源不受影响

    await store.undo()
    #expect(store.toast == nil)
    #expect(store.items.filter { !$0.isRead }.count == 3)
    #expect(store.items[0].isRead)
    let restored = try await lib.kit.counts.get().byFeed
    #expect(restored[lib.feedA] == 3)
  }

  @Test func markAllReadWithNothingUnread() async throws {
    let lib = try Library(count: 1, base: base)
    let store = lib.store(.feed(lib.feedA))
    await store.start()
    await store.markAllRead()
    await store.markAllRead()
    #expect(store.toast?.message == "没有未读的文章")
    #expect(store.toast?.undo == nil)
  }

  @Test func emptyScope() async throws {
    let lib = try Library(count: 0, base: base)
    let store = lib.store(.starred)
    await store.start()
    #expect(store.loadedOnce && store.sections.isEmpty && store.error == nil)
  }

  @Test func skimTranslatesOnlyNonChineseTitles() async throws {
    let lib = try Library(count: 3, base: base)
    let fake = FakeTitleTranslator()
    let store = lib.store(.all, translation: fake)
    await store.start()
    store.setSkim(true)
    #expect(store.titlesRunning)
    try await waitUntil { !store.titlesRunning }
    #expect(fake.requested.count == 1)
    #expect(fake.requested[0].count == 3)  // 中文标题不送
    let rows = store.sections.flatMap(\.rows)
    #expect(rows.filter { $0.skimTitle.hasPrefix("译：") }.count == 3)
    #expect(rows.contains { $0.skimTitle == "中文标题第0篇" })
  }

  @Test func skimWithoutKeyShowsOriginalSilently() async throws {
    let lib = try Library(count: 2, base: base)
    let coordinator = TranslationCoordinator(
      db: lib.db, worker: try DOMWorker(bundle: .main, lazy: true), client: DeepSeekClient(), secrets: InMemorySecretStore(),
      settings: { VersoModels.Settings() }, events: lib.events)
    let store = lib.store(.all, translation: coordinator)
    await store.start()
    store.setSkim(true)
    try await waitUntil { !store.titlesRunning }
    #expect(store.toast == nil)
    #expect(store.sections.flatMap(\.rows).contains { $0.skimTitle == "Article 0" })
    store.setSkim(false)
    #expect(!store.skim)
  }

  @Test func titleTranslatedEventPatchesRow() async throws {
    let lib = try Library(count: 1, base: base)
    let store = lib.store(.all)
    await store.start()
    let id = try #require(store.items.first { $0.title == "Article 0" }?.id)
    lib.events.emit(.titleTranslated(articleId: id, titleZh: "第 0 篇"))
    try await waitUntil { store.item(id)?.titleZh == "第 0 篇" }
  }
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
  for _ in 0..<200 {
    if condition() { return }
    try await Task.sleep(for: .milliseconds(10))
  }
  Issue.record("等待超时")
}

/// 只实现 translateTitles：每条译成「译：原文」
private final class FakeTitleTranslator: TranslationService, @unchecked Sendable {
  private let lock = NSLock()
  private var _requested: [[Int64]] = []
  var requested: [[Int64]] { lock.withLock { _requested } }

  func translateTitles(_ ids: [Int64]) async throws(VersoError) -> [Int64: String] {
    lock.withLock { _requested.append(ids) }
    return Dictionary(uniqueKeysWithValues: ids.map { ($0, "译：\($0)") })
  }

  func view(_ articleId: Int64) async throws(VersoError) -> TranslationView { throw .internal("unused") }
  func estimate(_ articleId: Int64) async throws(VersoError) -> Estimate { throw .internal("unused") }
  func start(_ articleId: Int64, mode: TranslateMode, priorityBlockIds: [String]) async throws(VersoError) {}
  func retryBlock(_ articleId: Int64, _ blockId: String) async throws(VersoError) {}
  func stop(_ articleId: Int64) async {}
  func clear(_ articleId: Int64) async throws(VersoError) {}
  func testConnection() async throws(VersoError) -> ConnectionTest { throw .internal("unused") }
  func listModels() async throws(VersoError) -> [String] { [] }
}
