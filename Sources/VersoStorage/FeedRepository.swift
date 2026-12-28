// feeds / folders 表的读写（对应 src/main/services/feeds/index.ts 里的 SQL）。

public import GRDB
public import VersoModels
import Foundation

/// feeds 表的一行（types.ts FeedRow）
public struct FeedRow: Equatable, Sendable, FetchableRecord {
  public var id: Int64
  public var folderId: Int64?
  public var title: String
  public var feedUrl: String
  public var siteUrl: String?
  public var iconUrl: String?
  public var alwaysFullText: Bool
  public var etag: String?
  public var lastModified: String?
  public var lastFetchedAt: EpochMillis?
  public var lastError: String?
  public var sortOrder: Int
  public var createdAt: EpochMillis

  public init(row: Row) {
    id = row["id"]
    folderId = row["folder_id"]
    title = row["title"]
    feedUrl = row["feed_url"]
    siteUrl = row["site_url"]
    iconUrl = row["icon_url"]
    alwaysFullText = (row["always_full_text"] as Int64? ?? 0) == 1
    etag = row["etag"]
    lastModified = row["last_modified"]
    lastFetchedAt = row["last_fetched_at"]
    lastError = row["last_error"]
    sortOrder = row["sort_order"]
    createdAt = row["created_at"]
  }
}

/// feeds.last_error 的 JSON：与 TS 版 JSON.stringify(toVersoError(err)) 相同的键名和顺序，detail 为空时不写
public enum LastErrorCodec {
  public static func encode(_ e: VersoError) -> String {
    var s = #"{"code":\#(quote(e.code.rawValue)),"message":\#(quote(e.message))"#
    if let d = e.detail, !d.isEmpty { s += #","detail":\#(quote(d))"# }
    return s + "}"
  }

  /// 损坏或缺字段时返回 nil（与 parseLastError 相同）
  public static func decode(_ raw: String?) -> VersoError? {
    guard let raw, let data = raw.data(using: .utf8),
      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let code = obj["code"] as? String, let message = obj["message"] as? String
    else { return nil }
    // 未知错误码按 INTERNAL 显示，避免旧库里的值让整棵树解码失败
    return VersoError(ErrorCode(rawValue: code) ?? .internal, message, detail: obj["detail"] as? String)
  }

  /// JSON.stringify 的字符串转义：" \ 和 U+0000–U+001F（\b \f \n \r \t 用短形式，其余 \u00xx 小写十六进制）；
  /// 孤立代理项在 Swift 字符串里不存在，不用处理
  static func quote(_ s: String) -> String {
    var out = "\""
    for u in s.unicodeScalars {
      switch u {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\u{08}": out += "\\b"
      case "\u{0C}": out += "\\f"
      case "\n": out += "\\n"
      case "\r": out += "\\r"
      case "\t": out += "\\t"
      case let c where c.value < 0x20: out += String(format: "\\u%04x", c.value)
      default: out.unicodeScalars.append(u)
      }
    }
    return out + "\""
  }
}

public struct FeedRepository: Sendable {
  let db: LibraryDatabase
  public init(_ db: LibraryDatabase) { self.db = db }

  // MARK: 读

  public func tree() throws(VersoError) -> FeedTree {
    try wrap("读取订阅列表") { try db.writer.read(Self.fetchTree) }
  }

  public func observeTree() -> AsyncStream<FeedTree> {
    db.observe("tree", Self.fetchTree)
  }

  static func fetchTree(_ db: Database) throws -> FeedTree {
    let folderRows = try Row.fetchAll(db, sql: "SELECT id, name, sort_order FROM folders ORDER BY sort_order ASC, id ASC")
    let feedRows = try FeedRow.fetchAll(db, sql: "SELECT * FROM feeds ORDER BY sort_order ASC, id ASC")
    let unread = try unreadByFeed(db)
    var folderUnread: [Int64: Int] = [:]
    let feeds = feedRows.map { row -> Feed in
      let n = unread[row.id] ?? 0
      if let f = row.folderId { folderUnread[f, default: 0] += n }
      return feed(row, unread: n)
    }
    let folders = folderRows.map { r -> Folder in
      let id: Int64 = r["id"]
      return Folder(id: id, name: r["name"], sortOrder: r["sort_order"], unread: folderUnread[id] ?? 0)
    }
    return FeedTree(folders: folders, feeds: feeds)
  }

