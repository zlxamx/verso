import Foundation
import GRDB
import Testing
import VersoDOM
import VersoModels
import VersoTranslation
@testable import VersoBooks
@testable import VersoStorage

private let bookKit = EPUBKit(
  files: [
    ("a.xhtml", "<h1>第一章 潮汐表</h1><p>\(text("甲", 93))</p><p>见<a href=\"n.xhtml#n1\">[1]</a></p>"),
    ("b.xhtml", "<h1>第二章 渡口</h1><p>\(text("乙", 294))</p><img src=\"p.png\"/>"),
    ("n.xhtml", "<h1>注释</h1><p id=\"n1\">注释内容</p>"),
  ],
  nav: EPUBKit.li("a.xhtml", "第一章 潮汐表") + EPUBKit.li("b.xhtml", "第二章 渡口"), nonlinear: ["n.xhtml"],
  extra: [("OEBPS/p.png", tinyPNG)])

@Suite("书架和导入")
struct BookServiceTests {
  @Test("预览不写任何东西；确认后入库，复制原文件")
  func importTwoSteps() async throws {
    let lib = try Library()
    let items = await lib.preview(
      try lib.file("潮汐表.epub", bookKit.data()), try lib.file("旧.txt", Data("第一章 甲\n一\n第二章 乙\n二".utf8)),
      try lib.file("x.pdf", Data("%PDF".utf8)), try lib.file("空.txt", Data()), lib.dir.appending(path: "没有.epub"))
    #expect(items.map { $0.error?.message } == [nil, nil, "只支持 EPUB 和 TXT。", "文件是空的。", "文件已经不在原来的位置了。"])
    #expect(items[0].preview?.title == "潮汐表" && items[0].preview?.chapterCount == 2 && items[1].preview?.split == .headings)
    #expect(try lib.count("books") == 0 && !FileManager.default.fileExists(atPath: lib.booksDir.path))

    guard case .added(let book) = try await lib.books.importBook(items[0], keepBoth: false) else { return #expect(Bool(false)) }
    #expect(book.state == .unread && book.position == nil && book.percent == 0 && book.author == "林舟" && book.chapterCount == 2)
    #expect(try Data(contentsOf: lib.booksDir.appending(path: book.uid).appending(path: "潮汐表.epub")) == bookKit.data())
    #expect(try lib.count("feeds") == 0 && lib.count("articles") == 0)
    await #expect(throws: VersoError.self) { try await lib.books.importBook(items[2], keepBoth: false) }
  }

  @Test("重复：同一文件、同书名作者、同一批里的；跳过或保留两份")
  func duplicates() async throws {
    let lib = try Library()
    let first = try await lib.add("a.epub", bookKit.data())
    var other = bookKit
    other.files[0].body += "<p>新版</p>"
    let items = await lib.preview(try lib.file("b.epub", bookKit.data()), try lib.file("c.epub", other.data()))
    for i in items { #expect(i.duplicate == .onShelf(first)) }
    #expect(try await lib.books.importBook(items[0], keepBoth: false) == .skipped(existing: first))
    #expect(try FileManager.default.contentsOfDirectory(atPath: lib.booksDir.path).count == 1)
    guard case .added(let second) = try await lib.books.importBook(items[0], keepBoth: true) else { return #expect(Bool(false)) }
    #expect(second.id != first.id && second.uid != first.uid)

    var fresh = bookKit
    fresh.title = "另一本"
    let batch = await lib.preview(try lib.file("d.epub", fresh.data()), try lib.file("e.epub", fresh.data()))
    #expect(batch[0].duplicate == nil && batch[1].duplicate == .inBatch(fileName: "d.epub"))
  }

  @Test("预览之后文件变了：不入库，也不留下半截的副本")
  func changedAfterPreview() async throws {
    let lib = try Library()
    let url = try lib.file("a.epub", bookKit.data())
    let item = await lib.preview(url)[0]
    try Data("x".utf8).write(to: url)
    await #expect(throws: VersoError.self) { try await lib.books.importBook(item, keepBoth: false) }
    try FileManager.default.removeItem(at: url)
    await #expect(throws: VersoError.self) { try await lib.books.importBook(item, keepBoth: false) }
    #expect(try lib.count("books") == 0)
    #expect(try FileManager.default.contentsOfDirectory(atPath: lib.booksDir.path).isEmpty)
  }

  @Test("打开、位置、全书百分比、剩余时间、手动改状态、从头读")
  func progress() async throws {
    let lib = try Library()
    let book = try await lib.add("a.epub", bookKit.data())
    let o = try await lib.books.outline(book.id)
    #expect(o.chapters.map(\.charCount) == [103, 299, 6] && o.chapters.map(\.linear) == [true, true, false])
    #expect(o.next(after: o.chapters[0].id)?.id == o.chapters[1].id && o.next(after: o.chapters[1].id) == nil)
    #expect(o.previous(before: o.chapters[0].id) == nil && o.next(after: o.chapters[2].id) == nil)

    let two = ContentID.chapter(o.chapters[1].id)
    try await lib.books.openChapter(o.chapters[1].id)
    try await lib.positions.saveProgress(two, ReadingProgress(percent: 50, blockHash: "h", blockOffset: 0.5))
    var b = try await lib.books.book(book.id)
    #expect(b.state == .reading && b.lastReadAt != nil && b.position?.chapterIndex == 1 && b.position?.minutesLeft == 1)
    #expect(abs(b.percent - (103 + 149.5) / 402 * 100) < 0.01)
    #expect(b.percent == o.percent(chapterId: o.chapters[1].id, chapterPercent: 50))
    #expect(try await lib.positions.progress([two, .chapter(o.chapters[0].id), .article(1)]) == [two: ReadingProgress(percent: 50, blockHash: "h", blockOffset: 0.5)])

    // 再打开同一章不动位置；换一章从头
    try await lib.books.openChapter(o.chapters[1].id)
    #expect(try await lib.books.book(book.id).position?.progress.percent == 50)
    try await lib.books.setState(book.id, .unread)
    b = try await lib.books.book(book.id)
    #expect(b.state == .unread && b.position?.progress.percent == 50)
    try await lib.books.setState(book.id, .finished)
    try await lib.books.openChapter(o.chapters[0].id)
    b = try await lib.books.book(book.id)
    #expect(b.state == .finished && b.position?.chapterIndex == 0 && b.percent == 0)
    try await lib.books.restart(book.id)
    b = try await lib.books.book(book.id)
    #expect(b.state == .reading && b.position == nil)
    // 去看一眼书末注释：正文读到哪不变
    try await lib.positions.saveProgress(two, ReadingProgress(percent: 30))
    try await lib.books.openChapter(o.chapters[2].id)
    try await lib.positions.saveProgress(.chapter(o.chapters[2].id), ReadingProgress(percent: 90))
    #expect(try await lib.books.book(book.id).position?.chapterIndex == 1)
    #expect(try await lib.books.book(book.id).position?.progress.percent == 30)
    // 章不在了：不报错也不写
    try await lib.positions.saveProgress(.chapter(9_999), ReadingProgress(percent: 1))
    await #expect(throws: VersoError.self) { try await lib.books.openChapter(9_999) }
  }

  @Test("取一章：正文、书内图片、注释、链接；不是图片的取不到")
  func reading() async throws {
    let lib = try Library()
    let book = try await lib.add("a.epub", bookKit.data())
    let o = try await lib.books.outline(book.id)
    let c = try await lib.books.chapter(o.chapters[1].id)
    #expect(c.showsTitle && c.bookTitle == "潮汐表" && c.html.contains(BookImageURL.make(bookId: book.id, path: "OEBPS/p.png")))
    let image = try await lib.books.image(bookId: book.id, path: "OEBPS/p.png")
    #expect(image.data == tinyPNG && image.mimeType == "image/png")
    for bad in ["OEBPS/content.opf", "OEBPS/a.xhtml", "../rss.db", "nope.png"] {
      await #expect(throws: VersoError.self) { try await lib.books.image(bookId: book.id, path: bad) }
    }
    let link = BookLink(file: 2, fragment: "n1", isNote: true)
    #expect(try await lib.books.chapter(o.chapters[0].id).html.contains(link.url))
    #expect(try await lib.books.footnote(link, in: book.id)?.contains("注释内容") == true)
    #expect(try await lib.books.resolve(link, in: book.id) == BookLinkTarget(chapterId: o.chapters[2].id, anchor: "2:n1"))
    // 重新打开（新的服务）取到的一个字都不差
    let again = LiveBookService(lib.db, booksDir: lib.booksDir)
    #expect(try await again.chapter(o.chapters[1].id) == c)
  }

  @Test("章名只有一两个字：正文里碰巧有这个字，不算已经写了标题")
  func shortTitles() async throws {
    let lib = try Library()
    var kit = EPUBKit()
    kit.files = [("a.xhtml", "<p>一天早上，潮水退了。</p>"), ("b.xhtml", "<div><h2>二</h2><p>又一天。</p></div>"),
      ("c.xhtml", "<h1>论郗鉴<a href=\"#n\"><sup>[1]</sup></a>——兼论京口</h1><p id=\"n\">正文。</p>")]
    kit.nav = EPUBKit.li("a.xhtml", "一") + EPUBKit.li("b.xhtml", "二") + EPUBKit.li("c.xhtml", "论郗鉴——兼论京口")
    let o = try await lib.books.outline(try await lib.add("a.epub", kit.data()).id)
    #expect(try await !lib.books.chapter(o.chapters[0].id).showsTitle)
    #expect(try await lib.books.chapter(o.chapters[1].id).showsTitle)
    #expect(try await lib.books.chapter(o.chapters[2].id).showsTitle, "章名里带注释号，也认得出")
  }

  @Test("开头是图：当作写着章名的题图；有图注、alt 是别的描述的是插图，照样写章名")
  func leadingImages() {
    func shows(_ img: String) -> Bool { !LiveBookService.showsTitle(img + "<p>正文。</p>", "第三章 灯塔") }
    #expect(!shows("<p><img src=\"a.png\"></p>") && !shows("<img src=\"a.png\" alt=\"image001.jpg\">") && !shows("<img src=\"a.png\" alt=\"第三章 灯塔\">"))
    #expect(shows("<img src=\"a.png\" alt=\"海边的一座旧房子\">") && shows("<img src=\"a.png\" alt=\"An old house by the sea\">"))
    #expect(shows("<figure><img src=\"a.png\"><figcaption>旧房子</figcaption></figure>"))
  }

  @Test("没关上的 embed 不吞掉后面的正文")
  func unclosedEmbed() {
    let m = BookMarkup(Data("<body><p>前</p><embed src=\"a.swf\"><p>后</p></body>".utf8))
    #expect(m.text(0..<m.tokens.count) == "前 后")
  }

  @Test("删除：副本进废纸篓，译文和位置删掉，摘录和卡片保留快照；移不走就什么都不删")
  func delete() async throws {
    let lib = try Library()
    let book = try await lib.add("a.epub", bookKit.data())
    let o = try await lib.books.outline(book.id)
    let chapter = o.chapters[1]
    try await lib.books.openChapter(chapter.id)
    let late = try await lib.notes.createExcerpt(NewExcerpt(source: .chapter(chapter.id), anchor: ExcerptAnchor(quoteText: "乙乙", startOffset: 3), blockIndex: 7))
    let early = try await lib.notes.createExcerpt(NewExcerpt(source: .chapter(chapter.id), anchor: ExcerptAnchor(quoteText: "渡口"), blockIndex: 0))
    let firstChapter = try await lib.notes.createExcerpt(NewExcerpt(source: .chapter(o.chapters[0].id), anchor: ExcerptAnchor(quoteText: "甲")))
    let card = try await lib.notes.createCard(title: "卡", body: "", excerptId: late.id)
    #expect(late.articleId == nil && late.sourceTitle == "第二章 渡口" && late.feedTitle == "潮汐表" && late.book?.chapterIndex == 1)
    #expect(try await lib.notes.excerpts(forChapter: chapter.id).map(\.id) == [early.id, late.id])
    #expect(try await lib.notes.excerpts(forBook: book.uid).map(\.id) == [firstChapter.id, early.id, late.id])
    #expect(try await lib.books.outline(book.id).noteCounts == [chapter.id: 2, o.chapters[0].id: 1])
    #expect(try await lib.notes.search(.excerpts, "潮汐表 渡口").count == 2)

    try await lib.books.delete(book.id)
    #expect(FileManager.default.fileExists(atPath: lib.trashDir.appending(path: "a.epub").path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: lib.booksDir.path).isEmpty)
    for t in ["books", "book_chapters", "book_toc", "book_progress", "chapter_translations"] { #expect(try lib.count(t) == 0, "\(t)") }
    let kept = try await lib.notes.excerpts(forBook: book.uid)
    #expect(kept.map(\.id) == [firstChapter.id, early.id, late.id])
    #expect(kept[2].book == ExcerptBook(uid: book.uid, bookId: nil, chapterId: nil, title: "潮汐表", author: "林舟", chapterTitle: "第二章 渡口", chapterIndex: 1, blockIndex: 7))
    #expect(try await lib.notes.card(card.id).excerpts.first?.book?.title == "潮汐表")
    await #expect(throws: VersoError.self) { try await lib.books.chapter(chapter.id) }

    let stuck = try Library(trashFails: true)
    let b2 = try await stuck.add("a.epub", bookKit.data())
    await #expect(throws: VersoError.self) { try await stuck.books.delete(b2.id) }
    #expect(try await stuck.books.chapter(try await stuck.books.outline(b2.id).chapters[0].id).showsTitle)
  }

  @Test("原文件副本被人拿走：说清楚，不崩；仍能删掉")
  func missingFile() async throws {
    let lib = try Library()
    let book = try await lib.add("a.epub", bookKit.data())
    let id = try await lib.books.outline(book.id).chapters[0].id
    try FileManager.default.removeItem(at: lib.booksDir.appending(path: book.uid))
    do {
      _ = try await lib.books.chapter(id)
      Issue.record("应该报错")
    } catch { #expect(error.message.contains("找不到这本书的文件")) }
    try await lib.books.delete(book.id)
    #expect(try lib.count("books") == 0)
  }

  @Test("备份：每本一份，文件不见了自动拿回来；坏文件不备份；删掉的书过 7 天才清")
  func backup() async throws {
    let lib = try Library()
    let backups = lib.dir.appending(path: "backups/books"), fm = FileManager.default
    let clock = MovingClock()
    func service() -> LiveBookService {
      LiveBookService(lib.db, booksDir: lib.booksDir, backupDir: backups, clock: clock, trash: { try FileManager.default.removeItem(at: $0) })
    }
    let books = service()
    let a = try await lib.add("a.epub", bookKit.data())
    #expect(try await books.backupBooks() == 1)
    #expect(try await books.backupBooks() == 0, "只备份一次")
    let id = try await books.outline(a.id).chapters[0].id
    let before = try await books.chapter(id)

    try fm.removeItem(at: lib.booksDir.appending(path: a.uid))
    #expect(try await service().chapter(id) == before, "整个目录没了也能打开")
    #expect(await books.hasFile(a.id))

    let b = try await lib.add("b.txt", Data("第一章 甲\n正文\n第二章 乙\n正文".utf8))
    try Data("坏了".utf8).write(to: lib.booksDir.appending(path: b.uid).appending(path: "b.txt"))
    #expect(try await books.backupBooks() == 0)
    #expect(!fm.fileExists(atPath: backups.appending(path: b.uid).path))

    try await books.delete(a.id)
    let kept = backups.appending(path: a.uid).path
    try await books.backupBooks()
    clock.advance(6 * 86_400_000)
    try await books.backupBooks()
    #expect(fm.fileExists(atPath: kept))
    clock.advance(2 * 86_400_000)
    try await books.backupBooks()
    #expect(!fm.fileExists(atPath: kept))
  }

  @Test("重新选原文件：一模一样才接上，进度和笔记都在，改过文件名也行")
  func relink() async throws {
    let lib = try Library()
    let book = try await lib.add("a.epub", bookKit.data())
    let chapter = try await lib.books.outline(book.id).chapters[1].id
    try await lib.positions.saveProgress(.chapter(chapter), ReadingProgress(percent: 40))
    _ = try await lib.notes.createExcerpt(NewExcerpt(source: .chapter(chapter), anchor: ExcerptAnchor(quoteText: "渡口")))
    try FileManager.default.removeItem(at: lib.booksDir.appending(path: book.uid))
    #expect(await !lib.books.hasFile(book.id))
    var other = bookKit
    other.title = "别的书"
    let wrong = try lib.file("wrong.epub", other.data()), right = try lib.file("改了名.epub", bookKit.data())
    await #expect(throws: VersoError.self) { try await lib.books.relink(book.id, to: wrong) }
    #expect(await !lib.books.hasFile(book.id))
    try await lib.books.relink(book.id, to: right)
    _ = try await lib.books.chapter(chapter)
    let now = try await lib.books.book(book.id)
    #expect(now.position?.chapterId == chapter && now.position?.progress.percent == 40)
    #expect(try await lib.notes.excerpts(forChapter: chapter).count == 1)
  }

  @Test("观察：书架和目录有变化就推；书删掉后目录的流结束")
  func observe() async throws {
    let lib = try Library()
    var shelf = lib.books.observeBooks().makeAsyncIterator()
    #expect(await shelf.next()?.isEmpty == true)
    let book = try await lib.add("a.epub", bookKit.data())
    #expect(await shelf.next()?.map(\.id) == [book.id])
    var outline = lib.books.observeOutline(book.id).makeAsyncIterator()
    let o = try #require(await outline.next())
    _ = try await lib.notes.createExcerpt(NewExcerpt(source: .chapter(o.chapters[0].id), anchor: ExcerptAnchor(quoteText: "甲")))
    #expect(await outline.next()?.noteCounts == [o.chapters[0].id: 1])
    try await lib.books.delete(book.id)
    #expect(await outline.next() == nil)
    #expect(await shelf.next()?.isEmpty == true)
  }

  @Test("TXT（GB18030）：入库后按存下的编码取回正文")
  func textBook() async throws {
    let lib = try Library()
    let t = "第一章 出发\r\n　　他说，我们就在这里等着。\r\n第二章 渡口\r\n　　他们都来了。"
    let book = try await lib.add("旧城故事.txt", t.data(using: TextDecoding.gb18030)!)
    let o = try await lib.books.outline(book.id)
    #expect(book.title == "旧城故事" && o.toc.map(\.title) == ["第一章 出发", "第二章 渡口"])
    #expect(try await lib.books.chapter(o.chapters[1].id).html == "<h2>第二章 渡口</h2><p>他们都来了。</p>")
  }
}

private final class MovingClock: VersoClock, @unchecked Sendable {
  private let lock = NSLock()
  private var value: EpochMillis = 1_800_000_000_000
  func now() -> EpochMillis { lock.withLock { value } }
  func advance(_ ms: Int64) { lock.withLock { value += ms } }
}
