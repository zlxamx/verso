// make smoke-book-notes：在库副本里导入现编的书、造摘录，把笔记页里书的部分走一遍（真实视图、真实按键），截浅色和深色图。
// 书删掉那一步先把副本文件删了再删书，不会往废纸篓里放东西。任何一项不过退出码 1。

import AppKit
import VersoModels

enum SmokeBookNotes {
  static func run(_ app: AppStore, dir: URL) async {
    guard let svc = app.env.notes, let books = app.env.books else { return Smoke.fail("库没打开") }
    let notes = app.notes
    do {
      // 1. 没有书的摘录：没有筛选，列表逐条
      let feedArticles = Array(app.list.rows.prefix(3))
      for (i, r) in feedArticles.enumerated() {
        _ = try await svc.createExcerpt(NewExcerpt(articleId: r.id, anchor: ExcerptAnchor(quoteText: "文章里的第 \(i + 1) 句：形状顺着手的习惯走，比尺寸更重要。"), note: i == 0 ? "先看结果，再看日志。" : ""))
      }
      app.select(.notes)
      await Smoke.waitUntil { notes.loadedOnce && !notes.excerpts.isEmpty }
      Smoke.check(!notes.hasBookExcerpts && notes.listItems == notes.excerptRows.map(NoteListItem.excerpt), "没有书的摘录：没有筛选，列表和原来一样")
      await snapshot(app, "0-no-books")

      // 2. 造书和摘录
      let tide = try await add(books, tideFile(dir)), rooms = try await add(books, dir.appending(path: "sample.epub"))
      let tideOutline = try await books.outline(tide.id)
      try await seedTide(svc, tideOutline)
      let one = try await books.outline(rooms.id).chapters[0]
      _ = try await svc.createExcerpt(NewExcerpt(source: .chapter(one.id), anchor: ExcerptAnchor(quoteText: "The sea has left, but not entirely."), quoteTranslated: "海走了，但没有全走。", blockIndex: 1))
      _ = try await svc.createExcerpt(NewExcerpt(articleId: feedArticles[0].id, anchor: ExcerptAnchor(quoteText: "空着的地方不是没做完，是留给眼睛休息的。")))
      try await books.openChapter(tideOutline.chapters[2].id)
      await notes.reload()
      let kinds = notes.listItems.prefix(3).map { if case .book(let r) = $0 { r.uid } else { "文章" } }
      Smoke.check(notes.hasBookExcerpts && kinds == ["文章", rooms.uid, tide.uid], "一本书一行，按最近一条和文章混排")
      await snapshot(app, "1-list")

      // 3. 筛选、搜书名 / 章名 / 作者
      await notes.setSourceFilter(.books)
      Smoke.check(notes.listItems.count == 2 && notes.selectedExcerpt == nil, "筛选「书」：只有两本书")
      await notes.setSourceFilter(.articles)
      Smoke.check(notes.listItems.allSatisfy { if case .excerpt = $0 { true } else { false } }, "筛选「文章」：没有书")
      await notes.setSourceFilter(.all)
      for q in ["潮汐表", "林舟", "渡口"] {
        notes.query = q
        await notes.reload()
        Smoke.check(notes.listItems.map(\.id) == [.book(tide.uid)], "搜「\(q)」找到这本书的摘录")
      }
      await snapshot(app, "2-search")
      notes.query = ""
      await notes.reload()

      if ProcessInfo.processInfo.environment["VERSO_SMOKE_CLICK"] == "1" { await clicks(app, rooms) }

      // 4. 键盘停到书上，↩ 打开
      while notes.focusedBook != tide.uid, notes.listItems.count > 1 {
        press(125)
        if notes.selectedId == nil, notes.focusedBook == nil { break }
      }
      Smoke.check(notes.focusedBook == tide.uid, "↓ 能停在书那一行")
      press(36)
      await Smoke.waitUntil { notes.openedBook?.loaded == true && !notes.excerpts.isEmpty }
      let b = notes.openedBook
      Smoke.check(b?.title == "潮汐表" && b?.author == "林舟" && b?.progress?.hasPrefix("读到") == true && b?.countText == "11 条摘录 · 4 章", "页头：\(b?.byline ?? "-")，\(b?.countText ?? "-")")
      Smoke.check(b.map { x in x.chapters.indices.compactMap(x.partHeading(before:)) } == ["第一部 涨潮", "第二部 平潮"], "章按「部」分开")
      await snapshot(app, "3-book")
      app.showBookNotes(uid: rooms.uid)
      await Smoke.waitUntil { notes.openedBook?.title == "Tide Tables" && notes.excerpts.count == 1 }
      Smoke.check(notes.openedBook?.coverURL != nil, "showBookNotes(uid:) 打开另一本，有封面")
      await snapshot(app, "4-cover")
      app.showBookNotes(uid: tide.uid)
      await Smoke.waitUntil { notes.excerpts.count == 11 }

      try await actions(app, svc, tide)
      try await jumpAndExport(app, svc, tide, dir)
      try await deleted(app, svc, books, tide, dir)
      try await speed(app, svc, books, dir)
    } catch {
      Smoke.fail("smoke-book-notes：\(error)")
    }
    Smoke.exitIfFailed()
    exit(0)
  }

