// make smoke-search：文章搜索和正文查找在真的窗口、WebKit 里走一遍，按键走事件队列。文章从真实库的副本里挑一篇长的，
// 书由 make-book.py 生成（先滚动、再双页）。截图在 build/smoke-search/（要录屏权限，没有就跳过）。

import AppKit
import VersoModels
import WebKit

enum SmokeSearch {
  private static var window: NSWindow { KeyboardShortcuts.shared.mainWindow! }

  static func run(_ app: AppStore, book: URL) async {
    guard let kit = app.env.kit else { return Smoke.fail("库没打开") }
    window.setContentSize(NSSize(width: 1280, height: 820))
    app.setUnreadOnly(false)
    app.select(.all)
    await Smoke.waitUntil { !app.list.loading && app.list.rows.count > 10 }
    var long: Article?
    for row in app.list.rows where long == nil {
      if let a = try? await kit.articles.get(row.id), a.wordCount > 1500, a.item.translationState == .none { long = a }
    }
    guard let long else { return Smoke.fail("没有合适的长文") }
    let word = await searching(app, long)
    await finding(app, long, word)
    await scopes(app, word)
    if let url = ProcessInfo.processInfo.environment["VERSO_SMOKE_PAGE"] { await savingPage(app, url) }
    await inBook(app, book)
    app.updateSettings { $0.bookLayout = .scroll }
    try? await Task.sleep(for: .milliseconds(200))
    Smoke.exitIfFailed()
    exit(0)
  }

  // MARK: - 工具

