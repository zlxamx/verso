// make smoke-books：电子书的整条主流程，各块界面接在一起走一遍。分两次启动：
// read = 没有书 → 导入 → 从提示条开始读 → 回到原来的文章 → 书架 → 划线、想法、翻译 → ⌘1 / ⌘2 → 笔记页 → 回到书里 → 书末注释 → 停在书里退出；
// restart = 回到书架、不自动打开书 → 接着读 → 读完 → 读着的时候删除 → 笔记还在，订阅照旧。
// perf = 只量一本大书的导入、打开、目录、换章。
// 各块自己的细节在 smoke-shelf、smoke-book-reader、smoke-book-notes 里。

import AppKit
import VersoModels

enum SmokeBooks {
  private typealias Reader = SmokeBookReader
  private static var env: [String: String] { ProcessInfo.processInfo.environment }

  static func run(_ app: AppStore, mode: String) async {
    KeyboardShortcuts.shared.mainWindow?.setContentSize(NSSize(width: 1280, height: 820))
    await Smoke.waitUntil { app.treeLoaded && app.shelf.loaded }
    // 这里按滚动版式走；双页的在 SmokeBookSpread
    app.updateSettings { $0.bookLayout = .scroll }
    do {
      switch mode {
      case "read": try await read(app)
      case "perf": try await perf(app)
      default: try await restart(app)
      }
    } catch {
      Smoke.fail("smoke-books：\(error)")
    }
    Smoke.exitIfFailed()
    exit(0)
  }

  private static func pause(_ ms: Int = 400) async { try? await Task.sleep(for: .milliseconds(ms)) }

  private static func opened(_ app: AppStore) async {
    await Smoke.waitUntil { app.bookReader?.chapter != nil && app.bookReader?.loading == false }
    await pause()
  }

  /// 书架、侧栏、顶栏、笔记页写的百分比是同一个数
  private static func samePercent(_ app: AppStore, _ id: Int64, _ when: String) async {
    guard let r = app.bookReader else { return Smoke.check(false, "\(when)：书没开着") }
    await r.flush()
    await Smoke.waitUntil { app.shelf.book(id).map(ShelfText.percent) == r.bookPercent }
    let shelf = app.shelf.book(id).map(ShelfText.percent) ?? -1
    Smoke.check(r.bookPercent == shelf && app.shelf.sidebar.first?.percent == "\(shelf)%", "\(when)：书里 \(r.bookPercent)%，书架 \(shelf)%，侧栏 \(app.shelf.sidebar.first?.percent ?? "-")")
  }

  // MARK: - 第一次启动

  private static func read(_ app: AppStore) async throws {
    UserDefaults.standard.removePersistentDomain(forName: "local.verso.reader.smoke-shelf")
    guard let books = app.env.books, let svc = app.env.notes else { return Smoke.fail("库没打开") }
    await Smoke.waitUntil { app.list.loadedOnce }
    Smoke.check(!app.hasBooks && app.selection == .all && app.showsSubscriptions && app.shelf.sidebar.isEmpty, "没有书：停在全部，侧栏没有书架")
    let rss = await Reader.leaveListScrolled(app)

    // 导入，从提示条开始读
    app.shelf.importer.add([URL(filePath: env["VERSO_SMOKE_BOOKS_FILE"] ?? "")])
    await Smoke.waitUntil { app.shelf.importer.canImport }
    Smoke.check(app.shelf.importer.rows.first?.detail == "A. Writer · 5 章", "书末注释不计章数：\(app.shelf.importer.rows.first?.detail ?? "-")")
    app.shelf.importer.confirm()
    await Smoke.waitUntil { app.toast?.actionLabel == "开始读" }
    app.runToastAction()
    await opened(app)
    guard let r = app.bookReader, let book = r.book else { return Smoke.fail("书没有打开") }
    let o = try await books.outline(book.id)
    Smoke.check(o.chapters.map(\.linear) == [true, true, true, true, true, false] && o.toc.last?.chapterId == o.chapters[5].id, "注释列在目录里，不算正文")
    Smoke.check(r.origin == .subscriptions, "从订阅这边打开的，左上角写「\(r.origin.title)」")
    SmokeShelf.press("1", .command)
    await pause()
    Smoke.check(app.bookReader == nil && !app.shelf.startsOnShelf, "侧栏打开的书，⌘1 收起；这时退出，下次停在订阅")
    app.openBook(book.id)
    await opened(app)
    Smoke.check(app.shelf.startsOnShelf, "读书时退出，下次停在书架")
    app.leaveBook()
    await pause()
    let back = await Reader.rssState(app)
    Smoke.check(back == rss && app.selection == .all, "离开书：文章、列表和正文的位置都和原来一样 \(rss) → \(back)")

    // 书架 → 读
    SmokeShelf.press("2", .command)
    await Smoke.waitUntil { app.selection == .shelf }
    Smoke.check(app.selection == .shelf && app.bookReader == nil, "⌘2 到书架（刚才是自己离开书的，不再打开它）")
    app.openBook(book.id)
    await opened(app)
    Smoke.check(app.bookReader?.origin == .shelf, "从书架打开")
    app.bookReader?.step(1)
    await Reader.shown(app, o.chapters[1].id)
    await Reader.scroll(app, to: 0.37)
    await samePercent(app, book.id, "读到第一章中间")

    edges(app)
    try await mark(app, svc, book)
    await translate(app)
    await sides(app, book, rss)
    try await notesPage(app, svc, book, o)
    await listedNotes(app, books, book, o)

    // 停在书里退出
    await app.flushBeforeQuit()
    let p = try await books.book(book.id).position
    Smoke.check(p?.chapterId == o.chapters[1].id && (p?.progress.percent ?? 0) > 20, "退出时停在第一章：\(p?.progress.percent ?? -1)")
  }

