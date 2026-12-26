// 阅读位置：文章在表 article_progress（迁移 v7），一篇一行；书在 book_progress（v8），一本一行。

import GRDB
public import VersoModels

public struct LiveReadingProgressService: ReadingProgressService {
  let db: LibraryDatabase
  let clock: any VersoClock

  public init(_ db: LibraryDatabase, clock: any VersoClock = SystemClock()) {
    self.db = db
    self.clock = clock
  }

  public func progress(_ contents: [ContentID]) async throws(VersoError) -> [ContentID: ReadingProgress] {
    let articles = contents.compactMap(\.articleId), chapters = contents.compactMap(\.chapterId)
    return try await wrapAsync("读取阅读位置") {
      try await db.writer.read { db in
        var out: [ContentID: ReadingProgress] = [:]
        for (id, p) in try Self.fetch(db, "article_progress", "article_id", articles) { out[.article(id)] = p }
        for (id, p) in try Self.fetch(db, "book_progress", "chapter_id", chapters) { out[.chapter(id)] = p }
        return out
      }
    }
  }

  private static func fetch(_ db: Database, _ table: String, _ column: String, _ ids: [Int64]) throws -> [(Int64, ReadingProgress)] {
    guard !ids.isEmpty else { return [] }
    return try Row.fetchAll(
      db, sql: "SELECT \(column), percent, block_hash, block_offset FROM \(table) WHERE \(column) IN (\(databaseQuestionMarks(count: ids.count)))",
      arguments: StatementArguments(ids)
    ).map { ($0[column], ReadingProgress(percent: $0["percent"], blockHash: $0["block_hash"], blockOffset: $0["block_offset"])) }
  }

  public func saveProgress(_ content: ContentID, _ p: ReadingProgress) async throws(VersoError) {
    let now = clock.now()
    try await wrapAsync("保存阅读位置") {
      try await db.writer.write { db in
        switch content {
        case .article(let articleId):
          try db.execute(
            sql: """
              INSERT INTO article_progress (article_id, percent, block_hash, block_offset, updated_at)
              SELECT id, ?, ?, ?, ? FROM articles WHERE id = ?
              ON CONFLICT(article_id) DO UPDATE SET percent = excluded.percent, block_hash = excluded.block_hash,
                block_offset = excluded.block_offset, updated_at = excluded.updated_at
              """,
            arguments: [p.percent, p.blockHash, p.blockOffset, now, articleId])
        case .chapter(let chapterId):
          try BookRepository.savePosition(db, chapterId: chapterId, p, now: now)
        }
      }
    }
  }

  public func clearProgress(_ content: ContentID) async throws(VersoError) {
    try await wrapAsync("清除阅读位置") {
      try await db.writer.write {
        switch content {
        case .article(let id): try $0.execute(sql: "DELETE FROM article_progress WHERE article_id = ?", arguments: [id])
        case .chapter(let id): try $0.execute(sql: "DELETE FROM book_progress WHERE chapter_id = ?", arguments: [id])
        }
      }
    }
  }
}
