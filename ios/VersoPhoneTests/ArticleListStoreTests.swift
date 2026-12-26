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

  func store(_ scope: Scope, translation: (any TranslationService)? = nil, settings: (any SettingsService)? = nil) -> ArticleListStore {
    ArticleListStore(
      scope: scope, articles: kit.articles, feeds: kit.feeds, counts: kit.counts, translation: translation, events: events, settings: settings)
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
    #expect(row.feedTitle == "field notes")
    #expect(row.feedIconURL?.absoluteString == "https://x.example/icon.png")
    #expect(row.thumbnailURL?.absoluteString == "https://x.example/a.jpg")
    #expect(row.isRead && row.isStarred && row.translated)

    // 没译文 / 中文源：速览显示原标题；部分已译不算「已翻译」
    it.titleZh = nil
    it.translationState = .partial
    let plain = ArticleRowModel.make(it, feed: nil, now: ms(now))
    #expect(plain.skimTitle == "The Notes" && plain.titleZh == nil && !plain.translated)
    #expect(plain.feedTitle == "")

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

  /// 「下一篇」：按列表顺序、跳过已读（未读范围），翻到页尾再取一页，最后一篇之后为 nil
  @Test func nextFollowsListSkipsReadAndLoadsMore() async throws {
    let lib = try Library(count: 5, base: base)
    let store = lib.store(.unread)
    store.pageSize = 3
    await store.start()
    let all = try await lib.kit.articles.list(ListQuery(scope: .unread, unreadOnly: true, limit: 50)).items.map(\.id)
    #expect(all.count == 7 && store.items.count == 3)

    store.opened(all[0])
    await store.toggleRead(all[1])
    #expect(await store.next(after: all[0])?.id == all[2])

    // 连着看到底：每篇恰好出现一次，包括没加载的页
    var seen: [Int64] = []
    var cur = all[0]
    while let n = await store.next(after: cur) {
      store.opened(n.id)
      seen.append(n.id)
      cur = n.id
    }
    #expect(seen == Array(all[2...]))
    #expect(await store.next(after: -1) == nil)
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

  /// 设置「自动翻译列表标题」「列表标题：只看译文」对普通列表生效，改了立刻更新
  @Test func titleSettingsApplyToPlainList() async throws {
    let lib = try Library(count: 2, base: base)
    let settings = LiveSettingsService(lib.db, secrets: InMemorySecretStore())
    let fake = FakeTitleTranslator()
    let store = lib.store(.all, translation: fake, settings: settings)
    await store.start()
    #expect(fake.requested.isEmpty)

    _ = try await settings.update { $0.autoTranslateTitles = true }
    try await waitUntil { store.sections.flatMap(\.rows).filter { $0.titleZh != nil }.count == 2 }
    #expect(fake.requested.map(\.count) == [2])  // 中文标题不送

    _ = try await settings.update { $0.listTitleMode = .translationOnly }
    try await waitUntil { store.sections.flatMap(\.rows).filter { $0.title.hasPrefix("译：") }.count == 2 }
    #expect(store.sections.flatMap(\.rows).allSatisfy { $0.titleZh == nil })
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

  @Test func mergeNewSetsNextCursorWhenOriginallyEmpty() async throws {
    let lib = try Library(count: 0, base: base)
    let emptyFeed = try FeedRepository(lib.db).insert(
      folderId: nil, title: "Empty", feedUrl: "https://c.example.com/rss", alwaysFullText: false, now: 0)
    let store = lib.store(.feed(emptyFeed))
    store.pageSize = 30
    await store.start()
    #expect(store.items.isEmpty)
    #expect(!store.hasMore)

    let newItems = (0..<65).map { i in
      NewArticle(
        guid: "c#\(i)", title: "New \(i)", url: "https://example.com/c/\(i)", author: nil, snippet: "Body \(i)",
        contentHtml: "<p>Body \(i)</p>", wordCount: 2, publishedAt: base - EpochMillis(i) * 60_000,
        audioUrl: nil, audioDuration: nil, coverUrl: nil)
    }
    _ = try ArticleRepository(lib.db).storeRefresh(
      feedId: emptyFeed, siteUrl: nil, iconUrl: nil, etag: nil, lastModified: nil, now: 2, items: newItems)

    await store.mergeNew()
    #expect(store.items.count == 30)
    #expect(store.hasMore)
    await store.loadMore()
    await store.loadMore()
    #expect(store.items.count == 65)
    #expect(!store.hasMore)
  }

  @Test func syncReturnedUpdatesOpenedAndVisibleRowsInPlace() async throws {
    let lib = try Library(count: 3, base: base)
    let store = lib.store(.unread)
    await store.start()
    let first = try #require(store.items.first?.id)
    let second = store.items[1].id
    store.rowAppeared(second)

    store.opened(first)
    #expect(store.item(first)?.isRead == true)
    try await lib.kit.articles.markRead([first], false)
    try await lib.kit.articles.star(first, true)
    try TranslationRepository(lib.db).saveTitleZh(articleId: first, html: "译文标题")
    try TranslationRepository(lib.db).setState(articleId: first, .done)

    try await lib.kit.articles.markRead([second], true)
    try await lib.kit.articles.star(second, true)

    await store.syncReturned()
    #expect(store.items.count == 5)
    let updatedFirst = try #require(store.item(first))
    #expect(!updatedFirst.isRead && updatedFirst.isStarred)
    #expect(updatedFirst.titleZh == "译文标题" && updatedFirst.translationState == .done)
    let updatedSecond = try #require(store.item(second))
    #expect(updatedSecond.isRead && updatedSecond.isStarred)
  }

  @Test func skimRapidToggleStaleCancelDoesNotBlockTitles() async throws {
    let lib = try Library(count: 40, base: base)
    let translator = ControllableTitleTranslator()
    let store = lib.store(.all, translation: translator)
    store.pageSize = 20
    await store.start()

    store.setSkim(true)
    try await waitUntil { translator.callCount == 1 }
    store.setSkim(false)
    store.setSkim(true)
    try await waitUntil { translator.callCount == 2 }

    // 旧任务迟到的取消回调不得覆写新任务或锁死后续翻译
    translator.resolve(at: 0, with: .failure(VersoError(.cancelled, "已取消")))
    try await Task.sleep(for: .milliseconds(20))
    #expect(store.titlesRunning)

    let secondIds = translator.ids(at: 1)
    translator.resolve(at: 1, with: .success(Dictionary(uniqueKeysWithValues: secondIds.map { ($0, "译：\($0)") })))
    try await waitUntil { !store.titlesRunning }
    #expect(secondIds.allSatisfy { store.item($0)?.titleZh == "译：\($0)" })

    // 后续翻页仍能继续翻译新页标题
    await store.loadMore()
    try await waitUntil { translator.callCount == 3 }
    let thirdIds = translator.ids(at: 2)
    translator.resolve(at: 2, with: .success(Dictionary(uniqueKeysWithValues: thirdIds.map { ($0, "译：\($0)") })))
    try await waitUntil { !store.titlesRunning }
    #expect(thirdIds.allSatisfy { store.item($0)?.titleZh == "译：\($0)" })
  }

  @Test func loadMoreFailureSetsErrorAndCanRetry() async throws {
    let lib = try Library(count: 60, base: base)
    let proxy = FailingNextPageArticleService(lib.kit.articles)
    let store = ArticleListStore(
      scope: .all, articles: proxy, feeds: lib.kit.feeds, counts: lib.kit.counts, translation: nil, events: lib.events)
    store.pageSize = 30
    await store.start()
    #expect(store.items.count == 30)
    let cursorBefore = try #require(store.nextCursor)
    #expect(store.loadMoreError == nil)

    await store.loadMore()
    #expect(store.items.count == 30)
    #expect(store.nextCursor == cursorBefore)
    #expect(store.loadMoreError == "分页读取失败")

    await store.loadMore()
    #expect(store.loadMoreError == nil)
    #expect(store.items.count == 60)
    #expect(store.nextCursor != cursorBefore)

    await store.loadMore()
    #expect(store.items.count == 62)
    #expect(!store.hasMore)
  }

  @Test func markAllReadLoadMoreThenUndoRestoresPagination() async throws {
    let lib = try Library(count: 70, base: base)
    let store = lib.store(.unread)
    store.pageSize = 30
    await store.start()
    #expect(store.items.count == 30)
    #expect(store.hasMore)

    await store.markAllRead()
    #expect(store.items.allSatisfy { $0.isRead })
    await store.loadMore()
    #expect(store.items.count == 30)
    #expect(!store.hasMore)

    await store.undo()
    #expect(store.items.allSatisfy { !$0.isRead })
    #expect(store.hasMore)
    await store.loadMore()
    await store.loadMore()
    #expect(store.items.count == 72)
    #expect(!store.hasMore)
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

  func view(_ content: ContentID) async throws(VersoError) -> TranslationView { throw .internal("unused") }
  func estimate(_ content: ContentID) async throws(VersoError) -> Estimate { throw .internal("unused") }
  func start(_ content: ContentID, mode: TranslateMode, priorityBlockIds: [String]) async throws(VersoError) {}
  func retryBlock(_ content: ContentID, _ blockId: String) async throws(VersoError) {}
  func stop(_ content: ContentID) async {}
  func clear(_ content: ContentID) async throws(VersoError) {}
  func testConnection() async throws(VersoError) -> ConnectionTest { throw .internal("unused") }
  func listModels() async throws(VersoError) -> [String] { [] }
}

/// 可按序号手动放行返回结果的标题翻译桩，用于测速览快速开关竞态
private final class ControllableTitleTranslator: TranslationService, @unchecked Sendable {
  private let lock = NSLock()
  private var calls: [(ids: [Int64], cont: CheckedContinuation<Result<[Int64: String], VersoError>, Never>)] = []

  var callCount: Int { lock.withLock { calls.count } }

  func ids(at index: Int) -> [Int64] { lock.withLock { calls[index].ids } }

  func resolve(at index: Int, with result: Result<[Int64: String], VersoError>) {
    let cont = lock.withLock { calls[index].cont }
    cont.resume(returning: result)
  }

  func translateTitles(_ ids: [Int64]) async throws(VersoError) -> [Int64: String] {
    let result: Result<[Int64: String], VersoError> = await withCheckedContinuation { cont in
      lock.withLock { calls.append((ids, cont)) }
    }
    switch result {
    case .success(let map): return map
    case .failure(let error): throw error
    }
  }

  func view(_ content: ContentID) async throws(VersoError) -> TranslationView { throw .internal("unused") }
  func estimate(_ content: ContentID) async throws(VersoError) -> Estimate { throw .internal("unused") }
  func start(_ content: ContentID, mode: TranslateMode, priorityBlockIds: [String]) async throws(VersoError) {}
  func retryBlock(_ content: ContentID, _ blockId: String) async throws(VersoError) {}
  func stop(_ content: ContentID) async {}
  func clear(_ content: ContentID) async throws(VersoError) {}
  func testConnection() async throws(VersoError) -> ConnectionTest { throw .internal("unused") }
  func listModels() async throws(VersoError) -> [String] { [] }
}

/// 包装真实 ArticleService：第一次带 cursor 的翻页抛错，之后正常透传
private final class FailingNextPageArticleService: ArticleService, @unchecked Sendable {
  private let base: any ArticleService
  private let lock = NSLock()
  private var failNextPaged = true

  init(_ base: any ArticleService) { self.base = base }

  func list(_ query: ListQuery) async throws(VersoError) -> Page<ArticleListItem> {
    if query.cursor != nil {
      let shouldFail = lock.withLock {
        let f = failNextPaged
        failNextPaged = false
        return f
      }
      if shouldFail { throw VersoError(.internal, "分页读取失败") }
    }
    return try await base.list(query)
  }

  func get(_ id: Int64) async throws(VersoError) -> Article { try await base.get(id) }
  func markRead(_ ids: [Int64], _ read: Bool) async throws(VersoError) { try await base.markRead(ids, read) }
  func markAllRead(_ scope: Scope) async throws(VersoError) -> (count: Int, undoToken: String) { try await base.markAllRead(scope) }
  func undo(_ token: String) async throws(VersoError) { try await base.undo(token) }
  func star(_ id: Int64, _ starred: Bool) async throws(VersoError) { try await base.star(id, starred) }
  func fetchFullText(_ id: Int64) async throws(VersoError) -> Article { try await base.fetchFullText(id) }
  func recordOpen(_ id: Int64) async throws(VersoError) { try await base.recordOpen(id) }
  func readingScores(days: Int) async throws(VersoError) -> [Int64: Int] { try await base.readingScores(days: days) }
}
