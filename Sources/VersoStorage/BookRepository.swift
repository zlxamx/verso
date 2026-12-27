// 电子书的读写（books、book_chapters、book_toc、book_progress）。只给 VersoBooks 用；GRDB 不出 VersoStorage。

public import Foundation
public import VersoModels
import Dispatch
import GRDB

/// 入库用的一本书
public struct NewBook: Sendable {
  public struct Chapter: Sendable {
    public var title: String
    /// 在原文件里的起止位置，由 VersoBooks 编解码
    public var source: String
    public var charCount: Int
    public var wordCount: Int
    public var linear: Bool
    public init(title: String, source: String, charCount: Int, wordCount: Int, linear: Bool) {
      self.title = title
      self.source = source
      self.charCount = charCount
      self.wordCount = wordCount
      self.linear = linear
    }
  }
  public struct Toc: Sendable {
    public var level: Int
    public var title: String
    /// chapters 里的下标
    public var chapter: Int
    public var anchor: String?
    public var isPart: Bool
    public init(level: Int, title: String, chapter: Int, anchor: String?, isPart: Bool) {
      self.level = level
      self.title = title
      self.chapter = chapter
      self.anchor = anchor
      self.isPart = isPart
    }
  }
  public var uid: String
  public var format: BookFormat
  public var title: String
  public var author: String
  public var language: String?
  public var fileName: String
  public var fileHash: String
  public var textEncoding: String?
  public var coverFile: String?
  public var parserVersion: Int
  public var chapters: [Chapter]
  public var toc: [Toc]
  public init(
    uid: String, format: BookFormat, title: String, author: String, language: String?, fileName: String, fileHash: String,
    textEncoding: String?, coverFile: String?, parserVersion: Int, chapters: [Chapter], toc: [Toc]
  ) {
    self.uid = uid
    self.format = format
    self.title = title
    self.author = author
    self.language = language
    self.fileName = fileName
    self.fileHash = fileHash
    self.textEncoding = textEncoding
    self.coverFile = coverFile
    self.parserVersion = parserVersion
    self.chapters = chapters
    self.toc = toc
  }
}

/// 找到原文件要用的
public struct BookFile: Hashable, Sendable {
  public var id: Int64
  public var uid: String
  public var format: BookFormat
  public var title: String
  public var fileName: String
  public var fileHash: String
  public var textEncoding: String?
}

public struct BookRepository: Sendable {
  let db: LibraryDatabase
  /// 数据目录下的 books/
  let booksDir: URL

  public init(_ db: LibraryDatabase, booksDir: URL) {
    self.db = db
    self.booksDir = booksDir
  }

  static func notFound(_ id: Int64) -> VersoError { VersoError(.validation, "找不到这本书。", detail: "book id=\(id)") }
  static func chapterNotFound(_ id: Int64) -> VersoError { VersoError(.validation, "找不到这一章。", detail: "chapter id=\(id)") }

  // MARK: - 书架

  /// 字数按 idx 之前的正文章合计，算全书百分比用
  private static let select = """
    SELECT b.*, p.chapter_id, p.percent, p.block_hash, p.block_offset, c.idx AS c_idx, c.title AS c_title, c.linear AS c_linear,
      c.char_count AS c_chars, c.word_count AS c_words,
      (SELECT COUNT(*) FROM book_chapters x WHERE x.book_id = b.id AND x.linear = 1) AS chapters,
      (SELECT COALESCE(SUM(x.char_count), 0) FROM book_chapters x WHERE x.book_id = b.id AND x.linear = 1) AS chars,
      (SELECT COALESCE(SUM(x.char_count), 0) FROM book_chapters x WHERE x.book_id = b.id AND x.linear = 1 AND x.idx < c.idx) AS before
    FROM books b LEFT JOIN book_progress p ON p.book_id = b.id LEFT JOIN book_chapters c ON c.id = p.chapter_id
    """

