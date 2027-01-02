// 同步：两三台设备各有一个库，经一个内存里的假服务器互相同步。
import Foundation
import GRDB
import Testing
import VersoModels
@testable import VersoStorage

/// 像 iCloud 那样：每条有版本，基于旧版本改的不收，退回现在的
private actor FakeServer: SyncTransport {
  private var items: [String: (remote: SyncRemote, seq: Int)] = [:]
  private var seq = 0
  /// 下一次保存时先假装断网
  private var failNext = false

  private func id(_ r: SyncRecord) -> String { r.kind.rawValue + "|" + r.key }
  func breakNext() { failNext = true }
  func record(_ kind: SyncKind, _ key: String) -> SyncRecord? { items[kind.rawValue + "|" + key]?.remote.record }
  var count: Int { items.count }

  func changes(since token: String?) async throws(VersoError) -> (changes: [SyncRemote], token: String) {
    let from = token.flatMap { Int($0) } ?? 0
    return (items.values.filter { $0.seq > from }.sorted { $0.seq < $1.seq }.map(\.remote), String(seq))
  }
  func save(_ uploads: [SyncUpload]) async throws(VersoError) -> [SyncSaved] {
    if failNext {
      failNext = false
      throw VersoError(.network, "断网")
    }
    return uploads.map { u in
      let now = items[id(u.record)]?.remote
      guard now?.version == u.base else { return .conflict(now!) }
      seq += 1
      items[id(u.record)] = (SyncRemote(record: u.record, version: "v\(seq)"), seq)
      return .saved(version: "v\(seq)")
    }
  }
}

private final class TestClock: VersoClock, @unchecked Sendable {
  private let lock = NSLock()
  private var t: EpochMillis = 1_800_000_000_000
  func now() -> EpochMillis { lock.withLock { t } }
  func advance(_ ms: EpochMillis = 1000) { lock.withLock { t += ms } }
}

private struct Device {
  let db: LibraryDatabase
  let engine: SyncEngine
  let notes: LiveNoteService
  let clock: TestClock

  init(_ clock: TestClock) throws {
    db = try LibraryDatabase.inMemory()
    engine = SyncEngine(db, clock: clock)
    notes = LiveNoteService(db, clock: clock)
    self.clock = clock
  }

  var feeds: FeedRepository { FeedRepository(db) }
  var articles: ArticleRepository { ArticleRepository(db) }

  @discardableResult
  func subscribe(_ url: String, title: String? = nil, folder: String? = nil, articles n: Int = 3) throws -> Int64 {
    let folderId = try folder.map { name in
      try db.writer.write { db in
        try db.execute(sql: "INSERT OR IGNORE INTO folders (name, sort_order) SELECT ?, 0 WHERE NOT EXISTS (SELECT 1 FROM folders WHERE name = ?)", arguments: [name, name])
        return try Int64.fetchOne(db, sql: "SELECT id FROM folders WHERE name = ?", arguments: [name])!
      }
    }
    let id = try feeds.insert(folderId: folderId, title: title ?? url, feedUrl: url, alwaysFullText: false, now: clock.now())
    try fetch(url, n)
    return id
  }
  /// 像刷新那样抓到文章
  func fetch(_ url: String, _ n: Int) throws {
    guard let id = try feeds.id(forFeedUrl: url) else { return }
    _ = try articles.storeRefresh(
      feedId: id, siteUrl: nil, iconUrl: nil, etag: nil, lastModified: nil, now: clock.now(),
      items: (0..<n).map {
        NewArticle(
          guid: "g\($0)", title: "A\($0)", url: nil, author: nil, snippet: "", contentHtml: "<p>x</p>", wordCount: 1, publishedAt: clock.now() - 1000,
          audioUrl: nil, audioDuration: nil, coverUrl: nil)
      })
  }
  func unsubscribe(_ url: String) throws { try db.writer.write { try $0.execute(sql: "DELETE FROM feeds WHERE feed_url = ?", arguments: [url]) } }
  func article(_ url: String, _ i: Int) throws -> Int64? {
    try db.writer.read {
      try Int64.fetchOne($0, sql: "SELECT a.id FROM articles a JOIN feeds f ON f.id = a.feed_id WHERE f.feed_url = ? AND a.guid = ?", arguments: [url, "g\(i)"])
    }
  }
  func read(_ url: String, _ i: Int, _ on: Bool = true) throws { if let id = try article(url, i) { try set("is_read", id, on) } }
  func star(_ url: String, _ i: Int, _ on: Bool = true) throws { if let id = try article(url, i) { try set("is_starred", id, on) } }
  private func set(_ column: String, _ id: Int64, _ on: Bool) throws {
    try db.writer.write { try $0.execute(sql: "UPDATE articles SET \(column) = ? WHERE id = ?", arguments: [on ? 1 : 0, id]) }
  }
  @discardableResult
  func highlight(_ url: String, _ i: Int, _ quote: String, note: String = "") throws -> Int64 {
    let article = try article(url, i)
    return try db.writer.write { db in
      try db.execute(
        sql: "INSERT INTO excerpts (article_id, source_title, quote_text, note, created_at, updated_at) VALUES (?, 'T', ?, ?, ?, ?)",
        arguments: [article, quote, note, clock.now(), clock.now()])
      return db.lastInsertedRowID
    }
  }
  func note(_ quote: String, _ text: String) throws {
    try db.writer.write { try $0.execute(sql: "UPDATE excerpts SET note = ?, updated_at = ? WHERE quote_text = ?", arguments: [text, clock.now(), quote]) }
  }
  func erase(_ quote: String) throws { try db.writer.write { try $0.execute(sql: "DELETE FROM excerpts WHERE quote_text = ?", arguments: [quote]) } }

