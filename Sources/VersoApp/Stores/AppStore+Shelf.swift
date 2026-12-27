// 书架接到 App 上：侧栏显示哪几块、书架和订阅之间切换、首次打开、导入的入口、对一本书的操作。

import AppKit
import UniformTypeIdentifiers
import VersoModels

extension AppStore {
  // MARK: - 有哪种内容才出现哪种入口

  var hasBooks: Bool { !shelf.books.isEmpty }
  /// 只剩空文件夹也算：不然文件夹会凭空消失
  var hasSubscriptions: Bool { !tree.feeds.isEmpty || !tree.folders.isEmpty }
  /// 侧栏的全部 / 未读 / 星标 / 订阅。订阅还没读出来时先按上次停在哪边猜，免得闪一下
  var showsSubscriptions: Bool { treeLoaded ? hasSubscriptions || creatingFolder : selection != .shelf }
  /// 没有订阅也没有书：给两个选择
  var showsWelcome: Bool { treeLoaded && shelf.loaded && !hasSubscriptions && !creatingFolder && !hasBooks && selection != .notes }
  /// 首次打开整页显示；以前记过笔记的留着侧栏，好去看笔记
  var showsSidebar: Bool { !(showsWelcome && notes.totals.cards + notes.totals.excerpts == 0) }

  // MARK: - 切换

  /// 回到书架这一页（侧栏、提示条）
  func showShelf() {
    select(.shelf)
    forgetResumeBook()
  }

  /// ⌘2：回到书架这边停着的地方。读书途中去了别处的，回到那本书；正在读书时回书架
  func switchToShelf() {
    let id = bookReader == nil ? bookWindow.resumeId : nil
    showShelf()
    if let id, shelf.book(id) != nil { openBook(id) }
  }

  /// 回到订阅（⌘1）：上次的范围、文章都还在
  func showSubscriptions() { select(lastArticleScope) }

  func observeBooks() async {
    guard let books = shelf.service else { return }
    for await list in books.observeBooks() {
      shelf.apply(list)
      settleSelection()
    }
  }

  /// 停着的那一边没有内容了（删掉最后一本书、退掉最后一个订阅），或者只有书：换到有内容的那边
  /// 正在读书时先不换，离开书时再看
  func settleSelection() {
    guard treeLoaded, shelf.loaded, bookReader == nil else { return }
    if selection == .shelf, !hasBooks {
      select(lastArticleScope)
    } else if selection.scope != nil, !hasSubscriptions, hasBooks {
      select(.shelf)
    }
  }

  // MARK: - 导入

  func importBooks() {
    guard shelf.service != nil, KeyboardShortcuts.shared.mainWindow?.attachedSheet == nil else { return }
    chooseBooks()
  }

  /// 导入窗口里的「继续添加文件」也用它
  func chooseBooks() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.epub, .plainText]
    panel.allowsMultipleSelection = true
    panel.message = "选择 EPUB 或 TXT，可以一次选多本"
    guard panel.runModal() == .OK else { return }
    shelf.importer.add(panel.urls)
  }

  /// 书的文件不见了：重新选当初导入的那一份
  func chooseFile(for book: BookReaderStore) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.epub, .plainText]
    panel.message = "选择当初导入的「\(book.book?.fileName ?? "")」"
    panel.prompt = "选择"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    Task { await book.relink(to: url) }
  }

  func booksImported(_ r: BookImportStore.Outcome) {
    Log.info("导入书：放进书架 \(r.added.count) 本，已有 \(r.skipped) 本", "books")
    guard let first = r.added.first else { return show("书架上已经有了，没有再加") }
    if r.added.count == 1 {
      show("《\(first.title)》已放进书架", action: "开始读", duration: .seconds(8)) { [weak self] in self?.openBook(first.id) }
    } else if selection == .shelf || !hasSubscriptions {
      // 只有书时会自己到书架
      show("\(r.added.count) 本书已放进书架")
    } else {
      show("\(r.added.count) 本书已放进书架", action: "去书架", duration: .seconds(8)) { [weak self] in self?.showShelf() }
    }
  }

  // MARK: - 一本书

  private func withBooks(_ body: @escaping (any BookService) async throws(VersoError) -> Void) {
    guard let books = shelf.service else { return }
    Task {
      do throws(VersoError) { try await body(books) } catch {
        Log.error("书架操作失败：\(error.message) \(error.detail ?? "")", "books")
        show(error.message)
      }
    }
  }

  func setBookState(_ id: Int64, _ state: BookState) {
    withBooks { b throws(VersoError) in try await b.setState(id, state) }
  }

  func restartBook(_ id: Int64) {
    withBooks { [weak self] b throws(VersoError) in
      await self?.flushClosing(id)
      let old = try await b.book(id)
      try await b.restart(id)
      guard let self else { return }
      openBook(id)
      guard let last = old.position else { return }
      show("从头开始读《\(old.title)》", action: "撤销", duration: .seconds(8)) { [weak self] in self?.undoRestart(old, last) }
    }
  }

  /// 回到清掉之前的地方和状态
  private func undoRestart(_ old: Book, _ last: BookPosition) {
    guard let positions = env.positions else { return }
    if bookReader?.bookId == old.id { closeBook() }
    withBooks { [weak self] b throws(VersoError) in
      await self?.flushClosing(old.id)
      try await positions.saveProgress(.chapter(last.chapterId), last.progress)
      try await b.setState(old.id, old.state)
      self?.openBook(old.id)
    }
  }

  func deleteBook(_ book: Book) {
    shelf.confirmDelete = nil
    if bookReader?.bookId == book.id { leaveBook() }
    withBooks { [weak self] b throws(VersoError) in
      await self?.flushClosing(book.id)
      await self?.stopTranslating(book.id, b)
      try await b.delete(book.id)
      self?.show("《\(book.title)》已移到废纸篓，笔记还在")
    }
  }

  /// 正在翻译这本书的某一章：先停下，不然译文没处存
  private func stopTranslating(_ bookId: Int64, _ books: any BookService) async {
    guard let translation = env.translation, loggedStatus.contains(where: { $0.key.isChapter && $0.value == .running }),
      let chapters = try? await books.outline(bookId).chapters
    else { return }
    for c in chapters where loggedStatus[.chapter(c.id)] == .running { await translation.stop(.chapter(c.id)) }
  }
}

private extension ContentID {
  var isChapter: Bool { if case .chapter = self { true } else { false } }
}