  private static func fetch(_ db: Database, _ booksDir: URL, _ tail: String, _ args: StatementArguments = []) throws -> [Book] {
    try Row.fetchAll(db, sql: "\(select) \(tail)", arguments: args).map { r in
      var position: BookPosition?
      var percent = 0.0
      if let chapterId: Int64 = r["chapter_id"] {
        let inChapter: Double = r["percent"]
        position = BookPosition(
          chapterId: chapterId, chapterIndex: r["c_idx"], chapterTitle: r["c_title"],
          progress: ReadingProgress(percent: inChapter, blockHash: r["block_hash"], blockOffset: r["block_offset"]),
          minutesLeft: BookProgressMath.minutesLeft(words: r["c_words"], chapterPercent: inChapter))
        if r["c_linear"] {
          percent = BookProgressMath.percent(before: r["before"], chapter: r["c_chars"], chapterPercent: inChapter, total: r["chars"])
        }
      }
      let uid: String = r["uid"]
      let cover: String? = r["cover_file"]
      return Book(
        id: r["id"], uid: uid, format: BookFormat(rawValue: r["format"]) ?? .epub, title: r["title"], author: r["author"],
        language: r["language"], fileName: r["file_name"], state: BookState(rawValue: r["state"]) ?? .unread,
        chapterCount: r["chapters"], charCount: r["chars"], coverURL: cover.map { booksDir.appending(path: uid).appending(path: $0) },
        position: position, percent: percent, addedAt: r["added_at"], lastReadAt: r["last_read_at"])
    }
  }

  private static let shelfOrder = "ORDER BY b.last_read_at IS NULL, b.last_read_at DESC, b.added_at DESC, b.id DESC"

  public func books() throws(VersoError) -> [Book] {
    try wrap("读取书架") { try db.writer.read { try Self.fetch($0, booksDir, Self.shelfOrder) } }
  }

  public func observeBooks() -> AsyncStream<[Book]> {
    let dir = booksDir
    return db.observe("books") { try Self.fetch($0, dir, Self.shelfOrder) }
  }

  public func book(_ id: Int64) throws(VersoError) -> Book {
    let found = try wrap("读取书") { try db.writer.read { try Self.fetch($0, booksDir, "WHERE b.id = ?", [id]).first } }
    guard let found else { throw Self.notFound(id) }
    return found
  }

  /// 书架上的同一本：文件一模一样，或书名和作者都相同
  public func duplicate(hash: String, title: String, author: String) throws(VersoError) -> Book? {
    try wrap("查找重复的书") { try db.writer.read { try Self.duplicate($0, booksDir, hash: hash, title: title, author: author) } }
  }

  private static func duplicate(_ db: Database, _ dir: URL, hash: String, title: String, author: String) throws -> Book? {
    try fetch(
      db, dir, "WHERE b.file_hash = ?1 OR (?3 != '' AND b.title = ?2 COLLATE NOCASE AND b.author = ?3 COLLATE NOCASE) \(shelfOrder) LIMIT 1",
      [hash, title, author]).first
  }

