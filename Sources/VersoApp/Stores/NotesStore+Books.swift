// 笔记按书整理（电子书第一期方案 §2 ⑦⑧⑨）：摘录列表的「全部 / 文章 / 书」、一本书合成一行、一本书的笔记按章排好。
// 归到同一本书用 ExcerptBook.uid（书删掉后 bookId 是空的）。
// 打开一本书时，NotesStore.excerpts 换成这本书的摘录（按章、章内先后），选中、改想法、关联、删除、撤销都走原来那一套。

import Foundation
import VersoModels

enum NoteSourceFilter: CaseIterable {
  case all, articles, books
  var title: String {
    switch self {
    case .all: "全部"
    case .articles: "文章"
    case .books: "书"
    }
  }
}

/// 摘录列表里的一行：一条文章摘录，或者一本书
enum NoteListItem: Identifiable, Equatable {
  case excerpt(ExcerptRowModel)
  case book(BookRowModel)

  enum ID: Hashable { case excerpt(Int64), book(String) }

  var id: ID {
    switch self {
    case .excerpt(let r): .excerpt(r.id)
    case .book(let r): .book(r.uid)
    }
  }

  /// excerpts 按更新时间从新到旧。书排在它最近一条的位置上；rows 与 excerpts 一一对应
  static func build(
    _ excerpts: [Excerpt], rows: [ExcerptRowModel], filter: NoteSourceFilter, library: [String: Book], searching: Bool, now: EpochMillis
  ) -> [NoteListItem] {
    var counts: [String: Int] = [:]
    for e in excerpts { if let uid = e.book?.uid { counts[uid, default: 0] += 1 } }
    var seen = Set<String>()
    var out: [NoteListItem] = []
    for (e, row) in zip(excerpts, rows) {
      if let book = e.book {
        guard filter != .articles, seen.insert(book.uid).inserted else { continue }
        out.append(.book(BookRowModel(book, latest: e, count: counts[book.uid] ?? 0, live: library[book.uid], searching: searching, now: now)))
      } else if filter != .books {
        out.append(.excerpt(row))
      }
    }
    return out
  }
}

/// 列表里的一本书：封面、书名、条数、最近时间和最近一条
struct BookRowModel: Equatable {
  let uid: String
  let bookId: Int64?
  let title: String
  let author: String
  let coverURL: URL?
  let count: String
  let date: String
  let latest: String

  init(_ b: ExcerptBook, latest e: Excerpt, count n: Int, live: Book?, searching: Bool, now: EpochMillis) {
    uid = b.uid
    bookId = b.bookId
    title = b.displayTitle
    author = b.author
    coverURL = live?.coverURL
    count = searching ? "\(n) 条符合" : "\(n) 条摘录"
    date = TimeText.relative(e.updatedAt, now: now)
    latest = ExcerptRowModel(e, now: now).quote
  }

  var isDeleted: Bool { bookId == nil }
  var accessibilityText: String {
    ([title, author, count, date] + (isDeleted ? [OpenedBook.deletedText] : []) + [latest]).filter { !$0.isEmpty }.joined(separator: "，")
  }
}

/// 打开着的一本书的笔记
struct OpenedBook: Equatable {
  let uid: String
  var title = ""
  var author = ""
  var coverURL: URL?
  /// 书已删除时为 nil
  var bookId: Int64?
  /// 「读到 38%」「读完」；还没读或书已删除时为 nil
  var progress: String?
  /// 全书的摘录数和有笔记的章数（不受搜索影响）
  var total = 0
  var chapterTotal = 0
  /// 按章排好，搜索时只有符合的
  var chapters: [BookNotesChapter] = []
  /// 章的序号 → 它上面的「第一部」；书已删除时没有
  var parts: [Int: String] = [:]
  /// 右栏从上到下的每一行
  var items: [BookNotesItem] = []
  var loaded = false

  static let deletedText = "这本书已删除"

  /// 「林舟 · 读到 38%」
  var byline: String { [author, isDeleted ? Self.deletedText : (progress ?? "")].filter { !$0.isEmpty }.joined(separator: " · ") }
  var countText: String { total == 0 ? "还没有笔记" : "\(total) 条摘录 · \(chapterTotal) 章" }
  var isDeleted: Bool { loaded && bookId == nil }

  /// 这一章前面要不要画「第一部」：和上一章不同才画
  func partHeading(before i: Int) -> String? {
    let part = parts[chapters[i].index]
    return part != (i > 0 ? parts[chapters[i - 1].index] : nil) ? part : nil
  }

  static func progress(of b: Book) -> String? {
    switch b.state {
    case .finished: "读完"
    default: b.position == nil ? nil : "读到 \(Int(b.percent.rounded(.down)))%"
    }
  }

  /// 目录里每一章属于哪一部：「第一部」下面、层级更深的都算它的
  static func parts(_ o: BookOutline) -> [Int: String] {
    let index = Dictionary(uniqueKeysWithValues: o.chapters.map { ($0.id, $0.index) })
    var out: [Int: String] = [:]
    var part: BookTocEntry?
    for t in o.toc {
      if t.isPart { part = t; continue }
      if let p = part, t.level <= p.level { part = nil }
      if let part, let i = index[t.chapterId], out[i] == nil { out[i] = part.title }
    }
    return out
  }
}