  func strings(_ sql: String) throws -> [String] { try db.writer.read { try String.fetchAll($0, sql: sql) } }
  /// 要在各台设备上一样的全部内容
  func state() throws -> [String] {
    try strings("SELECT 'feed ' || f.feed_url || ' ' || f.title || ' ' || COALESCE(d.name, '-') FROM feeds f LEFT JOIN folders d ON d.id = f.folder_id ORDER BY 1")
      + strings("""
        SELECT 'article ' || f.feed_url || ' ' || a.guid || ' ' || a.is_read || a.is_starred || ' ' || COALESCE(p.percent, '-')
        FROM articles a JOIN feeds f ON f.id = a.feed_id LEFT JOIN article_progress p ON p.article_id = a.id ORDER BY 1
        """)
      + strings("""
        SELECT 'excerpt ' || e.quote_text || '|' || e.note || '|' || e.color || '|' || e.mark_style || '|' || COALESCE(a.guid, '-')
        FROM excerpts e LEFT JOIN articles a ON a.id = e.article_id ORDER BY 1
        """)
  }
}

@Suite("同步")
struct SyncTests {
  private let clock = TestClock()
  private let server = FakeServer()
  private let u = "https://a.test/rss", w = "https://b.test/rss"

  private func sync(_ devices: Device...) async throws {
    for d in devices {
      clock.advance()
      _ = try await d.engine.sync(server)
    }
  }
  /// 两台设备：a 订阅了 u，已经同步好，b 也抓到了文章
  private func pair() async throws -> (Device, Device) {
    let a = try Device(clock), b = try Device(clock)
    try a.subscribe(u, title: "甲", folder: "科技")
    try await sync(a, b)
    try b.fetch(u, 3)
    return (a, b)
  }

  @Test("没用过同步的库里不多出表；订阅、文件夹传到新设备")
  func firstSync() async throws {
    let plain = try Device(clock)
    #expect(try plain.strings("SELECT name FROM sqlite_master WHERE name LIKE 'sync%'").isEmpty)
    let (a, b) = try await pair()
    #expect(try b.strings("SELECT title FROM feeds") == ["甲"] && b.strings("SELECT name FROM folders") == ["科技"])
    // 没有改动：一条都不传
    #expect(try await a.engine.sync(server) == SyncSummary())
    let n = await server.count
    #expect(n == 1)
  }

