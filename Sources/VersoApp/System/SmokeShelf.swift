// make smoke-shelf：在库副本上走一遍书架，任何一项不过退出码 1。分三次启动：
// both = 有订阅、没有书的副本：导入（EPUB、TXT、重复、损坏）、书架首次出现、筛选、改状态、键盘、切换、删除，最后停在书架；
// restore = 接着同一个库重新启动：回到书架，再把书删光，侧栏变回原样；
// only = 空库：首次打开 → 只有书 → 删光后又是首次打开。
// 截图用系统的 screencapture 拍真实窗口（要屏幕录制权限，没有就只跳过截图），在 build/smoke-shelf/。

import AppKit
import VersoModels

enum SmokeShelf {
  private static var shelf: ShelfStore!
  private static var env: [String: String] { ProcessInfo.processInfo.environment }
  private static func file(_ name: String) -> URL { URL(filePath: env["VERSO_SMOKE_SHELF_BOOKS"] ?? "").appending(path: name) }

  static func run(_ app: AppStore, mode: String) async {
    shelf = app.shelf
    await Smoke.waitUntil { app.treeLoaded && app.shelf.loaded }
    switch mode {
    case "both": await both(app)
    case "restore": await restore(app)
    default: await only(app)
    }
    Smoke.exitIfFailed()
    exit(0)
  }

  // MARK: - 有订阅，没有书

  private static func both(_ app: AppStore) async {
    UserDefaults.standard.removePersistentDomain(forName: "local.verso.reader.smoke-shelf")
    await Smoke.waitUntil { app.list.loadedOnce }
    Smoke.check(app.hasSubscriptions && !app.hasBooks && app.showsSubscriptions && !app.showsWelcome && app.selection == .all, "没有书：侧栏和正文照旧")
    press("2", .command)
    await pause()
    Smoke.check(app.selection == .all, "没有书时 ⌘2 不起作用")
    if let id = app.list.rows.dropFirst(3).first?.id { app.list.select(id) }
    await Smoke.waitUntil { app.reader.article != nil }
    await shoot("1-没有书")
    await dropChecks(app)

    // 第一次：EPUB、TXT（两种分章）、同一本的副本、损坏的、不支持的
    shelf.importer.add(["长夜行船.epub", "旧城故事.txt", "雨夜札记.txt", "潮汐表.epub", "潮汐表 副本.epub", "损坏.epub", "订阅.opml"].map(file))
    await Smoke.waitUntil { !shelf.importer.parsing }
    let details = shelf.importer.rows.map(\.detail)
    Log.info("smoke-shelf：\(details)")
    Smoke.check(details.prefix(4) == ["顾南 · 24 章", "按章节标题分成 48 章", details[2], "林舟 · 12 章"], "EPUB 和有标题的 TXT 的章数")
    Smoke.check(details[2].hasPrefix("没有找到章节标题，已按长度分成"), "没有标题的 TXT 按长度分")
    Smoke.check(details[4] == "和「潮汐表.epub」是同一本", "同一批里重复")
    Smoke.check(shelf.importer.rows[5].failed && shelf.importer.rows[6].failed, "损坏的、不支持的说明原因")
    Smoke.check(shelf.importer.importCount == 4 && !app.hasBooks, "确认之前什么都不入库")
    await pause(0.6)
    await shoot("2-导入", sheet: true)
    shelf.importer.confirm()
    await Smoke.waitUntil { shelf.books.count == 4 && !shelf.importer.isOpen }
    Smoke.check(shelf.books.count == 4, "放进 4 本")
    Smoke.check(app.selection == .all && app.toast?.actionLabel == "去书架", "留在原来的文章上，提示可以去书架")
    Smoke.check(shelf.sidebar.count == 1 && shelf.sidebar[0].percent == nil, "侧栏出现书架，列着刚放进来的一本")
    await pause(0.6)
    await shoot("3-书架第一次出现")

    // 第二次：书架上已有；再加几本凑满一屏
    shelf.importer.add([file("潮汐表 副本.epub"), file("small-rooms.epub")] + (0..<5).map { file("more-\($0).epub") })
    await Smoke.waitUntil { !shelf.importer.parsing }
    Smoke.check(shelf.importer.rows[0].detail == "书架上已经有这本，还没开始" && shelf.importer.importCount == 6, "书架上已有的默认跳过")
    shelf.importer.setKeepBoth(shelf.importer.rows[0].id, true)
    await pause(0.6)
    await shoot("4-导入时已有同一本", sheet: true)
    shelf.importer.confirm()
    await Smoke.waitUntil { shelf.books.count == 11 && !shelf.importer.isOpen }
    Smoke.check(shelf.books.count { $0.title == "潮汐表" } == 2, "保留两份")
    await shelfPage(app)
  }

