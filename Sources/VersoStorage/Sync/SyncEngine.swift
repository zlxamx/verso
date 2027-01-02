// 两台设备之间同步订阅、已读、星标、阅读位置和文章里的划线。还没有接到界面上，也没有真正的传输（以后是 iCloud）。
//
// 每条数据记着「上次和服务器一致时的样子」（sync_records.base），同步时拿它和本机、服务器上的做三方比较（SyncMerge）。
// 本机改了什么是比出来的，写数据的地方不用管同步。scan() 要时常调一下（切到后台、改完一阵子），改动的时间才准。
//
// 两张表在第一次用到时才建，不进 Migrations：没开同步的人库里什么都不多。
// 不同步：存下的网页（别的设备没有正文）、书和书里的划线、卡片、设置、译文。

import Foundation
import GRDB
public import VersoModels

public struct SyncEngine: Sendable {
  let db: LibraryDatabase
  let clock: any VersoClock
  /// 已读只管最近这些天的文章，老的不传
  static let readWindow: EpochMillis = 60 * 86_400_000
  static let maxRounds = 10

  public init(_ db: LibraryDatabase, clock: any VersoClock = SystemClock()) {
    self.db = db
    self.clock = clock
  }

  // MARK: - 对外

  /// 看看本机改了什么，记下时间。不联网
  public func scan() async throws(VersoError) {
    try await wrapAsync("核对同步") { try await db.writer.write { try SyncPass($0, now: clock.now()).scan() } }
  }

  /// 取回别的设备改的，合并，再传上去。中途断了没关系，下次接着来
  public func sync(_ transport: any SyncTransport) async throws(VersoError) -> SyncSummary {
    try await scan()
    var summary = SyncSummary()
    for _ in 0..<Self.maxRounds {
      let token = try await read { try $0.meta("token") }
      let (changes, next) = try await transport.changes(since: token)
      summary.received += try await write { pass in
        let n = try changes.reduce(0) { try $0 + (pass.receive($1) ? 1 : 0) }
        try pass.removeEmptiedFolders()
        try pass.setMeta("token", next)
        return n
      }
      let uploads = try await write { pass in
        try pass.scan()
        return try pass.uploads()
      }
      if uploads.isEmpty { return summary }
      let results = try await transport.save(uploads)
      guard results.count == uploads.count else { throw .internal("同步结果数目不对：\(results.count) / \(uploads.count)") }
      summary.sent += try await write { pass in
        var n = 0
        for (u, r) in zip(uploads, results) {
          switch r {
          case .saved(let version):
            try pass.saved(u.record, version)
            n += 1
          case .conflict(let remote): _ = try pass.receive(remote)
          }
        }
        try pass.removeEmptiedFolders()
        return n
      }
    }
    throw .internal("同步了 \(Self.maxRounds) 轮还没有结束")
  }

  private func write<T: Sendable>(_ body: @escaping @Sendable (SyncPass) throws -> T) async throws(VersoError) -> T {
    try await wrapAsync("同步") { try await db.writer.write { try body(SyncPass($0, now: clock.now())) } }
  }
  private func read<T: Sendable>(_ body: @escaping @Sendable (SyncPass) throws -> T) async throws(VersoError) -> T { try await write(body) }
}

/// 一次事务里的活
private final class SyncPass {
  private let db: Database
  private let now: EpochMillis
  /// 因为同步挪走过订阅的文件夹，空了就删
  private var leftFolders: Set<Int64> = []

  /// 库里记着的一条
  private struct Stored {
    var base: SyncRecord?
    var version: String?
    /// 对应本机的哪一行；nil = 本机还没有（文章还没抓到）
    var localId: Int64?
    /// 那一行是什么时候建的：行号会被后来的重用，两样都对上才是同一行
    var localMark: EpochMillis?
    /// 和 base 不同的地方，第一次看到时的时间
    var stamps: [String: SyncField] = [:]
  }
  private struct Local {
    var id: Int64
    var mark: EpochMillis
    var values: [String: String]
    /// 表里自己记着修改时间的
    var times: [String: EpochMillis] = [:]
  }
  private static let deletedStamp = "#deleted"

