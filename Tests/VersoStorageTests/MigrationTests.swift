// S1-01 / S1-02：表结构与基线完全一致；v1/v2 SQL 冻结防篡改；老库升级不动已有表。
import CryptoKit
import Foundation
import GRDB
import Testing
import VersoModels
@testable import VersoStorage

enum StoragePaths {
  static let macos = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  static let golden = macos.appending(path: "Tests/Golden")

  static func tempDB() -> String {
    FileManager.default.temporaryDirectory.appending(path: "verso-test-\(UUID().uuidString).db").path
  }
}

struct SchemaObject: Codable, Equatable {
  var type: String
  var name: String
  var tbl_name: String
  var sql: String?
}

func schema(_ db: LibraryDatabase) throws -> [SchemaObject] {
  try db.writer.read { db in
    try Row.fetchAll(db, sql: "SELECT type, name, tbl_name, sql FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name")
      .map { SchemaObject(type: $0["type"], name: $0["name"], tbl_name: $0["tbl_name"], sql: $0["sql"]) }
  }
}

@Suite("数据库迁移")
struct MigrationTests {
  static let v3Objects: Set<String> = ["article_opens", "idx_article_opens_at"]
  /// N1-01 笔记与卡片库
  static let v4Objects: Set<String> = [
    "excerpts", "idx_excerpts_article", "idx_excerpts_status", "idx_excerpts_updated", "cards", "idx_cards_updated",
    "card_excerpts", "idx_card_excerpts_excerpt", "card_links", "idx_card_links_target"
  ]
  /// 阅读位置
  static let v7Objects: Set<String> = ["article_progress"]
  /// 电子书
  static let v8Objects: Set<String> = [
    "books", "idx_books_hash", "book_chapters", "book_toc", "idx_book_toc_chapter", "book_progress", "idx_book_progress_chapter",
    "chapter_translations", "book_excerpts", "idx_book_excerpts_book", "idx_book_excerpts_uid", "idx_book_excerpts_chapter"
  ]

  struct SchemaGolden: Decodable {
    var userVersion: Int
    var objects: [SchemaObject]
  }

  @Test("S1-01：新建空库里 v1、v2 的表结构与 Electron 版（openDb）逐字相同；v3 起只多出新增的表和索引")
  func newDatabaseSchema() throws {
    let golden = try JSONDecoder().decode(SchemaGolden.self, from: Data(contentsOf: StoragePaths.golden.appending(path: "schema/schema.json")))
    let path = StoragePaths.tempDB()
    defer { try? FileManager.default.removeItem(atPath: path) }
    let db = try LibraryDatabase.open(path: path)
    #expect(golden.userVersion == 2)
    #expect(try db.userVersion() == Migrations.all.count)
    let objects = try schema(db)
    #expect(objects.filter { golden.objects.map(\.name).contains($0.name) } == golden.objects)
    #expect(Set(objects.map(\.name)).subtracting(golden.objects.map(\.name)) == Self.v3Objects.union(Self.v4Objects).union(Self.v7Objects).union(Self.v8Objects))
    // 不能有 GRDB 自己的迁移表
    #expect(try schema(db).allSatisfy { !$0.name.hasPrefix("grdb_") })
  }

