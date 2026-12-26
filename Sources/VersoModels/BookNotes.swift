// 书里的摘录：来源怎么写，按章分组，整本书导出成一个 Markdown 文件。纯函数，不碰文件系统和界面。

public import Foundation

extension Excerpt {
  /// 来源的两段字：文章是标题、订阅源；书是书名、「作者 · 章名」。文章没有标题时第一段是空串，由调用方写「未命名文章」
  public var sourceNames: (title: String, detail: String) {
    guard let book else { return (sourceTitle, feedTitle) }
    return (book.displayTitle, [book.author, book.chapterTitle].filter { !$0.isEmpty }.joined(separator: " · "))
  }

  /// 能重新建一条一样的摘录的来源；原文章或书已删除时为 nil
  public var source: ContentID? {
    if let book { return book.chapterId.map(ContentID.chapter) }
    return articleId.map(ContentID.article)
  }
}

extension ExcerptBook {
  public var displayTitle: String { title.isEmpty ? "未命名的书" : title }
  public var displayChapter: String { chapterTitle.isEmpty ? "未命名的章" : chapterTitle }
}

/// 一本书的笔记里的一章
public struct BookNotesChapter: Identifiable, Hashable, Sendable {
  public var id: Int { index }
  /// BookChapter.index；书删掉后仍在快照里，所以按它分组
  public var index: Int
  public var title: String
  public var excerpts: [Excerpt]
  public init(index: Int, title: String, excerpts: [Excerpt]) {
    self.index = index
    self.title = title
    self.excerpts = excerpts
  }

  /// excerpts 已按章、章内先后排好（NoteService.excerpts(forBook:) 的顺序）
  public static func group(_ excerpts: [Excerpt]) -> [BookNotesChapter] {
    var out: [BookNotesChapter] = []
    for e in excerpts {
      guard let b = e.book else { continue }
      if out.last?.index == b.chapterIndex {
        out[out.count - 1].excerpts.append(e)
      } else {
        out.append(BookNotesChapter(index: b.chapterIndex, title: b.displayChapter, excerpts: [e]))
      }
    }
    return out
  }
}

extension CardMarkdown {
  /// 一本书的笔记：YAML frontmatter（书名、作者、摘录数）+ 每章一个二级标题，下面是原文、译文、想法、日期。写法同卡片导出里的「摘录」一节
  public static func renderBook(_ excerpts: [Excerpt], timeZone: TimeZone = .current) -> String {
    guard let book = excerpts.first?.book else { return "" }
    var lines = ["---", "title: \(yaml(book.displayTitle))"]
    if !book.author.isEmpty { lines.append("author: \(yaml(book.author))") }
    if let last = excerpts.map(\.updatedAt).max() { lines.append("updated: \(isoTime(last, timeZone))") }
    lines += ["excerpts: \(excerpts.count)", "source: Verso", "---", ""]
    for c in BookNotesChapter.group(excerpts) {
      lines += ["## \(escapeLinkText(oneLine(c.title)))", ""]
      for e in c.excerpts { lines += excerptLines(e, timeZone, source: day(e.createdAt, timeZone)) }
    }
    while lines.last == "" { lines.removeLast() }
    return lines.joined(separator: "\n") + "\n"
  }

  /// 建议文件名（含 .md）
  public static func bookFileName(_ book: ExcerptBook) -> String { baseName(book.displayTitle) + ".md" }
}