  /// 真实鼠标点击（CLICK=1 才跑：窗口要在前台，会抢一两秒焦点，跑完还回去）
  private static func clicks(_ app: AppStore, _ rooms: Book) async {
    let notes = app.notes
    let before = NSWorkspace.shared.frontmostApplication
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
    await Smoke.waitUntil { window?.isKeyWindow == true }
    await click(498, 107)
    await Smoke.waitUntil { notes.sourceFilter == .books }
    Smoke.check(notes.sourceFilter == .books, "鼠标点「书」：筛选")
    await click(393, 107)
    await Smoke.waitUntil { notes.sourceFilter == .all }
    await layout()
    await click(506, 234)
    await Smoke.waitUntil { notes.openedBook?.loaded == true }
    Smoke.check(notes.openedBook?.uid == rooms.uid, "鼠标点书那一行：打开这本书")
    await layout()
    Smoke.check(notes.selectedId == nil, "刚打开时什么都没选")
    await click(860, 165)
    await Smoke.waitUntil { notes.selectedId != nil }
    Smoke.check(notes.selectedId != nil && notes.selectedId == notes.excerpts.first?.id, "鼠标点一条：选中并展开")
    before?.activate()
    await notes.closeBook()
    await layout()
  }

  /// 5. 在书里改一条：选中、写想法、换颜色、关联、升级、回来
  private static func actions(_ app: AppStore, _ svc: any NoteService, _ tide: Book) async throws {
    let notes = app.notes
    press(125)
    let first = notes.excerpts[0].id
    Smoke.check(notes.selectedId == first, "↓ 选中第一条")
    await layout()
    press(36)
    await Smoke.waitUntil { editor() != nil && editor()?.window?.firstResponder === editor() }
    guard let tv = editor(), tv.window?.firstResponder === tv else { return Smoke.fail("↩ 没有进想法输入框") }
    tv.insertText("想法是在这里写的。", replacementRange: tv.selectedRange())
    await notes.noteSaver.settle()
    Smoke.check(try await svc.excerpt(first).note.contains("想法是在这里写的。"), "想法直接写，自动保存")
    press(53)
    Smoke.check(notes.selectedId == first && !(tv.window?.firstResponder is CardTextView), "Esc 先离开输入框")
    if let e = notes.selectedExcerpt { await notes.setColor(e, .pink) }
    let card = try await svc.createCard(title: "SBN 潮汐 \(Int(Date().timeIntervalSince1970))", body: "正文", excerptId: nil)
    if let e = notes.selectedExcerpt { await notes.link(e, to: CardRef(id: card.id, title: card.title)) }
    let e = try await svc.excerpt(first)
    Smoke.check(e.color == .pink && e.cards.map(\.id) == [card.id], "换颜色、关联卡片")
    app.dismissToast()
    await snapshot(app, "5-selected")
    await notes.showCard(card.id)
    await Smoke.waitUntil { notes.cardDetail?.id == card.id }
    await snapshot(app, "6-card-source")
    app.showBookNotes(uid: tide.uid)
    await Smoke.waitUntil { notes.excerpts.count == 11 }

    notes.select(notes.excerpts[1].id)
    let second = notes.excerpts[1]
    await notes.upgradeToCard(second)
    Smoke.check(notes.segment == .cards && notes.upgradeOrigin?.bookUid == tide.uid, "升级为卡片，进卡片编辑")
    await notes.undo()
    Smoke.check(notes.openedBook?.uid == tide.uid && notes.selectedId == second.id && notes.selectedExcerpt?.note == second.note, "撤销升级：回到这本书的这一条，想法还在")
    app.dismissToast()

    // 纯高亮直接删，能撤销，位置不变
    if let plain = notes.excerpts.first(where: { $0.note.isEmpty && $0.cards.isEmpty }), let i = notes.excerpts.firstIndex(of: plain) {
      await notes.requestDelete(plain)
      Smoke.check(notes.excerpts.count == 10, "删除一条")
      await notes.undo()
      Smoke.check(notes.excerpts.count == 11 && notes.excerpts[i].anchor == plain.anchor, "撤销删除：回到原来的位置")
    }
    app.dismissToast()
  }

