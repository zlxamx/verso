// 翻译相关的读写（translations、articles.title_zh / translation_state、usage_log），SQL 与 translator.ts 相同。
// 只给 VersoTranslation 用；GRDB 不出 VersoStorage。

public import VersoModels
import GRDB

/// 翻译要用的文章字段（正文优先取冷表 article_bodies）
public struct TranslationSource: Sendable {
  public var id: Int64
  public var title: String
  public var contentHtml: String
  public var titleZh: String?
}

/// usage_log 的一行（计价用）
public struct UsageRow: Equatable, Sendable {
  public var articleId: Int64?
  public var input: Int
  public var output: Int
  public var at: EpochMillis
  public init(articleId: Int64?, input: Int, output: Int, at: EpochMillis) {
    self.articleId = articleId
    self.input = input
    self.output = output
    self.at = at
  }
}

public struct TranslationRepository: Sendable {
  let db: LibraryDatabase
  public init(_ db: LibraryDatabase) { self.db = db }

  public func article(_ id: Int64) throws(VersoError) -> TranslationSource {
    let row = try wrap("读取文章") {
      try db.writer.read {
        try Row.fetchOne(
          $0,
          sql: """
            SELECT a.id, a.title, COALESCE(b.content_html, a.content_html, '') AS content_html, a.title_zh
            FROM articles a LEFT JOIN article_bodies b ON b.article_id = a.id WHERE a.id = ?
            """, arguments: [id])
      }
    }
    guard let row else { throw VersoError(.validation, "找不到这篇文章。", detail: "article id=\(id)") }
    return TranslationSource(id: id, title: row["title"], contentHtml: row["content_html"], titleZh: row["title_zh"])
  }

  /// para_hash → translated_html
  public func doneMap(_ articleId: Int64) throws(VersoError) -> [String: String] {
    try wrap("读取译文") {
      try db.writer.read { db in
        let rows = try Row.fetchAll(db, sql: "SELECT para_hash, translated_html FROM translations WHERE article_id = ?", arguments: [articleId])
        return Dictionary(rows.map { ($0["para_hash"] as String, $0["translated_html"] as String) }, uniquingKeysWith: { a, _ in a })
      }
    }
  }

  /// 只读主键里的 para_hash，高频计数用
  public func doneHashes(_ articleId: Int64) throws(VersoError) -> Set<String> {
    try wrap("读取译文") {
      Set(try db.writer.read { try String.fetchAll($0, sql: "SELECT para_hash FROM translations WHERE article_id = ?", arguments: [articleId]) })
    }
  }

  public func saveBlock(articleId: Int64, hash: String, html: String, model: String, at: EpochMillis) throws(VersoError) {
    try wrap("保存译文") {
      try db.writer.write {
        try $0.execute(
          sql: """
            INSERT INTO translations (article_id, para_hash, translated_html, model, created_at) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(article_id, para_hash) DO UPDATE SET translated_html = excluded.translated_html, model = excluded.model, created_at = excluded.created_at
            """, arguments: [articleId, hash, html, model, at])
      }
    }
  }

  public func saveTitleZh(articleId: Int64, html: String) throws(VersoError) {
    try wrap("保存标题译文") {
      try db.writer.write { try $0.execute(sql: "UPDATE articles SET title_zh = ? WHERE id = ?", arguments: [html, articleId]) }
    }
  }

  public func setState(articleId: Int64, _ state: TranslationState) throws(VersoError) {
    try wrap("更新翻译状态") {
      try db.writer.write {
        try $0.execute(sql: "UPDATE articles SET translation_state = ? WHERE id = ?", arguments: [state.rawValue, articleId])
      }
    }
  }

  /// 删除全部译文和 title_zh，状态回到 none
  public func clear(articleId: Int64) throws(VersoError) {
    try wrap("清除译文") {
      try db.writer.write {
        try $0.execute(sql: "DELETE FROM translations WHERE article_id = ?", arguments: [articleId])
        try $0.execute(sql: "UPDATE articles SET title_zh = NULL, translation_state = 'none' WHERE id = ?", arguments: [articleId])
      }
    }
  }

  /// 还没有 title_zh 的文章标题（按 id 去重，不保证顺序与入参相同）
  public func untranslatedTitles(_ ids: [Int64]) throws(VersoError) -> [(id: Int64, title: String)] {
    guard !ids.isEmpty else { return [] }
    let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
    return try wrap("读取标题") {
      try db.writer.read { db in
        try Row.fetchAll(db, sql: "SELECT id, title FROM articles WHERE title_zh IS NULL AND id IN (\(marks))", arguments: StatementArguments(ids))
          .map { (id: $0["id"] as Int64, title: $0["title"] as String) }
      }
    }
  }

  /// articleId 为 nil = 列表标题批量翻译
  public func logUsage(articleId: Int64?, model: String, promptTokens: Int, completionTokens: Int, at: EpochMillis) throws(VersoError) {
    try wrap("记录用量") {
      try db.writer.write {
        try $0.execute(
          sql: "INSERT INTO usage_log (article_id, model, prompt_tokens, completion_tokens, created_at) VALUES (?, ?, ?, ?, ?)",
          arguments: [articleId, model, promptTokens, completionTokens, at])
      }
    }
  }

  public func usage(since: EpochMillis) throws(VersoError) -> [UsageRow] {
    try wrap("读取用量") {
      try db.writer.read { db in
        try Row.fetchAll(db, sql: "SELECT article_id, prompt_tokens, completion_tokens, created_at FROM usage_log WHERE created_at >= ?", arguments: [since])
          .map { UsageRow(articleId: $0["article_id"], input: $0["prompt_tokens"], output: $0["completion_tokens"], at: $0["created_at"]) }
      }
    }
  }
}