  init(_ db: Database, now: EpochMillis) throws {
    self.db = db
    self.now = now
    try db.execute(
      sql: """
        CREATE TABLE IF NOT EXISTS sync_records (
          kind     TEXT NOT NULL,
          key      TEXT NOT NULL,
          base     TEXT,
          version  TEXT,
          local_id INTEGER,
          local_mark INTEGER,
          stamps   TEXT NOT NULL DEFAULT '{}',
          PRIMARY KEY (kind, key)
        ) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS sync_meta (name TEXT PRIMARY KEY, value TEXT NOT NULL);
        """)
  }

  func meta(_ name: String) throws -> String? { try String.fetchOne(db, sql: "SELECT value FROM sync_meta WHERE name = ?", arguments: [name]) }
  func setMeta(_ name: String, _ value: String) throws {
    try db.execute(sql: "INSERT OR REPLACE INTO sync_meta (name, value) VALUES (?, ?)", arguments: [name, value])
  }

  // MARK: - 核对本机

  func scan() throws {
    // 开始同步之前就有的，不知道什么时候改的，记成 0：别的设备上有明确时间的算新
    let first = try meta("scanned") == nil
    for kind in SyncKind.allCases {
      var stored = try all(kind)
      if kind == .excerpt { try nameExcerpts(&stored) }
      let locals = try self.locals(kind, stored)
      for (key, local) in locals {
        var s = stored[key] ?? Stored()
        if kind == .article, let base = s.base, !Self.same(s, local) {
          // 别的设备读过，这篇刚抓到（或退订后又订回来）：把那边的状态补上，本机已经动过的也算
          let mine = SyncRecord(kind: kind, key: key, fields: local.values.mapValues { SyncField($0, at: now) })
          s.localId = try apply(SyncMerge.merge(base: nil, mine: .present(mine), remote: base))
          s.localMark = local.mark
          try save(kind, key, s)
          continue
        }
        let old = s
        (s.localId, s.localMark) = (local.id, local.mark)
        s.stamps = stamps(s, local, at: first ? 0 : now)
        if stored[key] == nil || s.stamps != old.stamps || !Self.same(old, local) { try save(kind, key, s) }
      }
      guard kind != .article else { continue }
      for (key, old) in stored where locals[key] == nil && old.localId != nil {
        var s = old
        if s.base == nil {
          // 还没传上去就删了
          try db.execute(sql: "DELETE FROM sync_records WHERE kind = ? AND key = ?", arguments: [kind.rawValue, key])
        } else if s.stamps[Self.deletedStamp] == nil {
          s.stamps = [Self.deletedStamp: SyncField("1", at: now)]
          try save(kind, key, s)
        }
      }
    }
    if first { try setMeta("scanned", "1") }
  }

  private static func same(_ s: Stored, _ local: Local) -> Bool { s.localId == local.id && s.localMark == local.mark }

  /// 和 base 一样的不记；值没再变的保留第一次看到的时间
  private func stamps(_ s: Stored, _ local: Local, at: EpochMillis) -> [String: SyncField] {
    let base = s.base.flatMap { $0.deletedAt == nil ? $0.fields : nil } ?? [:]
    var out: [String: SyncField] = [:]
    for (name, value) in local.values where base[name]?.value != value {
      if let seen = s.stamps[name], seen.value == value { out[name] = seen } else { out[name] = SyncField(value, at: local.times[name] ?? at) }
    }
    return out
  }

  private func mine(_ kind: SyncKind, _ key: String, _ s: Stored, _ local: Local) -> SyncRecord {
    let base = s.base?.fields ?? [:], changed = stamps(s, local, at: now)
    return SyncRecord(kind: kind, key: key, fields: local.values.reduce(into: [:]) { $0[$1.key] = changed[$1.key] ?? base[$1.key] ?? SyncField($1.value, at: now) })
  }

  // MARK: - 收

