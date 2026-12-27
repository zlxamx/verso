// 电子书的数据模型。书和章不进 feeds / articles；正文不进库，按需从 books/ 里的原文件解析。

public import Foundation

public enum BookFormat: String, Codable, Sendable { case epub, txt }

/// 还没开始 / 在读 / 读完。可以手动改；第一次打开时自动从「还没开始」变成「在读」
public enum BookState: String, Codable, CaseIterable, Sendable { case unread, reading, finished }

/// 读到哪了：哪一章、章内的位置
public struct BookPosition: Hashable, Sendable {
  public var chapterId: Int64
  /// 章在书里的序号（从 0 起，见 BookChapter.index）
  public var chapterIndex: Int
  public var chapterTitle: String
  /// 章内位置，恢复方法与文章相同
  public var progress: ReadingProgress
  /// 本章还要读几分钟（至少 1）
  public var minutesLeft: Int
  public init(chapterId: Int64, chapterIndex: Int, chapterTitle: String, progress: ReadingProgress, minutesLeft: Int) {
    self.chapterId = chapterId
    self.chapterIndex = chapterIndex
    self.chapterTitle = chapterTitle
    self.progress = progress
    self.minutesLeft = minutesLeft
  }
}

/// 书架上的一本书
public struct Book: Identifiable, Hashable, Sendable {
  public var id: Int64
  /// 这一份的固定标识：books/ 下的目录名；书删掉后，摘录靠它归到一起（ExcerptBook.uid）
  public var uid: String
  public var format: BookFormat
  public var title: String
  /// 没有作者时为空串
  public var author: String
  /// BCP 47，如 "zh-CN"；书里没写时为 nil
  public var language: String?
  public var fileName: String
  public var state: BookState
  /// 正文章数（不含书末注释这类附属内容）
  public var chapterCount: Int
  /// 全书字数（不算空白）
  public var charCount: Int
  /// 没有封面时为 nil，界面用书名生成
  public var coverURL: URL?
  /// nil = 没读过，或点了「从头开始读」
  public var position: BookPosition?
  /// 全书读到百分之几（按字数），0...100。读完的书也按位置算，界面按 state 显示「读完」
  public var percent: Double
  public var addedAt: EpochMillis
  /// 「上次读到」按它排
  public var lastReadAt: EpochMillis?
  public init(
    id: Int64, uid: String, format: BookFormat, title: String, author: String, language: String? = nil, fileName: String,
    state: BookState, chapterCount: Int, charCount: Int, coverURL: URL? = nil, position: BookPosition? = nil, percent: Double = 0,
    addedAt: EpochMillis, lastReadAt: EpochMillis? = nil
  ) {
    self.id = id
    self.uid = uid
    self.format = format
    self.title = title
    self.author = author
    self.language = language
    self.fileName = fileName
    self.state = state
    self.chapterCount = chapterCount
    self.charCount = charCount
    self.coverURL = coverURL
    self.position = position
    self.percent = percent
    self.addedAt = addedAt
    self.lastReadAt = lastReadAt
  }
}

/// 一章：阅读、翻译、划线、换章的单位。全书正文按先后切成若干章，不重叠
public struct BookChapter: Identifiable, Hashable, Sendable {
  public var id: Int64
  public var bookId: Int64
  /// 从 0 起，按阅读顺序；附属内容（linear = false）排在最后
  public var index: Int
  public var title: String
  /// 字数，不算空白；全书进度按它算
  public var charCount: Int
  /// 与文章相同的词数口径（中文两个字算一词），估算时间用
  public var wordCount: Int
  /// false = 书末注释这类附属内容：只能从链接跳过去，不参与「下一章」、章数和全书进度
  public var linear: Bool
  public init(id: Int64, bookId: Int64, index: Int, title: String, charCount: Int, wordCount: Int, linear: Bool = true) {
    self.id = id
    self.bookId = bookId
    self.index = index
    self.title = title
    self.charCount = charCount
    self.wordCount = wordCount
    self.linear = linear
  }
}

