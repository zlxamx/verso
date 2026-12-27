// make smoke-book-spread：双页版式在真的窗口和 WebKit 里走一遍。书由 make-book.py spread-zh / spread-en 生成，翻译用本地模拟接口。
// 中文：分页、翻页（真按键、造出来的触控板手势）、章的头尾、位置、划线、注释；英文：左原文右译文；很长的一章：量速度。

import AppKit
import VersoModels
import WebKit

enum SmokeBookSpread {
  private typealias Reader = SmokeBookReader
  private static let size = NSSize(width: 1440, height: 900)

  static func run(_ app: AppStore, dir: URL) async {
    guard let books = app.env.books, let window = KeyboardShortcuts.shared.mainWindow else { return Smoke.fail("库没打开或没有窗口") }
    let hints = UserDefaults.standard.integer(forKey: FocusStore.hintKey)
    window.setContentSize(size)
    await Smoke.waitUntil { app.treeLoaded && app.shelf.loaded }
    do {
      let zh = try await add(books, dir.appending(path: "zh.epub")), en = try await add(books, dir.appending(path: "en.epub"))
      let o = try await books.outline(zh.id)
      // 两部分各开一个进程同时跑
      if ProcessInfo.processInfo.environment["VERSO_SMOKE_PART"] == "zh" {
        try await layout(app, zh, o, window)
        await turning(app, o)
        try await keepsPlace(app, books, zh, o, window)
      } else {
        app.updateSettings { $0.bookLayout = .spread }
        app.openBook(zh.id)
        await Smoke.waitUntil { app.bookReader?.pages != nil && app.bookReader?.loading == false }
        try await notes(app, zh, o)
        await long(app, o, window)
        try await facing(app, en, try await books.outline(en.id), window)
      }
    } catch {
      Smoke.fail("\(error)")
    }
    UserDefaults.standard.set(hints, forKey: FocusStore.hintKey)
    Smoke.exitIfFailed()
    exit(0)
  }

  // MARK: - 工具

  private static func add(_ books: any BookService, _ url: URL) async throws -> Book {
    var item: BookImportItem?
    for await i in books.previewImport([url]) { item = i }
    guard let item, case .added(let book) = try await books.importBook(item, keepBoth: true) else { throw VersoError(.validation, "没有导入成功") }
    return book
  }

  private static func reader(_ app: AppStore) -> BookReaderStore { app.bookReader! }
  private static func pause(_ ms: Int = 350) async { try? await Task.sleep(for: .milliseconds(ms)) }

  @discardableResult
  private static func js(_ app: AppStore, _ code: String, _ args: [String: Any] = [:]) async -> [String: Any] {
    await Reader.js(app, helpers + code, args) as? [String: Any] ?? [:]
  }

  /// 眼前的页框、每行文字的位置
  private static let helpers = """
    var page = document.getElementById('verso-page').getBoundingClientRect(), root = document.getElementById('verso-article')
    var css = getComputedStyle(document.documentElement), line = parseFloat(css.getPropertyValue('--pg-line'))
    var near = function (r) { return r.left >= page.left - 1 && r.right <= page.right + 1 && r.width > 0 }
    var rects = function (n) { var g = document.createRange(); g.selectNodeContents(n); return Array.from(g.getClientRects()) }
    var shown = Array.from(root.querySelectorAll('[data-block-id]')).filter(function (e) { return Array.from(e.getClientRects()).some(near) })
    var first = shown[0] ? shown[0].getAttribute('data-block-id') : '-'

    """

  /// 眼前第一段和它露出来的第一行离页顶多远
  private static func spot(_ app: AppStore) async -> String { await js(app, "return { id: first }")["id"] as? String ?? "-" }
  private static func shows(_ app: AppStore, _ id: String) async -> Bool {
    await js(app, "return { on: shown.some(function (e) { return e.getAttribute('data-block-id') === id }) }", ["id": id])["on"] as? Bool ?? false
  }

  private static func setLayout(_ app: AppStore, _ l: BookLayout) async {
    app.updateSettings { $0.bookLayout = l }
    await Smoke.waitUntil { (app.bookReader?.pages != nil) == (l == .spread) }
    await pause()
  }

  private static func press(_ key: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []) async {
    SmokeShelf.press(key, mods, code: code)
    await pause(320)
  }

