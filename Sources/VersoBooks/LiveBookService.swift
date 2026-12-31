// BookService 的实现。原文件副本和封面放在 books/<uid>/；正文按需从副本解析，只在内存里留最近几章，不落盘。

public import Foundation
public import VersoModels
public import VersoStorage

public actor LiveBookService: BookService {
  /// 把原文件副本移走。默认移到废纸篓（iOS 没有废纸篓，直接删）；测试换成别的
  public typealias Trash = @Sendable (URL) throws -> Void

  let repo: BookRepository
  let booksDir: URL
  /// 书文件的备份放哪；nil = 不备份（开发副本、手机）
  let backupDir: URL?
  let clock: any VersoClock
  private let trash: Trash

  private enum Reader { case epub(EPUBBook), txt(TextBook) }
  /// 最近打开的两本
  private var readers: [(id: Int64, reader: Reader)] = []
  /// 最近几章：打开一章时翻译、段落 hash、估算各要取一次
  private var chapters: [ChapterContent] = []
  private static let keptChapters = 6

  /// booksDir：数据目录下的 books/，第一次导入时才建
  public init(
    _ db: LibraryDatabase, booksDir: URL, backupDir: URL? = nil, clock: any VersoClock = SystemClock(),
    trash: @escaping Trash = LiveBookService.moveToTrash
  ) {
    self.repo = BookRepository(db, booksDir: booksDir)
    self.booksDir = booksDir
    self.backupDir = backupDir
    self.clock = clock
    self.trash = trash
  }

  public static let moveToTrash: Trash = { url in
    #if os(macOS)
      try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    #else
      try FileManager.default.removeItem(at: url)
    #endif
  }

  // MARK: - 书架

  public func books() throws(VersoError) -> [Book] { try repo.books() }
  public nonisolated func observeBooks() -> AsyncStream<[Book]> { repo.observeBooks() }
  public func book(_ id: Int64) throws(VersoError) -> Book { try repo.book(id) }
  public func setState(_ id: Int64, _ state: BookState) throws(VersoError) { try repo.setState(id, state) }
  public func restart(_ id: Int64) throws(VersoError) { try repo.restart(id, now: clock.now()) }

  public func delete(_ id: Int64) throws(VersoError) {
    let file = try repo.file(id)
    let dir = booksDir.appending(path: file.uid)
    let original = dir.appending(path: file.fileName)
    // 先移走文件：移不走就什么都不删
    if FileManager.default.fileExists(atPath: original.path) {
      do { try trash(original) } catch { throw VersoError(.internal, "没能把书移到废纸篓，这本书还在。", detail: "\(error)") }
    }
    try repo.delete(id)
    // 剩下的只有封面，可以重建
    try? FileManager.default.removeItem(at: dir)
    readers.removeAll { $0.id == id }
    chapters.removeAll { $0.chapter.bookId == id }
  }

  // MARK: - 导入

  public nonisolated func previewImport(_ urls: [URL]) -> AsyncStream<BookImportItem> {
    let repo = self.repo
    return AsyncStream { continuation in
      let task = Task.detached(priority: .userInitiated) {
        var seen: [(hash: String, title: String, author: String, name: String)] = []
        for url in urls {
          if Task.isCancelled { break }
          var item = BookImportItem(fileURL: url)
          do throws(VersoError) {
            let p = try BookParser.parse(url)
            let title = p.preview.title, author = p.preview.author
            item.preview = p.preview
            item.parsed = p
            if let old = try repo.duplicate(hash: p.fileHash, title: title, author: author) {
              item.duplicate = .onShelf(old)
            } else if let twin = seen.first(where: {
              $0.hash == p.fileHash || (!author.isEmpty && $0.title.lowercased() == title.lowercased() && $0.author.lowercased() == author.lowercased())
            }) {
              item.duplicate = .inBatch(fileName: twin.name)
            }
            seen.append((p.fileHash, title, author, url.lastPathComponent))
          } catch {
            item.preview = nil
            item.parsed = nil
            item.error = error
          }
          continuation.yield(item)
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  public func importBook(_ item: BookImportItem, keepBoth: Bool) throws(VersoError) -> BookImportResult {
    if let e = item.error { throw e }
    guard let p = item.parsed as? ParsedBook else { throw .internal("没有解析结果：\(item.fileURL.lastPathComponent)") }
    // 不用复制文件就能知道要跳过
    if !keepBoth, let old = try repo.duplicate(hash: p.fileHash, title: p.preview.title, author: p.preview.author) {
      return .skipped(existing: old)
    }
    let uid = UUID().uuidString.lowercased()
    let dir = booksDir.appending(path: uid)
    let source = item.fileURL.resolvingSymlinksInPath()
    let name = item.fileURL.lastPathComponent
    let copy = dir.appending(path: name)
    var done = false
    defer { if !done { try? FileManager.default.removeItem(at: dir) } }
    do {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try FileManager.default.copyItem(at: source, to: copy)
      if let cover = p.cover { try cover.write(to: dir.appending(path: Self.coverName)) }
    } catch {
      if !FileManager.default.fileExists(atPath: source.path) { throw VersoError(.validation, "文件已经不在原来的位置了。", detail: "\(error)") }
      throw VersoError(.internal, "没能把书复制到书架，可能是磁盘空间不够。", detail: "\(error)")
    }
    // 预览之后文件又变了的话，章的位置对不上
    guard BookParser.hash(try BookParser.read(copy)) == p.fileHash else {
      throw VersoError(.validation, "这个文件在导入前又变了，请重新添加。")
    }
    let (book, inserted) = try repo.insert(
      NewBook(
        uid: uid, format: p.preview.format, title: p.preview.title, author: p.preview.author, language: p.language, fileName: name,
        fileHash: p.fileHash, textEncoding: p.encoding, coverFile: p.cover == nil ? nil : Self.coverName, parserVersion: BookParser.version,
        chapters: p.structure.chapters, toc: p.structure.toc),
      keepBoth: keepBoth, now: clock.now())
    done = inserted
    return inserted ? .added(book) : .skipped(existing: book)
  }

  static let coverName = "cover.jpg"

  // MARK: - 阅读

  public func outline(_ bookId: Int64) throws(VersoError) -> BookOutline { try repo.outline(bookId) }
  public nonisolated func observeOutline(_ bookId: Int64) -> AsyncStream<BookOutline> { repo.observeOutline(bookId) }
  public func openChapter(_ chapterId: Int64) throws(VersoError) { try repo.openChapter(chapterId, now: clock.now()) }

  private func reader(_ bookId: Int64) throws(VersoError) -> (file: BookFile, reader: Reader) {
    let file = try repo.file(bookId)
    if let i = readers.firstIndex(where: { $0.id == bookId }) {
      readers.append(readers.remove(at: i))
      return (file, readers[readers.count - 1].reader)
    }
    let url = booksDir.appending(path: file.uid).appending(path: file.fileName)
    guard FileManager.default.fileExists(atPath: url.path) || restoreFromBackup(file) else {
      throw VersoError(.validation, "找不到这本书的文件，可能被移走了。选择当初导入的文件，进度、译文和笔记都会接上。", detail: url.path)
    }
    let data = try BookParser.read(url)
    let r: Reader
    switch file.format {
    case .epub: r = .epub(try EPUBBook(data))
    case .txt:
      let encoding = file.textEncoding.flatMap(TextDecoding.Name.init) ?? TextDecoding.detect(data)
      r = .txt(TextBook(TextDecoding.decode(data, encoding).text))
    }
    readers.append((bookId, r))
    if readers.count > 2 { readers.removeFirst() }
    return (file, r)
  }

  private static func decode<T: Decodable>(_ json: String) throws(VersoError) -> T {
    do { return try JSONDecoder().decode(T.self, from: Data(json.utf8)) } catch { throw .internal("章的位置读不出来：\(json)") }
  }

  public func chapter(_ id: Int64) throws(VersoError) -> ChapterContent {
    if let i = chapters.firstIndex(where: { $0.chapter.id == id }) {
      chapters.append(chapters.remove(at: i))
      return chapters[chapters.count - 1]
    }
    let (chapter, source) = try repo.chapter(id)
    let (file, reader) = try reader(chapter.bookId)
    let html: String
    switch reader {
    case .epub(let book): html = try book.html(try Self.decode(source), bookId: chapter.bookId)
    case .txt(let book): html = book.html(try Self.decode(source))
    }
    let c = ChapterContent(chapter: chapter, bookTitle: file.title, html: html, showsTitle: Self.showsTitle(html, chapter.title))
    chapters.append(c)
    if chapters.count > Self.keptChapters { chapters.removeFirst() }
    return c
  }

  /// 正文开头几百字里有没有章名（只比字母和数字，标点、空格常有出入）
  static func showsTitle(_ html: String, _ title: String) -> Bool {
    func key(_ s: String) -> String { String(s.unicodeScalars.filter(CharacterSet.alphanumerics.contains)).lowercased() }
    let m = BookMarkup(Data(html.utf8.prefix(20_000)))
    let want = key(title)
    // 开头就是图：多半是写着章名的题图，再画一个章名会单独占掉一页
    if let i = m.tokens.firstIndex(where: { $0.name == "img" || $0.kind == .text && TextCount($0.text).chars > 0 }), m.tokens[i].name == "img", m.inlineImage(i) == 0, !isPicture(m, i, want, key) { return true }
    // 「一」「12」这样的章名，正文里碰巧就有：要单独占一段才算
    if want.count <= 2 { return !want.isEmpty && m.blocks.prefix(4).contains { key(m.text(m.element($0), limit: 20)) == want } }
    func head(_ m: BookMarkup) -> String { key(m.text(0..<m.tokens.count, limit: title.count * 2 + 60)) }
    if head(m).contains(want) { return true }
    // 正文里的章名带着注释号，目录里没有
    let plain = String(decoding: html.utf8.prefix(20_000), as: UTF8.self).replacing(/<a [^>]*\?note[^>]*>.*?<\/a>|<sup[^>]*>.*?<\/sup>/.dotMatchesNewlines(), with: "")
    return head(BookMarkup(Data(plain.utf8))).contains(want)
  }

  /// 开头的图认得出是插图，不是写着章名的题图：带图注，或 alt 是一句别的描述
  private static func isPicture(_ m: BookMarkup, _ at: Int, _ title: String, _ key: (String) -> String) -> Bool {
    if let f = m.tokens[..<at].lastIndex(where: { $0.kind == .open && $0.name == "figure" }) {
      let r = m.element(f)
      if r.contains(at), m.tokens[r].contains(where: { $0.name == "figcaption" }) { return true }
    }
    let alt = m.tokens[at].attrs["alt"] ?? "", k = key(alt)
    // 「image001」「cover.jpg」这样的不算描述
    let words = alt.split(whereSeparator: \.isWhitespace).count
    guard k.count > 4, words >= 3 || k.unicodeScalars.contains(where: { $0.value > 0x2E80 }) else { return false }
    return !k.contains(title) && !title.contains(k)
  }

  public func resolve(_ link: BookLink, in bookId: Int64) throws(VersoError) -> BookLinkTarget? {
    guard case .epub(let book) = try reader(bookId).reader else { return nil }
    let all = try repo.sources(bookId)
    var sources: [EPUBSource] = []
    for s in all { sources.append(try Self.decode(s.source)) }
    return try book.resolve(link, in: sources).map { BookLinkTarget(chapterId: all[$0.chapter].chapter.id, anchor: $0.anchor) }
  }

  public func footnote(_ link: BookLink, in bookId: Int64) throws(VersoError) -> String? {
    guard case .epub(let book) = try reader(bookId).reader else { return nil }
    return try book.footnote(link, bookId: bookId)
  }

  public func image(bookId: Int64, path: String) throws(VersoError) -> BookImage {
    guard case .epub(let book) = try reader(bookId).reader, let real = book.package.imagePath(path), let type = book.package.imageTypes[real],
      let data = try book.package.zip.read(real, limit: ZipArchive.Limit.image)
    else { throw VersoError(.validation, "书里没有这张图片。", detail: path) }
    return BookImage(data: data, mimeType: type)
  }
}
