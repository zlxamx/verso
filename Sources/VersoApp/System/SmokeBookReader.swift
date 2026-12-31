// make smoke-book-reader：图书阅读视图在真的窗口和 WebKit 里走一遍。书由 make-book.py novel-en 生成：
// 书名页 · 第一部（两章，第二章里有小节）· 第二部（两章，最后一章一屏放得下）· 书末注释。翻译用本地模拟接口。

import AppKit
import VersoModels
import WebKit

enum SmokeBookReader {
  static func run(_ app: AppStore, book url: URL) async {
    // 这里按滚动版式走；双页的在 SmokeBookSpread
    app.updateSettings { $0.bookLayout = .scroll }
    guard let books = app.env.books, let window = KeyboardShortcuts.shared.mainWindow else { return Smoke.fail("库没打开或没有窗口") }
    let hints = UserDefaults.standard.integer(forKey: FocusStore.hintKey)
    defer { UserDefaults.standard.set(hints, forKey: FocusStore.hintKey) }
    window.setContentSize(NSSize(width: 1280, height: 820))
    do {
      var item: BookImportItem?
      for await i in books.previewImport([url]) { item = i }
      guard let item, case .added(let book) = try await books.importBook(item, keepBoth: true) else { return Smoke.fail("没有导入成功") }
      let o = try await books.outline(book.id)
      let ids = o.chapters.map(\.id)
      Log.info("smoke-book-reader：\(o.chapters.map { "\($0.title)(\($0.linear))" })")
      guard ids.count == 6, !o.chapters[5].linear else { return Smoke.fail("章数不对") }

      let rss = await leaveListScrolled(app)
      try await openAndRead(app, books, book, o, window)
      try await reopen(app, books, book)
      await survivesProcessDeath(app)
      try await toc(app, books, book, o)
      try await notesAndLinks(app, books, book, o)
      await translating(app, o, window)
      try await highlighting(app, book, o)
      try await beside(app, o, window)
      await focusing(app, window)
      await keys(app, window, o)
      try await finishing(app, books, book, o)
      await backToList(app, rss)
      try await writingACard(app, book)
    } catch {
      Smoke.fail("\(error)")
    }
    UserDefaults.standard.set(hints, forKey: FocusStore.hintKey)
    Smoke.exitIfFailed()
    exit(0)
  }

  // MARK: - 工具

  private static func reader(_ app: AppStore) -> BookReaderStore { app.bookReader! }

  static func shown(_ app: AppStore, _ id: Int64) async {
    await Smoke.waitUntil { app.bookReader.map { $0.chapter?.id == id && !$0.loading } ?? false }
    Smoke.check(app.bookReader?.chapter?.id == id, "到了第 \(id) 章「\(app.bookReader?.chapter?.title ?? "-")」")
    try? await Task.sleep(for: .milliseconds(350))
  }

  @discardableResult
  static func js(_ app: AppStore, _ code: String, _ args: [String: Any] = [:]) async -> Any? { await reader(app).bridge?.call(code, args) }

  /// 像用户那样滚到正文的这个比例，停下
  static func scroll(_ app: AppStore, to part: Double) async {
    await js(app, "window.dispatchEvent(new Event('wheel')); window.scrollTo(0, p >= 1 ? 1e7 : p * document.getElementById('verso-article').offsetHeight)", ["p": part])
    try? await Task.sleep(for: .milliseconds(650))
    await reader(app).flush()
  }

  /// 视口顶上那一段和它的位置
  static func spot(_ app: AppStore) async -> (id: String, top: Double) {
    let a = await js(app, "return VersoReader.anchor()") as? [String: Any]
    return (a?["id"] as? String ?? "-", (a?["top"] as? NSNumber)?.doubleValue ?? .nan)
  }
  /// 图片载入时赶上入场动画，会差一两个像素
  static func same(_ a: (id: String, top: Double), _ b: (id: String, top: Double)) -> Bool { a.id == b.id && abs(a.top - b.top) < 4 }

  private static func position(_ books: any BookService, _ book: Book) async throws -> (chapter: Int64?, percent: Double) {
    let p = try await books.book(book.id).position
    return (p?.chapterId, p?.progress.percent ?? -1)
  }