  /// 触控板的一次手势：按下、移动、松手、惯性
  private static func swipe(_ app: AppStore, dx: Double, dy: Double = 0) async {
    guard let web = reader(app).bridge?.webView else { return }
    func send(_ x: Double, _ y: Double, phase: Int64, momentum: Int64) {
      guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0) else { return }
      e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
      e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
      e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
      if let ns = NSEvent(cgEvent: e) { web.scrollWheel(with: ns) }
    }
    send(0, 0, phase: 1, momentum: 0)
    for _ in 0..<12 { send(dx / 12, dy / 12, phase: 2, momentum: 0) }
    send(0, 0, phase: 4, momentum: 0)
    for i in 0..<30 { send(dx / Double(4 + i), dy / Double(4 + i), phase: 0, momentum: i == 0 ? 1 : 2) }
    send(0, 0, phase: 0, momentum: 3)
    await pause(320)
  }

  /// 浅色、深色各拍一张真窗口；没有录屏权限时退回普通截图
  private static func snap(_ app: AppStore, _ name: String) async {
    guard let out = app.env.smokePath, let window = KeyboardShortcuts.shared.mainWindow else { return }
    for (scheme, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      NSApp.appearance = NSAppearance(named: look)
      await pause(300)
      let path = URL(filePath: out).deletingLastPathComponent().appending(path: "\(name)-\(scheme).png").path
      let p = Process()
      p.executableURL = URL(filePath: "/usr/sbin/screencapture")
      p.arguments = ["-x", "-o", "-l\(window.windowNumber)", path]
      try? p.run()
      while p.isRunning { await pause(30) }
      if !FileManager.default.fileExists(atPath: path) { _ = await Smoke.snapshot(app: app, output: path) }
    }
    NSApp.appearance = NSAppearance(named: .aqua)
    await pause(150)
  }

  /// 真的点开「⋯」，拍下弹出的菜单
  private static func snapMenu(_ app: AppStore) async {
    guard let out = app.env.smokePath, let window = KeyboardShortcuts.shared.mainWindow, let content = window.contentView else { return }
    let path = URL(filePath: out).deletingLastPathComponent().appending(path: "menu-light.png").path
    var titles: [String] = []
    // 菜单开着时主线程在它自己的循环里，用 common 模式的计时器
    let timer = Timer(timeInterval: 0.6, repeats: false) { _ in
      MainActor.assumeIsolated {
        let own = Int(ProcessInfo.processInfo.processIdentifier)
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let menu = list.first { $0[kCGWindowOwnerPID as String] as? Int == own && ($0[kCGWindowLayer as String] as? Int ?? 0) >= 101 }
        if let id = menu?[kCGWindowNumber as String] as? Int {
          let p = Process()
          p.executableURL = URL(filePath: "/usr/sbin/screencapture")
          p.arguments = ["-x", "-o", "-l\(id)", path]
          try? p.run()
          p.waitUntilExit()
        }
        opened?.cancelTrackingWithoutAnimation()
      }
    }
    let watch = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
      nonisolated(unsafe) let menu = n.object as? NSMenu
      MainActor.assumeIsolated { opened = menu }
    }
    RunLoop.main.add(timer, forMode: .common)
    let at = NSPoint(x: content.bounds.width - 29, y: content.bounds.height - 26)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
        NSApp.postEvent(e, atStart: false)
      }
    }
    await pause(1200)
    NotificationCenter.default.removeObserver(watch)
    titles = opened?.items.map { ($0.state == .on ? "✓" : "") + $0.title } ?? []
    opened = nil
    Smoke.check(titles.contains("版式") && titles.contains("滚动") && titles.contains("✓双页"), "「⋯」菜单里选版式：\(titles)")
  }
  private static var opened: NSMenu?

  // MARK: - 中文

  private static func layout(_ app: AppStore, _ book: Book, _ o: BookOutline, _ window: NSWindow) async throws {
    app.openBook(book.id)
    await Reader.shown(app, o.chapters[0].id)
    Smoke.check(app.settings.bookLayout == .scroll && reader(app).pages == nil, "默认是滚动")
    await Reader.scroll(app, to: 0.3)
    let before = await Reader.spot(app).id
    await setLayout(app, .spread)
    let there = await shows(app, before)
    Smoke.check(there, "换成双页：正在读的那段 \(before) 还在眼前")
    await snap(app, "odd-blocks")
    await snapMenu(app)
    // 逐页看完整章：行都在网格上、图不切开、标题不单独留在页底
    let whole = await js(
      app, """
        var flow = document.getElementById('verso-flow').getBoundingClientRect(), off = 0, n = 0, where = '', T = root.querySelector('table')
        var step = parseFloat(css.getPropertyValue('--pg-page')) + parseFloat(css.getPropertyValue('--pg-gap')), H = page.height
        root.querySelectorAll('p[data-block-id], li[data-block-id]').forEach(function (p) {
          if (p.closest('table')) return
          Array.from(p.getClientRects()).forEach(function (r) { n++; var y = (r.top - page.top) / line; if (Math.abs(y - Math.round(y)) > 0.06) { off++; if (!where) where = p.getAttribute('data-block-id') + ' ' + y.toFixed(2) } })
        })
        var imgs = Array.from(root.querySelectorAll('img')).map(function (i) { return { parts: i.getClientRects().length, h: i.getBoundingClientRect().height } })
        var alone = Array.from(root.querySelectorAll('h1, h2')).filter(function (h) {
          return h.nextElementSibling && Math.floor((h.getBoundingClientRect().left - flow.left + 1) / step) !== Math.floor((h.nextElementSibling.getClientRects()[0].left - flow.left + 1) / step)
        }).length
        var p = getComputedStyle(root.querySelector('p[data-block-id]')), li = getComputedStyle(root.querySelector('li'))
        var wide = Array.from(root.querySelectorAll('pre, table, blockquote')).filter(function (e) { return e.scrollWidth > parseFloat(css.getPropertyValue('--pg-page')) + 1 }).length
        return { off: off, where: where + ' 表高 ' + T.getBoundingClientRect().height + ' 补 ' + T.style.getPropertyValue('--pg-rest'), n: n, imgs: imgs.length, cut: imgs.filter(function (i) { return i.parts !== 1 || i.h > H + 1 || i.h < 20 }).length, alone: alone,
          indent: parseFloat(p.textIndent) / parseFloat(p.fontSize), align: p.textAlign, gap: p.marginTop, li: li.textIndent, wide: wide, line: line, H: H }
        """)
    func num(_ d: [String: Any], _ k: String) -> Double { (d[k] as? NSNumber)?.doubleValue ?? .nan }
    Smoke.check(num(whole, "off") == 0 && num(whole, "n") > 50, "左右行对齐：\(num(whole, "n")) 处都在行格上，差的 \(num(whole, "off"))（\(whole["where"] ?? "")）")
    Smoke.check(num(whole, "imgs") == 2 && num(whole, "cut") == 0, "图不超过一页、不切开")
    Smoke.check(num(whole, "alone") == 0, "标题不单独留在页底")
    Smoke.check(num(whole, "indent") == 2 && whole["gap"] as? String == "0px" && whole["li"] as? String == "0px" && whole["align"] as? String == "justify" && num(whole, "wide") == 0, "段首缩进两字、段间不空；列表不缩进；表格和代码不出页：\(whole)")
    let r = reader(app)
    r.mouseMoved(fromTop: 400, fromBottom: 400, fromSide: 40)
    let text = r.pages?.text ?? "-"
    Smoke.check(r.progressVisible && text.contains("–") && text.contains("共"), "鼠标靠近左右边：页码和翻页按钮出现，「\(text)」")
    await snap(app, "main")
    r.mouseMoved(fromTop: 400, fromBottom: 400, fromSide: 400)
    Smoke.check(!r.progressVisible, "移开就收")
    await snap(app, "quiet")
    await setLayout(app, .scroll)
    let back = await js(app, "var h = innerHeight; return { on: Array.from(root.querySelectorAll('[data-block-id]')).some(function (e) { var b = e.getBoundingClientRect(); return e.getAttribute('data-block-id') === id && b.bottom > 0 && b.top < h }), y: scrollY }", ["id": before])
    Smoke.check(back["on"] as? Bool == true, "换回滚动：还是那一段（滚到 \(num(back, "y"))）")
    await setLayout(app, .spread)
  }

  private static func turning(_ app: AppStore, _ o: BookOutline) async {
    let r = reader(app)
    await r.page.goTo(nil)
    await pause()
    func first() -> Int { r.pages?.first ?? -1 }
    Smoke.check(first() == 1 && r.pages?.last == 2, "从第 1–2 页开始")
    let web = r.bridge!.webView
    web.window?.makeFirstResponder(web)
    var path: [Int] = []
    for (key, code, mods) in [(" ", 49, []), ("\u{F703}", 124, []), ("\u{F72D}", 121, []), (" ", 49, .shift), ("\u{F702}", 123, []), ("\u{F72C}", 116, [])] as [(String, UInt16, NSEvent.ModifierFlags)] {
      await press(key, code, mods)
      path.append(first())
    }
    Smoke.check(path == [3, 5, 7, 5, 3, 1], "空格、→、PageDown 往后，⇧空格、←、PageUp 往回：\(path)")
    await swipe(app, dx: -260)
    let one = first()
    await swipe(app, dx: 0, dy: -400)
    let two = first()
    await swipe(app, dx: 300)
    Smoke.check(one == 3 && two == 5 && first() == 3, "触控板一次手势翻一次，惯性不连翻：\(one) \(two) \(first())")
    // 旁白、查找把后面的内容滚出来
    await js(app, "root.querySelectorAll('h2')[1].scrollIntoView({ inline: 'nearest', block: 'nearest' }); return {}")
    await pause()
    let revealed = await js(app, "return { on: near(root.querySelectorAll('h2')[1].getClientRects()[0]), x: document.getElementById('verso-page').scrollLeft }")
    Smoke.check(revealed["on"] as? Bool == true && revealed["x"] as? Int == 0, "系统要露出后面的内容时跟着翻到那一页")
    // 章末
    await r.page.goTo(.init(ReadingProgress(percent: 100)))
    await pause()
    while let p = r.pages, p.last < p.total { await press("\u{F703}", 124) }
    let end = await js(app, "var b = document.querySelector('.verso-end-next').getBoundingClientRect(); return { on: near(b) }")
    Smoke.check(end["on"] as? Bool == true && r.chapter?.id == o.chapters[0].id, "章末先看到「下一章」，不自动换")
    await snap(app, "end")
    await press("\u{F703}", 124)
    await Reader.shown(app, o.chapters[1].id)
    Smoke.check(first() == 1, "再翻才到下一章，从头开始")
    await press("\u{F702}", 123)
    await Reader.shown(app, o.chapters[0].id)
    let tail = await js(app, "var all = root.querySelectorAll('[data-block-id]'); return { on: Array.from(all[all.length - 1].getClientRects()).some(near) }")
    Smoke.check(tail["on"] as? Bool == true, "章首再往回翻：到上一章的末页")
    await reader(app).flush()
    let at = try? await app.env.books?.book(o.book.id).position?.chapterId
    Smoke.check(at == o.chapters[1].id, "只是回看，读到哪不变")
  }

  /// 眼前的内容在这些操作之后都还是那一段
  private static func keepsPlace(_ app: AppStore, _ books: any BookService, _ book: Book, _ o: BookOutline, _ window: NSWindow) async throws {
    var r = reader(app)
    // 停在跨几页的那一段的中间
    await js(app, "return { ok: VersoReader.goTo({ percent: 0 }) }")
    var guardCount = 0
    while guardCount < 40 {
      guardCount += 1
      let mid = await js(app, "var p = Array.from(root.querySelectorAll('p')).sort(function (a, b) { return b.textContent.length - a.textContent.length })[0]; return { id: p.getAttribute('data-block-id'), mid: first === p.getAttribute('data-block-id') && near(p.getClientRects()[p.getClientRects().length - 1]) === false }")
      if mid["mid"] as? Bool == true { break }
      await press(" ", 49)
    }
    let id = await spot(app), was = r.pages
    // 眼前第一行的字
    let words = "var w = ''; var walk = document.createTreeWalker(shown[0], 4), t = walk.nextNode(); while (t && !w) { for (var i = 0; i < t.length; i += 5) { var g = document.createRange(); g.setStart(t, i); g.setEnd(t, Math.min(t.length, i + 1)); var q = g.getBoundingClientRect(); if (near(q)) { w = i; break } } t = walk.nextNode() } return { at: w }"
    func at() async -> Double { (await js(app, words)["at"] as? NSNumber)?.doubleValue ?? -1 }
    let start = await at()
    Smoke.check(start > 100, "停在 \(id) 的中间（第 \(Int(start)) 个字，\(was?.text ?? "-")）")
    func still(_ what: String, exact: Bool = true) async {
      let now = await spot(app), n = await at(), on = await shows(app, id)
      Smoke.check(on && (!exact || (now == id && abs(n - start) <= 6)), "\(what)：还在那里（\(now) 第 \(Int(n)) 个字）")
    }
    window.setContentSize(NSSize(width: 1000, height: 640))
    await pause(500)
    r.notes.openDrawer()
    await pause(500)
    Smoke.check(r.pages?.first == r.pages?.last, "窄窗口开着抽屉：自动变单页")
    await still("变窄变矮", exact: false)
    await snap(app, "narrow")
    r.notes.closeDrawer()
    window.setContentSize(size)
    await pause(500)
    await still("变回来")
    r.notes.openDrawer()
    await pause(500)
    await still("开抽屉", exact: false)
    await snap(app, "drawer")
    r.notes.closeDrawer()
    await pause(500)
    await still("关抽屉")
    let top = "return { y: page.top }"
    let y0 = (await js(app, top)["y"] as? NSNumber)?.doubleValue ?? 0
    r.focus.enter()
    await pause(700)
    let y1 = (await js(app, top)["y"] as? NSNumber)?.doubleValue ?? 0
    Smoke.check(y1 == y0 + 52, "专注：页框在窗口里的位置不变（\(y0) → \(y1)）")
    await still("进专注")
    await snap(app, "focus")
    r.focus.exit()
    await pause(700)
    await still("出专注")
    app.updateSettings { $0.readerFontSize = 18 }
    await Smoke.waitUntil { app.settings.readerFontSize == 18 }
    await pause(500)
    await still("字号变大", exact: false)
    app.updateSettings { $0.readerFontSize = 16 }
    await Smoke.waitUntil { app.settings.readerFontSize == 16 }
    await pause(500)
    await still("字号变回来")
    if let pid = (r.bridge?.webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, pid > 0 { kill(pid, SIGKILL) }
    await Smoke.waitUntil { r.bridge?.isReady == false }
    await Smoke.waitUntil { r.bridge?.isReady == true && !r.loading }
    await pause(900)
    await still("网页进程被杀后")
    await r.flush()
    let stored = try await books.book(book.id)
    Smoke.check(ShelfText.percent(stored) == r.bookPercent, "全书百分比和书架一样：\(ShelfText.percent(stored)) \(r.bookPercent)")
    app.closeBook()
    app.openBook(book.id)
    await Smoke.waitUntil { app.bookReader?.pages != nil && app.bookReader?.loading == false }
    await pause(500)
    r = reader(app)
    await still("关掉再打开")
    r.openToc(r.tocRows.first { $0.anchor != nil }!)
    await pause(500)
    let section = await js(app, "return { on: near(root.querySelector('h2').getClientRects()[0]) }")
    Smoke.check(section["on"] as? Bool == true && r.returnPoint != nil, "目录里的小节：翻到那一页，能返回")
    r.goBack()
    await pause(500)
    await still("回到刚才读的地方")
    _ = o
  }

  private static func notes(_ app: AppStore, _ book: Book, _ o: BookOutline) async throws {
    let r = reader(app)
    guard let svc = app.env.notes else { return Smoke.fail("没有笔记服务") }
    await r.page.goTo(nil)
    await pause()
    // 从左页最后一段选到右页第一段
    let picked = await js(app, "shown = shown.filter(function (e) { return e.textContent.length > 12 && !e.querySelector('img') }); var L = shown.filter(function (e) { return e.getClientRects()[0].left < page.left + page.width / 2 }).pop(), R = shown.filter(function (e) { return e.getClientRects()[0].left > page.left + page.width / 2 })[0]; var g = document.createRange(); g.setStart(L.firstChild, 2); g.setEnd(R.firstChild, 6); var s = getSelection(); s.removeAllRanges(); s.addRange(g); return { text: s.toString() }")
    await Smoke.waitUntil { r.notes.selection != nil }
    Smoke.check(r.notes.selection != nil && (picked["text"] as? String ?? "").count > 8, "从左页选到右页")
    await snap(app, "selection")
    r.notes.toggleThought()
    r.notes.thought = "回一句"
    await r.notes.saveSelection(withThought: true)
    await pause(400)
    let list = try await svc.excerpts(forBook: book.uid)
    let dot = await js(app, "var d = root.querySelector('.verso-hl-note'); return { dot: !!d && near(d.getBoundingClientRect()), margin: document.documentElement.classList.contains('verso-margin-on') }")
    Smoke.check(list.map(\.note) == ["回一句"] && dot["dot"] as? Bool == true && dot["margin"] as? Bool == false, "存成摘录，想法是高亮后面的圆点")
    await js(app, "getSelection().removeAllRanges(); return {}")
    await js(app, "var m = root.querySelector('mark.verso-hl'), b = m.getClientRects()[0]; m.dispatchEvent(new MouseEvent('click', { bubbles: true, clientX: b.left + 4, clientY: b.top + 4 })); return {}")
    await Smoke.waitUntil { r.notes.panel.excerpt != nil }
    let panel = r.notes.panelRect
    Smoke.check(r.notes.panel.draft == "回一句" && r.notes.panelMargin == nil && (panel?.x ?? -1) > 0 && (panel?.x ?? 9999) < 1440, "点高亮：面板贴着那一句（\(panel.map { "\(Int($0.x)),\(Int($0.y))" } ?? "-")）")
    await snap(app, "panel")
    r.notes.closePanel()
    // 注释
    await js(app, "root.querySelector('sup').click(); return {}")
    await Smoke.waitUntil { r.noteOpen }
    await pause()
    let note = await js(app, "var n = document.getElementById('verso-note').getBoundingClientRect(); return { x: n.left, right: n.right, ok: n.left >= page.left - 1 && n.right <= page.left + parseFloat(css.getPropertyValue('--pg-page')) + 1 && n.top > 0 && n.bottom < innerHeight }")
    Smoke.check(note["ok"] as? Bool == true, "注释就地弹出，不出这一页：\(note)")
    r.mouseMoved(fromTop: 400, fromBottom: 400, fromSide: 40)
    await snap(app, "note")
    r.mouseMoved(fromTop: nil, fromBottom: nil)
    await press("\u{F703}", 124)
    Smoke.check(!r.noteOpen, "翻页就收起注释")
    // 从别的章跳到摘录、书内链接：只是看一眼
    r.step(1)
    await Reader.shown(app, o.chapters[1].id)
    await press(" ", 49)
    await pause(500)
    await r.flush()
    guard let excerpt = list.first else { return Smoke.check(false, "没有摘录，后面的没法查") }
    r.reveal(chapterId: o.chapters[0].id, excerptId: excerpt.id)
    await Reader.shown(app, o.chapters[0].id)
    let mark = await js(app, "return { on: near(root.querySelector('mark.verso-hl').getClientRects()[0]) }")
    let at = try await app.env.books?.book(book.id).position?.chapterId
    Smoke.check(mark["on"] as? Bool == true && at == o.chapters[1].id && r.returnPoint != nil, "从笔记跳到那条摘录：翻到那一页，不改读到哪")
    r.goBack()
    await Reader.shown(app, o.chapters[1].id)
    Smoke.check(r.pages?.first == 3, "回到刚才读的那一页：\(r.pages?.text ?? "-")")
    // 最后一章：停一会儿算读完
    r.openToc(r.tocRows.last { !$0.isPart }!)
    await Reader.shown(app, o.chapters[3].id)
    r.stayHere()
    await pause(3300)
    await r.flush()
    let done = try await app.env.books?.book(book.id)
    Smoke.check(done?.state == .finished && r.bookPercent == 100, "最后一章一页放得下：停一会儿算读完，全书 100%")
  }

  // MARK: - 很长的一章

  private static func long(_ app: AppStore, _ o: BookOutline, _ window: NSWindow) async {
    let r = reader(app)
    func millis(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }
    let t0 = ContinuousClock.now
    r.reveal(chapterId: o.chapters[2].id, excerptId: nil)
    while r.chapter?.id != o.chapters[2].id || r.loading { try? await Task.sleep(for: .milliseconds(2)) }
    let open = millis(ContinuousClock.now - t0)
    await pause(600)
    let cost = await js(
      app, """
        var ms = function (f) { var t = performance.now(); f(); document.getElementById('verso-flow').getBoundingClientRect(); return Math.round((performance.now() - t) * 10) / 10 }
        var turns = []
        for (var i = 0; i < 20; i++) turns.push(ms(function () { VersoReader.turnPage(false) }))
        return { chars: root.textContent.length, turn: Math.max.apply(null, turns), relayout: ms(function () { window.dispatchEvent(new Event('resize')) }) }
        """)
    await pause(500)
    let before = await spot(app)
    // 真的改窗口大小，直到网页按新宽度排好
    var resized: [Double] = []
    for w in [1300.0, 1100, 1440] {
      let t = ContinuousClock.now
      window.setContentSize(NSSize(width: w, height: 900))
      for _ in 0..<400 {
        if await js(app, "return { ok: innerWidth === w && Math.abs(page.width + 2 * page.left - w) < 2 }", ["w": w])["ok"] as? Bool == true { break }
        try? await Task.sleep(for: .milliseconds(2))
      }
      resized.append(millis(ContinuousClock.now - t))
    }
    await pause(300)
    let after = await spot(app)
    func n(_ k: String) -> Double { (cost[k] as? NSNumber)?.doubleValue ?? .nan }
    Log.info(String(format: "smoke-book-spread 速度：%.0f 字、%d 页；打开并首次分页 %.0f ms；翻一页最长 %.1f ms；重排 %.0f ms；改窗口大小 %@ ms", n("chars"), r.pages?.total ?? 0, open, n("turn"), n("relayout"), resized.map { "\(Int($0))" }.joined(separator: " / ")))
    Smoke.check(n("chars") > 100_000 && n("turn") < 16 && open < 1500 && n("relayout") < 400, "很长的一章：翻页在一帧以内")
    Smoke.check(before == after, "改来改去停在同一段：\(before) → \(after)")
    // 动画真的走完
    let slid = await js(app, "var f = document.getElementById('verso-flow'), t = performance.now(), a = f.getBoundingClientRect().left; VersoReader.turnPage(false); await new Promise(function (r) { setTimeout(r, 300) }); return { moved: a - f.getBoundingClientRect().left, want: page.width + parseFloat(css.getPropertyValue('--pg-gap')) }")
    Smoke.check(abs(((slid["moved"] as? NSNumber)?.doubleValue ?? 0) - ((slid["want"] as? NSNumber)?.doubleValue ?? 1)) < 1, "翻一次正好移两页：\(slid)")
    app.closeBook()
    await pause()
  }

  // MARK: - 左原文，右译文

  private static func facing(_ app: AppStore, _ book: Book, _ o: BookOutline, _ window: NSWindow) async throws {
    app.openBook(book.id)
    await Reader.shown(app, o.chapters[0].id)
    let r = reader(app), t = r.translation
    Smoke.check(r.pages != nil, "版式对另一本书也生效")
    await press(" ", 49)
    let id = await spot(app), visible = await r.page.visibleBlockIds()
    let rows = """
      var half = page.left + page.width / 2, bad = [], pairs = 0
      root.querySelectorAll('[data-verso-for]').forEach(function (z) {
        var e = z.parentElement, a = rects(e).filter(function (r) { return r.width > 1 })[0], b = z.getClientRects()[0], s = e.getClientRects()[0], cell = e.matches('td, th') ? getComputedStyle(e) : null
        if (!b || !e.hasAttribute('data-block-id')) return bad.push('outside')
        pairs++
        if ((!cell && Math.abs(b.top - s.top) > 1) || Math.abs(b.left - s.left - (cell ? parseFloat(cell.paddingLeft) : 0) - (page.width - parseFloat(css.getPropertyValue('--pg-page')))) > 1.5) bad.push(e.getAttribute('data-block-id'))
        if (e.getClientRects().length > 1 && e.textContent.length < 1500) bad.push('split ' + e.getAttribute('data-block-id'))
      })
      var f = document.querySelector('[data-block-id="' + id + '"]').getClientRects()[0]
      return { pairs: pairs, bad: bad.join(), top: f.top - page.top, on: near(f) }
      """
    t.translate()
    var tops: [Double] = [], firstDone: [String] = []
    for _ in 0..<400 {
      let s = await js(app, rows, ["id": id])
      if (s["pairs"] as? Int ?? 0) > 0 { tops.append((s["on"] as? Bool == true ? (s["top"] as? NSNumber)?.doubleValue : nil) ?? -999) }
      if firstDone.isEmpty, t.counts.done > 0 {
        firstDone = (await js(app, "return { ids: Array.from(root.querySelectorAll('.verso-zh:not(.verso-zh-pending)')).map(function (z) { return z.getAttribute('data-verso-for') }) }")["ids"] as? [String]) ?? []
        await snap(app, "facing-arriving")
      }
      if t.status != .running, t.counts.done > 0 { break }
      try? await Task.sleep(for: .milliseconds(60))
    }
    await pause(500)
    Smoke.check(firstDone.first.map(visible.contains) == true, "先翻眼前这两页：最先到的 \(firstDone.prefix(3))，眼前是 \(visible.prefix(5))")
    Smoke.check(tops.count > 5 && tops.allSatisfy { abs($0 - tops[0]) < 2 && $0 >= -1 && $0 < 2 }, "译文陆续到（量了 \(tops.count) 次）：正在读的那段一直在页首（\(tops.min() ?? -1) ~ \(tops.max() ?? -1)）")
    let all = await js(app, rows, ["id": id])
    Smoke.check(t.status == .done && (all["pairs"] as? Int ?? 0) == t.counts.total && all["bad"] as? String == "", "左原文、右译文逐段对齐，一对不拆开：\(all)")
    let longOne = await js(app, "var p = Array.from(root.querySelectorAll('p')).sort(function (a, b) { return b.textContent.length - a.textContent.length })[0]; return { parts: p.getClientRects().length, fits: rects(p).every(function (r) { return r.bottom <= page.bottom + 1 && r.top >= page.top - 1 }) }")
    Smoke.check((longOne["parts"] as? Int ?? 0) > 1 && longOne["fits"] as? Bool == true, "超过一页高的段落接到下一页，读得完：\(longOne)")
    await r.page.goTo(nil)
    await pause()
    Smoke.check(r.pages?.first == 1 && r.pages?.last == 2, "页码仍按左右两页算：\(r.pages?.text ?? "-")")
    await snap(app, "facing")
    await SmokePair.check(r.bridge!, "双页") { await snap(app, "pair") }
    await press(" ", 49)
    let place = await spot(app)
    t.cycleMode()
    await pause(500)
    let zhMode = await js(app, "return { facing: document.documentElement.classList.contains('verso-facing'), indent: getComputedStyle(root.querySelector('p[data-block-id]')).textIndent }")
    let zhOn = await shows(app, place)
    Smoke.check(zhMode["facing"] as? Bool == false && zhMode["indent"] as? String == "32px" && zhOn, "只看译文：普通双页，还是那一段")
    await snap(app, "only-zh")
    t.cycleMode()
    await pause(500)
    let originalOn = await shows(app, place)
    Smoke.check(originalOn, "只看原文：还是那一段")
    await snap(app, "only-original")
    t.cycleMode()
    await pause(500)
    let backOn = await shows(app, place)
    Smoke.check(backOn, "回到对照：还是那一段")
    // 上下对照
    window.setContentSize(NSSize(width: 1000, height: 760))
    r.notes.openDrawer()
    await pause(600)
    let stacked = await js(app, "var z = shown[1].nextElementSibling; return { single: !document.documentElement.classList.contains('verso-two'), under: !!z && z.hasAttribute('data-verso-for') }")
    let narrowOn = await shows(app, place)
    Smoke.check(stacked["single"] as? Bool == true && stacked["under"] as? Bool == true && narrowOn, "窄了：单页，译文在原文下面，还是那一段")
    await snap(app, "stacked")
    r.notes.closeDrawer()
    window.setContentSize(size)
    await pause(600)
    // 减弱动画
    app.updateSettings { $0.reduceMotion = true }
    await Smoke.waitUntil { app.settings.reduceMotion }
    await pause()
    let still = await js(app, "var f = document.getElementById('verso-flow'), a = f.getBoundingClientRect().left; VersoReader.turnPage(false); return { moved: a - f.getBoundingClientRect().left, want: page.width + parseFloat(css.getPropertyValue('--pg-gap')) }")
    Smoke.check(abs(((still["moved"] as? NSNumber)?.doubleValue ?? 0) - ((still["want"] as? NSNumber)?.doubleValue ?? 1)) < 1, "减弱动画：直接到位 \(still)")
    app.updateSettings { $0.reduceMotion = false }
  }
}