  private static func press(_ s: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []) async {
    guard let e = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code)
    else { return }
    NSApp.postEvent(e, atStart: false)
    try? await Task.sleep(for: .milliseconds(300))
  }

  private static func shot(_ name: String) async {
    let dir = URL(filePath: "build/smoke-search")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let p = Process()
    p.executableURL = URL(filePath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "-o", "-l\(window.windowNumber)", dir.appending(path: name + ".png").path]
    try? p.run()
    while p.isRunning { try? await Task.sleep(for: .milliseconds(30)) }
  }

  /// 现在标着几处、当前那一处的文字、它在不在屏幕里
  private static func marks(_ b: ReaderBridge) async -> (count: Int, text: String, visible: Bool) {
    let r = await b.call("""
      var all = CSS.highlights.get('verso-find'), cur = CSS.highlights.get('verso-find-at')
      if (!cur || !cur.size) return { n: 0, t: '', v: false }
      var r = Array.from(cur)[0], q = r.getBoundingClientRect()
      return { n: all.size + cur.size, t: r.toString(), v: q.top >= 0 && q.bottom <= innerHeight && q.left >= 0 && q.right <= innerWidth }
      """) as? [String: Any]
    return ((r?["n"] as? NSNumber)?.intValue ?? 0, r?["t"] as? String ?? "", r?["v"] as? Bool ?? false)
  }

  private static func settle(_ app: AppStore, _ text: String) async {
    app.list.typeSearch(text)
    await Smoke.waitUntil { app.list.search == text && !app.list.loading }
    try? await Task.sleep(for: .milliseconds(250))
  }

  // MARK: - 列表里搜

  /// 用文章后半段里的一个长词去搜；返回那个词
  private static func searching(_ app: AppStore, _ a: Article) async -> String {
    app.list.select(a.id)
    await Smoke.waitUntil { app.reader.article?.id == a.id && app.reader.loadingId == nil }
    let word = await app.reader.bridge.call("""
      var t = document.getElementById('verso-article').innerText
      var w = t.slice(t.length * 0.6).match(/[A-Za-z]{8,}/g) || t.slice(t.length * 0.6).match(/[\\u4e00-\\u9fff]{4}/g) || ['']
      return w[0]
      """) as? String ?? ""
    app.list.select(app.list.rows.first { $0.id != a.id }?.id)
    try? await Task.sleep(for: .milliseconds(500))
    let rows = app.list.rows.map(\.id)
    await press("F", 3, [.command, .shift])
    Smoke.check(app.list.searchOpen && window.firstResponder is NSText, "⇧⌘F 打开搜索框，焦点在里面")
    let t0 = ContinuousClock.now
    await settle(app, word)
    Log.info(String(format: "smoke-search：搜「%@」%d 篇，%.0f ms（含停顿 250 + 等 250）", word, app.list.rows.count, millis(since: t0)))
    Smoke.check(app.list.rows.contains { $0.id == a.id }, "搜到了那一篇")
    let row = app.list.rows.first { $0.id == a.id }
    Smoke.check(row.map { ($0.originalTitle + $0.snippet).localizedCaseInsensitiveContains(word) } ?? false, "那一行看得出为什么搜到：\(row?.snippet.prefix(50) ?? "")")
    await shot("1-list")
    app.list.select(a.id)
    await Smoke.waitUntil { app.reader.article?.id == a.id && app.reader.find.isOpen }
    try? await Task.sleep(for: .milliseconds(500))
    let m = await marks(app.reader.bridge)
    Smoke.check(m.count > 0 && m.count == app.reader.find.result.total && m.visible && m.text.lowercased() == word.lowercased(), "打开后停在命中的地方：\(m)")
    await shot("2-opened")
    await settle(app, "没有这样的字句xyzzy")
    Smoke.check(app.list.rows.isEmpty, "搜不到时列表是空的")
    await shot("3-empty")
    app.list.endSearch()
    await Smoke.waitUntil { !app.list.loading && app.list.rows.map(\.id) == rows }
    Smoke.check(app.list.rows.map(\.id) == rows, "结束搜索后列表恢复原样")
    return word
  }

  private static func scopes(_ app: AppStore, _ word: String) async {
    app.select(.unread)
    app.searchArticles()
    await settle(app, word)
    Smoke.check(!app.list.rows.isEmpty, "在「未读」里也能搜到读过的")
    app.select(.all)
    await Smoke.waitUntil { !app.list.loading }
    Smoke.check(!app.list.searchOpen && app.list.rows.count > 10, "换范围就结束搜索")
  }

  // MARK: - 正文里找

  private static func finding(_ app: AppStore, _ a: Article, _ word: String) async {
    let find = app.reader.find
    let b = app.reader.bridge
    await press("\u{1B}", 53)
    let gone = await marks(b).count
    Smoke.check(!find.isOpen && gone == 0, "Esc 收起，标记去掉")
    await press("f", 3, .command)
    Smoke.check(find.isOpen && find.focused && window.firstResponder is NSText, "⌘F 打开，焦点在查找框")
    find.type("the")
    try? await Task.sleep(for: .milliseconds(400))
    if find.result.total < 4 { find.type("的") }
    try? await Task.sleep(for: .milliseconds(400))
    let n = max(find.result.total, 1), at = find.result.at
    await press("\r", 36)
    await press("g", 5, .command)
    Smoke.check(n > 3 && find.result.at == (at + 1) % n + 1, "回车和 ⌘G 到下一处：\(at) → \(find.result)")
    await press("G", 5, [.command, .shift])
    let m = await marks(b)
    Smoke.check(find.result.at == at % n + 1 && m.visible && m.count == n, "⇧⌘G 回上一处，在屏幕里：\(m)")
    await shot("4-find")
    let anchor = await b.call("return VersoReader.anchorTopOf((VersoReader.anchor() || {}).id)") as? NSNumber
    find.close()
    try? await Task.sleep(for: .milliseconds(200))
    let after = await b.call("return VersoReader.anchorTopOf((VersoReader.anchor() || {}).id)") as? NSNumber
    Smoke.check(anchor == after, "查找条收起时正文不动")
  }

  // MARK: - 存网页

  private static func savingPage(_ app: AppStore, _ url: String) async {
    app.pasteboard = NSPasteboard(name: .init("verso-smoke"))
    func paste(_ s: String) async {
      app.pasteboard.clearContents()
      app.pasteboard.setString(s, forType: .string)
      window.makeFirstResponder(nil)
      await press("v", 9, .command)
    }
    await paste("这不是网址")
    Smoke.check(!app.savingPage && app.savedPages == nil, "剪贴板里不是网址：不管")
    app.select(.starred)
    await paste(url)
    await Smoke.waitUntil { !app.savingPage && app.reader.article?.url == url && app.reader.loadingId == nil }
    guard let a = app.reader.article, a.url == url, let feed = app.savedPages else { return Smoke.check(false, "⌘V 存下并打开：\(app.toast?.message ?? "-")") }
    try? await Task.sleep(for: .seconds(2))
    Smoke.check(app.selection == .feed(feed.id) && app.list.rows.first?.id == a.id, "⌘V 存下并打开「\(a.item.title)」\(a.author ?? "")")
    let images = await app.reader.bridge.call("""
      var all = Array.from(document.querySelectorAll('#verso-article img'))
      all.forEach(i => { i.loading = 'eager' })
      await new Promise(r => setTimeout(r, 2500))
      return { n: all.length, ok: all.filter(i => i.naturalWidth > 1).length }
      """) as? [String: Any]
    Smoke.check(images?["n"] as? Int == images?["ok"] as? Int, "图片都显示：\(images ?? [:])")
    await shot("6-page")
    let n = app.list.rows.count
    app.select(.all)
    await paste(url)
    await Smoke.waitUntil { !app.savingPage && app.selection == .feed(feed.id) && !app.list.loading }
    Smoke.check(app.list.rows.count == n && app.reader.article?.id == a.id, "再存一次：打开原来那篇，不重复")
    app.select(.all)
    let saving = Task { await app.savePage(url) }
    await Task.yield()
    app.select(.starred)
    _ = await saving.value
    Smoke.check(app.selection == .starred && app.toast?.actionLabel == "打开", "存的时候去看别的了：不拉走，只给「打开」")
    app.runToastAction()
    await Smoke.waitUntil { app.reader.article?.id == a.id && app.selection == .feed(feed.id) && !app.list.loading }
    Smoke.check(app.reader.article?.id == a.id, "点「打开」到那一篇")
    app.deletePage(a.id)
    await Smoke.waitUntil { app.list.rows.isEmpty }
    Smoke.check(app.list.rows.isEmpty && app.reader.article == nil, "删除后列表空了，正文关上")
  }

  // MARK: - 书

  private static func inBook(_ app: AppStore, _ url: URL) async {
    guard let books = app.env.books else { return }
    var item: BookImportItem?
    for await i in books.previewImport([url]) { item = i }
    guard let item, case .added(let book) = try? await books.importBook(item, keepBoth: true) else { return Smoke.fail("没有导入成功") }
    for layout in [BookLayout.scroll, .spread] {
      app.updateSettings { $0.bookLayout = layout }
      await Smoke.waitUntil { app.settings.bookLayout == layout }
      app.openBook(book.id)
      await Smoke.waitUntil { app.bookReader?.chapter != nil && app.bookReader?.loading == false }
      guard let r = app.bookReader, let b = r.bridge else { return Smoke.fail("书没打开") }
      while r.outline?.chapters.firstIndex(where: { $0.id == r.chapter?.id }) ?? 9 < 2 {
        r.step(1)
        try? await Task.sleep(for: .milliseconds(700))
      }
      await press("f", 3, .command)
      r.find.type("the")
      try? await Task.sleep(for: .milliseconds(400))
      let n = r.find.result.total
      r.find.step(-1)
      try? await Task.sleep(for: .milliseconds(500))
      let m = await marks(b)
      Smoke.check(n > 3 && r.find.result.at > 0 && m.visible, "书（\(layout.rawValue)）：找到 \(n) 处，往回绕，在眼前：\(m)")
      await shot("5-book-\(layout.rawValue)")
      let id = r.chapter?.id
      r.step(1)
      await Smoke.waitUntil { r.chapter?.id != id && !r.loading }
      try? await Task.sleep(for: .milliseconds(500))
      let next = await marks(b)
      Smoke.check(r.find.isOpen && next.count == r.find.result.total && next.count > 0, "换章接着找：\(r.find.result)")
      await press("\u{1B}", 53)
      Smoke.check(!r.find.isOpen && app.bookReader != nil, "Esc 只收起查找")
      app.leaveBook()
      await Smoke.waitUntil { app.bookReader == nil }
    }
  }
}