  @Test("v1、v2 迁移 SQL 保持冻结，与历史基准逐字节一致")
  func migrationsVerbatim() throws {
    let expected = [
      "0e9173e46face5a6635d87f673e4813eb02731b24157069544a581cc9edb73bb",
      "ad8897b76ef2cb8f3658bdee7c97066e106ae261fbda3ba09649d9e01102a43a"
    ]
    let actual = Migrations.all.prefix(2).map { sql in
      SHA256.hash(data: Data(sql.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    #expect(Array(actual) == expected)
  }

  @Test("迁移到最新版本，重复打开不重复执行")
  func migrateOnce() throws {
    let path = StoragePaths.tempDB()
    defer { try? FileManager.default.removeItem(atPath: path) }
    let db = try LibraryDatabase.open(path: path)
    #expect(try db.userVersion() == Migrations.all.count)
    let tables = try db.writer.read { try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name") }
    #expect(
      tables == [
        "article_bodies", "article_opens", "article_progress", "articles", "book_chapters", "book_excerpts",
        "book_progress", "book_toc", "books", "card_excerpts", "card_links", "cards", "chapter_translations", "excerpts", "feeds", "folders", "settings",
        "translations", "usage_log"
      ])
    try db.writer.write { try $0.execute(sql: "INSERT INTO folders (name) VALUES ('x')") }
    // 再打开一次：不重跑迁移（重跑 v1 会因为表已存在而失败），数据还在
    let again = try LibraryDatabase.open(path: path)
    #expect(try again.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM folders") } == 1)
  }

  @Test("冷热分表：直接写入 articles.content_html 会自动迁移至 article_bodies 并清空热表字段")
  func hotColdTrigger() throws {
    let db = try LibraryDatabase.inMemory()
    try db.writer.write { db in
      try db.execute(sql: "INSERT INTO feeds (id, title, feed_url, created_at) VALUES (1, 'F', 'https://a.test/rss', 0)")
      try db.execute(
        sql: "INSERT INTO articles (id, feed_id, guid, title, content_html, published_at, fetched_at) VALUES (1, 1, 'g1', 'T1', '<p>Heavy HTML</p>', 0, 0)")
    }
    try db.writer.read { db in
      let v1 = try String.fetchOne(db, sql: "SELECT content_html FROM articles WHERE id = 1")
      #expect(v1 == "")
      let v2 = try String.fetchOne(db, sql: "SELECT content_html FROM article_bodies WHERE article_id = 1")
      #expect(v2 == "<p>Heavy HTML</p>")
    }
  }

  @Test("S1-02：v1 老库升级到最新：正文搬进冷表，其他数据不变，结构与新建库相同")
  func upgradeFromV1() throws {
    let path = StoragePaths.tempDB()
    defer { try? FileManager.default.removeItem(atPath: path) }
    do {
      let q = try DatabaseQueue(path: path)
      try q.write { db in
        try db.execute(sql: Migrations.v1)
        try db.execute(sql: "PRAGMA user_version = 1")
        try db.execute(sql: "INSERT INTO feeds (id, title, feed_url, created_at) VALUES (1, 'F', 'https://a.test/rss', 5)")
        try db.execute(
          sql: "INSERT INTO articles (id, feed_id, guid, title, content_html, published_at, fetched_at, is_read) VALUES (1, 1, 'g', 'T', '<p>x</p>', 7, 8, 1)")
        try db.execute(sql: "INSERT INTO settings (key, value) VALUES ('app', '{\"theme\":\"dark\"}')")
      }
    }
    let db = try LibraryDatabase.open(path: path)
    #expect(try db.userVersion() == Migrations.all.count)
    let fresh = try LibraryDatabase.inMemory()
    #expect(try schema(db) == schema(fresh))
    try db.writer.read { db in
      let v3 = try String.fetchOne(db, sql: "SELECT content_html FROM article_bodies WHERE article_id = 1")
      #expect(v3 == "<p>x</p>")
      let v4 = try String.fetchOne(db, sql: "SELECT content_html FROM articles WHERE id = 1")
      #expect(v4 == "")
      let v5 = try Int.fetchOne(db, sql: "SELECT is_read FROM articles WHERE id = 1")
      #expect(v5 == 1)
      let v6 = try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'app'")
      #expect(v6 == "{\"theme\":\"dark\"}")
    }
  }

  @Test("v7 → v8：已有的表、索引和数据都不变，只多出电子书的表")
  func upgradeFromV7() throws {
    let path = StoragePaths.tempDB()
    defer { try? FileManager.default.removeItem(atPath: path) }
    let tables = ["feeds", "articles", "article_bodies", "article_progress", "translations", "excerpts", "cards", "card_excerpts", "usage_log"]
    func dump(_ db: Database) throws -> [[String]] {
      try tables.map { try Row.fetchAll(db, sql: "SELECT * FROM \($0) ORDER BY rowid").map { $0.description.replacing(/\ mark_style:"\w+"/, with: "") } }
    }
    let before = try DatabaseQueue(path: path).write { db in
      for sql in Migrations.all.prefix(7) { try db.execute(sql: sql) }
      try db.execute(
        sql: """
          PRAGMA user_version = 7;
          INSERT INTO feeds (id, title, feed_url, created_at) VALUES (1, 'F', 'https://a.test/rss', 5);
          INSERT INTO articles (id, feed_id, guid, title, content_html, published_at, fetched_at) VALUES (1, 1, 'g1', 'T1', '<p>x</p>', 7, 8);
          INSERT INTO article_progress VALUES (1, 40, 'h', 0.5, 9);
          INSERT INTO translations VALUES (1, 'h1', '<p>甲</p>', 'm', 500);
          INSERT INTO excerpts (id, article_id, source_title, quote_text, created_at, updated_at) VALUES (1, 1, 'T1', 'q', 1, 1);
          INSERT INTO cards (id, title, created_at, updated_at) VALUES (1, 'C', 1, 1);
          INSERT INTO card_excerpts VALUES (1, 1, 1);
          INSERT INTO usage_log VALUES (1, 1, 'm', 10, 20, 5);
          """)
      return try dump(db)
    }
    let oldSchema = try schema(try LibraryDatabase.openReadOnly(path: path))
    let db = try LibraryDatabase.open(path: path)
    #expect(try db.userVersion() == 9)
    #expect(try db.writer.read(dump) == before)
    let now = try schema(db)
    #expect(now.filter { !Self.v8Objects.contains($0.name) && $0.name != "excerpts" } == oldSchema.filter { $0.name != "excerpts" })
    #expect(try now == schema(LibraryDatabase.inMemory()))
  }

  @Test("v8 → v9：以前的划线都是涂色，别的都不变；新划线存得下样式")
  func upgradeFromV8() async throws {
    let path = StoragePaths.tempDB()
    defer { try? FileManager.default.removeItem(atPath: path) }
    try await DatabaseQueue(path: path).write { db in
      for sql in Migrations.all.prefix(8) { try db.execute(sql: sql) }
      try db.execute(
        sql: """
          PRAGMA user_version = 8;
          INSERT INTO feeds (id, title, feed_url, created_at) VALUES (1, 'F', 'https://a.test/rss', 5);
          INSERT INTO articles (id, feed_id, guid, title, content_html, published_at, fetched_at) VALUES (1, 1, 'g1', 'T1', '<p>x</p>', 7, 8);
          INSERT INTO excerpts (id, article_id, source_title, quote_text, color, created_at, updated_at) VALUES (1, 1, 'T1', 'q', 'blue', 1, 1);
          """)
    }
    let notes = LiveNoteService(try LibraryDatabase.open(path: path))
    let old = try await notes.excerpt(1)
    #expect(old.style == .fill && old.color == .blue && old.anchor.quoteText == "q")
    let made = try await notes.createExcerpt(NewExcerpt(articleId: 1, anchor: .init(quoteText: "新"), style: .wave))
    #expect(made.style == .wave)
    let changed = try await notes.updateExcerpt(1, ExcerptPatch(style: .line))
    #expect(changed.style == .line && changed.color == .blue)
  }

  @Test("v6 → v7：已有的表、索引和数据都不变，只多出阅读位置表")
  func upgradeFromV6() throws {
    let path = StoragePaths.tempDB()
    defer { try? FileManager.default.removeItem(atPath: path) }
    let tables = ["folders", "feeds", "articles", "article_bodies", "article_opens", "translations", "excerpts", "cards", "card_excerpts", "settings"]
    func dump(_ db: Database) throws -> [[String]] {
      try tables.map { try Row.fetchAll(db, sql: "SELECT * FROM \($0) ORDER BY rowid").map { $0.description.replacing(/\ mark_style:"\w+"/, with: "") } }
    }
    let before: [[String]]
    do {
      let q = try DatabaseQueue(path: path)
      before = try q.write { db in
        for sql in Migrations.all.prefix(6) { try db.execute(sql: sql) }
        try db.execute(sql: "PRAGMA user_version = 6")
        try db.execute(
          sql: """
            INSERT INTO folders (id, name) VALUES (1, '科技');
            INSERT INTO feeds (id, folder_id, title, feed_url, created_at) VALUES (1, 1, 'F', 'https://a.test/rss', 5);
            INSERT INTO articles (id, feed_id, guid, title, content_html, published_at, fetched_at, is_read, is_starred)
              VALUES (1, 1, 'g1', 'T1', '<p>x</p>', 7, 8, 1, 0), (2, 1, 'g2', 'T2', '<p>y</p>', 9, 8, 0, 1);
            INSERT INTO article_opens VALUES (1, 100);
            INSERT INTO translations VALUES (1, 'h1', '<p>甲</p>', 'm', 500);
            INSERT INTO excerpts (id, article_id, source_title, quote_text, created_at, updated_at) VALUES (1, 1, 'T1', 'q', 1, 1);
            INSERT INTO cards (id, title, created_at, updated_at) VALUES (1, 'C', 1, 1);
            INSERT INTO card_excerpts VALUES (1, 1, 1);
            INSERT INTO settings VALUES ('app', '{"theme":"dark"}');
            """)
        return try dump(db)
      }
    }
    let oldSchema = try schema(try LibraryDatabase.openReadOnly(path: path))
    let db = try LibraryDatabase.open(path: path)
    #expect(try db.userVersion() == Migrations.all.count)
    let added = Self.v7Objects.union(Self.v8Objects)
    #expect(try schema(db).filter { !added.contains($0.name) && $0.name != "excerpts" } == oldSchema.filter { $0.name != "excerpts" })
    #expect(try schema(db) == schema(try LibraryDatabase.inMemory()))
    #expect(try db.writer.read(dump) == before)
  }

  @Test("S1-02：打开已是 v2 的库不改动任何表结构和数据")
  func openV2Untouched() throws {
    let path = StoragePaths.tempDB()
    defer { try? FileManager.default.removeItem(atPath: path) }
    let first = try LibraryDatabase.open(path: path)
    try first.writer.write { db in
      try db.execute(sql: "INSERT INTO feeds (id, title, feed_url, created_at) VALUES (1, 'F', 'https://a.test/rss', 5)")
      try db.execute(sql: "INSERT INTO articles (id, feed_id, guid, title, content_html, published_at, fetched_at) VALUES (1, 1, 'g', 'T', '<p>x</p>', 7, 8)")
    }
    let before = try schema(first)
    let dump = try first.writer.read { try Row.fetchAll($0, sql: "SELECT * FROM articles").map(\.description) }
    let reopened = try LibraryDatabase.open(path: path)
    #expect(try schema(reopened) == before)
    #expect(try reopened.writer.read { try Row.fetchAll($0, sql: "SELECT * FROM articles").map(\.description) } == dump)
  }

  @Test("更高版本的库（由更新的版本创建）不降级、不报错")
  func newerVersionIsLeftAlone() throws {
    let path = StoragePaths.tempDB()
    defer { try? FileManager.default.removeItem(atPath: path) }
    let db = try LibraryDatabase.open(path: path)
    try db.writer.writeWithoutTransaction { try $0.execute(sql: "PRAGMA user_version = 9") }
    let again = try LibraryDatabase.open(path: path)
    #expect(try again.userVersion() == 9)
  }

  @Test("PRAGMA 与 client.ts 相同：WAL、外键、synchronous NORMAL、写连接 busy_timeout 3000")
  func pragmas() throws {
    let path = StoragePaths.tempDB()
    defer { try? FileManager.default.removeItem(atPath: path) }
    let db = try LibraryDatabase.open(path: path)
    // 写连接与 client.ts 相同；GRDB 的读连接池固定用 10 秒等待（WAL 下读不会被写挡住，不影响行为）
    try db.writer.writeWithoutTransaction { db in
      let v7 = try String.fetchOne(db, sql: "PRAGMA journal_mode")
      #expect(v7 == "wal")
      let v8 = try Int.fetchOne(db, sql: "PRAGMA foreign_keys")
      #expect(v8 == 1)
      let v9 = try Int.fetchOne(db, sql: "PRAGMA synchronous")
      #expect(v9 == 1)
      let v10 = try Int.fetchOne(db, sql: "PRAGMA temp_store")
      #expect(v10 == 2)
      let v11 = try Int.fetchOne(db, sql: "PRAGMA busy_timeout")
      #expect(v11 == 3000)
    }
  }
}