  /// 返回本机有没有因此改变
  func receive(_ remote: SyncRemote) throws -> Bool {
    let r = remote.record
    guard Self.acceptable(r) else { return false }
    var s = try one(r.kind, r.key) ?? Stored()
    guard s.version != remote.version else { return false }
    let local = try locals(r.kind, [r.key: s], only: true)[r.key]
    let state: SyncMerge.Mine
    var base = s.base
    if let local {
      if r.kind == .article, !Self.same(s, local) { base = nil }
      state = .present(mine(r.kind, r.key, s, local))
    } else if r.kind != .article, s.localId != nil, s.base?.deletedAt == nil {
      state = .deleted(s.stamps[Self.deletedStamp]?.at ?? now)
    } else {
      state = .absent
    }
    let merged = SyncMerge.merge(base: base, mine: state, remote: r, keep: try local.map { try r.kind == .excerpt && onCard($0.id) } ?? false)
    s.base = r
    s.version = remote.version
    var did = false
    if case .deleted(let at) = state, merged.deletedAt != nil, r.deletedAt == nil {
      // 本机删除算数：等着传上去
      s.stamps = [Self.deletedStamp: SyncField("1", at: at)]
    } else {
      if case .present(let m) = state { did = !m.sameContent(merged) } else { did = merged.deletedAt == nil }
      s.localId = did || merged.deletedAt != nil ? try apply(merged, at: local?.id) : local?.id ?? s.localId
      s.localMark = try s.localId.flatMap { try mark(r.kind, $0) }
      s.stamps = merged.deletedAt != nil ? [:] : merged.fields.filter { r.deletedAt != nil || r.fields[$0.key]?.value != $0.value.value }
    }
    try save(r.kind, r.key, s)
    return did
  }

  func saved(_ record: SyncRecord, _ version: String) throws {
    var s = try one(record.kind, record.key) ?? Stored()
    s.base = record
    s.version = version
    if record.deletedAt != nil { (s.localId, s.localMark) = (nil, nil) }
    s.stamps = s.stamps.filter { record.fields[$0.key]?.value != $0.value.value && !(record.deletedAt != nil && $0.key == Self.deletedStamp) }
    try save(record.kind, record.key, s)
  }

  // MARK: - 传

  func uploads() throws -> [SyncUpload] {
    var out: [SyncUpload] = []
    for kind in SyncKind.allCases {
      let stored = try all(kind)
      let locals = try self.locals(kind, stored)
      for (key, s) in stored.sorted(by: { $0.key < $1.key }) {
        if let local = locals[key] {
          let m = mine(kind, key, s, local)
          if s.base.map({ !$0.sameContent(m) }) ?? true { out.append(SyncUpload(record: m, base: s.version)) }
        } else if let at = s.stamps[Self.deletedStamp]?.at, let base = s.base, base.deletedAt == nil {
          out.append(SyncUpload(record: SyncRecord(kind: kind, key: key, fields: base.fields, deletedAt: at), base: s.version))
        }
      }
    }
    return out
  }

  // MARK: - 读本机

  /// 已经记着的都读；没记着的只读值得传的。only：收一条时只看那一条
  private func locals(_ kind: SyncKind, _ stored: [String: Stored], only: Bool = false) throws -> [String: Local] {
    switch kind {
    case .feed: try feeds()
    case .article: try articles(stored, only: only)
    case .excerpt: try excerpts(stored)
    }
  }

  private func feeds() throws -> [String: Local] {
    let rows = try Row.fetchAll(
      db, sql: "SELECT f.id, f.created_at, f.feed_url, f.title, f.always_full_text, d.name AS folder FROM feeds f LEFT JOIN folders d ON d.id = f.folder_id WHERE f.feed_url != ?",
      arguments: [SavedPages.feedUrl])
    return rows.reduce(into: [:]) { out, r in
      out[r["feed_url"]] = Local(
        id: r["id"], mark: r["created_at"], values: ["title": r["title"], "folder": r["folder"] ?? "", "fulltext": (r["always_full_text"] as Int) == 1 ? "1" : "0"])
    }
  }

  static func articleKey(_ feedUrl: String, _ guid: String) -> String { feedUrl + "\n" + guid }
  private static func splitKey(_ key: String) -> (feedUrl: String, guid: String)? {
    let parts = key.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
    return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
  }

  private static let articleColumns = """
    SELECT a.id, a.fetched_at, a.guid, f.feed_url, a.is_read, a.is_starred, p.percent, p.block_hash, p.block_offset, p.updated_at
    FROM articles a JOIN feeds f ON f.id = a.feed_id LEFT JOIN article_progress p ON p.article_id = a.id
    """