  static func unreadByFeed(_ db: Database) throws -> [Int64: Int] {
    let rows = try Row.fetchAll(db, sql: "SELECT feed_id, COUNT(*) AS cnt FROM articles WHERE is_read = 0 GROUP BY feed_id")
    return Dictionary(uniqueKeysWithValues: rows.map { ($0["feed_id"] as Int64, $0["cnt"] as Int) })
  }

  static func feed(_ row: FeedRow, unread: Int) -> Feed {
    Feed(
      id: row.id, folderId: row.folderId, title: row.title, feedUrl: row.feedUrl, siteUrl: row.siteUrl, iconUrl: row.iconUrl,
      alwaysFullText: row.alwaysFullText, lastFetchedAt: row.lastFetchedAt, lastError: LastErrorCodec.decode(row.lastError),
      unread: unread)
  }

  public func feed(_ id: Int64) throws(VersoError) -> Feed {
    let found = try wrap("读取订阅源") {
      try db.writer.read { db -> Feed? in
        guard let row = try FeedRow.fetchOne(db, sql: "SELECT * FROM feeds WHERE id = ?", arguments: [id]) else { return nil }
        let n = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM articles WHERE feed_id = ? AND is_read = 0", arguments: [id]) ?? 0
        return Self.feed(row, unread: n)
      }
    }
    guard let found else { throw Self.notFound(id) }
    return found
  }

  public func row(_ id: Int64) throws(VersoError) -> FeedRow? {
    try wrap("读取订阅源") { try db.writer.read { try FeedRow.fetchOne($0, sql: "SELECT * FROM feeds WHERE id = ?", arguments: [id]) } }
  }

  public func allRows() throws(VersoError) -> [FeedRow] {
    try wrap("读取订阅源") { try db.writer.read { try FeedRow.fetchAll($0, sql: "SELECT * FROM feeds ORDER BY sort_order ASC, id ASC") } }
  }

  public func id(forFeedUrl url: String) throws(VersoError) -> Int64? {
    try wrap("读取订阅源") { try db.writer.read { try Int64.fetchOne($0, sql: "SELECT id FROM feeds WHERE feed_url = ?", arguments: [url]) } }
  }

  public func folderExists(_ id: Int64) throws(VersoError) -> Bool {
    try wrap("读取文件夹") { try db.writer.read { try Bool.fetchOne($0, sql: "SELECT 1 FROM folders WHERE id = ?", arguments: [id]) ?? false } }
  }

  public func knownGuids(feedId: Int64) throws(VersoError) -> Set<String> {
    try wrap("读取文章") { try db.writer.read { Set(try String.fetchAll($0, sql: "SELECT guid FROM articles WHERE feed_id = ?", arguments: [feedId])) } }
  }

  public struct KnownFeedArticles: Sendable {
    public var guids: Set<String>
    /// 未抓过全文且未翻译的已有文章：guid → 当前已存正文字符长度（用于判断 RSS 是否升级了更长正文）
    public var updatableHtmlLengths: [String: Int]
    public init(guids: Set<String>, updatableHtmlLengths: [String: Int]) {
      self.guids = guids
      self.updatableHtmlLengths = updatableHtmlLengths
    }
  }

  public func knownArticles(feedId: Int64) throws(VersoError) -> KnownFeedArticles {
    try wrap("读取文章") {
      try db.writer.read { db in
        let rows = try Row.fetchAll(
          db,
          sql: """
            SELECT a.guid, a.is_full_text, a.translation_state,
                   LENGTH(COALESCE(b.content_html, a.content_html, '')) AS body_len
            FROM articles a
            LEFT JOIN article_bodies b ON b.article_id = a.id
            WHERE a.feed_id = ?
            """,
          arguments: [feedId])
        var guids = Set<String>()
        var updatable: [String: Int] = [:]
        guids.reserveCapacity(rows.count)
        for row in rows {
          let guid: String = row["guid"]
          guids.insert(guid)
          let isFullText: Int64 = row["is_full_text"] ?? 0
          let translationState: String = row["translation_state"] ?? "none"
          if isFullText == 0, translationState == "none" {
            updatable[guid] = row["body_len"] ?? 0
          }
        }
        return KnownFeedArticles(guids: guids, updatableHtmlLengths: updatable)
      }
    }
  }

