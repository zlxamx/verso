// 文章读取（S0 最小集）。SQL 与 src/main/services/feeds/articles.ts 相同：只读热表、复合索引 + 游标分页。

public import VersoModels
import Foundation
import GRDB

public struct ArticleRepository: Sendable {
  let db: LibraryDatabase
  public init(_ db: LibraryDatabase) { self.db = db }

  public func list(_ q: ListQuery) throws(VersoError) -> Page<ArticleListItem> {
    guard q.limit > 0 else { throw VersoError(.validation, "每页条数必须是正整数。") }
    var conditions: [String] = []
    var args: [any DatabaseValueConvertible] = []
    switch q.scope {
    case .all: break
    case .unread: conditions.append("a.is_read = 0")
    case .starred: conditions.append("a.is_starred = 1")
    case .folder(let id):
      conditions.append("a.feed_id IN (SELECT id FROM feeds WHERE folder_id = ?)")
      args.append(id)
    case .feed(let id):
      conditions.append("a.feed_id = ?")
      args.append(id)
    }
    if q.unreadOnly, q.scope != .unread { conditions.append("a.is_read = 0") }
    if let cursor = q.cursor {
      let c = try Cursor.decode(cursor)
      conditions.append("(a.published_at < ? OR (a.published_at = ? AND a.id < ?))")
      args += [c.p, c.p, c.i]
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
    let rows = try wrap("读取文章列表") { try db.writer.read { try Row.fetchAll($0, sql: sql, arguments: StatementArguments(finalArgs)) } }
    let items = rows.prefix(q.limit).map(Self.listItem)
    let next = rows.count > q.limit ? items.last.map { Cursor.encode(publishedAt: $0.publishedAt, id: $0.id) } : nil
    return Page(items: Array(items), nextCursor: next)
  }

  public func get(_ id: Int64) throws(VersoError) -> Article {
    let sql = """
      SELECT a.id, a.feed_id, a.title, a.title_zh, a.url, a.author, a.snippet,
             COALESCE(b.content_html, a.content_html, '') AS content_html,
             a.is_full_text, a.word_count, a.published_at,
             a.is_read, a.is_starred, a.translation_state,
             a.audio_url, a.audio_duration, a.cover_url
      FROM articles a LEFT JOIN article_bodies b ON b.article_id = a.id
      WHERE a.id = ?
      """
    let row = try wrap("读取文章") { try db.writer.read { try Row.fetchOne($0, sql: sql, arguments: [id]) } }
    guard let row else { throw VersoError(.validation, "找不到这篇文章。", detail: "article id=\(id)") }
    return Article(
      item: Self.listItem(row), url: row["url"], author: row["author"], contentHtml: row["content_html"],
      isFullText: (row["is_full_text"] as Int64? ?? 0) == 1, wordCount: row["word_count"] ?? 0)
  }

  public func feedTitles() throws(VersoError) -> [Int64: String] {
    try wrap("读取订阅源") {
      try db.writer.read { db in
        Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT id, title FROM feeds").map { ($0["id"] as Int64, $0["title"] as String) })
      }
    }
  }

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

  static func listItem(_ row: Row) -> ArticleListItem {
    let audioUrl: String? = row["audio_url"]
    let cover: String? = row["cover_url"]
    return ArticleListItem(
      id: row["id"], feedId: row["feed_id"], title: row["title"], titleZh: row["title_zh"], snippet: row["snippet"] ?? "",
      publishedAt: row["published_at"], isRead: (row["is_read"] as Int64? ?? 0) == 1, isStarred: (row["is_starred"] as Int64? ?? 0) == 1,
      translationState: TranslationState(rawValue: row["translation_state"] ?? "none") ?? .none,
      imageUrl: audioUrl == nil ? cover : nil,
      audio: audioUrl.map { AudioInfo(url: $0, durationSec: row["audio_duration"], coverUrl: cover) })
  }
}

/// 游标：无填充 base64url 编码的 {"p":publishedAt,"i":id}，与 TS 版相同
public enum Cursor {
  public static func encode(publishedAt: Int64, id: Int64) -> String {
    Data(#"{"p":\#(publishedAt),"i":\#(id)}"#.utf8).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
  }

  static func decode(_ s: String) throws(VersoError) -> (p: Int64, i: Int64) {
    var b64 = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while b64.count % 4 != 0 { b64 += "=" }
    struct C: Decodable { var p: Int64; var i: Int64 }
    guard let data = Data(base64Encoded: b64), let c = try? JSONDecoder().decode(C.self, from: data) else {
      throw VersoError(.validation, "分页游标无效。")
    }
    return (c.p, c.i)
  }
}