  private static func shelfPage(_ app: AppStore) async {
    let list = app.list.rows.map(\.id), article = app.reader.article?.id
    press("2", .command)
    await Smoke.waitUntil { app.selection == .shelf }
    Smoke.check(app.selection == .shelf, "⌘2 到书架")

    // 造进度和状态：读到中间、刚开始、读完
    await read(app, "长夜行船", chapter: 2, percent: 40)
    await read(app, "Small Rooms", chapter: 6, percent: 50)
    await read(app, "潮汐表", chapter: 4, percent: 30)
    for t in ["慢慢来", "雨夜札记"] { if let b = book(t) { app.setBookState(b.id, .finished) } }
    await Smoke.waitUntil { shelf.counts[.finished] == 2 && shelf.counts[.reading] == 3 }
    Smoke.check(shelf.counts == [.all: 11, .reading: 3, .unread: 6, .finished: 2], "筛选的本数 \(shelf.counts)")
    Smoke.check(shelf.resume?.title == "潮汐表" && shelf.resume?.detail.hasPrefix("第5章 · 本章还有约") == true, "上次读到：\(shelf.resume?.detail ?? "-")")
    Smoke.check(shelf.sidebar.map(\.title) == ["潮汐表", "Small Rooms", "长夜行船"], "侧栏列在读的：\(shelf.sidebar.map { "\($0.title) \($0.percent ?? "")" })")
    await dismissToast(app)
    await shoot("5-书架")
    dark(true)
    await shoot("6-书架深色")
    dark(false)

    for f in ShelfFilter.allCases.reversed() {
      shelf.filter = f
      Smoke.check(shelf.visible.count == shelf.counts[f] && shelf.visible.allSatisfy { f.includes($0.state) }, "筛选「\(f.title)」\(shelf.visible.count) 本")
      if f == .finished { await shoot("7-筛选读完") }
    }

    // 键盘：方向键走到，回车打开
    shelf.cursor = nil
    await arrows([125, 125, 124])
    let cursor = shelf.cursor
    Smoke.check(cursor == .book(shelf.visible[1].id), "方向键走到第二本（\(cursor.map { "\($0)" } ?? "没有光标")）")
    await shoot("8-键盘光标")

    // 走到最后一本，滚下去；去订阅再回来还在那儿
    await arrows([125, 125, 125, 125])
    let y = scrollY()
    app.showSubscriptions()
    await pause()
    app.showShelf()
    await pause()
    Smoke.check(y > 0 && abs(scrollY() - y) < 2, "切走再回来，书架停在原处（\(Int(y)) → \(Int(scrollY()))）")

    // 右键菜单里的几件事
    guard let b = book("长夜行船") else { return Smoke.fail("书不见了") }
    app.setBookState(b.id, .unread)
    await Smoke.waitUntil { shelf.book(b.id)?.state == .unread }
    Smoke.check(shelf.book(b.id)?.position != nil && !shelf.sidebar.contains { $0.id == b.id }, "暂时不读：侧栏不列了，位置还在")
    let before = shelf.book(b.id)?.position
    app.restartBook(b.id)
    await Smoke.waitUntil { shelf.book(b.id)?.state == .reading && shelf.book(b.id)?.percent == 0 }
    Smoke.check(shelf.book(b.id)?.percent == 0 && shelf.resume?.id == b.id, "从头开始读")
    await Smoke.waitUntil { app.bookReader?.chapter != nil && app.bookReader?.loading == false }
    Smoke.check(app.bookReader?.bookId == b.id && app.bookReader?.chapter?.index == 0, "从头开始读：打开了第一章")
    Smoke.check(app.toast?.actionLabel == "撤销", "从头开始读能撤销")
    app.runToastAction()
    await Smoke.waitUntil { app.bookReader?.loading == false && app.bookReader?.chapter?.id == before?.chapterId && shelf.book(b.id)?.position?.progress.percent == before?.progress.percent }
    Smoke.check(app.bookReader?.chapter?.id == before?.chapterId && shelf.book(b.id)?.position?.progress.percent == before?.progress.percent, "撤销：回到清掉之前读的地方（\(before?.chapterTitle ?? "-")，\(before?.progress.percent ?? -1)%）")
    app.leaveBook()
    await pause()
    Smoke.check(app.selection == .shelf && app.bookReader == nil, "从书架打开的，离开时回书架")

    shelf.confirmDelete = b
    await pause(0.6)
    await shoot("9-删除确认")
    app.deleteBook(b)
    await Smoke.waitUntil { shelf.book(b.id) == nil }
    Smoke.check((try? FileManager.default.contentsOfDirectory(atPath: env["VERSO_TRASH_DIR"] ?? ""))?.contains { $0.hasSuffix("长夜行船.epub") } == true, "删除：文件副本移到废纸篓")

    // 回到订阅：列表和文章都在原处
    await Smoke.waitUntil { KeyboardShortcuts.shared.mainWindow?.attachedSheet == nil }
    press("1", .command)
    await Smoke.waitUntil { app.selection == .all }
    await pause()
    Smoke.check(app.selection == .all && app.list.rows.map(\.id).starts(with: list) && app.reader.article?.id == article && article != nil, "⌘1 回到订阅，列表和文章没变（\(app.selection)，\(list.count) → \(app.list.rows.count) 篇）")
    app.showShelf()
    await pause()
  }

