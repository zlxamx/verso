// 假的书架服务：书放在内存里；解析结果由测试按文件名给，可以卡住某一本看中间状态。

import Foundation
import VersoModels

@testable import VersoApp

nonisolated func makeBook(
  _ id: Int64, _ title: String, _ state: BookState = .unread, percent: Double = 0, chapter: String? = nil, author: String = "", added: Int64 = 0,
  read: Int64? = nil
) -> Book {
  Book(
    id: id, uid: "u\(id)", format: .epub, title: title, author: author, fileName: "\(title).epub", state: state, chapterCount: 10, charCount: 1000,
    position: chapter.map { BookPosition(chapterId: id * 10, chapterIndex: 1, chapterTitle: $0, progress: ReadingProgress(percent: 50, blockHash: "h"), minutesLeft: 7) },
    percent: percent, addedAt: added, lastReadAt: read)
}

actor FakeBookService: BookService {
  enum Parsed: Sendable {
    case book(title: String, author: String, onShelf: Book? = nil)
    case bad(String)
  }
  let parsed: [String: Parsed]
  /// 入库时失败的文件
  let failing: Set<String>
  private(set) var imported: [(name: String, keepBoth: Bool)] = []
  private(set) var calls: [String] = []
  private var gates: [CheckedContinuation<Void, Never>] = []
  private var held: Set<String>

  init(_ parsed: [String: Parsed] = [:], hold: Set<String> = [], failing: Set<String> = []) {
    self.parsed = parsed
    self.failing = failing
    held = hold
  }

  /// 正卡在某一本上
  var isHolding: Bool { !gates.isEmpty }

  func release() {
    held = []
    for g in gates { g.resume() }
    gates = []
  }
  private func wait(_ name: String) async {
    if held.contains(name) { await withCheckedContinuation { gates.append($0) } }
  }

  nonisolated func previewImport(_ urls: [URL]) -> AsyncStream<BookImportItem> {
    AsyncStream { c in
      let t = Task {
        for u in urls {
          await wait(u.lastPathComponent)
          var item = BookImportItem(fileURL: u)
          switch parsed[u.lastPathComponent] {
          case .book(let title, let author, let old):
            item.preview = BookPreview(format: .epub, title: title, author: author, chapterCount: 3, charCount: 100, split: .toc)
            if let old { item.duplicate = .onShelf(old) }
          case .bad(let m): item.error = VersoError(.validation, m)
          case nil: item.error = VersoError(.validation, "只支持 EPUB 和 TXT。")
          }
          c.yield(item)
        }
        c.finish()
      }
      c.onTermination = { _ in t.cancel() }
    }
  }

  func importBook(_ item: BookImportItem, keepBoth: Bool) async throws(VersoError) -> BookImportResult {
    let name = item.fileURL.lastPathComponent
    await wait("import:" + name)
    if failing.contains(name) { throw VersoError(.internal, "磁盘空间不够") }
    imported.append((name, keepBoth))
    return .added(makeBook(Int64(imported.count), item.preview?.title ?? name))
  }

  nonisolated func observeBooks() -> AsyncStream<[Book]> { AsyncStream { $0.finish() } }
  func books() -> [Book] { [] }
  func book(_ id: Int64) throws(VersoError) -> Book { throw unused }
  func setState(_ id: Int64, _ state: BookState) { calls.append("\(id) \(state)") }
  func restart(_ id: Int64) { calls.append("\(id) restart") }
  func delete(_ id: Int64) { calls.append("\(id) delete") }
  func hasFile(_ bookId: Int64) -> Bool { true }
  func relink(_ bookId: Int64, to url: URL) {}
  func outline(_ bookId: Int64) throws(VersoError) -> BookOutline { throw unused }
  nonisolated func observeOutline(_ bookId: Int64) -> AsyncStream<BookOutline> { AsyncStream { $0.finish() } }
  func openChapter(_ chapterId: Int64) {}
  func resolve(_ link: BookLink, in bookId: Int64) -> BookLinkTarget? { nil }
  func footnote(_ link: BookLink, in bookId: Int64) -> String? { nil }
  func chapter(_ id: Int64) throws(VersoError) -> ChapterContent { throw unused }
  func image(bookId: Int64, path: String) throws(VersoError) -> BookImage { throw unused }
  private var unused: VersoError { VersoError(.internal, "没有用到") }
}