  private static func snap(_ app: AppStore, _ name: String) async {
    guard let out = app.env.smokePath?.replacingOccurrences(of: ".png", with: "-\(name).png") else { return }
    // 平时的截图把网页叠在最上面，看不到目录、浮层；VERSO_SMOKE_SCREENCAPTURE=1 时改用系统截图（需要终端有录屏权限）
    guard ProcessInfo.processInfo.environment["VERSO_SMOKE_SCREENCAPTURE"] != nil, let window = KeyboardShortcuts.shared.mainWindow else {
      _ = await Smoke.snapshot(app: app, output: out)
      return
    }
    let p = Process()
    p.executableURL = URL(filePath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "-o", "-l\(window.windowNumber)", out]
    try? p.run()
    while p.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
  }

  static func find<T: NSView>(_ v: NSView?, _ type: T.Type) -> T? { v.flatMap { v in (v as? T) ?? v.subviews.lazy.compactMap { find($0, type) }.first } }

  // MARK: - 步骤

  /// 先在文章列表里打开一篇、把列表滚下去一段：读完书回来要一模一样
  static func leaveListScrolled(_ app: AppStore) async -> (article: Int64?, listY: CGFloat, webY: Double) {
    app.setUnreadOnly(false)
    await Smoke.waitUntil { !app.list.loading && app.list.rows.count > 40 }
    app.list.select(app.list.rows[2].id)
    await Smoke.waitUntil { app.reader.article != nil && app.reader.loadingId == nil }
    try? await Task.sleep(for: .milliseconds(500))
    // 选一篇够长、滚得动的
    for row in app.list.rows.prefix(12) {
      await app.reader.bridge.call("window.scrollTo(0, 240)")
      if (await app.reader.bridge.call("return window.scrollY") as? NSNumber)?.doubleValue == 240 { break }
      app.list.select(row.id)
      await Smoke.waitUntil { app.reader.article?.id == row.id && app.reader.loadingId == nil }
      try? await Task.sleep(for: .milliseconds(400))
    }
    find(KeyboardShortcuts.shared.mainWindow?.contentView, ArticleNSTableView.self)?.scrollRowToVisible(35)
    try? await Task.sleep(for: .milliseconds(500))
    return await rssState(app)
  }

  static func rssState(_ app: AppStore) async -> (article: Int64?, listY: CGFloat, webY: Double) {
    let table = find(KeyboardShortcuts.shared.mainWindow?.contentView, ArticleNSTableView.self)
    let y = (await app.reader.bridge.call("return window.scrollY") as? NSNumber)?.doubleValue ?? -1
    return (app.reader.article?.id, table?.enclosingScrollView?.contentView.bounds.minY ?? -1, y)
  }

  private static func backToList(_ app: AppStore, _ before: (article: Int64?, listY: CGFloat, webY: Double)) async {
    app.closeBook()
    try? await Task.sleep(for: .milliseconds(600))
    let after = await rssState(app)
    Smoke.check(after == before && before.listY > 0, "回来以后文章、列表和正文的滚动位置都没变：\(before) → \(after)")
    Smoke.check(!app.bookHasUnsaved, "关掉的书都存完了")
  }

  private static func openAndRead(_ app: AppStore, _ books: any BookService, _ book: Book, _ o: BookOutline, _ window: NSWindow) async throws {
    app.openBook(book.id)
    await shown(app, o.chapters[0].id)
    let web = reader(app).bridge!.webView
    Smoke.check(web.window === window && web.frame.width == window.contentView?.bounds.width, "侧栏和列表收起，正文铺满：\(web.frame.size)")
    Smoke.check(window.firstResponder === web, "键盘焦点在正文上")
    // 书名页一屏放得下：空格直接换章
    reader(app).space(up: false, turn: true)
    await shown(app, o.chapters[1].id)
    await scroll(app, to: 0.4)
    let p = try await position(books, book)
    Smoke.check(p.chapter == o.chapters[1].id && p.percent > 20 && p.percent < 80, "滚动停下就存：\(p)")
    await snap(app, "main")
    await scroll(app, to: 1)
    let end = try await position(books, book)
    Smoke.check(reader(app).chapter?.id == o.chapters[1].id && end.percent == 100, "滚到章末停住，存成 100%：\(end)")
    let text = await js(app, "return document.getElementById('verso-end').textContent") as? String ?? ""
    Smoke.check(text.contains("下一章\(o.chapters[2].title)") && text.contains("上一章"), "章末是上一章和下一章：\(text)")
    await snap(app, "end")
    await js(app, "document.querySelector('.verso-end-next').click()")
    await shown(app, o.chapters[2].id)
    Smoke.check(await js(app, "return window.scrollY") as? Int == 0, "下一章从头开始")
  }