/// 目录里的一行。目录可以有好几级，一章里可以有好几行（小节）
public struct BookTocEntry: Identifiable, Hashable, Sendable {
  /// 在目录里的序号，从 0 起
  public var id: Int
  /// 0 = 最外层
  public var level: Int
  public var title: String
  public var chapterId: Int64
  /// 章内的位置，交给阅读页滚过去；nil = 章的开头
  public var anchor: String?
  /// 「第一部」这种分组标题：自己不是一章，点它去它下面的第一章
  public var isPart: Bool
  public init(id: Int, level: Int, title: String, chapterId: Int64, anchor: String? = nil, isPart: Bool = false) {
    self.id = id
    self.level = level
    self.title = title
    self.chapterId = chapterId
    self.anchor = anchor
    self.isPart = isPart
  }
}

/// 一本书的目录和各章，附每章笔记数。换章、画目录、算进度都用它
public struct BookOutline: Hashable, Sendable {
  public var book: Book
  /// 按 index 排
  public var chapters: [BookChapter]
  public var toc: [BookTocEntry]
  /// chapterId → 摘录数；没有的不在里面
  public var noteCounts: [Int64: Int]
  public init(book: Book, chapters: [BookChapter], toc: [BookTocEntry], noteCounts: [Int64: Int] = [:]) {
    self.book = book
    self.chapters = chapters
    self.toc = toc
    self.noteCounts = noteCounts
  }

  public func chapter(_ id: Int64) -> BookChapter? { chapters.first { $0.id == id } }

  /// 下一章；最后一章和附属内容没有
  public func next(after id: Int64) -> BookChapter? { neighbor(of: id, 1) }
  public func previous(before id: Int64) -> BookChapter? { neighbor(of: id, -1) }
  private func neighbor(of id: Int64, _ step: Int) -> BookChapter? {
    let main = chapters.filter(\.linear)
    guard let i = main.firstIndex(where: { $0.id == id }), main.indices.contains(i + step) else { return nil }
    return main[i + step]
  }

  /// 停在这一章的这个位置时，全书读到百分之几
  public func percent(chapterId: Int64, chapterPercent: Double) -> Double {
    let main = chapters.filter(\.linear)
    guard let i = main.firstIndex(where: { $0.id == chapterId }) else { return 0 }
    return BookProgressMath.percent(
      before: main[..<i].reduce(0) { $0 + $1.charCount }, chapter: main[i].charCount, chapterPercent: chapterPercent,
      total: main.reduce(0) { $0 + $1.charCount })
  }

  /// 这一章还要读几分钟
  public func minutesLeft(chapterId: Int64, chapterPercent: Double) -> Int {
    BookProgressMath.minutesLeft(words: chapter(chapterId)?.wordCount ?? 0, chapterPercent: chapterPercent)
  }
}

public enum BookProgressMath {
  /// 每分钟词数，与文章的「预计阅读」相同
  static let wordsPerMinute = 230.0

  public static func percent(before: Int, chapter: Int, chapterPercent: Double, total: Int) -> Double {
    guard total > 0 else { return 0 }
    let read = Double(before) + Double(chapter) * min(100, max(0, chapterPercent)) / 100
    return min(100, read / Double(total) * 100)
  }

  public static func minutesLeft(words: Int, chapterPercent: Double) -> Int {
    max(1, Int((Double(words) * (1 - min(100, max(0, chapterPercent)) / 100) / wordsPerMinute).rounded()))
  }
}

/// 一章可以显示的正文。图片是 verso-reader:// 地址，书内链接是 BookLink 地址，脚本、样式、远程资源都已去掉。
/// 仍要和订阅正文一样经过切段和阅读页的净化
public struct ChapterContent: Hashable, Sendable {
  public var chapter: BookChapter
  public var bookTitle: String
  public var html: String
  /// 正文开头已经有章名：界面不用再画一遍标题
  public var showsTitle: Bool
  public init(chapter: BookChapter, bookTitle: String, html: String, showsTitle: Bool) {
    self.chapter = chapter
    self.bookTitle = bookTitle
    self.html = html
    self.showsTitle = showsTitle
  }
}

// MARK: - 书内链接和图片的地址

