// S1-14 / S1-16 / S1-17 与 tests/feeds/articles-folders-counts.test.ts 的移植（不走网络：直接用刷新入库事务灌数据）。
import Foundation
import GRDB
import Testing
import VersoModels
@testable import VersoStorage

/// 测试数据：建一个源并插入 n 篇文章（与 buildRssWithCount 相同：同一时间戳或每篇早 1 分钟）
func seedFeed(
  _ db: LibraryDatabase, url: String, folderId: Int64? = nil, count: Int, base: EpochMillis = 1_795_000_000_000, sameTimestamp: Bool = false
) throws -> Int64 {
  let feeds = FeedRepository(db)
  let id = try feeds.insert(folderId: folderId, title: url, feedUrl: url, alwaysFullText: false, now: 0)
  let items = (1...max(count, 1)).prefix(count).map { i in
    NewArticle(
      guid: "\(url)#\(i)", title: "Article \(i)", url: "\(url)/p/\(i)", author: nil, snippet: "Body of article \(i).",
      contentHtml: "<p>Body of article \(i).</p>", wordCount: 4, publishedAt: sameTimestamp ? base : base - EpochMillis(i) * 60_000,
      audioUrl: nil, audioDuration: nil, coverUrl: nil)
  }
  _ = try ArticleRepository(db).storeRefresh(feedId: id, siteUrl: nil, iconUrl: nil, etag: nil, lastModified: nil, now: 1, items: items)
  return id
}

@Suite("文章列表与游标")
struct ArticleRepositoryTests {
  @Test("60 篇文章按默认每页 50 条分两页，不重不漏（含相同时间戳 tie-breaker）")
  func pagination() throws {
    let db = try LibraryDatabase.inMemory()
    let feed = try seedFeed(db, url: "https://bulk.example.com/rss.xml", count: 60, sameTimestamp: true)
    let repo = ArticleRepository(db)
    let p1 = try repo.list(ListQuery(scope: .feed(feed), unreadOnly: false))
    #expect(p1.items.count == 50)
    #expect(p1.nextCursor != nil)
    let p2 = try repo.list(ListQuery(scope: .feed(feed), unreadOnly: false, cursor: p1.nextCursor))
    #expect(p2.items.count == 10)
    #expect(p2.nextCursor == nil)
    #expect(Set((p1.items + p2.items).map(\.id)).count == 60)
    // 按 (published_at, id) 倒序
    let ids = (p1.items + p2.items).map(\.id)
    #expect(ids == ids.sorted(by: >))
  }

  @Test("S1-14：5 种范围 × unreadOnly，小页逐页翻完与一次取完结果相同")
  func scopesTimesUnreadOnly() throws {
    let db = try LibraryDatabase.inMemory()
    let folder = try db.insertFolder("F")
    let a = try seedFeed(db, url: "https://a.example.com/rss", folderId: folder, count: 7, sameTimestamp: true)
    let b = try seedFeed(db, url: "https://b.example.com/rss", count: 5)
    let repo = ArticleRepository(db)
    let all = try repo.list(ListQuery(scope: .all, unreadOnly: false, limit: 1000)).items
    try repo.setRead([all[0].id, all[3].id, all[8].id], true)
    try repo.star(all[1].id, true)
    try repo.star(all[3].id, true)

    let current = try repo.list(ListQuery(scope: .all, unreadOnly: false, limit: 1000)).items
    func expected(_ scope: Scope, _ unreadOnly: Bool) -> [Int64] {
      current.filter { item in
        let inScope: Bool =
          switch scope {
          case .all: true
          case .unread: !item.isRead
          case .starred: item.isStarred
          case .folder: item.feedId == a
          case .feed(let id): item.feedId == id
          }
        return inScope && (!unreadOnly || !item.isRead)
      }.map(\.id)
    }
    for scope in [Scope.all, .unread, .starred, .folder(folder), .feed(b)] {
      for unreadOnly in [false, true] {
        var got: [Int64] = []
        var cursor: String?
        repeat {
          let page = try repo.list(ListQuery(scope: scope, unreadOnly: unreadOnly, cursor: cursor, limit: 2))
          got += page.items.map(\.id)
          cursor = page.nextCursor
        } while cursor != nil
        #expect(got == expected(scope, unreadOnly), "\(scope) unreadOnly=\(unreadOnly)")
      }
    }
  }

  @Test("get 只读，不改已读状态；非法页大小 / 游标 → VALIDATION；找不到 → VALIDATION")
  func getAndValidation() throws {
    let db = try LibraryDatabase.inMemory()
    let feed = try seedFeed(db, url: "https://x.example.com/rss", count: 1)
    let repo = ArticleRepository(db)
    let item = try repo.list(ListQuery(scope: .feed(feed), unreadOnly: false)).items[0]
    let article = try repo.get(item.id)
    #expect(article.contentHtml == "<p>Body of article 1.</p>")
    #expect(article.item.isRead == false)
    #expect(try repo.get(item.id).item.isRead == false)
    #expect(throws: VersoError(.validation, "每页条数必须是正整数。")) { try repo.list(ListQuery(scope: .all, unreadOnly: false, limit: 0)) }
    #expect(throws: VersoError(.validation, "分页游标无效。")) { try repo.list(ListQuery(scope: .all, unreadOnly: false, cursor: "eyJ4IjoxfQ")) }
    #expect(throws: VersoError(.validation, "找不到这篇文章。", detail: "article id=999")) { try repo.get(999) }
  }

  @Test("markRead 每 500 条一批：1200 篇一次标完")
  func markReadChunks() throws {
    let db = try LibraryDatabase.inMemory()
    _ = try seedFeed(db, url: "https://big.example.com/rss", count: 1200)
    let repo = ArticleRepository(db)
    let ids = try repo.unreadIds(in: .all)
    #expect(ids.count == 1200)
    try repo.setRead(ids, true)
    #expect(try repo.unreadIds(in: .all).isEmpty)
  }
}

