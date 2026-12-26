// 翻译相关的读写（translations、articles.title_zh / translation_state、usage_log），SQL 与 translator.ts 相同。
// 只给 VersoTranslation 用；GRDB 不出 VersoStorage。

public import VersoModels
import GRDB

/// 翻译要用的字段。文章的正文优先取冷表 article_bodies；书里的一章由 VersoBooks 解析好再给
public struct TranslationSource: Sendable {
  public var id: ContentID
  public var title: String
  public var contentHtml: String
  public var titleZh: String?
  public init(id: ContentID, title: String, contentHtml: String, titleZh: String?) {
    self.id = id
    self.title = title
    self.contentHtml = contentHtml
    self.titleZh = titleZh
  }
}

extension ContentID {
  /// 译文存在哪张表、按哪一列找。两张表的其余列相同
  fileprivate var cache: (table: String, column: String, id: Int64) {
    switch self {
    case .article(let id): ("translations", "article_id", id)
    case .chapter(let id): ("chapter_translations", "chapter_id", id)
    }
  }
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
    return TranslationSource(id: .article(id), title: row["title"], contentHtml: row["content_html"], titleZh: row["title_zh"])
  }

  /// para_hash → translated_html
  public func doneMap(_ content: ContentID) throws(VersoError) -> [String: String] {
    let c = content.cache
    return try wrap("读取译文") {
      try db.writer.read { db in
        let rows = try Row.fetchAll(db, sql: "SELECT para_hash, translated_html FROM \(c.table) WHERE \(c.column) = ?", arguments: [c.id])
        return Dictionary(rows.map { ($0["para_hash"] as String, $0["translated_html"] as String) }, uniquingKeysWith: { a, _ in a })
      }
    }
  }

  /// 只读主键里的 para_hash，高频计数用
  public func doneHashes(_ content: ContentID) throws(VersoError) -> Set<String> {
    let c = content.cache
    return try wrap("读取译文") {
      Set(try db.writer.read { try String.fetchAll($0, sql: "SELECT para_hash FROM \(c.table) WHERE \(c.column) = ?", arguments: [c.id]) })
    }
  }

  /// 章已经不在（翻译途中把书删了）→ VALIDATION
  public func saveBlock(_ content: ContentID, hash: String, html: String, model: String, at: EpochMillis) throws(VersoError) {
    let c = content.cache
    try wrap("保存译文") {
      try db.writer.write { db in
        if let id = content.chapterId, try Int64.fetchOne(db, sql: "SELECT id FROM book_chapters WHERE id = ?", arguments: [id]) == nil {
          throw BookRepository.chapterNotFound(id)
        }
        try db.execute(
          sql: """
            INSERT INTO \(c.table) (\(c.column), para_hash, translated_html, model, created_at) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(\(c.column), para_hash) DO UPDATE SET translated_html = excluded.translated_html, model = excluded.model, created_at = excluded.created_at
            """, arguments: [c.id, hash, html, model, at])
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

  /// 删除全部译文；文章连同 title_zh，状态回到 none
  public func clear(_ content: ContentID) throws(VersoError) {
    let c = content.cache
    try wrap("清除译文") {
      try db.writer.write {
        try $0.execute(sql: "DELETE FROM \(c.table) WHERE \(c.column) = ?", arguments: [c.id])
        if let articleId = content.articleId {
          try $0.execute(sql: "UPDATE articles SET title_zh = NULL, translation_state = 'none' WHERE id = ?", arguments: [articleId])
        }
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

  /// articleId 为 nil = 列表标题批量翻译，或书里的一章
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
