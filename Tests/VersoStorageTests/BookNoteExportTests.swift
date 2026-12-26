// 一本书的笔记导出成一个 Markdown 文件：按章分标题，原文、译文、想法，转义同卡片导出；卡片里书摘录的出处。

import Foundation
import Testing
@testable import VersoModels
@testable import VersoStorage

@Suite("一本书的笔记导出 Markdown")
struct BookNoteExportTests {
  private let tz = TimeZone(secondsFromGMT: 8 * 3600)!
  /// 2026-12-20 10:00 +08:00
  private let t0: EpochMillis = 1_797_732_000_000

  private func ex(
    _ id: Int64, _ quote: String, tr: String? = nil, note: String = "", chapter: Int, _ title: String, side: QuoteSide = .original,
    book: String = "潮汐表：\"新\"版", author: String = "林舟", bookId: Int64? = nil
  ) -> Excerpt {
    Excerpt(
      id: id, articleId: nil, sourceTitle: title, sourceUrl: nil, feedTitle: book, anchor: ExcerptAnchor(quoteText: quote, side: side),
      quoteTranslated: tr, note: note, color: .yellow, status: .inbox, createdAt: t0, updatedAt: t0 + id * 1000, cards: [],
      book: ExcerptBook(uid: "u", bookId: bookId, chapterId: nil, title: book, author: author, chapterTitle: title, chapterIndex: chapter))
  }

  @Test("整个文件")
  func whole() {
    let text = CardMarkdown.renderBook(
      [
        ex(1, "The sea has left.\n\nNot entirely.", tr: "海走了。", note: " 全书的意思 \n", chapter: 0, "[[渡口]]\n上"),
        ex(2, "整段原文", tr: "划的译文", chapter: 0, "[[渡口]]\n上", side: .translation), ex(3, "一句", chapter: 3, ""),
      ], timeZone: tz)
    #expect(text == """
      ---
      title: "潮汐表：\\"新\\"版"
      author: "林舟"
      updated: 2026-12-20T10:00:03+08:00
      excerpts: 3
      source: Verso
      ---

      ## \\[\\[渡口\\]\\] 上

      > The sea has left.
      >
      > Not entirely.
      >
      > 海走了。

      全书的意思

      — 2026-12-20

      > 划的译文
      >
      > 整段原文

      — 2026-12-20

      ## 未命名的章

      > 一句

      — 2026-12-20

      """)
    #expect(CardMarkdown.bookFileName(ex(1, "", chapter: 0, "").book!) == "潮汐表：＂新＂版.md")
    #expect(CardMarkdown.bookFileName(ex(1, "", chapter: 0, "", book: "").book!) == "未命名的书.md")
  }

  @Test("卡片导出里，书摘录的出处是书名、作者、章名")
  func cardSource() {
    #expect(CardMarkdown.sourceLine(ex(1, "q", chapter: 0, "渡口\n上", book: "潮汐表"), tz) == "潮汐表 · 林舟 · 渡口 上 · 2026-12-20")
    #expect(CardMarkdown.sourceLine(ex(1, "q", chapter: 0, "", book: "潮汐表", author: ""), tz) == "潮汐表 · 2026-12-20")
  }

  @Test("写到文件；没有笔记的书报错，不留空文件")
  func toFile() async throws {
    let notes = LiveNoteService(try LibraryDatabase.inMemory())
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).md")
    await #expect(throws: VersoError.self) { try await NoteExporter.exportBook("u", to: url, service: notes) }
    #expect(!FileManager.default.fileExists(atPath: url.path))
  }
}
