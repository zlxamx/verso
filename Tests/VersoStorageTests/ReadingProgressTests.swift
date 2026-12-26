import GRDB
import Testing
import VersoModels
import VersoStorage

@Suite("阅读位置")
struct ReadingProgressTests {
  @Test("写入、覆盖、清除；文章不存在时不报错；删文章、删源时一起删")
  func saveAndClear() async throws {
    let db = try LibraryDatabase.inMemory()
    let service = LiveReadingProgressService(db)
    try await db.writer.write {
      try $0.execute(
        sql: """
          INSERT INTO feeds (id, title, feed_url, created_at) VALUES (1, 'A', 'https://a.test/rss', 0), (2, 'B', 'https://b.test/rss', 0);
          INSERT INTO articles (id, feed_id, guid, title, content_html, published_at, fetched_at)
            VALUES (11, 1, 'a', 'T', '', 0, 0), (12, 1, 'b', 'T', '', 0, 0), (21, 2, 'c', 'T', '', 0, 0);
          """)
    }
    let p = ReadingProgress(percent: 9.9, blockHash: "h", blockOffset: 0.25)
    try await service.saveProgress(11, p)
    #expect(try await service.progress([11, 12]) == [11: p])
    try await service.saveProgress(11, ReadingProgress(percent: 60))
    #expect(try await service.progress([11]) == [11: ReadingProgress(percent: 60)])
    try await service.saveProgress(999, ReadingProgress(percent: 50))
    try await service.clearProgress(11)
    #expect(try await service.progress([11, 999]).isEmpty)
    #expect(try await service.progress([]).isEmpty)

    try await service.saveProgress(12, ReadingProgress(percent: 50))
    try await service.saveProgress(21, ReadingProgress(percent: 50))
    try await db.writer.write { try $0.execute(sql: "DELETE FROM articles WHERE id = 12; DELETE FROM feeds WHERE id = 2") }
    #expect(try await service.progress([12, 21]).isEmpty)
  }

  @Test("「读到 40%」只在 10%–85% 之间显示")
  func shownPercent() {
    func shown(_ p: Double) -> Int? { ReadingProgress(percent: p).shownPercent }
    #expect(shown(9.9) == nil && shown(10) == 10 && shown(39.6) == 40 && shown(85) == 85 && shown(85.1) == nil)
  }
}