  // MARK: - 重新启动

  private static func restore(_ app: AppStore) async {
    Smoke.check(app.selection == .shelf && app.hasBooks, "重新启动后回到书架")
    app.showSubscriptions()
    await Smoke.waitUntil { app.list.loadedOnce }
    Smoke.check(!app.list.rows.isEmpty, "从书架启动后，切到订阅能取到列表（\(app.list.rows.count) 篇）")
    app.showShelf()
    for b in shelf.books { app.deleteBook(b) }
    await Smoke.waitUntil { shelf.books.isEmpty && app.selection != .shelf }
    Smoke.check(app.selection == .all && !app.hasBooks && app.showsSubscriptions && !app.showsWelcome, "书删光：书架消失，回到订阅")
  }

  // MARK: - 空库

  private static func only(_ app: AppStore) async {
    Smoke.check(app.showsWelcome && !app.showsSidebar, "空库：首次打开给两个选择")
    await shoot("10-首次打开")
    dark(true)
    await shoot("11-首次打开深色")
    dark(false)
    shelf.importer.add([file("潮汐表.epub"), file("small-rooms.epub")])
    await Smoke.waitUntil { shelf.importer.canImport }
    shelf.importer.confirm()
    await Smoke.waitUntil { app.selection == .shelf }
    Smoke.check(app.selection == .shelf && !app.showsWelcome && app.showsSidebar && !app.showsSubscriptions, "只有书：直接到书架，侧栏没有全部 / 未读 / 星标 / 订阅")
    await read(app, "潮汐表", chapter: 4, percent: 30)
    await dismissToast(app)
    await shoot("12-只有书")
    press("1", .command)
    await pause()
    Smoke.check(app.selection == .shelf, "没有订阅时 ⌘1 不起作用")
    for b in shelf.books { app.deleteBook(b) }
    await Smoke.waitUntil { app.showsWelcome }
    Smoke.check(app.showsWelcome, "书删光：又是首次打开")
  }

  // MARK: - 拖放

  /// 找到接文件的那层视图，用假的拖放信息走一遍
  private static func dropChecks(_ app: AppStore) async {
    guard let content = KeyboardShortcuts.shared.mainWindow?.contentView, let area = find(content) else { return Smoke.check(false, "窗口上没有接文件的视图") }
    Smoke.check(area.convert(area.bounds, to: nil).size == content.bounds.size, "接文件的范围是整个窗口")
    let hit = content.hitTest(NSPoint(x: content.bounds.midX, y: content.bounds.midY))
    Smoke.check(hit != nil && hit !== area, "不挡鼠标点击")
    let opml = FakeDrag([file("订阅.opml")])
    Smoke.check(area.draggingEntered(opml) == [] && shelf.dropNames == nil, "拖 OPML 不当成书")
    let drag = FakeDrag([file("长夜行船.epub")])
    Smoke.check(area.draggingEntered(drag) == .copy && shelf.dropNames == ["长夜行船.epub"], "拖着书进来有提示")
    await shoot("13-拖进窗口")
    area.draggingExited(drag)
    Smoke.check(shelf.dropNames == nil, "拖出去提示消失")
    Smoke.check(area.performDragOperation(drag) && shelf.importer.isOpen && shelf.importer.rows.count == 1, "松开进导入窗口")
    await Smoke.waitUntil { !shelf.importer.parsing }
    shelf.importer.cancel()
    await Smoke.waitUntil { KeyboardShortcuts.shared.mainWindow?.attachedSheet == nil }
    Smoke.check(!app.hasBooks && !shelf.importer.isOpen, "取消：什么都没放进去")
  }