  /// 返回新书；keepBoth = false 且书架上已有同一本时不写，返回那一本（inserted = false）
  public func insert(_ b: NewBook, keepBoth: Bool, now: EpochMillis) throws(VersoError) -> (book: Book, inserted: Bool) {
    try wrap("加入书架") {
      try db.writer.write { db in
        if !keepBoth, let old = try Self.duplicate(db, booksDir, hash: b.fileHash, title: b.title, author: b.author) { return (old, false) }
        try db.execute(
          sql: """
            INSERT INTO books (uid, format, title, author, language, file_name, file_hash, text_encoding, cover_file, parser_version, added_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
          arguments: [
            b.uid, b.format.rawValue, b.title, b.author, b.language, b.fileName, b.fileHash, b.textEncoding, b.coverFile, b.parserVersion, now
          ])
        let bookId = db.lastInsertedRowID
        var ids: [Int64] = []
        for (i, c) in b.chapters.enumerated() {
          try db.execute(
            sql: "INSERT INTO book_chapters (book_id, idx, title, source, char_count, word_count, linear) VALUES (?, ?, ?, ?, ?, ?, ?)",
            arguments: [bookId, i, c.title, c.source, c.charCount, c.wordCount, c.linear])
          ids.append(db.lastInsertedRowID)
        }
        for (i, t) in b.toc.enumerated() {
          try db.execute(
            sql: "INSERT INTO book_toc (book_id, idx, level, title, chapter_id, anchor, is_part) VALUES (?, ?, ?, ?, ?, ?, ?)",
            arguments: [bookId, i, t.level, t.title, ids[t.chapter], t.anchor, t.isPart])
        }
        guard let book = try Self.fetch(db, booksDir, "WHERE b.id = ?", [bookId]).first else { throw Self.notFound(bookId) }
        return (book, true)
      }
    }
  }

  // MARK: - 状态

  public func setState(_ id: Int64, _ state: BookState) throws(VersoError) {
    try wrap("修改书的状态") {
      try db.writer.write { db in
        try db.execute(sql: "UPDATE books SET state = ? WHERE id = ?", arguments: [state.rawValue, id])
        if db.changesCount == 0 { throw Self.notFound(id) }
      }
    }
  }

  public func restart(_ id: Int64, now: EpochMillis) throws(VersoError) {
    try wrap("从头开始读") {
      try db.writer.write { db in
        try db.execute(sql: "UPDATE books SET state = 'reading', last_read_at = ? WHERE id = ?", arguments: [now, id])
        if db.changesCount == 0 { throw Self.notFound(id) }
        try db.execute(sql: "DELETE FROM book_progress WHERE book_id = ?", arguments: [id])
      }
    }
  }

  /// 摘录留下，只断开和书的联系
  public func delete(_ id: Int64) throws(VersoError) {
    try wrap("删除书") { try db.writer.write { try $0.execute(sql: "DELETE FROM books WHERE id = ?", arguments: [id]) } }
  }

  // MARK: - 位置

  /// 章已不在时什么也不做。书末注释这类附属内容不记：看完注释，这本书仍读到正文原来那里
  static func savePosition(_ db: Database, chapterId: Int64, _ p: ReadingProgress, now: EpochMillis) throws {
    guard let bookId = try Int64.fetchOne(db, sql: "SELECT book_id FROM book_chapters WHERE id = ? AND linear = 1", arguments: [chapterId]) else { return }
    try db.execute(
      sql: """
        INSERT INTO book_progress (book_id, chapter_id, percent, block_hash, block_offset, updated_at) VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(book_id) DO UPDATE SET chapter_id = excluded.chapter_id, percent = excluded.percent, block_hash = excluded.block_hash,
          block_offset = excluded.block_offset, updated_at = excluded.updated_at
        """,
      arguments: [bookId, chapterId, p.percent, p.blockHash, p.blockOffset, now])
    try db.execute(sql: "UPDATE books SET last_read_at = ? WHERE id = ?", arguments: [now, bookId])
  }

  public func openChapter(_ chapterId: Int64, now: EpochMillis) throws(VersoError) {
    try wrap("打开一章") {
      try db.writer.write { db in
        guard let r = try Row.fetchOne(
          db,
          sql: "SELECT c.book_id, p.chapter_id FROM book_chapters c LEFT JOIN book_progress p ON p.book_id = c.book_id WHERE c.id = ?",
          arguments: [chapterId])
        else { throw Self.chapterNotFound(chapterId) }
        if (r["chapter_id"] as Int64?) != chapterId { try Self.savePosition(db, chapterId: chapterId, ReadingProgress(percent: 0), now: now) }
        try db.execute(
          sql: "UPDATE books SET last_read_at = ?, state = CASE state WHEN 'unread' THEN 'reading' ELSE state END WHERE id = ?",
          arguments: [now, r["book_id"] as Int64])
      }
    }
  }

  // MARK: - 目录和章

  private static let chapterColumns = "id, book_id, idx, title, char_count, word_count, linear"
  private static func chapter(_ r: Row) -> BookChapter {
    BookChapter(
      id: r["id"], bookId: r["book_id"], index: r["idx"], title: r["title"], charCount: r["char_count"], wordCount: r["word_count"],
      linear: r["linear"])
  }

  private static func outline(_ db: Database, _ dir: URL, _ bookId: Int64) throws -> BookOutline? {
    guard let book = try fetch(db, dir, "WHERE b.id = ?", [bookId]).first else { return nil }
    let chapters = try Row.fetchAll(
      db, sql: "SELECT \(chapterColumns) FROM book_chapters WHERE book_id = ? ORDER BY idx", arguments: [bookId]).map(chapter)
    let toc = try Row.fetchAll(
      db, sql: "SELECT idx, level, title, chapter_id, anchor, is_part FROM book_toc WHERE book_id = ? ORDER BY idx", arguments: [bookId]
    ).map {
      BookTocEntry(id: $0["idx"], level: $0["level"], title: $0["title"], chapterId: $0["chapter_id"], anchor: $0["anchor"], isPart: $0["is_part"])
    }
    let notes = try Row.fetchAll(
      db, sql: "SELECT chapter_id, COUNT(*) AS n FROM book_excerpts WHERE book_id = ? AND chapter_id IS NOT NULL GROUP BY chapter_id",
      arguments: [bookId])
    return BookOutline(
      book: book, chapters: chapters, toc: toc, noteCounts: Dictionary(uniqueKeysWithValues: notes.map { ($0["chapter_id"], $0["n"]) }))
  }

  public func outline(_ bookId: Int64) throws(VersoError) -> BookOutline {
    let found = try wrap("读取目录") { try db.writer.read { try Self.outline($0, booksDir, bookId) } }
    guard let found else { throw Self.notFound(bookId) }
    return found
  }

  public func observeOutline(_ bookId: Int64) -> AsyncStream<BookOutline> {
    let dir = booksDir
    let source = db.observe("book outline") { try Self.outline($0, dir, bookId) }
    return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let task = Task {
        for await o in source {
          guard let o else { break }
          continuation.yield(o)
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  private static func file(_ r: Row) -> BookFile {
    BookFile(
      id: r["id"], uid: r["uid"], format: BookFormat(rawValue: r["format"]) ?? .epub, title: r["title"], fileName: r["file_name"],
      fileHash: r["file_hash"], textEncoding: r["text_encoding"])
  }

  public func file(_ bookId: Int64) throws(VersoError) -> BookFile {
    let row = try wrap("读取书") { try db.writer.read { try Row.fetchOne($0, sql: "SELECT * FROM books WHERE id = ?", arguments: [bookId]) } }
    guard let row else { throw Self.notFound(bookId) }
    return Self.file(row)
  }

  /// 全部书的文件，备份用
  public func files() throws(VersoError) -> [BookFile] {
    try wrap("读取书") { try db.writer.read { try Row.fetchAll($0, sql: "SELECT * FROM books ORDER BY id").map(Self.file) } }
  }

  /// 一本书各章在原文件里的位置，按 idx 排
  public func sources(_ bookId: Int64) throws(VersoError) -> [(chapter: BookChapter, source: String)] {
    try wrap("读取章节") {
      try db.writer.read { db in
        try Row.fetchAll(
          db, sql: "SELECT \(Self.chapterColumns), source FROM book_chapters WHERE book_id = ? ORDER BY idx", arguments: [bookId]
        ).map { (Self.chapter($0), $0["source"]) }
      }
    }
  }

  public func chapter(_ id: Int64) throws(VersoError) -> (chapter: BookChapter, source: String) {
    let row = try wrap("读取章节") {
      try db.writer.read { try Row.fetchOne($0, sql: "SELECT \(Self.chapterColumns), source FROM book_chapters WHERE id = ?", arguments: [id]) }
    }
    guard let row else { throw Self.chapterNotFound(id) }
    return (Self.chapter(row), row["source"])
  }
}