/// 正文里指向本书别处的链接。写成 https 地址，切段和译文还原才会原样保留；.invalid 域名永远不会真的联网
public struct BookLink: Hashable, Sendable {
  static let base = "https://verso-book.invalid/"
  /// 指向书里的第几个文件（spine 序号）
  public var file: Int
  /// 那个文件里的元素 id；nil = 文件开头
  public var fragment: String?
  /// 看起来是注释号：点了就地弹出
  public var isNote: Bool
  public init(file: Int, fragment: String?, isNote: Bool = false) {
    self.file = file
    self.fragment = fragment
    self.isNote = isNote
  }

  public var url: String {
    Self.base + "\(file)" + (isNote ? "?note" : "")
      + (fragment.map { "#" + ($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") } ?? "")
  }

  /// 不是书内链接时为 nil
  public init?(url: String) {
    guard url.hasPrefix(Self.base) else { return nil }
    let rest = url.dropFirst(Self.base.count)
    let parts = rest.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
    let head = parts[0].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
    guard let file = Int(head[0]), file >= 0 else { return nil }
    self.file = file
    isNote = head.count > 1 && head[1] == "note"
    fragment = parts.count > 1 ? String(parts[1]).removingPercentEncoding.flatMap { $0.isEmpty ? nil : $0 } : nil
  }

  /// 正文里元素的 `data-verso-anchor`，也是 BookTocEntry.anchor / BookLinkTarget.anchor 的写法
  public static func anchor(file: Int, _ id: String) -> String { "\(file):\(id)" }
}

/// 书内链接跳到哪
public struct BookLinkTarget: Hashable, Sendable {
  public var chapterId: Int64
  /// 章内的位置；nil = 章的开头
  public var anchor: String?
  public init(chapterId: Int64, anchor: String?) {
    self.chapterId = chapterId
    self.anchor = anchor
  }
}

/// 书内图片：`verso-reader://app/book/<bookId>/<包里的路径>`
public enum BookImageURL {
  static let base = "verso-reader://app/book/"
  /// 字母、数字和 -._~ 以外都编码，路径分隔符保留
  private static let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")

  public static func make(bookId: Int64, path: String) -> String {
    "\(base)\(bookId)/\(path.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
  }

  public static func parse(_ url: String) -> (bookId: Int64, path: String)? {
    guard url.hasPrefix(base) else { return nil }
    let parts = url.dropFirst(base.count).split(separator: "/", maxSplits: 1)
    guard parts.count == 2, let id = Int64(parts[0]), let path = String(parts[1]).removingPercentEncoding, !path.isEmpty else { return nil }
    return (id, path)
  }
}

public struct BookImage: Hashable, Sendable {
  public var data: Data
  /// 只会是 image/*
  public var mimeType: String
  public init(data: Data, mimeType: String) {
    self.data = data
    self.mimeType = mimeType
  }
}

// MARK: - 导入

/// TXT 是怎么分章的
public enum BookSplit: Hashable, Sendable {
  /// EPUB 自带的目录
  case toc
  /// EPUB 没有目录，按文件和标题分
  case files
  /// TXT：按「第几章」这类标题
  case headings
  /// TXT：没找到标题，按长度分
  case length
}

/// 导入前给用户看的
public struct BookPreview: Hashable, Sendable {
  public var format: BookFormat
  public var title: String
  public var author: String
  public var chapterCount: Int
  public var charCount: Int
  public var split: BookSplit
  /// 解析时遇到的小问题（少了几张图等），可以直接显示
  public var warnings: [String]
  public init(
    format: BookFormat, title: String, author: String, chapterCount: Int, charCount: Int, split: BookSplit, warnings: [String] = []
  ) {
    self.format = format
    self.title = title
    self.author = author
    self.chapterCount = chapterCount
    self.charCount = charCount
    self.split = split
    self.warnings = warnings
  }
}

public enum BookDuplicate: Hashable, Sendable {
  /// 书架上已经有
  case onShelf(Book)
  /// 和这次一起选的另一个文件是同一本
  case inBatch(fileName: String)
}

/// 预览里的一行。能导入的由 `importBook` 入库；parsed 是解析结果，界面不用看
public struct BookImportItem: Identifiable, Sendable {
  public var id: UUID
  public var fileURL: URL
  /// 解析失败时为 nil，原因在 error
  public var preview: BookPreview?
  /// message 可以直接显示（DRM、损坏、空书、格式不支持……）
  public var error: VersoError?
  public var duplicate: BookDuplicate?
  public var parsed: (any Sendable)?
  public init(
    id: UUID = UUID(), fileURL: URL, preview: BookPreview? = nil, error: VersoError? = nil, duplicate: BookDuplicate? = nil,
    parsed: (any Sendable)? = nil
  ) {
    self.id = id
    self.fileURL = fileURL
    self.preview = preview
    self.error = error
    self.duplicate = duplicate
    self.parsed = parsed
  }
}

public enum BookImportResult: Hashable, Sendable {
  case added(Book)
  /// 书架上已经有同一本，没有再加
  case skipped(existing: Book)
}

// MARK: - 服务

/// 翻译取章节正文用
public protocol ChapterProviding: Sendable {
  func chapter(_ id: Int64) async throws(VersoError) -> ChapterContent
}

/// 阅读页取书内图片用
public protocol BookImageProviding: Sendable {
  /// path 是包里的路径。只给图片，不是图片或没有就抛 VALIDATION
  func image(bookId: Int64, path: String) async throws(VersoError) -> BookImage
}

/// 章内阅读位置走 ReadingProgressService（`.chapter(id)`），译文走 TranslationService，摘录走 NoteService
public protocol BookService: ChapterProviding, BookImageProviding {
  // 书架
  /// 最近读过的在前，没读过的按加入时间从新到旧
  func books() async throws(VersoError) -> [Book]
  /// 书、状态、进度有变化时推送；第一次订阅马上给一份
  func observeBooks() -> AsyncStream<[Book]>
  func book(_ id: Int64) async throws(VersoError) -> Book
  /// 标为读完、移出在读（改回 .unread）等。位置保留，再打开时接着读
  func setState(_ id: Int64, _ state: BookState) async throws(VersoError)
  /// 从头开始读：清掉位置，状态变成在读
  func restart(_ id: Int64) async throws(VersoError)
  /// 原文件副本移到废纸篓；译文、位置一起删，摘录和卡片保留。要先请用户确认
  func delete(_ id: Int64) async throws(VersoError)

  /// 书的文件还在不在（书本身不存在时为 true）
  func hasFile(_ bookId: Int64) async -> Bool
  /// 文件不见了，用户重新选了一份：和当初导入的一模一样才接上，否则抛 VALIDATION
  func relink(_ bookId: Int64, to url: URL) async throws(VersoError)

  // 导入：先预览，用户确认后逐本入库
  /// 按 urls 的顺序，解析好一本给一本；不写库、不复制文件。停止读取这个流就停止解析
  func previewImport(_ urls: [URL]) -> AsyncStream<BookImportItem>
  /// keepBoth = false 时书架上已有同一本就跳过；true = 保留两份
  func importBook(_ item: BookImportItem, keepBoth: Bool) async throws(VersoError) -> BookImportResult

  // 阅读
  func outline(_ bookId: Int64) async throws(VersoError) -> BookOutline
  /// 目录、笔记数、位置、状态有变化时推送；书被删掉时结束
  func observeOutline(_ bookId: Int64) -> AsyncStream<BookOutline>
  /// 开始读这一章时调用：记下「上次读到」，还没开始的变成在读。换了章的话位置移到这一章开头，同一章则不动。
  /// 附属内容（linear = false）不改位置
  func openChapter(_ chapterId: Int64) async throws(VersoError)
  /// 书内链接去哪；指向的地方不存在时为 nil
  func resolve(_ link: BookLink, in bookId: Int64) async throws(VersoError) -> BookLinkTarget?
  /// 注释的内容（HTML，净化规则同正文）。太长或不像注释时为 nil，直接跳过去
  func footnote(_ link: BookLink, in bookId: Int64) async throws(VersoError) -> String?
}
