// 阅读位置（表 article_progress，迁移 v7）。

import GRDB
public import VersoModels

public struct LiveReadingProgressService: ReadingProgressService {
  let db: LibraryDatabase
  let clock: any VersoClock

  public init(_ db: LibraryDatabase, clock: any VersoClock = SystemClock()) {
    self.db = db
    self.clock = clock
  }

  public func progress(_ articleIds: [Int64]) async throws(VersoError) -> [Int64: ReadingProgress] {
    try await wrapAsync("读取阅读位置") {
      try await db.writer.read { db in
        let rows = try Row.fetchAll(
          db,
          sql: "SELECT article_id, percent, block_hash, block_offset FROM article_progress WHERE article_id IN (\(databaseQuestionMarks(count: articleIds.count)))",
          arguments: StatementArguments(articleIds))
        return Dictionary(uniqueKeysWithValues: rows.map {
          ($0["article_id"], ReadingProgress(percent: $0["percent"], blockHash: $0["block_hash"], blockOffset: $0["block_offset"]))
        })
      }
    }
  }

  public func saveProgress(_ articleId: Int64, _ p: ReadingProgress) async throws(VersoError) {
    let now = clock.now()
    try await wrapAsync("保存阅读位置") {
      try await db.writer.write {
        try $0.execute(
          sql: """
            INSERT INTO article_progress (article_id, percent, block_hash, block_offset, updated_at)
            SELECT id, ?, ?, ?, ? FROM articles WHERE id = ?
            ON CONFLICT(article_id) DO UPDATE SET percent = excluded.percent, block_hash = excluded.block_hash,
              block_offset = excluded.block_offset, updated_at = excluded.updated_at
            """,
          arguments: [p.percent, p.blockHash, p.blockOffset, now, articleId])
      }
    }
  }

  public func clearProgress(_ articleId: Int64) async throws(VersoError) {
    try await wrapAsync("清除阅读位置") {
      try await db.writer.write { try $0.execute(sql: "DELETE FROM article_progress WHERE article_id = ?", arguments: [articleId]) }
    }
  }
}