  @Test("已读、星标、读到哪传过去；标回未读也传；只改不同的两项互不覆盖")
  func articleState() async throws {
    let (a, b) = try await pair()
    try a.read(u, 0)
    try b.star(u, 0)
    try await LiveReadingProgressService(a.db, clock: clock).saveProgress(.article(try #require(try a.article(u, 1))), ReadingProgress(percent: 40, blockHash: "h", blockOffset: 0.5))
    try await sync(a, b, a)
    #expect(try a.state() == b.state())
    #expect(try b.state().contains("article \(u) g0 11 -") && b.state().contains("article \(u) g1 00 40.0"))
    clock.advance()
    try b.read(u, 0, false)
    try await sync(b, a)
    #expect(try a.state().contains("article \(u) g0 01 -"))
  }

  @Test("那边读过的，这边后来才抓到：抓到就是已读，不会反过来传成未读；退订又订回来也一样")
  func stateArrivesBeforeArticle() async throws {
    let (a, b) = try await pair()
    try a.fetch(u, 5)
    try a.read(u, 4)
    try await sync(a, b)
    try b.fetch(u, 5)
    try await sync(b, a)
    #expect(try b.state().contains("article \(u) g4 10 -") && a.state() == b.state())

    try b.unsubscribe(u)
    try b.subscribe(u, title: "甲", folder: "科技", articles: 5)
    try await sync(b, a)
    #expect(try a.state().contains("article \(u) g4 10 -") && a.state() == b.state())
  }

  @Test("两台本来都有同一个订阅：合成一个，谁的都不删；先开始的算数")
  func bothHadTheSameFeed() async throws {
    let a = try Device(clock), b = try Device(clock)
    try a.subscribe(u, title: "甲的名字")
    try b.subscribe(u, title: "乙的名字")
    try b.subscribe(w)
    try a.read(u, 0)
    try b.read(u, 1)
    try await sync(a, b, a)
    #expect(try a.strings("SELECT title FROM feeds WHERE feed_url = '\(u)'") == ["甲的名字"])
    try a.fetch(w, 3)
    #expect(try a.state() == b.state())
    #expect(try a.strings("SELECT guid FROM articles WHERE is_read = 1 ORDER BY 1") == ["g0", "g1"])
  }

  @Test("退订传过去；一台早就退订过的，新设备加入时不会被删；改文件夹名，旧的不留空")
  func feeds() async throws {
    let (a, b) = try await pair()
    try await a.db.writer.write { try $0.execute(sql: "UPDATE folders SET name = '技术'") }
    try await sync(a, b)
    #expect(try b.strings("SELECT name FROM folders") == ["技术"])
    try a.unsubscribe(u)
    try await sync(a, b)
    #expect(try b.strings("SELECT title FROM feeds").isEmpty)

    let c = try Device(clock)
    try c.subscribe(u, title: "丙")
    try await sync(c, a)
    #expect(try a.strings("SELECT title FROM feeds") == ["丙"])
  }

  @Test("一边退订、一边改名：后做的算数")
  func unsubscribeVersusRename() async throws {
    for renameLater in [true, false] {
      let clock = TestClock(), server = FakeServer()
      let a = try Device(clock), b = try Device(clock)
      try a.subscribe(u, title: "甲")
      for d in [a, b] { _ = try await d.engine.sync(server) }
      let rename = { try a.feeds.update(a.feeds.id(forFeedUrl: self.u)!, title: "新名字", folderId: nil, alwaysFullText: false) }
      clock.advance()
      if renameLater { try b.unsubscribe(u) } else { try rename() }
      try await a.engine.scan()
      try await b.engine.scan()
      clock.advance()
      if renameLater { try rename() } else { try b.unsubscribe(u) }
      for d in [a, b] { try await d.engine.scan() }
      for d in [b, a, b] { _ = try await d.engine.sync(server) }
      #expect(try a.strings("SELECT title FROM feeds") == (renameLater ? ["新名字"] : []))
      #expect(try b.strings("SELECT title FROM feeds") == a.strings("SELECT title FROM feeds"))
    }
  }

  @Test("划线和想法传过去，接在对应的文章上；文章后到的，到了再接")
  func excerpts() async throws {
    let (a, b) = try await pair()
    try a.highlight(u, 0, "一句话", note: "想法")
    try a.fetch(u, 4)
    try a.highlight(u, 3, "另一句")
    try await sync(a, b)
    #expect(try b.state().filter { $0.hasPrefix("excerpt") } == ["excerpt 一句话|想法|yellow|fill|g0", "excerpt 另一句||yellow|fill|-"])
    try b.fetch(u, 4)
    try await sync(b, a)
    #expect(try a.state() == b.state() && b.state().contains("excerpt 另一句||yellow|fill|g3"))
    // 退订后划线还在两边，出处不丢
    try a.unsubscribe(u)
    try await sync(a, b)
    #expect(try b.strings("SELECT quote_text FROM excerpts ORDER BY 1") == ["一句话", "另一句"])
    #expect(try await a.engine.sync(server) == SyncSummary())
  }

  @Test("两边改了同一条想法：都留下，新的在前；一边改想法一边换颜色：都要")
  func bothEditedNote() async throws {
    let (a, b) = try await pair()
    try a.highlight(u, 0, "句", note: "原来")
    try await sync(a, b)
    try a.note("句", "甲写的")
    clock.advance()
    try b.note("句", "乙写的")
    try await b.db.writer.write { try $0.execute(sql: "UPDATE excerpts SET color = 'blue'") }
    try await sync(a, b, a)
    #expect(try a.strings("SELECT note FROM excerpts") == ["乙写的\n\n甲写的"] && a.strings("SELECT color FROM excerpts") == ["blue"])
    #expect(try a.state() == b.state())
  }

  @Test("一边删、一边改想法：留下改过的，先后都一样；没人改过就真的删")
  func deleteVersusEdit() async throws {
    for editorFirst in [true, false] {
      let clock = TestClock(), server = FakeServer()
      let a = try Device(clock), b = try Device(clock)
      try a.subscribe(u)
      try a.highlight(u, 0, "句")
      try a.highlight(u, 1, "没人改")
      for d in [a, b] { _ = try await d.engine.sync(server) }
      clock.advance()
      try a.erase("句")
      try a.erase("没人改")
      try b.note("句", "还有用")
      for d in editorFirst ? [b, a, b] : [a, b, a] { _ = try await d.engine.sync(server) }
      #expect(try a.strings("SELECT quote_text || note FROM excerpts") == ["句还有用"])
      #expect(try b.strings("SELECT quote_text || note FROM excerpts") == ["句还有用"])
    }
  }

  @Test("挂在卡片上的划线，别的设备删了也不删；删掉后新划的用了同一个行号，不会当成改了原来那条")
  func excerptEdges() async throws {
    let (a, b) = try await pair()
    let id = try a.highlight(u, 0, "在卡片上")
    try await a.db.writer.write { db in
      try db.execute(sql: "INSERT INTO cards (id, title, created_at, updated_at) VALUES (1, 'C', 0, 0)")
      try db.execute(sql: "INSERT INTO card_excerpts VALUES (1, ?, 0)", arguments: [id])
    }
    try await sync(a, b)
    try b.erase("在卡片上")
    try await sync(b, a)
    #expect(try a.strings("SELECT quote_text FROM excerpts") == ["在卡片上"])

  }

  @Test("删掉后新划的用了同一个行号，不会当成改了原来那条")
  func reusedRow() async throws {
    let (a, b) = try await pair()
    let first = try b.highlight(u, 1, "旧的", note: "旧想法")
    try await sync(b, a)
    try b.erase("旧的")
    clock.advance()
    #expect(try b.highlight(u, 1, "新的") == first)
    try await sync(b, a, b)
    #expect(try a.strings("SELECT quote_text || note FROM excerpts") == ["新的"])
    #expect(try a.state() == b.state())
  }

  @Test("存下的网页、书里的划线不传；别的设备传来不是网址的订阅不收")
  func excluded() async throws {
    let (a, b) = try await pair()
    let saved = try a.feeds.ensureSavedPages(now: 0)
    _ = try a.articles.insertPage(
      feedId: saved, NewArticle(
        guid: "p", title: "P", url: nil, author: nil, snippet: "", contentHtml: "<p>x</p>", wordCount: 1, publishedAt: clock.now(), audioUrl: nil,
        audioDuration: nil, coverUrl: nil), now: 0)
    let inBook = try a.highlight(u, 0, "书里的")
    try await a.db.writer.write {
      try $0.execute(sql: "INSERT INTO book_excerpts (excerpt_id, book_uid, book_title, chapter_title, chapter_index) VALUES (?, 'u', 'B', 'C', 0)", arguments: [inBook])
    }
    let before = await server.count
    try await sync(a)
    let after = await server.count
    #expect(before == after)
    _ = try await server.save([SyncUpload(record: SyncRecord(kind: .feed, key: "file:///etc/passwd", fields: ["title": SyncField("x", at: 1)]), base: nil)])
    try await sync(b)
    #expect(try b.strings("SELECT title FROM feeds") == ["甲"])
  }

  @Test("传到一半断网：下次接着来，不重不漏")
  func interrupted() async throws {
    let (a, b) = try await pair()
    try a.read(u, 0)
    try a.highlight(u, 0, "句")
    await server.breakNext()
    await #expect(throws: VersoError.self) { try await a.engine.sync(server) }
    try await sync(a, b)
    #expect(try a.state() == b.state() && b.strings("SELECT quote_text FROM excerpts") == ["句"])
  }

  /// 随便操作几百次、随便什么时候同步，最后都同步完，三台要一模一样，而且不再有东西要传
  @Test("三台设备随机操作后一致", arguments: 1...25)
  func converges(seed: Int) async throws {
    var rng = SplitMix(seed: UInt64(seed))
    let clock = TestClock(), server = FakeServer()
    let devices = [try Device(clock), try Device(clock), try Device(clock)]
    let urls = ["https://a.test/rss", "https://b.test/rss", "https://c.test/rss"]
    var made = 0
    for _ in 0..<120 {
      clock.advance(EpochMillis(Int.random(in: 1...5000, using: &rng)))
      let d = devices.randomElement(using: &rng)!, url = urls.randomElement(using: &rng)!, i = Int.random(in: 0..<4, using: &rng)
      let quotes = try d.strings("SELECT quote_text FROM excerpts ORDER BY 1")
      switch Int.random(in: 0..<12, using: &rng) {
      case 0: if try d.feeds.id(forFeedUrl: url) == nil { try d.subscribe(url, folder: ["x", "y"].randomElement(using: &rng), articles: 4) }
      case 1: try d.unsubscribe(url)
      case 2: if let id = try d.feeds.id(forFeedUrl: url) { try d.feeds.update(id, title: "T\(made)", folderId: nil, alwaysFullText: false) }
      case 3: try d.fetch(url, 4)
      case 4, 5: try d.read(url, i, Bool.random(using: &rng))
      case 6: try d.star(url, i, Bool.random(using: &rng))
      case 7:
        if try d.article(url, i) != nil {
          made += 1
          try d.highlight(url, i, "q\(made)")
        }
      case 8: if let q = quotes.randomElement(using: &rng) { made += 1; try d.note(q, "n\(made)") }
      case 9: if let q = quotes.randomElement(using: &rng) { try d.erase(q) }
      default: _ = try await d.engine.sync(server)
      }
    }
    for _ in 0..<3 {
      for d in devices {
        clock.advance()
        _ = try await d.engine.sync(server)
        for url in urls { try d.fetch(url, 4) }
      }
    }
    for d in devices { _ = try await d.engine.sync(server) }
    let states = try devices.map { try $0.state() }
    #expect(states[0] == states[1] && states[1] == states[2])
    for d in devices { #expect(try await d.engine.sync(server) == SyncSummary()) }
  }
}

private struct SplitMix: RandomNumberGenerator {
  var state: UInt64
  init(seed: UInt64) { state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9e37_79b9_7f4a_7c15
    var z = state
    z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
    return z ^ (z >> 31)
  }
}