  private static func reopen(_ app: AppStore, _ books: any BookService, _ book: Book) async throws {
    await scroll(app, to: 0.55)
    let before = await spot(app)
    app.closeBook()
    Smoke.check(app.bookReader == nil, "返回后阅读视图收起")
    app.openBook(book.id)
    await Smoke.waitUntil { app.bookReader?.chapter != nil && app.bookReader?.loading == false }
    try? await Task.sleep(for: .milliseconds(500))
    let after = await spot(app)
    Smoke.check(same(before, after), "再打开回到原处：\(before) → \(after)")
    // 滚完马上退出 App
    await js(app, "window.dispatchEvent(new Event('wheel')); window.scrollBy(0, 300)")
    await Smoke.waitUntil { app.hasPendingSaves }
    let was = try await position(books, book)
    await app.flushBeforeQuit()
    let now = try await position(books, book)
    Smoke.check(now.percent > was.percent, "滚完立刻退出也存上了：\(was.percent) → \(now.percent)")
  }

  private static func survivesProcessDeath(_ app: AppStore) async {
    let before = await spot(app)
    guard let pid = (reader(app).bridge?.webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, pid > 0 else {
      return Smoke.check(false, "拿不到网页进程")
    }
    kill(pid, SIGKILL)
    try? await Task.sleep(for: .seconds(2))
    let after = await spot(app)
    Smoke.check(same(before, after), "网页进程被杀后回到原处：\(before) → \(after)")
  }

  private static func toc(_ app: AppStore, _ books: any BookService, _ book: Book, _ o: BookOutline) async throws {
    let r = reader(app)
    let before = await spot(app)
    r.toggleToc()
    try? await Task.sleep(for: .milliseconds(400))
    Smoke.check(r.currentTocRow?.chapterId == o.chapters[2].id && r.tocRows.contains { $0.isPart } && r.tocRows.contains { $0.level == 2 }, "目录有分组、小节，标出当前章")
    await snap(app, "toc")
    r.openToc(r.tocRows.first { $0.chapterId == o.chapters[3].id && !$0.isPart }!)
    await shown(app, o.chapters[3].id)
    Smoke.check(r.returnPoint?.chapterId == o.chapters[2].id, "出现「回到刚才读的地方」")
    await snap(app, "jump")
    r.goBack()
    await shown(app, o.chapters[2].id)
    let after = await spot(app)
    Smoke.check(Self.same(before, after) && r.returnPoint == nil, "返回停在原处：\(before) → \(after)")
    let section = r.tocRows.first { $0.anchor != nil }!
    r.openToc(section)
    try? await Task.sleep(for: .milliseconds(500))
    let y = (await js(app, "return document.querySelector('#verso-article h2').getBoundingClientRect().top") as? NSNumber)?.doubleValue ?? -1
    Smoke.check((0...60).contains(y), "目录里的小节滚到标题（离顶 \(Int(y))）")
    r.goBack()
    try? await Task.sleep(for: .milliseconds(300))
    let again = await spot(app)
    Smoke.check(same(again, before), "同一章里也能返回：\(again)")
    await r.flush()
    let p = try await position(books, book)
    Smoke.check(p.chapter == o.chapters[2].id, "位置跟着回来")
  }

  private static func notesAndLinks(_ app: AppStore, _ books: any BookService, _ book: Book, _ o: BookOutline) async throws {
    let r = reader(app)
    r.step(-1)
    await shown(app, o.chapters[1].id)
    await scroll(app, to: 0.02)
    let before = await spot(app)
    await js(app, "document.querySelector('#verso-article sup').click()")
    await Smoke.waitUntil { r.noteOpen }
    try? await Task.sleep(for: .milliseconds(200))
    let note = await js(
      app, "var e = document.querySelector('.verso-side-note'), n = e.getBoundingClientRect(), a = document.querySelector('#verso-article sup').getBoundingClientRect(), t = document.getElementById('verso-article').getBoundingClientRect(); return { text: e.textContent, gap: n.left - t.right, line: Math.abs(n.top + 10 - a.bottom), inside: n.right <= innerWidth && !document.getElementById('verso-note') }"
    ) as? [String: Any] ?? [:]
    Smoke.check((note["text"] as? String ?? "").contains("local fishermen") && note["inside"] as? Bool == true && (note["gap"] as? NSNumber)?.doubleValue == 32 && ((note["line"] as? NSNumber)?.doubleValue ?? 99) < 12, "注释放在旁边，和注释号同一行：\(note)")
    await snap(app, "note")
    Smoke.check(r.escape(), "Esc 收起注释")
    await Smoke.waitUntil { !r.noteOpen }
    // 等网页也收起了：旁边还开着时再点注释号是收起它
    try? await Task.sleep(for: .milliseconds(200))
    await js(app, "document.querySelector('#verso-article sup').click()")
    await Smoke.waitUntil { r.noteOpen }
    try? await Task.sleep(for: .milliseconds(200))
    await js(app, "document.querySelector('.verso-side-note button').click()")
    await shown(app, o.chapters[5].id)
    let p = try await position(books, book)
    Smoke.check(p.chapter == o.chapters[1].id && r.returnPoint != nil, "到书末注释里看，不改读到哪")
    r.goBack()
    await shown(app, o.chapters[1].id)
    let after = await spot(app)
    Smoke.check(same(before, after), "看完注释回到原处：\(before) → \(after)")
    await js(app, "Array.from(document.querySelectorAll('#verso-article a')).find(function (a) { return a.textContent.indexOf('later') >= 0 }).click()")
    await shown(app, o.chapters[3].id)
    let y = (await js(app, "return window.scrollY") as? NSNumber)?.doubleValue ?? 0
    Smoke.check(y > 500 && r.returnPoint?.chapterId == o.chapters[1].id, "书内链接跳到那一段，能返回")
    r.goBack()
    await shown(app, o.chapters[1].id)
    await js(app, "document.querySelector('#verso-article img').click()")
    await Smoke.waitUntil { app.image != nil }
    Smoke.check(app.image?.data.flatMap(NSImage.init(data:)) != nil, "书里的图能放大看")
    app.image = nil
  }

  private static func translating(_ app: AppStore, _ o: BookOutline, _ window: NSWindow) async {
    let r = reader(app), t = r.translation
    await scroll(app, to: 0.1)
    Smoke.check(t.status == .none && t.translatable, "没点之前不翻译")
    t.translate()
    await Smoke.waitUntil { t.counts.done >= 3 }
    Smoke.check(t.status == .running, "翻译中")
    // 最窄的窗口、抽屉开着、翻译按钮最宽的时候，顶栏也不能把正文撑出去
    window.setContentSize(NSSize(width: 1000, height: 640))
    r.notes.openDrawer()
    try? await Task.sleep(for: .milliseconds(300))
    Smoke.check(r.bridge?.webView.frame.width == 1000 - 361, "窄窗口放得下：正文宽 \(r.bridge?.webView.frame.width ?? -1)")
    await snap(app, "narrow")
    r.notes.closeDrawer()
    window.setContentSize(NSSize(width: 1280, height: 820))
    for _ in 0..<300 where t.status == .running { try? await Task.sleep(for: .milliseconds(100)) }
    try? await Task.sleep(for: .milliseconds(500))
    let n = (await js(app, "return document.querySelectorAll('.verso-zh:not(.verso-zh-pending):not(.verso-zh-failed)').length") as? NSNumber)?.intValue ?? -1
    Smoke.check(t.status == .done && n == t.counts.total, "这一章翻完：页面上 \(n) 段，共 \(t.counts.total)")
    await snap(app, "bilingual")
    t.cycleMode()
    try? await Task.sleep(for: .milliseconds(300))
    Smoke.check(await js(app, "return document.getElementById('verso-article').classList.contains('verso-only-zh')") as? Bool == true, "只看译文")
    t.cycleMode()
    t.cycleMode()
    r.step(1)
    await shown(app, o.chapters[2].id)
    Smoke.check(t.status == .none && t.counts.done == 0, "下一章不自动翻译")
    r.step(-1)
    await shown(app, o.chapters[1].id)
    Smoke.check(t.status == .done, "回来译文直接显示")
  }

  private static func highlighting(_ app: AppStore, _ book: Book, _ o: BookOutline) async throws {
    let r = reader(app)
    guard let svc = app.env.notes else { return Smoke.fail("没有笔记服务") }
    await js(app, "window.scrollTo(0, 0)")
    try? await Task.sleep(for: .milliseconds(400))
    let pick = "var s = getSelection(), g = document.createRange(), n = document.querySelectorAll('#verso-article p[data-block-id]')[i]; g.selectNodeContents(n); s.removeAllRanges(); s.addRange(g); return n.textContent"
    _ = await js(app, pick, ["i": 0])
    await Smoke.waitUntil { r.notes.selection != nil }
    await snap(app, "selection")
    // 拷贝到私有剪贴板，不动用户的
    let board = NSPasteboard.withUniqueName()
    await r.bridge?.copySelection(fallback: "", to: board)
    let picked = r.notes.selection?.quoteText ?? "-"
    Smoke.check(board.string(forType: .string)?.filter { !$0.isWhitespace } == picked.filter { !$0.isWhitespace }, "拷贝：就是选中的那一段：\(board.string(forType: .string) ?? "-") ｜ \(picked)")
    if let s = r.notes.selection { Smoke.check(s.bounds != nil && s.area.height >= s.rect.cgRect.height, "报来整段选区的范围") }
    await r.notes.saveSelection(withThought: false, color: .green)
    _ = await js(app, pick, ["i": 1])
    await Smoke.waitUntil { r.notes.selection != nil }
    r.notes.toggleThought()
    r.notes.thought = "回一句"
    await r.notes.saveSelection(withThought: true)
    let list = try await svc.excerpts(forBook: book.uid)
    Smoke.check(list.count == 2 && list.map(\.note) == ["", "回一句"] && list.map(\.color) == [.green, .default] && list.allSatisfy { $0.book?.chapterId == o.chapters[1].id }, "高亮和想法存成这一章的摘录")
    let marks = (await js(app, "return document.querySelectorAll('mark.verso-hl').length") as? NSNumber)?.intValue ?? 0
    Smoke.check(marks >= 2, "高亮画出来了")
    await js(app, "getSelection().removeAllRanges()")
    try? await Task.sleep(for: .milliseconds(300))
    await js(app, "document.querySelector('mark.verso-hl').click()")
    await Smoke.waitUntil { r.notes.marked != nil }
    Smoke.check(r.notes.marked?.excerpt.id == list.first?.id && r.notes.panel.excerpt == nil, "点没写想法的高亮：出操作条")
    let used = (MarkedHighlight.lastColor, MarkedHighlight.lastStyle)
    await r.notes.restyleMarked(ExcerptPatch(style: .wave))
    (MarkedHighlight.lastColor, MarkedHighlight.lastStyle) = used
    try? await Task.sleep(for: .milliseconds(300))
    let waves = (await js(app, "return document.querySelectorAll('mark.verso-hl-wave').length") as? NSNumber)?.intValue ?? 0
    Smoke.check(waves > 0 && r.notes.marked?.excerpt.style == .wave, "换成波浪线：画出来了，操作条还在")
    await snap(app, "marked")
    r.notes.dismissForOutsideAction()
    _ = await js(app, "Array.from(document.querySelectorAll('mark.verso-hl')).find(function (m) { return m.getAttribute('data-excerpt-id') === id && !m.closest('a') }).click()", ["id": "\(list[1].id)"])
    await Smoke.waitUntil { r.notes.panel.excerpt != nil }
    Smoke.check(r.notes.panel.excerpt?.id == list.last?.id && r.notes.marked == nil, "点写了想法的高亮：打开面板")
    r.notes.closePanel()
    // 从别的章，由抽屉（全书）跳回这条
    r.step(1)
    await shown(app, o.chapters[2].id)
    await scroll(app, to: 0.3)
    r.notes.scope = .book
    r.notes.openDrawer()
    try? await Task.sleep(for: .milliseconds(400))
    await snap(app, "drawer")
    r.notes.select(list[1].id)
    await shown(app, o.chapters[1].id)
    Smoke.check(r.returnPoint?.chapterId == o.chapters[2].id && r.notes.drawerOpen, "抽屉里点别的章的笔记：跳过去，能返回")
    r.notes.closeDrawer()
    // 从笔记页来的入口：同一本书直接跳，另开也一样
    app.closeBook()
    app.openBook(book.id, chapterId: o.chapters[1].id, excerptId: list[0].id)
    await shown(app, o.chapters[1].id)
    let visible = await js(app, "var m = document.querySelector('mark.verso-hl').getBoundingClientRect(); return m.top >= 0 && m.bottom <= innerHeight") as? Bool
    Smoke.check(visible == true && reader(app).returnPoint?.chapterId == o.chapters[2].id, "打开到那条摘录，能回到原来读的地方")
  }

  /// 正文旁边的想法、注释的译文、改想法的面板；抽屉不推正文；窗口窄了退回弹出
  private static func beside(_ app: AppStore, _ o: BookOutline, _ window: NSWindow) async throws {
    let r = reader(app)
    r.stayHere()
    await js(app, "window.scrollTo(0, 0)")
    try? await Task.sleep(for: .milliseconds(300))
    func at(_ expr: String) async -> Double { (await js(app, "return " + expr) as? NSNumber)?.doubleValue ?? .nan }
    let left = "document.getElementById('verso-article').getBoundingClientRect().left"
    let row = "(function () { var t = document.querySelector('.verso-thought').getBoundingClientRect(), m = document.querySelectorAll('mark.verso-hl[data-excerpt-id=\"\(r.notes.excerpts[1].id)\"]')[0].getBoundingClientRect(); return Math.abs(t.top + 10.5 - (m.top + m.height / 2)) })()"
    let off = await at(row), count = await at("document.querySelectorAll('.verso-thought').length")
    Smoke.check(count == 1 && off < 3, "只有写了想法的在旁边，和那句对齐（差 \(off)）")
    let dots = await at("Array.from(document.querySelectorAll('.verso-hl-note')).filter(function (e) { return e.getClientRects().length }).length")
    Smoke.check(dots == 0, "旁边有了，高亮后面不再点圆点")

    await js(app, "Array.from(document.querySelectorAll('#verso-article sup')).find(function (e) { return e.getClientRects().length }).click()")
    await Smoke.waitUntil { r.noteOpen }
    for _ in 0..<40 where await at("document.querySelectorAll('.verso-note-zh').length") != 1 { try? await Task.sleep(for: .milliseconds(100)) }
    let zh = await js(app, "var e = document.querySelector('.verso-note-zh'); return e ? e.textContent : ''") as? String ?? ""
    Smoke.check(zh.contains("译"), "看双语时注释也有译文：\(zh)")
    let overlap = await at("(function () { var b = -1, bad = 0; Array.from(document.querySelectorAll('.verso-thought, .verso-side-note')).map(function (e) { return e.getBoundingClientRect() }).sort(function (x, y) { return x.top - y.top }).forEach(function (q) { if (q.top < b) bad++; b = q.bottom }); return bad })()")
    Smoke.check(overlap == 0, "旁边的几条不叠在一起")
    await snap(app, "beside")
    _ = r.escape()
    try? await Task.sleep(for: .milliseconds(300))

    await js(app, "document.querySelector('.verso-thought').click()")
    await Smoke.waitUntil { r.notes.panel.excerpt != nil }
    try? await Task.sleep(for: .milliseconds(300))
    Smoke.check(r.notes.panelMargin != nil && r.notes.panel.draft == "回一句", "点旁边的想法：就地打开面板")
    await snap(app, "beside-edit")
    r.notes.closePanel()

    let before = await at(left)
    var jumps: [Double] = []
    r.notes.openDrawer()
    for _ in 0..<12 {
      jumps.append(await at(left))
      try? await Task.sleep(for: .milliseconds(25))
    }
    let opened = await at(left)
    // 1280 宽：抽屉 361，正文离它 20，要让 98
    Smoke.check(abs(before - opened - 71) <= 2 && jumps.allSatisfy { $0 <= before + 1 }, "开抽屉只往左让到放得下：\(before) → \(opened)，途中 \(jumps)")
    r.notes.closeDrawer()
    try? await Task.sleep(for: .milliseconds(300))
    let closed = await at(left)
    Smoke.check(closed == before, "关掉回到原处")
    window.setContentSize(NSSize(width: 1460, height: 820))
    try? await Task.sleep(for: .milliseconds(400))
    let wide = await at(left)
    r.notes.scope = .book
    r.notes.openDrawer()
    try? await Task.sleep(for: .milliseconds(400))
    let still = await at(left)
    Smoke.check(abs(still - wide) < 1, "窗口够宽：开抽屉正文不动 \(wide) → \(still)")
    await snap(app, "drawer-wide")
    r.notes.closeDrawer()

    window.setContentSize(NSSize(width: 1000, height: 720))
    try? await Task.sleep(for: .milliseconds(800))
    let middle = await at(left)
    Smoke.check(abs(middle - 170) < 1, "关抽屉的同时变窄：正文仍居中（\(middle)）")
    await js(app, "Array.from(document.querySelectorAll('#verso-article sup')).find(function (e) { return e.getClientRects().length }).click()")
    await Smoke.waitUntil { r.noteOpen }
    try? await Task.sleep(for: .milliseconds(300))
    let gap = await at("document.getElementById('verso-note').getBoundingClientRect().top - Array.from(document.querySelectorAll('#verso-article sup')).find(function (e) { return e.getClientRects().length }).getBoundingClientRect().bottom")
    let dot = await at("Array.from(document.querySelectorAll('.verso-hl-note')).filter(function (e) { return e.getClientRects().length }).length")
    Smoke.check((0...30).contains(gap) && dot >= 1, "窗口窄：注释就地弹出，想法是圆点（\(gap)，\(dot)）")
    await snap(app, "beside-narrow")
    _ = r.escape()
    window.setContentSize(NSSize(width: 1280, height: 820))
    try? await Task.sleep(for: .milliseconds(500))
  }

  private static func focusing(_ app: AppStore, _ window: NSWindow) async {
    let r = reader(app)
    r.stayHere()
    await scroll(app, to: 0.4)
    func fromBottom(_ id: String?) async -> (String, Double) {
      let x = await js(
        app, """
          var top = document.documentElement.classList.contains('verso-focus') ? 52 : 0
          var e = id ? document.querySelector('[data-block-id="' + id + '"]') : Array.from(document.querySelectorAll('[data-block-id]')).find(function (e) { return e.getBoundingClientRect().top >= top })
          return { id: e.getAttribute('data-block-id'), y: innerHeight - e.getBoundingClientRect().top }
          """, ["id": id ?? ""]) as? [String: Any]
      return (x?["id"] as? String ?? "-", (x?["y"] as? NSNumber)?.doubleValue ?? .nan)
    }
    let before = await fromBottom(nil)
    r.focus.enter()
    try? await Task.sleep(for: .milliseconds(900))
    let inside = await fromBottom(before.0)
    Smoke.check(abs(inside.1 - before.1) < 1 && r.bridge!.webView.frame.size == window.contentView?.bounds.size, "进入专注：铺满窗口，正在读的那段不动 \(before) → \(inside)")
    Smoke.check(window.standardWindowButton(.closeButton)?.alphaValue == 0, "红绿灯收起")
    r.mouseMoved(fromTop: 5, fromBottom: 800)
    try? await Task.sleep(for: .milliseconds(300))
    Smoke.check(r.focus.barVisible && r.progressVisible && window.standardWindowButton(.closeButton)?.alphaValue == 1, "鼠标到顶部：工具栏和进度小字出现")
    await snap(app, "focus-bar")
    r.mouseMoved(fromTop: 400, fromBottom: 400)
    Smoke.check(!r.focus.barVisible && !r.progressVisible, "移开就收")
    Smoke.check(r.escape() && !r.focus.isActive, "Esc 退出专注")
    try? await Task.sleep(for: .milliseconds(900))
    let after = await fromBottom(before.0)
    Smoke.check(abs(after.1 - before.1) < 1, "退出时也不动：\(after)")
  }

  /// 真的按键：放进自己的事件队列，由快捷键监视器接住
  private static func keys(_ app: AppStore, _ window: NSWindow, _ o: BookOutline) async {
    let r = reader(app)
    func press(_ s: String, _ code: UInt16) async {
      guard let e = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code)
      else { return }
      NSApp.postEvent(e, atStart: false)
      try? await Task.sleep(for: .milliseconds(250))
    }
    await press("t", 17)
    let opened = r.tocOpen, cursor = r.tocCursor
    await press("\u{F701}", 125)
    let moved = r.tocCursor != cursor
    await press("\u{1B}", 53)
    Smoke.check(opened && moved && !r.tocOpen, "T 打开目录，下键移动，Esc 收起")
    await press(app.settings.shortcutKey(.toggleFocus), 3)
    let focused = r.focus.isActive
    await press("\u{1B}", 53)
    Smoke.check(focused && !r.focus.isActive && !app.focus.isActive, "F 进专注，Esc 退出")
    await scroll(app, to: 0)
    await press(app.settings.shortcutKey(.next), 38)
    await shown(app, o.chapters[2].id)
    await press(" ", 49)
    try? await Task.sleep(for: .milliseconds(500))
    let y = (await js(app, "return window.scrollY") as? NSNumber)?.doubleValue ?? 0
    Smoke.check(y > 300 && r.chapter?.id == o.chapters[2].id, "空格翻一页")
    await scroll(app, to: 1)
    await press(" ", 49)
    await shown(app, o.chapters[3].id)
    await press(app.settings.shortcutKey(.previous), 40)
    await shown(app, o.chapters[2].id)
  }