  /// 鼠标移动交给真的跟踪视图：靠近窗口顶部、底部才出现进度小字
  private static func edges(_ app: AppStore) {
    guard let r = app.bookReader, let window = KeyboardShortcuts.shared.mainWindow, let view = Reader.find(window.contentView, EdgeMouseTracker.TrackingView.self) else {
      return Smoke.check(false, "没有跟踪鼠标的视图")
    }
    func move(_ y: CGFloat) -> Bool {
      if let e = NSEvent.mouseEvent(
        with: .mouseMoved, location: view.convert(NSPoint(x: view.bounds.midX, y: y), to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
      { view.mouseMoved(with: e) }
      return r.progressVisible
    }
    let h = view.bounds.height
    Smoke.check([h / 2, 10, h / 2, h - 10, h / 2].map(move) == [false, true, false, true, false], "进度小字：平时没有，鼠标到窗口底部、顶部才出现")
  }

  // MARK: - 大书的速度（make book-ui-perf F=…）

  private static func perf(_ app: AppStore) async throws {
    guard let window = KeyboardShortcuts.shared.mainWindow, let books = app.env.books else { return Smoke.fail("没有窗口") }
    func ms(_ t: ContinuousClock.Instant) -> Double { (ContinuousClock.now - t) / .milliseconds(1) }
    func drawn(_ t: ContinuousClock.Instant) -> Double {
      window.contentView?.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      return ms(t)
    }
    func chapter(_ id: Int64?) async {
      while app.bookReader?.chapter == nil || app.bookReader?.loading == true || (id != nil && app.bookReader?.chapter?.id != id) {
        try? await Task.sleep(for: .milliseconds(1))
      }
    }
    var t = ContinuousClock.now
    app.shelf.importer.add([URL(filePath: env["VERSO_SMOKE_BOOKS_FILE"] ?? "")])
    while !app.shelf.importer.canImport, !app.shelf.importer.rows.contains(where: \.failed) { try? await Task.sleep(for: .milliseconds(2)) }
    let parse = ms(t)
    t = .now
    app.shelf.importer.confirm()
    while app.shelf.books.isEmpty { try? await Task.sleep(for: .milliseconds(1)) }
    let add = ms(t)
    let id = app.shelf.books[0].id
    t = .now
    app.openBook(id)
    await chapter(nil)
    let open = ms(t)
    guard let r = app.bookReader else { return Smoke.fail("没有打开") }
    let o = try await books.outline(id), main = o.chapters.filter(\.linear)
    await pause()
    t = .now
    r.toggleToc()
    let toc = drawn(t)
    await pause()
    t = .now
    for _ in 0..<50 {
      r.moveTocCursor(1)
      _ = drawn(t)
    }
    let cursor = ms(t) / 50
    r.closeToc()
    var turns: [Double] = []
    for _ in 0..<min(40, main.count - 1) {
      let next = main[main.firstIndex { $0.id == r.chapter?.id }! + 1].id
      t = .now
      r.step(1)
      await chapter(next)
      turns.append(ms(t))
      await pause(120)
    }
    t = .now
    if let last = r.tocRows.last(where: { !$0.isPart }) {
      r.openToc(last)
      await chapter(last.chapterId)
    }
    let far = ms(t)
    turns.sort()
    app.leaveBook()
    await pause()
    t = .now
    app.openBook(id)
    await chapter(nil)
    print(String(
      format: "《%@》%d 章 %d 字（界面里量）\n  解析预览 %.0f ms，确认到上架 %.0f ms\n  第一次打开 %.0f ms，再次打开 %.0f ms\n  呼出目录（%d 行）%.0f ms，上下键一步 %.1f ms\n  换章 %d 次：中位 %.0f ms，最长 %.0f ms；从目录跳到最后一章 %.0f ms\n  内存 %.0f MB",
      o.book.title, main.count, o.book.charCount, parse, add, open, ms(t), r.tocRows.count, toc, cursor, turns.count, turns[turns.count / 2], turns.last ?? 0, far,
      Smoke.footprintMB()))
  }

  private static func mark(_ app: AppStore, _ svc: any NoteService, _ book: Book) async throws {
    guard let r = app.bookReader else { return }
    let pick = "var s = getSelection(), g = document.createRange(), n = document.querySelectorAll('#verso-article p[data-block-id]')[i]; g.selectNodeContents(n); s.removeAllRanges(); s.addRange(g)"
    let before = await Reader.spot(app)
    for (i, thought) in [(14, ""), (15, "这一段要再读一遍。")] {
      _ = await Reader.js(app, pick, ["i": i])
      await Smoke.waitUntil { r.notes.selection != nil }
      if !thought.isEmpty {
        r.notes.toggleThought()
        r.notes.thought = thought
      }
      await r.notes.saveSelection(withThought: !thought.isEmpty)
      await Smoke.waitUntil { r.notes.selection == nil }
    }
    let list = try await svc.excerpts(forBook: book.uid)
    Smoke.check(list.map(\.note) == ["", "这一段要再读一遍。"], "划线、写想法")
    let after = await Reader.spot(app)
    Smoke.check(Reader.same(before, after), "划线时正文不动：\(before) → \(after)")
  }

  private static func translate(_ app: AppStore) async {
    guard let t = app.bookReader?.translation else { return }
    let before = await Reader.spot(app)
    t.translate()
    for _ in 0..<300 where t.status != .done { try? await Task.sleep(for: .milliseconds(100)) }
    await pause(700)
    let after = await Reader.spot(app)
    Smoke.check(t.status == .done && t.counts.done == t.counts.total, "翻译这一章：\(t.counts.done) / \(t.counts.total)")
    Smoke.check(Reader.same(before, after), "译文插进来，正在读的那段不动：\(before) → \(after)")
  }

  /// 读书途中 ⌘1 去订阅、⌘2 回来
  private static func sides(_ app: AppStore, _ book: Book, _ rss: (article: Int64?, listY: CGFloat, webY: Double)) async {
    await Reader.scroll(app, to: 0.5)
    // 行高是估的，重建以后绝对高度会变：看最上面是哪一篇、露出多少
    let top = app.list.topRow
    let before = await Reader.spot(app)
    SmokeShelf.press("1", .command)
    await Smoke.waitUntil { app.bookReader == nil && app.selection == .all }
    await Smoke.waitUntil { app.reader.loadingId == nil }
    await pause(900)
    let feeds = await Reader.rssState(app), now = app.list.topRow
    Smoke.check(app.selection == .all && feeds.article == rss.article && top != nil && now?.id == top?.id && abs((now?.offset ?? 999) - (top?.offset ?? 0)) < 2 && abs(feeds.webY - rss.webY) < 4, "读书途中 ⌘1：订阅停在原处 \(rss.webY)、\(top.map { "\($0)" } ?? "-") → \(feeds.webY)、\(now.map { "\($0)" } ?? "-")")
    SmokeShelf.press("2", .command)
    await opened(app)
    let after = await Reader.spot(app)
    Smoke.check(app.bookReader?.bookId == book.id && app.selection == .shelf && Reader.same(before, after), "⌘2 回到那本书的原处：\(before) → \(after)")
    await samePercent(app, book.id, "回来以后")
  }

  private static func notesPage(_ app: AppStore, _ svc: any NoteService, _ book: Book, _ o: BookOutline) async throws {
    let before = await Reader.spot(app)
    app.showBookNotes(uid: book.uid)
    await Smoke.waitUntil { app.notes.openedBook?.loaded == true && app.notes.excerpts.count == 2 }
    Smoke.check(app.bookReader == nil && app.selection == .notes && app.notes.openedBook?.uid == book.uid, "书里 → 笔记页：打开这本书的笔记")
    Smoke.check(app.notes.openedBook?.progress == "读到 \(app.shelf.book(book.id).map(ShelfText.percent) ?? -1)%", "笔记页也是同一个百分比：\(app.notes.openedBook?.progress ?? "-")")
    let e = app.notes.excerpts[1]
    app.jumpToSource(e)
    await opened(app)
    let visible = await Reader.js(app, "return Array.from(document.querySelectorAll('mark.verso-hl')).some(function (m) { var r = m.getBoundingClientRect(); return r.top >= 0 && r.bottom <= innerHeight })") as? Bool
    Smoke.check(app.bookReader?.origin == .notes && app.bookReader?.chapter?.id == o.chapters[1].id && visible == true, "回到书里：滚到那条摘录")
    Smoke.check(app.bookReader?.returnPoint != nil, "能回到刚才读的地方")
    app.leaveBook()
    await pause()
    Smoke.check(app.selection == .notes && app.notes.openedBook?.uid == book.uid, "从笔记来的，离开时回到这本书的笔记")
    SmokeShelf.press("2", .command)
    await Smoke.waitUntil { app.selection == .shelf }
    app.openBook(book.id)
    await opened(app)
    let after = await Reader.spot(app)
    Smoke.check(Reader.same(before, after), "看过笔记，读到的地方没变：\(before) → \(after)")
  }

  /// 目录里的「Notes」：能打开，不改读到哪
  private static func listedNotes(_ app: AppStore, _ books: any BookService, _ book: Book, _ o: BookOutline) async {
    guard let r = app.bookReader, let row = r.tocRows.last else { return Smoke.check(false, "没有目录") }
    let before = await Reader.spot(app), percent = r.bookPercent
    r.openToc(row)
    await Reader.shown(app, o.chapters[5].id)
    await r.flush()
    let at = try? await books.book(book.id).position?.chapterId
    Smoke.check(r.bookPercent == percent && at == o.chapters[1].id && r.returnPoint != nil, "从目录打开注释：进度不变，能返回")
    r.goBack()
    await Reader.shown(app, o.chapters[1].id)
    let after = await Reader.spot(app)
    Smoke.check(Reader.same(before, after), "返回原处：\(before) → \(after)")
  }

  // MARK: - 重新启动

  private static func restart(_ app: AppStore) async throws {
    guard let books = app.env.books, let svc = app.env.notes, let book = app.shelf.books.first else { return Smoke.fail("书不见了") }
    let o = try await books.outline(book.id)
    Smoke.check(app.selection == .shelf && app.bookReader == nil && app.shelf.resume?.id == book.id, "重新启动：回到书架，不自动打开书")
    app.openBook(book.id)
    await opened(app)
    Smoke.check(app.bookReader?.chapter?.id == o.chapters[1].id && app.bookReader?.chapterPercent ?? 0 > 20, "接着读：\(app.bookReader?.chapterPercent ?? -1)%")
    await samePercent(app, book.id, "重新打开")

    // 一直读到最后一章正文
    for c in o.chapters[2...4] {
      await Reader.scroll(app, to: 1)
      app.bookReader?.space(up: false, turn: true)
      await Reader.shown(app, c.id)
    }
    let end = await Reader.js(app, "return document.getElementById('verso-end').textContent") as? String ?? ""
    Smoke.check(end.contains("读完了") && end.contains("回到书架") && !end.contains("Notes"), "最后一章正文就是结尾：\(end)")
    // 一屏放得下：停 3 秒算读到末尾
    await pause(3300)
    await app.bookReader?.flush()
    await Smoke.waitUntil { app.shelf.book(book.id)?.state == .finished }
    Smoke.check(app.shelf.book(book.id)?.state == .finished && app.bookReader?.bookPercent == 100, "读完最后一章正文就算读完")

    // 读着的时候删掉（侧栏、书架的删除都走 deleteBook）
    app.deleteBook(book)
    Smoke.check(app.bookReader == nil, "删除正在读的书：先收起阅读视图")
    await Smoke.waitUntil { !app.hasBooks && app.selection != .shelf }
    Smoke.check(app.selection == .all && app.showsSubscriptions && !app.showsWelcome, "书删光：书架消失，回到订阅")
    SmokeShelf.press("2", .command)
    await pause()
    Smoke.check(app.selection == .all && app.bookReader == nil, "没有书了，⌘2 不起作用")
    await Smoke.waitUntil { app.list.loadedOnce && !app.list.rows.isEmpty }
    Smoke.check(!app.list.rows.isEmpty, "订阅的列表照常（\(app.list.rows.count) 篇）")
    let trash = try FileManager.default.contentsOfDirectory(atPath: env["VERSO_TRASH_DIR"] ?? "")
    let left = (try? FileManager.default.contentsOfDirectory(atPath: app.env.dataDir?.appending(path: "books").path ?? "")) ?? []
    Smoke.check(trash.contains { $0.hasSuffix("novel.epub") } && left.isEmpty, "文件副本进了废纸篓，书的目录是空的：\(left)")
    app.showBookNotes(uid: book.uid)
    await Smoke.waitUntil { app.notes.openedBook?.loaded == true && app.notes.excerpts.count == 2 }
    let kept = try await svc.excerpts(forBook: book.uid)
    Smoke.check(app.notes.openedBook?.isDeleted == true && kept.map(\.note) == ["", "这一段要再读一遍。"] && kept[0].book?.title == "Small Rooms", "笔记还在，写明书已删除")
  }
}