  // MARK: 写

  /// 与 feeds.add 相同：sort_order 取 MAX + 1
  public func insert(folderId: Int64?, title: String, feedUrl: String, siteUrl: String? = nil, alwaysFullText: Bool, now: EpochMillis)
    throws(VersoError) -> Int64
  {
    try wrap("添加订阅源") {
      try db.writer.write { db in
        try Self.insert(db, folderId: folderId, title: title, feedUrl: feedUrl, siteUrl: siteUrl, alwaysFullText: alwaysFullText, now: now)
      }
    }
  }

  static func insert(_ db: Database, folderId: Int64?, title: String, feedUrl: String, siteUrl: String?, alwaysFullText: Bool, now: EpochMillis)
    throws -> Int64
  {
    let next = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(sort_order), -1) + 1 FROM feeds") ?? 0
    try db.execute(
      sql: """
        INSERT INTO feeds (folder_id, title, feed_url, site_url, always_full_text, sort_order, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        """,
      arguments: [folderId, title, feedUrl, siteUrl, alwaysFullText ? 1 : 0, next, now])
    return db.lastInsertedRowID
  }

  public func update(_ id: Int64, title: String, folderId: Int64?, alwaysFullText: Bool) throws(VersoError) {
    try wrap("修改订阅源") {
      try db.writer.write {
        try $0.execute(
          sql: "UPDATE feeds SET title = ?, folder_id = ?, always_full_text = ? WHERE id = ?",
          arguments: [title, folderId, alwaysFullText ? 1 : 0, id])
      }
    }
  }

  /// 「存下的网页」这个源：第一次存的时候才建
  public func ensureSavedPages(now: EpochMillis) throws(VersoError) -> Int64 {
    try wrap("保存网页") {
      try db.writer.write { db in
        try Int64.fetchOne(db, sql: "SELECT id FROM feeds WHERE feed_url = ?", arguments: [SavedPages.feedUrl])
          ?? Self.insert(db, folderId: nil, title: SavedPages.title, feedUrl: SavedPages.feedUrl, siteUrl: nil, alwaysFullText: false, now: now)
      }
    }
  }

  /// 所有源都打开「总是抓取全文」
  public func enableFullTextForAll() throws(VersoError) {
    try wrap("修改订阅源") { try db.writer.write { try $0.execute(sql: "UPDATE feeds SET always_full_text = 1") } }
  }

  /// 连同文章、正文、译文一起删（外键 ON DELETE CASCADE）
  public func delete(_ id: Int64) throws(VersoError) {
    try wrap("删除订阅源") { try db.writer.write { try $0.execute(sql: "DELETE FROM feeds WHERE id = ?", arguments: [id]) } }
  }

  public func setLastError(_ id: Int64, _ error: VersoError) throws(VersoError) {
    try wrap("记录错误") {
      try db.writer.write { try $0.execute(sql: "UPDATE feeds SET last_error = ? WHERE id = ?", arguments: [LastErrorCodec.encode(error), id]) }
    }
  }

  public func markNotModified(_ id: Int64, now: EpochMillis) throws(VersoError) {
    try wrap("更新订阅源") {
      try db.writer.write { db in
        try db.execute(sql: "UPDATE feeds SET last_fetched_at = ?, last_error = NULL WHERE id = ?", arguments: [now, id])
        try ArticleRepository.prunePodcast(db, feedId: id)
      }
    }
  }

  /// 订阅源没有图标时补一个（只在仍为空时写）
  public func fillIcon(_ id: Int64, _ iconUrl: String) throws(VersoError) {
    try wrap("更新图标") {
      try db.writer.write { try $0.execute(sql: "UPDATE feeds SET icon_url = ? WHERE id = ? AND icon_url IS NULL", arguments: [iconUrl, id]) }
    }
  }

  static func notFound(_ id: Int64) -> VersoError { VersoError(.validation, "找不到这个订阅源。", detail: "feed id=\(id)") }
}