/// 一本书的笔记右栏里的一行
enum BookNotesItem: Identifiable, Equatable {
  case chapter(index: Int, title: String)
  case excerpt(Excerpt)

  enum ID: Hashable { case chapter(Int), excerpt(Int64) }

  var id: ID {
    switch self {
    case .chapter(let i, _): .chapter(i)
    case .excerpt(let e): .excerpt(e.id)
    }
  }

  var chapterIndex: Int? {
    switch self {
    case .chapter(let i, _): i
    case .excerpt(let e): e.book?.chapterIndex
    }
  }

  static func flatten(_ chapters: [BookNotesChapter]) -> [BookNotesItem] {
    chapters.flatMap { c in [.chapter(index: c.index, title: c.title)] + c.excerpts.map(BookNotesItem.excerpt) }
  }
}

/// 请右栏滚到这一行（seq：连着点同一章也要再滚一次）
struct BookScrollRequest: Equatable {
  let id: BookNotesItem.ID
  let seq: Int
}

/// 从书的笔记回到列表时要恢复的样子
struct NotesListReturn {
  var query = ""
  var selectedId: Int64?
}

// MARK: - 筛选

extension NotesStore {
  static let noArticleExcerptsText = "还没有文章的摘录。"
  static let emptyBookText = "这本书还没有笔记。读的时候选中打动你的句子，高亮或写下一句回应。"
}

// MARK: - 一本书的笔记

extension NotesStore {
  /// 从列表点开一本书：带着列表的搜索词进去，回来时恢复
  func openListedBook(_ uid: String) async {
    guard isExcerptSegment, openedBook == nil else { return }
    let q = query
    await openBook(uid, returnTo: NotesListReturn(query: q, selectedId: selectedId), query: q)
  }

  /// 打开一本书的笔记（列表、书架、阅读页都走这里）。excerptId：打开后选中这一条
  func openBook(_ uid: String, returnTo: NotesListReturn = .init(), query q: String = "", excerptId: Int64? = nil) async {
    prepareBook(uid, returnTo: returnTo, query: q, excerptId: excerptId)
    await reload()
  }

  /// 「‹ 全部摘录」
  func closeBook() async {
    guard let uid = openedBook?.uid else { return }
    let back = listReturn
    leaveBook()
    query = back.query
    searchTask?.cancel()
    returnToRow(book: uid, excerptId: back.selectedId)
    await reload()
  }

  /// 左栏点一章：右栏滚过去
  func jumpToChapter(_ index: Int) {
    scrollBook(to: .chapter(index), chapter: index)
  }

  /// chapter：滚过去以后左栏标哪一章。最后几章可能滚不到顶，所以这一下的滚动上报不算（见 bookScrolled）
  func scrollBook(to id: BookNotesItem.ID, chapter: Int?) {
    if let chapter { activeChapter = chapter }
    bookJumpedAt = .now
    bookScrollSeq += 1
    bookScroll = BookScrollRequest(id: id, seq: bookScrollSeq)
  }

  /// 右栏滚动了，最上面那一行在这一章：左栏标出来
  func bookScrolled(to chapter: Int) {
    guard activeChapter != chapter, openedBook != nil, bookJumpedAt.duration(to: .now) > .milliseconds(400) else { return }
    activeChapter = chapter
  }

  // MARK: 键盘（有书的摘录时才有；KeyboardShortcuts 调用）

  /// ↑↓：列表里上下移动（书也停得住），一本书的笔记里在各条之间移动
  func moveSelection(_ step: Int) {
    if openedBook != nil {
      guard !excerpts.isEmpty else { return }
      let i: Int
      if let cur = excerpts.firstIndex(where: { $0.id == selectedId }) {
        i = cur + step
      } else {
        // 没选中时从正看着的那一章开始
        i = excerpts.firstIndex { $0.book?.chapterIndex == activeChapter } ?? 0
      }
      guard excerpts.indices.contains(i) else { return }
      select(excerpts[i].id)
      return scrollBook(to: .excerpt(excerpts[i].id), chapter: excerpts[i].book?.chapterIndex)
    }
    guard !listItems.isEmpty else { return }
    let current: NoteListItem.ID? = focusedBook.map { .book($0) } ?? selectedId.map { .excerpt($0) }
    let i = listItems.firstIndex { $0.id == current }.map { $0 + step } ?? 0
    guard listItems.indices.contains(i) else { return }
    switch listItems[i].id {
    case .excerpt(let id): select(id)
    case .book(let uid): focusBook(uid)
    }
    listScroll = listItems[i].id
  }

  /// ↩：打开停着的那本书；一本书的笔记里进想法输入框。返回 false = 没有可做的
  func activateSelection() -> Bool {
    if openedBook != nil {
      guard selectedId != nil else { return false }
      focusThought = true
      return true
    }
    guard let uid = focusedBook else { return false }
    Task { await openListedBook(uid) }
    return true
  }

  /// Esc：先取消选中，再回到列表
  func escapeBook() {
    guard openedBook != nil else { return }
    if selectedId != nil { select(nil) } else { Task { await closeBook() } }
  }
}
