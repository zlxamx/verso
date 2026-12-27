// 打开、离开一本书。状态都在 BookReaderStore 里；这里只管「主窗口现在读的是哪本」，以后开独立窗口时，每个窗口各有一个 BookWindow。

import AppKit
import VersoModels

@MainActor
@Observable
final class BookWindow {
  fileprivate(set) var reader: BookReaderStore?
  /// 已经离开、还在存位置和想法的
  @ObservationIgnored fileprivate var closing: [BookReaderStore] = []
  /// 离开时还开着的书（⌘1 去订阅、去笔记页）：⌘2 回到它。点「书架」这样明确离开的不记；只在内存里，重新启动回书架
  @ObservationIgnored fileprivate(set) var resumeId: Int64?
  /// 打开书之前键盘焦点在哪，回来时还给它
  @ObservationIgnored fileprivate weak var responder: NSResponder?
}

/// 从哪打开的书，离开时就回哪：那里的界面一直在下面没有动
enum BookOrigin {
  case shelf, subscriptions, notes

  init(_ s: SidebarItem) { self = s == .shelf ? .shelf : s == .notes ? .notes : .subscriptions }

  var title: String {
    switch self {
    case .shelf: "书架"
    case .subscriptions: "订阅"
    case .notes: "笔记"
    }
  }
}

extension AppStore {
  var bookReader: BookReaderStore? { bookWindow.reader }

  /// 现在按 F 归谁管
  var currentFocus: FocusStore { bookReader?.focus ?? focus }
  var isFocused: Bool { currentFocus.isActive }

  /// 打开书，回到上次读的地方
  func openBook(_ bookId: Int64) { openBook(bookId, at: nil) }

  /// 打开到某章；有摘录就滚到那条，没有就到章的开头。之后可以「回到刚才读的地方」
  func openBook(_ bookId: Int64, chapterId: Int64, excerptId: Int64?) { openBook(bookId, at: (chapterId, excerptId)) }

  private func openBook(_ bookId: Int64, at target: (chapterId: Int64, excerptId: Int64?)?) {
    if let r = bookReader, r.bookId == bookId {
      if let target {
        r.reveal(chapterId: target.chapterId, excerptId: target.excerptId)
      } else if r.error != nil {
        r.open()
      }
      return
    }
    guard let books = env.books, let positions = env.positions, let translation = env.translation else { return show("还没有打开数据库") }
    let again = bookReader != nil
    closeBook()
    bookWindow.resumeId = nil
    // 读书算停在书架这边：这时退出，下次启动在书架
    shelf.rememberSide(.shelf)
    focus.exit()
    readerNotes.dismissForOutsideAction()
    if !again { bookWindow.responder = KeyboardShortcuts.shared.mainWindow?.firstResponder }
    let r = BookReaderStore(
      bookId: bookId, page: ReaderBridge(book: (bookId, books)), books: books, positions: positions, translation: translation, notes: env.notes,
      events: env.events, blockHashes: { try? await translation.blockHashes(.chapter($0)) }, origin: BookOrigin(selection))
    r.app = self
    r.applyAppearance(settings)
    bookWindow.reader = r
    if bookWindow.closing.contains(where: { $0.bookId == bookId }) {
      // 刚关掉又打开同一本：等它把位置存完
      Task {
        await flushClosing(bookId)
        if bookReader === r { r.open(at: target) }
      }
    } else {
      r.open(at: target)
    }
  }

  /// 已经收起的这本书把位置和想法存完
  func flushClosing(_ bookId: Int64) async {
    for r in bookWindow.closing where r.bookId == bookId { await r.flush() }
  }

  /// 顶栏「书架 / 订阅 / 笔记」、读完后的按钮：回到打开书之前的地方
  func leaveBook() {
    guard bookReader != nil else { return }
    closeBook()
    bookWindow.resumeId = nil
    settleSelection()
  }

  func forgetResumeBook() { bookWindow.resumeId = nil }

  /// 收起阅读视图，下面原来的界面原样露出来。位置和想法在后台存完
  func closeBook() {
    guard let r = bookReader else { return }
    if image != nil { image = nil }
    r.focus.exit()
    bookWindow.reader = nil
    bookWindow.resumeId = r.bookId
    shelf.rememberSide(selection)
    bookWindow.closing.append(r)
    Task {
      await r.close()
      bookWindow.closing.removeAll { $0 === r }
    }
    let responder = bookWindow.responder
    DispatchQueue.main.async { [weak responder] in
      guard let window = KeyboardShortcuts.shared.mainWindow, self.bookReader == nil else { return }
      if let view = responder as? NSView, view.window === window { window.makeFirstResponder(view) }
    }
  }

  func bookDeleted(_ r: BookReaderStore) {
    guard bookReader === r else { return }
    leaveBook()
    show("这本书已经删除")
  }

  // MARK: - 退出前、写卡片前

  private var openBooks: [BookReaderStore] { bookWindow.closing + [bookReader].compactMap { $0 } }
  var bookHasUnsaved: Bool { !bookWindow.closing.isEmpty || bookReader?.hasUnsaved == true }
  func flushBooks() async { for r in openBooks { await r.flush() } }
  func settleBookThoughts() async { for r in openBooks { await r.notes.settle() } }

  // MARK: - 自查

  /// 没有书架时直接打开一本：VERSO_BOOK=<书的 id，或 EPUB / TXT 文件>。只在开发版里有效
  func openBookFromEnvironment() {
    guard !DataLocation.isRelease, let raw = ProcessInfo.processInfo.environment["VERSO_BOOK"], !raw.isEmpty, let books = env.books else { return }
    if let id = Int64(raw) { return openBook(id) }
    Task {
      do throws(VersoError) {
        for await item in books.previewImport([URL(filePath: raw)]) {
          switch try await books.importBook(item, keepBoth: false) {
          case .added(let b), .skipped(let b): openBook(b.id)
          }
        }
      } catch {
        show(error.message)
      }
    }
  }
}