  /// 6. 按章跳转、回到书里、导出
  private static func jumpAndExport(_ app: AppStore, _ svc: any NoteService, _ tide: Book, _ dir: URL) async throws {
    let notes = app.notes
    notes.select(nil)
    guard let b = notes.openedBook, let third = b.chapters.dropFirst(2).first else { return Smoke.fail("章不够") }
    notes.jumpToChapter(third.index)
    await layout()
    Smoke.check((flow()?.contentView.bounds.minY ?? 0) > 100 && notes.activeChapter == third.index, "点一章：右栏滚过去，左栏标出这一章")
    await snapshot(app, "7-chapter")

    guard let e = notes.excerpts.last, let chapterId = e.book?.chapterId else { return Smoke.fail("没有章 id") }
    Smoke.check(NotesStore.sourceJump(e) == .book(tide.id, chapterId: chapterId), "「回到书里」给出书、章和摘录")

    let file = dir.appending(path: "潮汐表.md")
    await app.exportBookMarkdown(tide.uid, to: file)
    app.dismissToast()
    let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    let heads = text.split(separator: "\n").filter { $0.hasPrefix("## ") }.map(String.init)
    Smoke.check(heads == b.chapters.map { "## " + $0.title } && text.contains("author: \"林舟\"") && text.contains("excerpts: 11"), "导出一个文件，按章分标题：\(heads.joined(separator: "、"))")
  }

