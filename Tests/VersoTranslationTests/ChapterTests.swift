// 书里的一章走同一套翻译：切段、流式、缓存、续翻、清除；文章的缓存不受影响。

import Foundation
import GRDB
import Testing
import VersoDOM
import VersoModels
import VersoStorage
@testable import VersoTranslation

private struct FakeChapters: ChapterProviding {
  func chapter(_ id: Int64) async throws(VersoError) -> ChapterContent {
    ChapterContent(
      chapter: BookChapter(id: id, bookId: 1, index: 0, title: "Low Tide", charCount: 1, wordCount: 1), bookTitle: "Tide Tables", html: sampleArticle,
      showsTitle: true)
  }
}

@Suite("翻译：书里的一章")
struct ChapterTests {
  let c: TestEnv
  let t: TranslationCoordinator

  init() throws {
    let c = try TestEnv()
    self.c = c
    let svc = c.settings
    t = TranslationCoordinator(
      db: c.db, worker: Shared.worker, client: c.ds.client(), secrets: c.secrets, settings: { () throws(VersoError) in try svc.settings() },
      events: c.bus, clock: FixedClock(ms: 0), options: TranslatorOptions(sleep: { _ in }, concurrency: 1, batchMaxItems: 2, requestTimeout: 0.5),
      chapters: FakeChapters())
    // 章的 id 故意和文章的一样
    try c.db.writer.write {
      try $0.execute(
        sql: """
          INSERT INTO books (id, uid, format, title, file_name, file_hash, parser_version, added_at) VALUES (1, 'u', 'epub', 'Tide Tables', 'a', 'h', 1, 0);
          INSERT INTO book_chapters (id, book_id, idx, title, source, char_count, word_count) VALUES (1, 1, 0, 'Low Tide', '{}', 1, 1);
          """)
    }
  }

  @Test("译文按章存，id 相同的文章不受影响；缓存键和文章的算法相同；不翻标题；用量不算在文章头上")
  func translate() async throws {
    let chapter = ContentID.chapter(1)
    #expect(try await t.estimate(chapter).remainingBlocks == 5)
    try await t.start(chapter, mode: .continue, priorityBlockIds: ["b2"])
    await t.idle()
    let v = try await t.view(chapter)
    #expect(v.content == chapter && v.status == .done && v.counts == TranslationCounts(total: 5, done: 5, failed: 0) && v.titleZh == nil)
    #expect(c.ds.calls == [["b2"], ["b0", "b1"], ["b3", "b5"]] || c.ds.calls.first?.first == "b2")
    #expect(!c.ds.calls.flatMap(\.self).contains("t"))
    let article = try await t.view(1)
    #expect(article.status == .none && article.titleZh == nil)
    #expect(try c.row("SELECT COUNT(*) AS n FROM translations")?["n"] == 0)
    #expect(try c.row("SELECT translation_state AS s FROM articles WHERE id = 1")?["s"] == "none")
    #expect(try c.row("SELECT COUNT(*) AS n FROM usage_log WHERE article_id IS NOT NULL")?["n"] == 0)
    let hashes = try await Set(c.db.writer.read { try String.fetchAll($0, sql: "SELECT para_hash FROM chapter_translations") })
    let seg = try await Shared.worker.segment(sampleArticle)
    #expect(hashes == Set(seg.blocks.filter { !$0.skipped }.map(\.hash)))
    #expect(try await t.blockHashes(chapter) == t.blockHashes(1))
    for e in c.bus.events {
      if case .translationBlock(let id, _, _) = e { #expect(id == chapter) }
      if case .translationStatus(let id, _, _) = e { #expect(id == chapter) }
      if case .titleTranslated = e { Issue.record("章不该翻标题") }
    }
    // 提示词里带书名和章名
    #expect(c.ds.bodies.allSatisfy { String(decoding: $0, as: UTF8.self).contains("Tide Tables · Low Tide") })

    try await t.clear(chapter)
    #expect(try await t.view(chapter).status == .none)
  }

  @Test("注释单独翻：存进这一章的缓存、不发事件、不打断正在翻的；翻过的和中文的不发请求")
  func note() async throws {
    let chapter = ContentID.chapter(1), html = "<ol><li><p>A phrase used by local fishermen.</p></li></ol>"
    let zh = try await t.translateNote(html, of: chapter)
    #expect(zh.count == 1 && c.ds.calls.count == 1)
    #expect(c.bus.events.isEmpty)
    #expect(try await t.translateNote(html, of: chapter) == zh)
    #expect(try await t.translateNote("<p>当地渔民的说法，指潮水退得最低的几天。</p>", of: chapter).isEmpty)
    #expect(c.ds.calls.count == 1)
    #expect(try c.row("SELECT COUNT(*) AS n FROM chapter_translations")?["n"] == 1)
    #expect(try c.row("SELECT COUNT(*) AS n FROM usage_log WHERE article_id IS NULL")?["n"] == 1)
  }

  @Test("很长的注释分批翻；中途断了，译好的留着，再点只翻剩下的")
  func longNote() async throws {
    let chapter = ContentID.chapter(1), html = (1...5).map { "<p>Paragraph number \($0) of a long note.</p>" }.joined()
    c.ds.queue = [.ok, .hang]
    await #expect(throws: VersoError.self) { try await t.translateNote(html, of: chapter) }
    #expect(c.ds.calls.map(\.count) == [2, 2])
    #expect(try c.row("SELECT COUNT(*) AS n FROM chapter_translations")?["n"] == 2)
    #expect(try await t.translateNote(html, of: chapter).count == 5)
    #expect(c.ds.calls.map(\.count) == [2, 2, 2, 1])
  }

  @Test("翻到一半书被删掉：停下来，不再发请求")
  func deletedMidway() async throws {
    c.ds.delayMs = 50
    try await t.start(.chapter(1), mode: .continue, priorityBlockIds: [])
    try await c.db.writer.write { try $0.execute(sql: "DELETE FROM books") }
    await t.idle()
    #expect(c.ds.calls.count == 1)
    #expect(try c.row("SELECT COUNT(*) AS n FROM chapter_translations")?["n"] == 0)
  }

  @Test("手机端没有接书：明确报错，文章照常")
  func withoutBooks() async throws {
    await #expect(throws: VersoError.self) { try await c.t.view(.chapter(1)) }
    #expect(try await c.t.view(1).counts.total == 5)
  }
}
