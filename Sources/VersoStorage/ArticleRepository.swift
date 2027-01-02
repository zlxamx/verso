// 文章读写。SQL 与 src/main/services/feeds/articles.ts、refresh.ts 相同：热表 + 冷表 article_bodies、复合索引 + 游标分页。

import GRDB
public import VersoModels
import Foundation

/// 刷新时一条新文章（parser.ts ParsedArticle 的入库字段）
public struct NewArticle: Sendable {
  public var guid: String
  public var title: String
  public var url: String?
  public var author: String?
  public var snippet: String
  public var contentHtml: String
  public var wordCount: Int
  public var publishedAt: EpochMillis
  public var audioUrl: String?
  public var audioDuration: Int?
  /// audio.coverUrl ?? imageUrl
  public var coverUrl: String?
  public init(
    guid: String, title: String, url: String?, author: String?, snippet: String, contentHtml: String, wordCount: Int,
    publishedAt: EpochMillis, audioUrl: String?, audioDuration: Int?, coverUrl: String?
  ) {
    self.guid = guid
    self.title = title
    self.url = url
    self.author = author
    self.snippet = snippet
    self.contentHtml = contentHtml
    self.wordCount = wordCount
    self.publishedAt = publishedAt
    self.audioUrl = audioUrl
    self.audioDuration = audioDuration
    self.coverUrl = coverUrl
  }
}

/// 本次刷新真正插入的文章（给 always_full_text 用）
public struct InsertedArticle: Sendable {
  public var id: Int64
  public var url: String?
  public var contentHtml: String
  public var coverUrl: String?
  public var hasAudio: Bool
}

/// 抓全文要用的原文章字段
public struct ArticleSource: Sendable {
  public var id: Int64
  public var url: String?
  public var contentHtml: String
  public var coverUrl: String?
  public var hasAudio: Bool
}

public struct ArticleRepository: Sendable {
  let db: LibraryDatabase
  public init(_ db: LibraryDatabase) { self.db = db }

  /// 播客只保留最新 50 集（星标的不删）
  public static let podcastKeep = 50

  // MARK: - 列表与详情

