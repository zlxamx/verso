// 侧栏「最常读」排序的数据：v3 迁移回填、记录打开、按源算阅读分；以及 feedSortOrder 设置的读写。
import Foundation
import GRDB
import Testing
import VersoModels
@testable import VersoStorage

@Suite("阅读记录")
struct ReadingScoresTests {
  private func articleIds(_ db: LibraryDatabase, feed: Int64) throws -> [Int64] {
    try db.writer.read { try Int64.fetchAll($0, sql: "SELECT id FROM articles WHERE feed_id = ? ORDER BY id", arguments: [feed]) }
  }

  @Test("v2 老库升级到最新：已有表不变；翻译过、加过星标的文章回填进 article_opens")
  func upgradeBackfills() throws {
    let path = StoragePaths.tempDB()
    defer { try? FileManager.default.removeItem(atPath: path) }
    do {
      let q = try DatabaseQueue(path: path)
      try q.write { db in
        for (i, sql) in Migrations.all.prefix(2).enumerated() {
          try db.execute(sql: sql)
          try db.execute(sql: "PRAGMA user_version = \(i + 1)")
        }
        try db.execute(sql: "INSERT INTO feeds (id, title, feed_url, created_at) VALUES (1, 'F', 'https://a.test/rss', 0)")
        for id in 1...3 {
          try db.execute(
            sql: "INSERT INTO articles (id, feed_id, guid, title, published_at, fetched_at, is_starred) VALUES (?, 1, ?, 'T', 0, ?, ?)",
            arguments: [id, "g\(id)", id * 100, id == 2 ? 1 : 0])
        }
        try db.execute(sql: "INSERT INTO translations VALUES (1, 'h1', '<p>甲</p>', 'm', 500), (1, 'h2', '<p>乙</p>', 'm', 700)")
      }
    }
    let before = try schema(try LibraryDatabase.openReadOnly(path: path)).filter { $0.name != "article_opens" }
    let db = try LibraryDatabase.open(path: path)
    #expect(try db.userVersion() == Migrations.all.count)
    #expect(try schema(db).filter { !MigrationTests.v3Objects.union(MigrationTests.v4Objects).union(MigrationTests.v7Objects).union(MigrationTests.v8Objects).contains($0.name) } == before)
    let rows = try db.writer.read { db in
      try Row.fetchAll(db, sql: "SELECT article_id, opened_at FROM article_opens ORDER BY article_id").map { [$0[0] as Int64, $0[1] as Int64] }
    }
    // 第 1 篇取最近一段译文的时间；第 2 篇星标取抓取时间；第 3 篇没有记录
    #expect(rows == [[1, 700], [2, 200]])
  }

  @Test("记录打开：同一篇反复打开只留最近一次；文章不存在时什么也不做；删源时记录一起删")
  func recordOpen() throws {
    let db = try LibraryDatabase.inMemory()
    let feed = try seedFeed(db, url: "https://a.test/rss", count: 2)
    let repo = ArticleRepository(db)
    let ids = try articleIds(db, feed: feed)
    try repo.recordOpen(ids[0], at: 1_000)
    try repo.recordOpen(ids[0], at: 2_000)
    try repo.recordOpen(999_999, at: 3_000)
    let rows = try db.writer.read { try Int64.fetchAll($0, sql: "SELECT opened_at FROM article_opens") }
    #expect(rows == [2_000])
    try FeedRepository(db).delete(feed)
    #expect(try db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM article_opens") } == 0)
  }

  @Test("阅读分：只算时间窗口内的打开，翻译过的多算 1，没读过的源不出现")
  func scores() throws {
    let db = try LibraryDatabase.inMemory()
    let a = try seedFeed(db, url: "https://a.test/rss", count: 3)
    let b = try seedFeed(db, url: "https://b.test/rss", count: 3)
    _ = try seedFeed(db, url: "https://c.test/rss", count: 3)
    let repo = ArticleRepository(db)
    let aIds = try articleIds(db, feed: a), bIds = try articleIds(db, feed: b)
    try repo.recordOpen(aIds[0], at: 10_000)
    try repo.recordOpen(aIds[1], at: 10_000)
    try repo.recordOpen(aIds[2], at: 500)  // 窗口外
    try repo.recordOpen(bIds[0], at: 10_000)
    try db.writer.write { try $0.execute(sql: "UPDATE articles SET translation_state = 'done' WHERE id = ?", arguments: [bIds[0]]) }
    #expect(try repo.readingScores(since: 1_000) == [a: 2, b: 2])
  }

  @Test("feedSortOrder：按 TS 风格的字符串读写，未知值取默认「添加顺序」")
  func sortOrderSetting() {
    #expect(SettingsCodec.decode(["feedSortOrder": "most-read"]).feedSortOrder == .mostRead)
    #expect(SettingsCodec.decode(["feedSortOrder": "name"]).feedSortOrder == .name)
    #expect(SettingsCodec.decode(["feedSortOrder": "random"]).feedSortOrder == .added)
    var new = Settings()
    new.feedSortOrder = .mostRead
    let merged = SettingsCodec.merge(["x": 1], old: Settings(), new: new)
    #expect(merged["feedSortOrder"] as? String == "most-read")
    #expect(merged["x"] as? Int == 1)
  }

  @Test("打开记录从哪天开始：回填的不算，没有记录时是空的")
  func firstRecordedOpen() throws {
    let db = try LibraryDatabase.inMemory()
    let ids = try articleIds(db, feed: try seedFeed(db, url: "https://a.test/rss", count: 4))
    let repo = ArticleRepository(db)
    #expect(try repo.firstRecordedOpen() == nil)
    let fetched = try #require(try db.writer.read { try Int64.fetchOne($0, sql: "SELECT fetched_at FROM articles WHERE id = ?", arguments: [ids[0]]) })
    try repo.recordOpen(ids[0], at: fetched)  // 按星标回填的样子
    #expect(try repo.firstRecordedOpen() == nil)
    try repo.recordOpen(ids[1], at: fetched + 9_000)
    try repo.recordOpen(ids[2], at: fetched + 5_000)
    #expect(try repo.firstRecordedOpen() == fetched + 5_000)
  }

  @Test("整理订阅的计数：只数这段时间的，没文章的源也在")
  func feedReview() throws {
    let db = try LibraryDatabase.inMemory()
    let base: EpochMillis = 1_795_000_000_000
    let a = try seedFeed(db, url: "https://a.test/rss", count: 5)
    let b = try FeedRepository(db).insert(folderId: nil, title: "B", feedUrl: "https://b.test/rss", alwaysFullText: false, now: 0)
    let repo = ArticleRepository(db)
    let ids = try articleIds(db, feed: a)
    try repo.recordOpen(ids[0], at: base)
    try repo.recordOpen(ids[1], at: 5)
    try repo.star(ids[2], true)
    // 每篇早一分钟：三分钟内有 3 篇
    let r = try repo.feedReview(since: base - 3 * 60_000)
    #expect(r[a] == FeedReview(total: 5, arrived: 3, opened: 1, lastOpenedAt: base, starred: 1, excerpts: 0, addedAt: 0))
    #expect(r[b] == FeedReview(total: 0, arrived: 0, opened: 0, lastOpenedAt: nil, starred: 0, excerpts: 0, addedAt: 0))
  }
}