  /// 抽屉里「写成卡片」：收起书，到笔记页编辑这张卡片；想法搬过去
  private static func writingACard(_ app: AppStore, _ book: Book) async throws {
    guard let svc = app.env.notes else { return Smoke.fail("没有笔记服务") }
    app.openBook(book.id)
    await Smoke.waitUntil { app.bookReader?.notes.excerpts.count == 2 }
    guard let e = reader(app).notes.excerpts.last else { return Smoke.check(false, "书里有摘录") }
    reader(app).notes.writeCard(e)
    await Smoke.waitUntil { app.notes.hasOpenCard }
    let after = try await svc.excerpt(e.id)
    Smoke.check(app.bookReader == nil && app.selection == .notes && app.notes.hasOpenCard, "写成卡片：到了笔记页，卡片打开着")
    let body = try await svc.card(after.cards.first?.id ?? -1).card.body
    Smoke.check(after.note.isEmpty && body.contains("回一句"), "想法搬进卡片：\(body)")
  }

  private static func finishing(_ app: AppStore, _ books: any BookService, _ book: Book, _ o: BookOutline) async throws {
    let r = reader(app)
    r.openToc(r.tocRows.last { $0.chapterId == o.chapters[3].id && !$0.isPart }!)
    await shown(app, o.chapters[3].id)
    await scroll(app, to: 1)
    r.space(up: false, turn: true)
    await shown(app, o.chapters[4].id)
    let text = await js(app, "return document.getElementById('verso-end').textContent") as? String ?? ""
    Smoke.check(text.contains("读完了") && !text.contains("下一章"), "最后一章：\(text)")
    await snap(app, "finished")
    // 一屏放得下：停 3 秒算读到末尾
    try? await Task.sleep(for: .milliseconds(3200))
    await r.flush()
    let b = try await books.book(book.id)
    Smoke.check(b.state == .finished && b.percent == 100 && r.bookPercent == 100, "书标为读完，全书 100%")
  }
}