  public func list(_ q: ListQuery) throws(VersoError) -> Page<ArticleListItem> {
    guard q.limit > 0 else { throw VersoError(.validation, "每页条数必须是正整数。") }
    var conditions: [String] = []
    var args: [any DatabaseValueConvertible] = []
    if let (clause, a) = Self.scopeCondition(q.scope) {
      conditions.append(clause)
      args += a
    }
    if q.unreadOnly, q.scope != .unread { conditions.append("a.is_read = 0") }
    if let cursor = q.cursor {
      let c = try Cursor.decode(cursor)
      conditions.append("(a.published_at < ? OR (a.published_at = ? AND a.id < ?))")
      args += [c.p, c.p, c.i]
    }
    let terms = ArticleSearch.terms(q.search)
    if !terms.isEmpty {
      let match = ArticleSearch.condition(terms)
      conditions.append(match.sql)
      args += match.args
    }
    let whereSql = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
    let sql = """
      SELECT a.id, a.feed_id, a.title, a.title_zh, a.snippet, a.published_at,
             a.is_read, a.is_starred, a.translation_state,
             a.audio_url, a.audio_duration, a.cover_url
      FROM articles a
      \(whereSql)
      ORDER BY a.published_at DESC, a.id DESC
      LIMIT ?
      """
    args.append(q.limit + 1)
    let finalArgs = args
    let (items, more) = try wrap("读取文章列表") {
      try db.writer.read { db in
        let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(finalArgs))
        var items = rows.prefix(q.limit).map(Self.listItem)
        if !terms.isEmpty {
          for i in items.indices { if let s = try ArticleSearch.context(db, items[i], terms) { items[i].snippet = s } }
        }
        return (items, rows.count > q.limit)
      }
    }
    let next = more ? items.last.map { Cursor.encode(publishedAt: $0.publishedAt, id: $0.id) } : nil
    return Page(items: items, nextCursor: next)
  }

  static func scopeCondition(_ scope: Scope) -> (String, [any DatabaseValueConvertible])? {
    switch scope {
    case .all: nil
    case .unread: ("a.is_read = 0", [])
    case .starred: ("a.is_starred = 1", [])
    case .folder(let id): ("a.feed_id IN (SELECT id FROM feeds WHERE folder_id = ?)", [id])
    case .feed(let id): ("a.feed_id = ?", [id])
    }
  }

  static let fullSelect = """
    SELECT a.id, a.feed_id, a.guid, a.title, a.title_zh, a.url, a.author, a.snippet,
           COALESCE(b.content_html, a.content_html, '') AS content_html,
           a.is_full_text, a.word_count, a.published_at, a.fetched_at,
           a.is_read, a.is_starred, a.translation_state,
           a.audio_url, a.audio_duration, a.cover_url
    FROM articles a
    LEFT JOIN article_bodies b ON b.article_id = a.id
    WHERE a.id = ?
    """

  public func get(_ id: Int64) throws(VersoError) -> Article {
    let row = try wrap("读取文章") { try db.writer.read { try Row.fetchOne($0, sql: Self.fullSelect, arguments: [id]) } }
    guard let row else { throw Self.notFound(id) }
    return Article(
      item: Self.listItem(row), url: row["url"], author: row["author"], contentHtml: row["content_html"],
      isFullText: (row["is_full_text"] as Int64? ?? 0) == 1, wordCount: row["word_count"] ?? 0)
  }

  public func source(_ id: Int64) throws(VersoError) -> ArticleSource {
    let row = try wrap("读取文章") { try db.writer.read { try Row.fetchOne($0, sql: Self.fullSelect, arguments: [id]) } }
    guard let row else { throw Self.notFound(id) }
    let audio: String? = row["audio_url"]
    return ArticleSource(id: id, url: row["url"], contentHtml: row["content_html"], coverUrl: row["cover_url"], hasAudio: audio != nil)
  }

  static func notFound(_ id: Int64) -> VersoError { VersoError(.validation, "找不到这篇文章。", detail: "article id=\(id)") }

  static func listItem(_ row: Row) -> ArticleListItem {
    let audioUrl: String? = row["audio_url"]
    let cover: String? = row["cover_url"]
    let state: String = row["translation_state"] ?? "none"
    return ArticleListItem(
      id: row["id"], feedId: row["feed_id"], title: row["title"], titleZh: row["title_zh"], snippet: row["snippet"] ?? "",
      publishedAt: row["published_at"], isRead: (row["is_read"] as Int64? ?? 0) == 1, isStarred: (row["is_starred"] as Int64? ?? 0) == 1,
      translationState: state == "partial" || state == "done" ? TranslationState(rawValue: state)! : .none,
      imageUrl: audioUrl == nil ? cover : nil,
      audio: audioUrl.map { AudioInfo(url: $0, durationSec: row["audio_duration"], coverUrl: cover) })
  }

  // MARK: - 状态

  /// 每 500 条一批，同一个事务
  public func setRead(_ ids: [Int64], _ read: Bool) throws(VersoError) {
    guard !ids.isEmpty else { return }
    try wrap("标记已读") {
      try db.writer.write { db in
        for start in stride(from: 0, to: ids.count, by: 500) {
          let chunk = Array(ids[start..<min(start + 500, ids.count)])
          let marks = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
          try db.execute(
            sql: "UPDATE articles SET is_read = ? WHERE id IN (\(marks))",
            arguments: StatementArguments([read ? 1 : 0] + chunk))
        }
      }
    }
  }

  /// markAllRead 要标的 id（scope 为 unread 时只看 is_read = 0）
  public func unreadIds(in scope: Scope) throws(VersoError) -> [Int64] {
    var conditions = ["a.is_read = 0"]
    var args: [any DatabaseValueConvertible] = []
    if scope != .unread, let (clause, a) = Self.scopeCondition(scope) {
      conditions.append(clause)
      args += a
    }
    let sql = "SELECT a.id FROM articles a WHERE \(conditions.joined(separator: " AND "))"
    let finalArgs = args
    return try wrap("读取文章") { try db.writer.read { try Int64.fetchAll($0, sql: sql, arguments: StatementArguments(finalArgs)) } }
  }

  public func star(_ id: Int64, _ starred: Bool) throws(VersoError) {
    try wrap("加星标") {
      try db.writer.write { try $0.execute(sql: "UPDATE articles SET is_starred = ? WHERE id = ?", arguments: [starred ? 1 : 0, id]) }
    }
  }

  // MARK: - 阅读记录（侧栏「最常读」排序）

  /// 记下文章最近一次被打开的时间；同一篇反复打开只更新时间。文章已被删除时什么也不做
  public func recordOpen(_ id: Int64, at now: EpochMillis) throws(VersoError) {
    try wrap("记录打开") {
      try db.writer.write {
        try $0.execute(
          sql: """
            INSERT INTO article_opens (article_id, opened_at) SELECT id, ? FROM articles WHERE id = ?
            ON CONFLICT(article_id) DO UPDATE SET opened_at = excluded.opened_at
            """,
          arguments: [now, id])
      }
    }
  }

  /// 每个源自 since 以来打开过几篇（翻译过的再多算 1），没有记录的源不在结果里
  public func readingScores(since: EpochMillis) throws(VersoError) -> [Int64: Int] {
    try wrap("读取阅读记录") {
      try db.writer.read { db in
        let rows = try Row.fetchAll(
          db,
          sql: """
            SELECT a.feed_id, COUNT(*) + SUM(a.translation_state != 'none') AS score
            FROM article_opens o JOIN articles a ON a.id = o.article_id
            WHERE o.opened_at >= ? GROUP BY a.feed_id
            """,
          arguments: [since])
        return Dictionary(uniqueKeysWithValues: rows.map { (row: Row) -> (Int64, Int) in (row["feed_id"], row["score"]) })
      }
    }
  }

  /// 打开记录从什么时候开始有：这张表是后来加的，建表时按翻译、星标回填的（时间和译文、入库时间一样）不算。一条都没有返回 nil
  public func firstRecordedOpen() throws(VersoError) -> EpochMillis? {
    try wrap("读取阅读记录") {
      try db.writer.read { db in
        try EpochMillis.fetchOne(
          db,
          sql: """
            SELECT MIN(o.opened_at) FROM article_opens o JOIN articles a ON a.id = o.article_id
            WHERE o.opened_at != a.fetched_at
              AND NOT EXISTS (SELECT 1 FROM translations t WHERE t.article_id = o.article_id AND t.created_at = o.opened_at)
            """)
      }
    }
  }

  /// 整理订阅用：每个源自 since 以来发了几篇、打开过几篇，最近一次打开，加过星标和划过线的（不限时间）。没有文章的源也在
  public func feedReview(since: EpochMillis) throws(VersoError) -> [Int64: FeedReview] {
    try wrap("读取订阅的阅读情况") {
      try db.writer.read { db in
        let rows = try Row.fetchAll(
          db,
          sql: """
            SELECT f.id, f.created_at,
              COUNT(a.id) AS total,
              COALESCE(SUM(a.published_at >= ?), 0) AS arrived,
              COALESCE(SUM(o.opened_at >= ?), 0) AS opened,
              MAX(o.opened_at) AS last_opened,
              COALESCE(SUM(a.is_starred), 0) AS starred,
              (SELECT COUNT(*) FROM excerpts e JOIN articles x ON x.id = e.article_id WHERE x.feed_id = f.id) AS excerpts
            FROM feeds f LEFT JOIN articles a ON a.feed_id = f.id LEFT JOIN article_opens o ON o.article_id = a.id
            GROUP BY f.id
            """,
          arguments: [since, since])
        return Dictionary(uniqueKeysWithValues: rows.map { r in
          (r["id"], FeedReview(
            total: r["total"], arrived: r["arrived"], opened: r["opened"], lastOpenedAt: r["last_opened"], starred: r["starred"], excerpts: r["excerpts"],
            addedAt: r["created_at"]))
        })
      }
    }
  }

  // MARK: - 刷新入库

  /// refresh.ts 的入库事务：源已被删就什么也不做；更新源信息、INSERT OR IGNORE 新文章、正文进冷表、清理播客
  /// newFeedUrl：同时换订阅地址，并让链接相同的旧文章改用新地址里的 guid
  public func storeRefresh(
    feedId: Int64, siteUrl: String?, iconUrl: String?, etag: String?, lastModified: String?, now: EpochMillis, items: [NewArticle],
    newFeedUrl: String? = nil
  ) throws(VersoError) -> [InsertedArticle] {
    try wrap("保存文章") {
      try db.writer.write { db -> [InsertedArticle] in
        guard try Bool.fetchOne(db, sql: "SELECT 1 FROM feeds WHERE id = ?", arguments: [feedId]) == true else { return [] }
        try db.execute(
          sql: """
            UPDATE feeds
            SET site_url = COALESCE(?, site_url),
                icon_url = COALESCE(?, icon_url),
                etag = ?,
                last_modified = ?,
                last_fetched_at = ?,
                last_error = NULL
            WHERE id = ?
            """,
          arguments: [siteUrl, iconUrl, etag, lastModified, now, feedId])
        if let newFeedUrl {
          try db.execute(sql: "UPDATE feeds SET feed_url = ? WHERE id = ?", arguments: [newFeedUrl, feedId])
          try Self.adoptGuids(db, feedId: feedId, items: items)
        }
        var added: [InsertedArticle] = []
        for item in items {
          try db.execute(
            sql: """
              INSERT OR IGNORE INTO articles (
                feed_id, guid, title, url, author, snippet,
                is_full_text, word_count, published_at, fetched_at,
                audio_url, audio_duration, cover_url
              ) VALUES (?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?, ?)
              """,
            arguments: [
              feedId, item.guid, item.title, item.url, item.author, item.snippet, item.wordCount, item.publishedAt, now,
              item.audioUrl, item.audioDuration, item.coverUrl,
            ])
          if db.changesCount == 0 {
            try Self.upgradeRssContentIfRicher(db, feedId: feedId, item: item)
            continue
          }
          let id = db.lastInsertedRowID
          if !item.contentHtml.isEmpty {
            try db.execute(
              sql: "INSERT OR REPLACE INTO article_bodies (article_id, content_html) VALUES (?, ?)", arguments: [id, item.contentHtml])
          }
          added.append(InsertedArticle(id: id, url: item.url, contentHtml: item.contentHtml, coverUrl: item.coverUrl, hasAudio: item.audioUrl != nil))
        }
        try Self.prunePodcast(db, feedId: feedId)
        return added
      }
    }
  }

  /// 同一篇文章在两个地址里的 guid 往往不同：按链接认出旧文章，只改它的 guid，已读、星标、划线、译文都跟着这一行。
  /// 一个链接对着好几篇（比如都指向首页）时分不清，不认
  private static func adoptGuids(_ db: Database, feedId: Int64, items: [NewArticle]) throws {
    let rows = try Row.fetchAll(db, sql: "SELECT id, guid, url FROM articles WHERE feed_id = ?", arguments: [feedId])
    var taken = Set(rows.map { $0["guid"] as String })
    let incoming = Set(items.map(\.guid))
    let old = Dictionary(grouping: rows, by: { linkKey($0["url"]) })
    let new = Dictionary(grouping: items, by: { linkKey($0.url) })
    for (key, found) in new {
      guard let key, found.count == 1, let match = old[key], match.count == 1 else { continue }
      let guid = found[0].guid
      guard !incoming.contains(match[0]["guid"]), taken.insert(guid).inserted else { continue }
      try db.execute(sql: "UPDATE articles SET guid = ? WHERE id = ?", arguments: [guid, match[0]["id"] as Int64])
    }
  }

  /// 比较链接时不计 http / https、www.、末尾的斜杠和 utm_ 跟踪参数
  static func linkKey(_ url: String?) -> String? {
    guard let url, var c = URLComponents(string: url), let host = c.host?.lowercased(), !host.isEmpty else { return nil }
    c.scheme = nil
    c.host = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    while c.percentEncodedPath.hasSuffix("/") { c.percentEncodedPath.removeLast() }
    let query = c.percentEncodedQueryItems?.filter { !$0.name.lowercased().hasPrefix("utm_") } ?? []
    c.percentEncodedQueryItems = query.isEmpty ? nil : query
    return c.string
  }

  /// 已有文章（未抓过全文、未翻译）在 RSS 正文明显变长时刷新正文、摘要、词数与缺省封面，保留已读/星标等状态
  private static func upgradeRssContentIfRicher(_ db: Database, feedId: Int64, item: NewArticle) throws {
    guard !item.contentHtml.isEmpty else { return }
    guard let row = try Row.fetchOne(
      db,
      sql: """
        SELECT a.id, a.is_full_text, a.word_count, a.translation_state,
               LENGTH(COALESCE(b.content_html, a.content_html, '')) AS body_len
        FROM articles a
        LEFT JOIN article_bodies b ON b.article_id = a.id
        WHERE a.feed_id = ? AND a.guid = ?
        """,
      arguments: [feedId, item.guid])
    else { return }
    let isFullText: Int64 = row["is_full_text"] ?? 0
    let translationState: String = row["translation_state"] ?? "none"
    guard isFullText == 0, translationState == "none" else { return }
    let oldWords: Int = row["word_count"] ?? 0
    let oldBodyLen: Int = row["body_len"] ?? 0
    let upgraded: Bool
    if oldBodyLen == 0 {
      upgraded = !item.contentHtml.isEmpty
    } else if oldWords == 0 && item.wordCount > 0 {
      upgraded = true
    } else {
      upgraded = item.wordCount >= oldWords + 15 && Double(item.wordCount) >= Double(oldWords) * 1.3
    }
    guard upgraded else { return }
    let id: Int64 = row["id"]
    try db.execute(
      sql: """
        UPDATE articles
        SET content_html = '', snippet = ?, word_count = ?, cover_url = COALESCE(cover_url, ?)
        WHERE id = ?
        """,
      arguments: [item.snippet, item.wordCount, item.coverUrl, id])
    try db.execute(
      sql: "INSERT OR REPLACE INTO article_bodies (article_id, content_html) VALUES (?, ?)",
      arguments: [id, item.contentHtml])
  }

  static func prunePodcast(_ db: Database, feedId: Int64) throws {
    try db.execute(
      sql: """
        DELETE FROM articles WHERE feed_id = ? AND audio_url IS NOT NULL AND is_starred = 0 AND id NOT IN (
          SELECT id FROM articles WHERE feed_id = ? AND audio_url IS NOT NULL ORDER BY published_at DESC, id DESC LIMIT ?
        )
        """,
      arguments: [feedId, feedId, Self.podcastKeep])
  }

  // MARK: - 存下的网页

  public func find(feedId: Int64, guid: String) throws(VersoError) -> (id: Int64, title: String)? {
    let row = try wrap("读取文章") {
      try db.writer.read { try Row.fetchOne($0, sql: "SELECT id, title FROM articles WHERE feed_id = ? AND guid = ?", arguments: [feedId, guid]) }
    }
    return row.map { ($0["id"], $0["title"]) }
  }

  /// 正文就是全文，以后不再自动抓
  public func insertPage(feedId: Int64, _ a: NewArticle, now: EpochMillis) throws(VersoError) -> Int64 {
    try wrap("保存网页") {
      try db.writer.write { db in
        try db.execute(
          sql: """
            INSERT INTO articles (feed_id, guid, title, url, author, snippet, is_full_text, word_count, published_at, fetched_at, cover_url)
            VALUES (?, ?, ?, ?, ?, ?, 1, ?, ?, ?, ?)
            """,
          arguments: [feedId, a.guid, a.title, a.url, a.author, a.snippet, a.wordCount, a.publishedAt, now, a.coverUrl])
        let id = db.lastInsertedRowID
        try db.execute(sql: "INSERT OR REPLACE INTO article_bodies (article_id, content_html) VALUES (?, ?)", arguments: [id, a.contentHtml])
        return id
      }
    }
  }

  /// 正文、译文、阅读位置跟着删（外键）；摘录留着
  public func delete(_ id: Int64) throws(VersoError) {
    try wrap("删除文章") { try db.writer.write { try $0.execute(sql: "DELETE FROM articles WHERE id = ?", arguments: [id]) } }
  }

  // MARK: - 全文

  /// 刷新时自动抓全文：只换正文、词数、封面，不动翻译状态（与 refresh.ts 相同）
  public func saveAutoFullText(_ id: Int64, contentHtml: String, wordCount: Int, coverUrl: String?) throws(VersoError) {
    try wrap("保存全文") {
      try db.writer.write { db in
        try db.execute(
          sql: "UPDATE articles SET content_html = '', is_full_text = 1, word_count = ?, cover_url = ? WHERE id = ?",
          arguments: [wordCount, coverUrl, id])
        try db.execute(sql: "INSERT OR REPLACE INTO article_bodies (article_id, content_html) VALUES (?, ?)", arguments: [id, contentHtml])
      }
    }
  }

  /// 手动抓全文：正文变了，旧译文只能覆盖一部分，已翻译过的文章降为 partial（与 articles.ts 相同）
  public func saveManualFullText(_ id: Int64, contentHtml: String, wordCount: Int, coverUrl: String?) throws(VersoError) {
    try wrap("保存全文") {
      try db.writer.write { db in
        try db.execute(
          sql: """
            UPDATE articles SET content_html = '', is_full_text = 1, word_count = ?, cover_url = ?,
              translation_state = CASE WHEN translation_state = 'none' THEN 'none' ELSE 'partial' END
            WHERE id = ?
            """,
          arguments: [wordCount, coverUrl, id])
        try db.execute(sql: "INSERT OR REPLACE INTO article_bodies (article_id, content_html) VALUES (?, ?)", arguments: [id, contentHtml])
      }
    }
  }

  // MARK: - 工具用

  /// 有译文的文章 id
  public func translatedArticleIds() throws(VersoError) -> [Int64] {
    try wrap("读取译文") { try db.writer.read { try Int64.fetchAll($0, sql: "SELECT DISTINCT article_id FROM translations ORDER BY article_id") } }
  }

  /// para_hash → translated_html
  public func translations(articleId: Int64) throws(VersoError) -> [String: String] {
    try wrap("读取译文") {
      try db.writer.read { db in
        let rows = try Row.fetchAll(db, sql: "SELECT para_hash, translated_html FROM translations WHERE article_id = ?", arguments: [articleId])
        return Dictionary(rows.map { ($0["para_hash"] as String, $0["translated_html"] as String) }, uniquingKeysWith: { a, _ in a })
      }
    }
  }
}

/// 游标：无填充 base64url 编码的 {"p":publishedAt,"i":id}，与 TS 版 Buffer.toString('base64url') 相同
public enum Cursor {
  public static func encode(publishedAt: Int64, id: Int64) -> String {
    Data(#"{"p":\#(publishedAt),"i":\#(id)}"#.utf8).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
  }

  /// 与 decodeCursor 相同：p 是有限数、i 是整数，否则 VALIDATION
  public static func decode(_ s: String) throws(VersoError) -> (p: Int64, i: Int64) {
    var b64 = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while b64.count % 4 != 0 { b64 += "=" }
    struct C: Decodable { var p: Int64; var i: Int64 }
    guard let data = Data(base64Encoded: b64), let c = try? JSONDecoder().decode(C.self, from: data) else {
      throw VersoError(.validation, "分页游标无效。")
    }
    return (c.p, c.i)
  }
}