@Suite("计数")
struct CountsTests {
  @Test("counts.unread 等于各源之和；byFolder 包含空文件夹")
  func sums() async throws {
    let db = try LibraryDatabase.inMemory()
    let tech = try db.insertFolder("Tech")
    let news = try db.insertFolder("News")
    let a = try seedFeed(db, url: "https://a.example.com/rss.xml", folderId: tech, count: 3)
    let b = try seedFeed(db, url: "https://b.example.com/rss.xml", folderId: tech, count: 2)
    let c = try seedFeed(db, url: "https://c.example.com/rss.xml", count: 4)
    let repo = ArticleRepository(db)
    try repo.setRead([try repo.list(ListQuery(scope: .feed(a), unreadOnly: false)).items[0].id], true)
    let counts = try await LiveCountsService(db).get()
    #expect(counts.unread == counts.byFeed.values.reduce(0, +))
    #expect(counts.unread == 8)
    #expect(counts.byFeed == [a: 2, b: 2, c: 4])
    #expect(counts.byFolder == [tech: 4, news: 0])
    #expect(counts.starred == 0)
  }

  @Test("S1-16：markRead 后 observe() 在 100ms 内推送新值")
  func observeLatency() async throws {
    let db = try LibraryDatabase.inMemory()
    let feed = try seedFeed(db, url: "https://o.example.com/rss", count: 3)
    let service = LiveCountsService(db)
    var it = service.observe().makeAsyncIterator()
    #expect(await it.next()?.unread == 3)
    let id = try ArticleRepository(db).list(ListQuery(scope: .feed(feed), unreadOnly: false)).items[0].id
    let clock = ContinuousClock()
    let start = clock.now
    try ArticleRepository(db).setRead([id], true)
    let next = await it.next()
    let elapsed = clock.now - start
    #expect(next?.unread == 2)
    #expect(elapsed < .milliseconds(100), "推送耗时 \(elapsed)")
  }

  @Test("observe：星标变化也推送；不影响计数的写入不推送重复值")
  func observeStarred() async throws {
    let db = try LibraryDatabase.inMemory()
    let feed = try seedFeed(db, url: "https://s.example.com/rss", count: 2)
    var it = LiveCountsService(db).observe().makeAsyncIterator()
    _ = await it.next()
    let id = try ArticleRepository(db).list(ListQuery(scope: .feed(feed), unreadOnly: false)).items[0].id
    try db.writer.write { try $0.execute(sql: "UPDATE articles SET title_zh = 'x' WHERE id = ?", arguments: [id]) }
    try ArticleRepository(db).star(id, true)
    #expect(await it.next()?.starred == 1)
  }
}

@Suite("文件夹")
struct FolderTests {
  @Test("S1-17：文件夹增删改、排序；删除文件夹后里面的源 folderId == nil")
  func crud() async throws {
    let db = try LibraryDatabase.inMemory()
    let folders = LiveFolderService(db)
    let tech = try await folders.create("Tech")
    let news = try await folders.create("  News ")
    #expect(news.name == "News")
    #expect(try await folders.rename(news.id, "Daily News").name == "Daily News")
    try await folders.reorder([news.id, tech.id])
    let feeds = FeedRepository(db)
    #expect(try feeds.tree().folders.map(\.id) == [news.id, tech.id])

    let a = try seedFeed(db, url: "https://a.example.com/rss.xml", folderId: tech.id, count: 3)
    let b = try seedFeed(db, url: "https://b.example.com/rss.xml", folderId: tech.id, count: 2)
    #expect(try feeds.tree().folders.first { $0.id == tech.id }?.unread == 5)
    try await folders.remove(tech.id)
    let tree = try feeds.tree()
    #expect(tree.folders.map(\.id) == [news.id])
    #expect(tree.feeds.first { $0.id == a }?.folderId == nil)
    #expect(tree.feeds.first { $0.id == b }?.folderId == nil)
    #expect(tree.feeds.first { $0.id == a }?.unread == 3)
  }

  @Test("名称为空或重名 → VALIDATION；找不到 → VALIDATION")
  func validation() async throws {
    let db = try LibraryDatabase.inMemory()
    let folders = LiveFolderService(db)
    let f = try await folders.create("A")
    _ = try await folders.create("B")
    await #expect(throws: VersoError(.validation, "文件夹名称不能为空。")) { try await folders.create("  ") }
    await #expect(throws: VersoError(.validation, "已经有同名的文件夹了。")) { try await folders.create("A") }
    await #expect(throws: VersoError(.validation, "已经有同名的文件夹了。")) { try await folders.rename(f.id, "B") }
    #expect(try await folders.rename(f.id, "A").name == "A")
    await #expect(throws: VersoError(.validation, "找不到这个文件夹。", detail: "folder id=99")) { try await folders.rename(99, "Z") }
  }

  @Test("删除订阅源连同文章、正文、译文一起删")
  func removeFeedCascades() throws {
    let db = try LibraryDatabase.inMemory()
    let feed = try seedFeed(db, url: "https://c.example.com/rss", count: 4)
    let id = try ArticleRepository(db).list(ListQuery(scope: .feed(feed), unreadOnly: false)).items[0].id
    try db.writer.write {
      try $0.execute(
        sql: "INSERT INTO translations (article_id, para_hash, translated_html, model, created_at) VALUES (?, 'h', 't', 'm', 0)", arguments: [id])
    }
    try FeedRepository(db).delete(feed)
    try db.writer.read { db in
      #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM articles") == 0)
      #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM article_bodies") == 0)
      #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM translations") == 0)
    }
  }
}