  private static func find(_ v: NSView) -> BookDropNSView? {
    if let d = v as? BookDropNSView { return d }
    for s in v.subviews { if let d = find(s) { return d } }
    return nil
  }

  // MARK: - 小工具

  private static func scrollY() -> CGFloat {
    func probe(_ v: NSView) -> NSView? { v is ShelfScrollMemory.Probe ? v : v.subviews.lazy.compactMap(probe).first }
    return KeyboardShortcuts.shared.mainWindow?.contentView.flatMap(probe)?.enclosingScrollView?.contentView.bounds.minY ?? -1
  }

  private static func book(_ title: String) -> Book? { shelf.books.first { $0.title == title } }

  private static func read(_ app: AppStore, _ title: String, chapter: Int, percent: Double) async {
    guard let b = book(title), let books = app.env.books, let positions = app.env.positions, let o = try? await books.outline(b.id) else {
      return Smoke.fail("找不到《\(title)》")
    }
    let id = o.chapters[chapter].id
    try? await books.openChapter(id)
    try? await positions.saveProgress(.chapter(id), ReadingProgress(percent: percent))
    await Smoke.waitUntil { (shelf.book(b.id)?.percent ?? 0) > 1 }
  }

  private static func dismissToast(_ app: AppStore) async {
    app.dismissToast()
    await pause(0.4)
  }

  private static func pause(_ s: Double = 0.3) async { try? await Task.sleep(for: .seconds(s)) }

  private static func dark(_ on: Bool) { NSApp.appearance = NSAppearance(named: on ? .darkAqua : .aqua) }

  private static func arrows(_ codes: [UInt16]) async {
    let keys: [UInt16: Int] = [123: NSLeftArrowFunctionKey, 124: NSRightArrowFunctionKey, 125: NSDownArrowFunctionKey, 126: NSUpArrowFunctionKey]
    for c in codes {
      let s = keys[c].flatMap(UnicodeScalar.init).map { String(Character($0)) } ?? "\r"
      press(s, c == 36 ? [] : [.function, .numericPad], code: c)
      await pause(0.15)
    }
  }

  /// 走真实的事件分发（KeyboardShortcuts 的监视器、SwiftUI 的焦点）
  static func press(_ key: String, _ mods: NSEvent.ModifierFlags = [], code: UInt16 = 0) {
    guard let w = KeyboardShortcuts.shared.mainWindow,
      let e = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
        context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)
    else { return }
    NSApp.sendEvent(e)
  }

  private static func shoot(_ name: String, sheet: Bool = false) async {
    await pause(0.5)
    guard let w = KeyboardShortcuts.shared.mainWindow, let out = env["VERSO_SMOKE"] else { return }
    let path = URL(filePath: out).deletingLastPathComponent().appending(path: "\(name).png").path
    let p = Process()
    p.executableURL = URL(filePath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "-o", "-l\((sheet ? w.attachedSheet : nil)?.windowNumber ?? w.windowNumber)", path]
    try? p.run()
    await withCheckedContinuation { c in DispatchQueue.global().async { p.waitUntilExit(); c.resume() } }
    Log.info("smoke-shelf 截图：\(name) \(FileManager.default.fileExists(atPath: path) ? "已存" : "没拍到")")
  }
}

/// 只有剪贴板内容的拖放信息
private final class FakeDrag: NSObject, NSDraggingInfo {
  let draggingPasteboard = NSPasteboard(name: .init("verso-smoke-\(UUID().uuidString)"))
  init(_ urls: [URL]) {
    super.init()
    draggingPasteboard.clearContents()
    draggingPasteboard.writeObjects(urls as [NSURL])
  }
  var draggingDestinationWindow: NSWindow? { nil }
  var draggingSourceOperationMask: NSDragOperation { .copy }
  var draggingLocation: NSPoint { .zero }
  var draggedImageLocation: NSPoint { .zero }
  var draggedImage: NSImage? { nil }
  var draggingSource: Any? { nil }
  var draggingSequenceNumber: Int { 0 }
  func slideDraggedImage(to screenPoint: NSPoint) {}
  var draggingFormation: NSDraggingFormation = .default
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1
  func enumerateDraggingItems(
    options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
    using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
  var springLoadingHighlight: NSSpringLoadingHighlight { .none }
  func resetSpringLoading() {}
}