  /// 7. 书删掉：笔记完整，说明「这本书已删除」，不能回到书里
  private static func deleted(_ app: AppStore, _ svc: any NoteService, _ books: any BookService, _ tide: Book, _ dir: URL) async throws {
    let notes = app.notes
    try FileManager.default.removeItem(at: dir.appending(path: "books/\(tide.uid)/\(tide.fileName)"))
    try await books.delete(tide.id)
    await notes.reload()
    let b = notes.openedBook
    Smoke.check(b?.isDeleted == true && b?.byline == "林舟 · 这本书已删除" && notes.excerpts.count == 11, "书删掉后笔记都在：\(b?.byline ?? "-")")
    Smoke.check(notes.excerpts.allSatisfy { NotesStore.sourceJump($0) == .bookDeleted }, "不提供回到书里")
    notes.select(notes.excerpts[2].id)
    await snapshot(app, "8-deleted")
    let file = dir.appending(path: "已删除的书.md")
    await app.exportBookMarkdown(tide.uid, to: file)
    app.dismissToast()
    Smoke.check(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)), "书删掉后仍能导出")
    press(53)
    press(53)
    await Smoke.waitUntil { notes.openedBook == nil && notes.loadedOnce }
    Smoke.check(notes.focusedBook == tide.uid, "Esc 回到列表，停在这本书上")
    await snapshot(app, "9-back")
  }

  /// 8. 一本书 500 条：打开、按章跳转、逐屏滚动
  private static func speed(_ app: AppStore, _ svc: any NoteService, _ books: any BookService, _ dir: URL) async throws {
    let notes = app.notes
    let big = try await add(books, dir.appending(path: "big.txt"))
    let chapters = try await books.outline(big.id).chapters
    let long = "这一句是现编的，说的是潮水和码头，长短不一，好让每一行的高度都不同。"
    for i in 0..<500 {
      _ = try await svc.createExcerpt(
        NewExcerpt(
          source: .chapter(chapters[i / 5].id), anchor: ExcerptAnchor(quoteText: "第 \(i) 句。" + String(repeating: long, count: 1 + i % 4)),
          quoteTranslated: i % 3 == 0 ? "Sentence \(i) about the tide." : nil, note: i % 2 == 0 ? "想法 \(i)" : "",
          color: HighlightColor.allCases[i % 4], blockIndex: i % 5))
    }
    await notes.reload()
    try? await Task.sleep(for: .milliseconds(500))
    Smoke.check(notes.listItems.filter { $0.id == .book(big.uid) }.count == 1, "500 条在列表里只占一行")
    let t0 = ContinuousClock.now
    await notes.openListedBook(big.uid)
    let loaded = ms(t0)
    draw()
    let shown = ms(t0)
    Smoke.check(notes.excerpts.count == 500 && shown < 1000, String(format: "500 条打开：读库 %.0f ms，画出来共 %.0f ms", loaded, shown))
    try? await Task.sleep(for: .milliseconds(500))

    guard let scroll = flow() else { return Smoke.fail("找不到右栏的滚动视图") }
    var frames: [Double] = []
    for _ in 0..<150 {
      let t = ContinuousClock.now
      let y = scroll.contentView.bounds.minY + 240
      scroll.contentView.scroll(to: NSPoint(x: 0, y: min(y, max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height))))
      scroll.reflectScrolledClipView(scroll.contentView)
      draw()
      frames.append(ms(t))
      try? await Task.sleep(for: .milliseconds(8))
    }
    frames.sort()
    Smoke.check(frames[142] < 50, String(format: "500 条滚动 150 步（每步 240pt）：平均 %.1f ms，P95 %.1f ms，最慢 %.1f ms", frames.reduce(0, +) / 150, frames[142], frames[149]))
    let at = notes.activeChapter
    Smoke.check((at ?? 0) > 3, "滚动时左栏跟着标出正看着的章（第 \(at ?? -1) 章）")

    let t1 = ContinuousClock.now
    notes.jumpToChapter(chapters[90].index)
    draw()
    let jump = ms(t1)
    try? await Task.sleep(for: .milliseconds(500))
    Smoke.check(notes.activeChapter == chapters[90].index, String(format: "跳到第 91 章 %.0f ms", jump))
    await snapshot(app, "a-500")
    if let e = notes.excerpts.first(where: { $0.book?.chapterIndex == chapters[90].index }) {
      let t2 = ContinuousClock.now
      notes.select(e.id)
      draw()
      Smoke.check(true, String(format: "点开一条 %.0f ms", ms(t2)))
      let t3 = ContinuousClock.now
      await notes.setColor(e, .green)
      draw()
      Smoke.check(true, String(format: "换颜色（写库 + 重读 500 条 + 重画）%.0f ms", ms(t3)))
    }
    // 长列表里从书回来：停在的那本书要看得见
    let first = app.list.rows[0].id
    for i in 0..<40 { _ = try await svc.createExcerpt(NewExcerpt(articleId: first, anchor: ExcerptAnchor(quoteText: "后来的第 \(i) 句。"))) }
    await notes.closeBook()
    await layout()
    let list = views(window?.contentView).compactMap { $0 as? NSScrollView }.first { $0.frame.width < 400 && ($0.documentView?.frame.height ?? 0) > 2500 }
    Smoke.check(notes.focusedBook == big.uid && (list?.contentView.bounds.minY ?? 0) > 1500, "从书回到长列表：滚到这本书那一行（\(Int(list?.contentView.bounds.minY ?? -1))）")
    Log.info(String(format: "smoke 内存：500 条打开并滚动后 %.0f MB", Smoke.footprintMB()))
  }

  // MARK: - 造数据

  private static func add(_ books: any BookService, _ url: URL) async throws -> Book {
    for await item in books.previewImport([url]) {
      if case .added(let b) = try await books.importBook(item, keepBoth: true) { return b }
    }
    throw VersoError(.internal, "没有导入成功：\(url.lastPathComponent)")
  }

  private static func tideFile(_ dir: URL) throws -> URL {
    let body = String(repeating: "　　这一段是现编的，说的是潮水、码头和一封没有寄出的信，写得很平常。\n", count: 40)
    let text = "第一部 涨潮\n" + ["第一章 潮汐表", "第二章 渡口", "第三章 没有名字的岛"].map { "\($0)\n\(body)" }.joined()
      + "第二部 平潮\n" + ["第四章 码头上的人", "第五章 两封没寄出的信"].map { "\($0)\n\(body)" }.joined()
    let url = dir.appending(path: "《潮汐表》作者：林舟.txt")
    try Data(text.utf8).write(to: url)
    return url
  }

  private static func seedTide(_ svc: any NoteService, _ o: BookOutline) async throws {
    let main = o.chapters.filter(\.linear)
    guard main.count == 5 else { throw VersoError(.internal, "章数不对：\(main.map(\.title))") }
    // 第三章没有摘录；故意不按章的先后存
    let all: [(Int, String, String?, String, HighlightColor)] = [
      (4, "信写好以后，她才发现自己并不想让他知道。", nil, "两封信都没寄，可能是同一个原因。", .yellow),
      (4, "没有寄出的信，也算说过了。", nil, "", .yellow), (4, "他把信封对着灯看了很久，里面的字是反的，反而好懂一些。", nil, "", .green),
      (0, "The tide keeps its own calendar.\n\nNobody in town owned a copy.", "潮水有自己的日历。\n\n镇上没有人有一份。", "", .yellow),
      (0, "一年只有几回，海会退到平时看不见的地方，把沉了很久的东西还给岸上。", nil, "", .green),
      (1, "渡口不收钱，只收一句话。", nil, "和第五章对照着看。", .blue), (1, "通到对面。", nil, "", .yellow), (1, "船开了，岸才慢慢往后退。", nil, "", .pink),
      (3, "码头上的人都在等同一条船，只是各等各的。", nil, "", .yellow), (3, "绳子一松，水声就近了。", nil, "", .blue),
      (0, "海走了，但没有全走。", nil, "全书的意思大概都在这一句里。", .yellow),
    ]
    for (i, x) in all.enumerated() {
      _ = try await svc.createExcerpt(
        NewExcerpt(source: .chapter(main[x.0].id), anchor: ExcerptAnchor(quoteText: x.1), quoteTranslated: x.2, note: x.3, color: x.4, blockIndex: i))
    }
  }

  // MARK: - 辅助

  private static var window: NSWindow? { KeyboardShortcuts.shared.mainWindow }

  private static func views(_ v: NSView?) -> [NSView] { v.map { [$0] + $0.subviews.flatMap(views) } ?? [] }

  private static func editor() -> CardTextView? {
    views(window?.contentView).compactMap { $0 as? CardTextView }.first { $0.identifier?.rawValue == "verso.excerptNote" }
  }

  /// 右栏的滚动视图：最宽的那个
  private static func flow() -> NSScrollView? {
    views(window?.contentView).compactMap { $0 as? NSScrollView }.max { $0.frame.width < $1.frame.width }
  }

  private static func ms(_ t: ContinuousClock.Instant) -> Double {
    let d = (ContinuousClock.now - t).components
    return Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15
  }

  private static func draw() {
    window?.contentView?.layoutSubtreeIfNeeded()
    window?.displayIfNeeded()
    CATransaction.flush()
  }

  private static func layout() async {
    for _ in 0..<3 {
      draw()
      try? await Task.sleep(for: .milliseconds(150))
    }
  }

  private static func press(_ code: UInt16) {
    guard let w = window,
      let e = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)
    else { return Smoke.fail("造不出按键") }
    NSApp.sendEvent(e)
  }

  /// 窗口内容里从左上角算的一点
  private static func click(_ x: CGFloat, _ y: CGFloat) async {
    guard let w = window, let h = w.contentView?.bounds.height else { return }
    for (i, type) in [NSEvent.EventType.leftMouseDown, .leftMouseUp].enumerated() {
      if let e = NSEvent.mouseEvent(
        with: type, location: NSPoint(x: x, y: h - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime + Double(i) * 0.02,
        windowNumber: w.windowNumber, context: nil, eventNumber: i, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
      try? await Task.sleep(for: .milliseconds(80))
    }
  }

  /// 浅色、深色各一张
  private static func snapshot(_ app: AppStore, _ name: String) async {
    guard let out = ProcessInfo.processInfo.environment["VERSO_SMOKE"] else { return }
    let before = NSApp.appearance
    for (scheme, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      NSApp.appearance = NSAppearance(named: look)
      await layout()
      _ = await Smoke.snapshot(app: app, output: out.replacingOccurrences(of: ".png", with: "-\(name)-\(scheme).png"))
    }
    NSApp.appearance = before
    await layout()
  }
}