  private func articles(_ stored: [String: Stored], only: Bool) throws -> [String: Local] {
    var out: [String: Local] = [:]
    func add(_ r: Row) {
      var times: [String: EpochMillis] = [:]
      if let t: EpochMillis = r["updated_at"] { times["progress"] = t }
      out[Self.articleKey(r["feed_url"], r["guid"])] = Local(
        id: r["id"], mark: r["fetched_at"],
        values: [
          "read": (r["is_read"] as Int) == 1 ? "1" : "0", "starred": (r["is_starred"] as Int) == 1 ? "1" : "0",
          "progress": Progress(r).map(Self.json) ?? "",
        ], times: times)
    }
    if !only {
      let rows = try Row.fetchCursor(
        db, sql: Self.articleColumns + " WHERE f.feed_url != ? AND ((a.is_read = 1 AND a.published_at >= ?) OR a.is_starred = 1 OR p.article_id IS NOT NULL)",
        arguments: [SavedPages.feedUrl, now - SyncEngine.readWindow])
      while let r = try rows.next() { add(r) }
    }
    let one = try db.cachedStatement(sql: Self.articleColumns + " WHERE f.feed_url = ? AND a.guid = ?")
    for key in stored.keys where out[key] == nil {
      if let (url, guid) = Self.splitKey(key), let r = try Row.fetchOne(one, arguments: [url, guid]) { add(r) }
    }
    return out
  }

  private struct Progress: Codable {
    var percent: Double
    var hash: String?
    var offset: Double
    init?(_ r: Row) {
      guard let p: Double = r["percent"] else { return nil }
      percent = p
      hash = r["block_hash"]
      offset = r["block_offset"]
    }
  }

  /// 摘录里不会再变的部分
  private struct Body: Codable {
    var quote: String, translated: String?, prefix: String, suffix: String, side: String
    var startHash: String?, startOffset: Int?, endHash: String?, endOffset: Int?
    var title: String, url: String?, feed: String, createdAt: EpochMillis
  }
  private struct ArticleRef: Codable { var feed: String, guid: String }

  private static let excerptColumns = """
    SELECT e.*, a.guid, f.feed_url FROM excerpts e LEFT JOIN articles a ON a.id = e.article_id LEFT JOIN feeds f ON f.id = a.feed_id
    WHERE NOT EXISTS (SELECT 1 FROM book_excerpts b WHERE b.excerpt_id = e.id)
    """

  private func excerpts(_ stored: [String: Stored]) throws -> [String: Local] {
    var out: [String: Local] = [:]
    for (key, s) in stored {
      guard let id = s.localId, let r = try Row.fetchOne(db, sql: Self.excerptColumns + " AND e.id = ?", arguments: [id]) else { continue }
      let b = Self.body(r)
      guard s.localMark == b.createdAt else { continue }
      var ref = ""
      if let feed: String = r["feed_url"], feed != SavedPages.feedUrl { ref = Self.json(ArticleRef(feed: feed, guid: r["guid"])) }
      // 退订后文章没了，出处仍记原来的
      if ref.isEmpty { ref = s.base?.fields["article"]?.value ?? s.stamps["article"]?.value ?? "" }
      let t: EpochMillis = r["updated_at"]
      let values: [String: String] = ["body": s.base?.fields["body"]?.value ?? Self.json(b), "article": ref, "note": r["note"], "color": r["color"], "style": r["mark_style"]]
      out[key] = Local(id: id, mark: b.createdAt, values: values, times: values.mapValues { _ in t })
    }
    return out
  }

  /// 还没有编号的摘录各发一个
  private func nameExcerpts(_ stored: inout [String: Stored]) throws {
    let live = try excerpts(stored)
    let named = Set(live.values.map(\.id))
    let rows = try Row.fetchAll(db, sql: "SELECT e.id, e.created_at FROM excerpts e WHERE NOT EXISTS (SELECT 1 FROM book_excerpts b WHERE b.excerpt_id = e.id)")
    for r in rows where !named.contains(r["id"]) {
      let key = UUID().uuidString
      stored[key] = Stored(localId: r["id"], localMark: r["created_at"])
      try save(.excerpt, key, stored[key]!)
    }
    try linkExcerpts(live, stored)
  }

  /// 摘录先到、文章后抓到：接上
  private func linkExcerpts(_ live: [String: Local], _ stored: [String: Stored]) throws {
    for (key, local) in live {
      guard let ref = stored[key]?.base?.fields["article"]?.value, let id = try article(ref) else { continue }
      try db.execute(sql: "UPDATE excerpts SET article_id = ? WHERE id = ? AND article_id IS NULL", arguments: [id, local.id])
    }
  }

  private func mark(_ kind: SyncKind, _ id: Int64) throws -> EpochMillis? {
    let sql =
      switch kind {
      case .feed: "SELECT created_at FROM feeds WHERE id = ?"
      case .article: "SELECT fetched_at FROM articles WHERE id = ?"
      case .excerpt: "SELECT created_at FROM excerpts WHERE id = ?"
      }
    return try EpochMillis.fetchOne(db, sql: sql, arguments: [id])
  }

  private func onCard(_ id: Int64) throws -> Bool {
    try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM card_excerpts WHERE excerpt_id = ?)", arguments: [id]) ?? false
  }

  private func article(_ ref: String) throws -> Int64? {
    guard let a = Self.decode(ArticleRef.self, ref) else { return nil }
    return try Int64.fetchOne(
      db, sql: "SELECT a.id FROM articles a JOIN feeds f ON f.id = a.feed_id WHERE f.feed_url = ? AND a.guid = ?", arguments: [a.feed, a.guid])
  }

  // MARK: - 写本机

  /// 收到的内容先看一眼：不是网址的订阅不要
  private static func acceptable(_ r: SyncRecord) -> Bool {
    switch r.kind {
    case .feed: r.key.hasPrefix("http://") || r.key.hasPrefix("https://")
    case .article: splitKey(r.key).map { $0.feedUrl != SavedPages.feedUrl } ?? false
    case .excerpt: r.deletedAt != nil || r.fields["body"].flatMap { decode(Body.self, $0.value) } != nil
    }
  }

  /// 把本机改成 r 的样子，返回对应的行
  private func apply(_ r: SyncRecord, at id: Int64? = nil) throws -> Int64? {
    let v = r.fields.mapValues(\.value)
    switch r.kind {
    case .feed: return try applyFeed(r, v)
    case .article: return try applyArticle(r, v)
    case .excerpt: return try applyExcerpt(r, v, id)
    }
  }

  private func applyFeed(_ r: SyncRecord, _ v: [String: String]) throws -> Int64? {
    let row = try Row.fetchOne(db, sql: "SELECT id, folder_id FROM feeds WHERE feed_url = ?", arguments: [r.key])
    if r.deletedAt != nil {
      if let row { try db.execute(sql: "DELETE FROM feeds WHERE id = ?", arguments: [row["id"] as Int64]) }
      return nil
    }
    let title = v["title"] ?? r.key, full = v["fulltext"] == "1"
    let folder = try folderId(v["folder"] ?? "")
    guard let row else {
      return try FeedRepository.insert(db, folderId: folder, title: title, feedUrl: r.key, siteUrl: nil, alwaysFullText: full, now: now)
    }
    let id: Int64 = row["id"]
    if let old: Int64 = row["folder_id"], old != folder { leftFolders.insert(old) }
    try db.execute(sql: "UPDATE feeds SET title = ?, folder_id = ?, always_full_text = ? WHERE id = ?", arguments: [title, folder, full ? 1 : 0, id])
    return id
  }

  private func folderId(_ name: String) throws -> Int64? {
    guard !name.isEmpty else { return nil }
    if let id = try Int64.fetchOne(db, sql: "SELECT id FROM folders WHERE name = ?", arguments: [name]) { return id }
    try db.execute(sql: "INSERT INTO folders (name, sort_order) VALUES (?, (SELECT COALESCE(MAX(sort_order), -1) + 1 FROM folders))", arguments: [name])
    return db.lastInsertedRowID
  }

  /// 别的设备给文件夹改了名：订阅都挪到新名字下面，旧的空了就去掉
  func removeEmptiedFolders() throws {
    for id in leftFolders {
      try db.execute(sql: "DELETE FROM folders WHERE id = ? AND NOT EXISTS (SELECT 1 FROM feeds WHERE folder_id = folders.id)", arguments: [id])
    }
    leftFolders = []
  }

  private func applyArticle(_ r: SyncRecord, _ v: [String: String]) throws -> Int64? {
    guard let (url, guid) = Self.splitKey(r.key),
      let id = try Int64.fetchOne(
        db, sql: "SELECT a.id FROM articles a JOIN feeds f ON f.id = a.feed_id WHERE f.feed_url = ? AND a.guid = ?", arguments: [url, guid])
    else { return nil }
    try db.execute(sql: "UPDATE articles SET is_read = ?, is_starred = ? WHERE id = ?", arguments: [v["read"] == "1" ? 1 : 0, v["starred"] == "1" ? 1 : 0, id])
    if let p = Self.decode(Progress.self, v["progress"] ?? "") {
      try db.execute(
        sql: "INSERT OR REPLACE INTO article_progress (article_id, percent, block_hash, block_offset, updated_at) VALUES (?, ?, ?, ?, ?)",
        arguments: [id, p.percent, p.hash, p.offset, r.fields["progress"]?.at ?? now])
    } else {
      try db.execute(sql: "DELETE FROM article_progress WHERE article_id = ?", arguments: [id])
    }
    return id
  }

  private func applyExcerpt(_ r: SyncRecord, _ v: [String: String], _ id: Int64?) throws -> Int64? {
    if r.deletedAt != nil {
      if let id { try db.execute(sql: "DELETE FROM excerpts WHERE id = ?", arguments: [id]) }
      return nil
    }
    let edited = ["note", "color", "style"].compactMap { r.fields[$0]?.at }.max() ?? now
    if let id {
      try db.execute(
        sql: "UPDATE excerpts SET note = ?, color = ?, mark_style = ?, updated_at = ? WHERE id = ?",
        arguments: [v["note"] ?? "", v["color"] ?? "yellow", v["style"] ?? "fill", edited, id])
      return id
    }
    guard let b = Self.decode(Body.self, v["body"] ?? "") else { return nil }
    try db.execute(
      sql: """
        INSERT INTO excerpts (article_id, source_title, source_url, feed_title, quote_text, quote_translated, note, color, prefix_text, suffix_text,
          start_block_hash, start_offset, end_block_hash, end_offset, created_at, updated_at, quote_side, mark_style)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """,
      arguments: [
        try article(v["article"] ?? ""), b.title, b.url, b.feed, b.quote, b.translated, v["note"] ?? "", v["color"] ?? "yellow", b.prefix, b.suffix,
        b.startHash, b.startOffset, b.endHash, b.endOffset, b.createdAt, edited, b.side, v["style"] ?? "fill",
      ])
    return db.lastInsertedRowID
  }

  private static func body(_ r: Row) -> Body {
    Body(
      quote: r["quote_text"], translated: r["quote_translated"], prefix: r["prefix_text"], suffix: r["suffix_text"], side: r["quote_side"],
      startHash: r["start_block_hash"], startOffset: r["start_offset"], endHash: r["end_block_hash"], endOffset: r["end_offset"],
      title: r["source_title"], url: r["source_url"], feed: r["feed_title"], createdAt: r["created_at"])
  }

  // MARK: - 同步自己的表

  private func all(_ kind: SyncKind) throws -> [String: Stored] {
    try Row.fetchAll(db, sql: "SELECT * FROM sync_records WHERE kind = ?", arguments: [kind.rawValue]).reduce(into: [:]) { $0[$1["key"]] = Self.stored($1) }
  }
  private func one(_ kind: SyncKind, _ key: String) throws -> Stored? {
    try Row.fetchOne(db, sql: "SELECT * FROM sync_records WHERE kind = ? AND key = ?", arguments: [kind.rawValue, key]).map(Self.stored)
  }
  private static func stored(_ r: Row) -> Stored {
    Stored(
      base: (r["base"] as String?).flatMap { decode(SyncRecord.self, $0) }, version: r["version"], localId: r["local_id"], localMark: r["local_mark"],
      stamps: decode([String: SyncField].self, r["stamps"]) ?? [:])
  }
  private func save(_ kind: SyncKind, _ key: String, _ s: Stored) throws {
    try db.execute(
      sql: "INSERT OR REPLACE INTO sync_records (kind, key, base, version, local_id, local_mark, stamps) VALUES (?, ?, ?, ?, ?, ?, ?)",
      arguments: [kind.rawValue, key, s.base.map(Self.json), s.version, s.localId, s.localMark, Self.json(s.stamps)])
  }

  /// 键按顺序排：同样的内容两台设备写出来一字不差
  private static func json(_ v: some Encodable) -> String {
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return (try? e.encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? ""
  }
  private static func decode<T: Decodable>(_ type: T.Type, _ s: String) -> T? { s.isEmpty ? nil : try? JSONDecoder().decode(type, from: Data(s.utf8)) }
}
