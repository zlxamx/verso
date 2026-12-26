// make smoke-focus：专注模式走一遍——进入、工具栏、切文章、文末（含自动取下一页、最后一篇）、翻译途中进出、窄窗口、退出。
// 每次进出都核对：正在读的那一段在屏幕上没动、没有误存阅读位置、还是同一个 WKWebView。翻译用本地模拟接口。

import AppKit
import VersoModels
import WebKit

enum SmokeFocus {
  static func run(_ app: AppStore) async {
    guard let kit = app.env.kit, let window = KeyboardShortcuts.shared.mainWindow else { return Smoke.fail("库没打开或没有窗口") }
    // 提示次数是用户的，走完还回去
    let hints = UserDefaults.standard.integer(forKey: FocusStore.hintKey)
    defer { UserDefaults.standard.set(hints, forKey: FocusStore.hintKey) }
    UserDefaults.standard.set(0, forKey: FocusStore.hintKey)
    app.setUnreadOnly(false)
    app.select(.all)
    await Smoke.waitUntil { !app.list.loading && app.list.rows.count > 40 }
    guard let long = await longArticle(app, kit.articles) else { return Smoke.fail("没有合适的长文") }
    window.setContentSize(NSSize(width: 1280, height: 820))
    app.list.select(long)
    await opened(app, long)
    await Smoke.waitUntil { !app.reader.fetchingFullText }
    await enterAndLeave(app, window, "平时的窗口")
    await toolbar(app, window)
    await translating(app, window)
    window.setContentSize(NSSize(width: 1000, height: 640))
    try? await Task.sleep(for: .milliseconds(500))
    await enterAndLeave(app, window, "窄窗口（重新换行）")
    window.setContentSize(NSSize(width: 1280, height: 820))
    await fullScreen(app, window)
    await neighbors(app)
    await lastArticle(app, window)
    UserDefaults.standard.set(hints, forKey: FocusStore.hintKey)
    Smoke.exitIfFailed()
  }

  private static func longArticle(_ app: AppStore, _ articles: any ArticleService) async -> Int64? {
    for row in app.list.rows.prefix(40) {
      if let a = try? await articles.get(row.id), a.wordCount > 1500, a.contentHtml.count < 80_000 { return row.id }
    }
    return nil
  }

  private static func opened(_ app: AppStore, _ id: Int64) async {
    await Smoke.waitUntil { app.reader.article?.id == id && app.reader.loadingId == nil }
    try? await Task.sleep(for: .milliseconds(300))
  }

  private static func endText(_ app: AppStore) async -> String {
    await app.reader.bridge.call("var e = document.getElementById('verso-end'); return e && !e.hidden ? e.textContent : ''") as? String ?? ""
  }

  /// 屏幕上第一个露出开头的段落：id 和离窗口底多远（网页的下沿贴着窗口底）
  private static func spot(_ app: AppStore, _ id: String? = nil) async -> (id: String, fromBottom: Double) {
    let r = await app.reader.bridge.call(
      """
      var top = document.documentElement.classList.contains('verso-focus') ? 52 : 0
      var e = id ? document.querySelector('[data-block-id="' + id + '"]') : Array.from(document.querySelectorAll('[data-block-id]')).find(function (e) {
        var r = e.getBoundingClientRect(); return r.height > 0 && r.top >= top })
      return e ? { id: e.getAttribute('data-block-id'), y: innerHeight - e.getBoundingClientRect().top } : {}
      """, ["id": id ?? ""]) as? [String: Any]
    return (r?["id"] as? String ?? "-", (r?["y"] as? NSNumber)?.doubleValue ?? .nan)
  }

  /// 这里是一下子跳到中间的，上方的图还没载入；测量途中载入会撑开正文、按新布局重报位置，那不算进出专注造成的
  private static func imagesLoaded(_ app: AppStore) async {
    await app.reader.bridge.call("document.querySelectorAll('#verso-article img').forEach(function (i) { i.loading = 'eager' })")
    for _ in 0..<50 {
      let waiting = await app.reader.bridge.call(
        "return Array.from(document.querySelectorAll('#verso-article img')).some(function (i) { return !i.complete })") as? Bool
      if waiting == false { return }
      try? await Task.sleep(for: .milliseconds(100))
    }
  }

  private static func enterAndLeave(_ app: AppStore, _ window: NSWindow, _ name: String) async {
    let web = app.reader.bridge.webView
    let sidebar = app.sidebarCollapsed
    await app.reader.bridge.call("window.dispatchEvent(new Event('wheel')); window.scrollTo(0, document.getElementById('verso-article').offsetHeight * 0.4)")
    await imagesLoaded(app)
    try? await Task.sleep(for: .milliseconds(900))
    let id = app.reader.article?.id ?? 0
    let saved = (try? await app.env.positions?.progress([id]))?[id]
    let before = await spot(app)
    let normalWidth = web.frame.width

    app.focus.enter()
    try? await Task.sleep(for: .milliseconds(1200))
    let inside = await spot(app, before.id)
    Smoke.check(abs(inside.fromBottom - before.fromBottom) < 1, "\(name)：进入时 \(before.id) 不动 \(before.fromBottom) → \(inside.fromBottom)")
    let content = window.contentView?.bounds.size ?? .zero
    Smoke.check(web.frame.size == content && web.frame.width > normalWidth, "\(name)：正文铺满窗口 \(web.frame.size)")
    Smoke.check(lights(window) == 0 && !app.focus.barVisible, "\(name)：红绿灯和工具栏收起")
    if let out = app.env.smokePath { _ = await Smoke.snapshot(app: app, output: out.replacingOccurrences(of: ".png", with: "-\(name.prefix(4)).png")) }

    Smoke.check(window.firstResponder === web, "\(name)：键盘焦点在正文上")

    app.focus.exit()
    try? await Task.sleep(for: .milliseconds(1200))
    let after = await spot(app, before.id)
    Smoke.check(abs(after.fromBottom - before.fromBottom) < 1, "\(name)：退出时 \(before.id) 不动 → \(after.fromBottom)")
    Smoke.check(web.frame.width == normalWidth && lights(window) == 1 && app.sidebarCollapsed == sidebar, "\(name)：三栏和红绿灯都回来")
    Smoke.check((try? await app.env.positions?.progress([id]))?[id] == saved, "\(name)：没有误存阅读位置")
    Smoke.check(web === app.reader.bridge.webView && web.window === window, "\(name)：WKWebView 没重建")
    Smoke.check(selectedRowVisible(window), "\(name)：列表选中当前文章并看得到")
  }

  private static func lights(_ window: NSWindow) -> CGFloat { window.standardWindowButton(.closeButton)?.alphaValue ?? -1 }

  private static func selectedRowVisible(_ window: NSWindow) -> Bool {
    func find(_ v: NSView) -> ArticleNSTableView? { (v as? ArticleNSTableView) ?? v.subviews.lazy.compactMap(find).first }
    guard let table = window.contentView.flatMap(find), table.selectedRow >= 0 else { return false }
    return table.visibleRect.contains(table.rect(ofRow: table.selectedRow))
  }

  /// 不动用户的鼠标：把「鼠标移动」事件放进自己的队列，由窗口按跟踪区派发（App 不在前台时系统不派发，直接告诉 FocusStore）
  private static func moveMouse(_ window: NSWindow, fromTop y: CGFloat) async {
    let at = NSPoint(x: window.frame.width / 2, y: window.frame.height - y)
    if NSApp.isActive, let e = NSEvent.mouseEvent(
      with: .mouseMoved, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
    {
      NSApp.postEvent(e, atStart: false)
    } else {
      Log.info("smoke-focus：App 不在前台，没走真实的鼠标跟踪")
      KeyboardShortcuts.shared.app?.focus.mouseMoved(fromTop: y)
    }
    try? await Task.sleep(for: .milliseconds(300))
  }

  private static func fullScreen(_ app: AppStore, _ window: NSWindow) async {
    window.toggleFullScreen(nil)
    await Smoke.waitUntil { window.styleMask.contains(.fullScreen) }
    try? await Task.sleep(for: .milliseconds(1500))
    await enterAndLeave(app, window, "系统全屏")
    Smoke.check(window.styleMask.contains(.fullScreen), "进出专注不影响系统全屏")
    // 专注着退出系统全屏：红绿灯仍收着
    app.focus.enter()
    window.toggleFullScreen(nil)
    await Smoke.waitUntil { !window.styleMask.contains(.fullScreen) }
    try? await Task.sleep(for: .milliseconds(1500))
    Smoke.check(app.focus.isActive && lights(window) == 0 && app.reader.bridge.webView.frame.size == window.contentView?.bounds.size, "专注时退出系统全屏，仍是专注的样子")
    app.focus.exit()
    try? await Task.sleep(for: .milliseconds(500))
  }

  private static func toolbar(_ app: AppStore, _ window: NSWindow) async {
    app.focus.enter()
    try? await Task.sleep(for: .milliseconds(700))
    let before = await spot(app)
    await moveMouse(window, fromTop: 5)
    let shown = await spot(app, before.id)
    Smoke.check(app.focus.barVisible && lights(window) == 1, "鼠标到顶部：工具栏和红绿灯出现")
    Smoke.check(shown.fromBottom == before.fromBottom, "工具栏出现时正文不动")
    await moveMouse(window, fromTop: 300)
    Smoke.check(!app.focus.barVisible && lights(window) == 0, "移开后收起")
    await app.articleNotes.open()
    Smoke.check(app.focus.escape() && !app.articleNotes.isOpen && app.focus.isActive, "Esc 先关笔记抽屉")
    Smoke.check(app.focus.escape() && !app.focus.isActive, "再按一次才退出")
    try? await Task.sleep(for: .milliseconds(500))
  }

  /// 翻译途中进出：翻译不停，正在读的那段不动
  private static func translating(_ app: AppStore, _ window: NSWindow) async {
    let reader = app.reader
    guard let id = reader.article?.id, let t = app.env.translation else { return Smoke.fail("没有打开文章") }
    try? await t.clear(id)
    app.list.select(nil)
    app.list.select(id)
    await opened(app, id)
    await reader.bridge.call("window.dispatchEvent(new Event('wheel')); window.scrollTo(0, 600)")
    reader.start(.continue)
    // 等眼前这一屏翻完再量：译文插进来本身就会推动正文，那不算进出专注造成的
    for _ in 0..<50 {
      let waiting = await reader.bridge.call(
        "return Array.from(document.querySelectorAll('.verso-zh-pending')).some(function (e) { return e.getBoundingClientRect().top < innerHeight + 300 })") as? Bool
      if reader.counts.done >= 3, waiting == false { break }
      try? await Task.sleep(for: .milliseconds(50))
    }
    for on in [true, false] {
      let before = await spot(app)
      on ? app.focus.enter() : app.focus.exit()
      try? await Task.sleep(for: .milliseconds(150))
      let after = await spot(app, before.id)
      Smoke.check(reader.status == .running, "翻译途中\(on ? "进入" : "退出")：翻译还在进行（\(reader.counts.done)/\(reader.counts.total)）")
      Smoke.check(abs(after.fromBottom - before.fromBottom) < 1, "翻译途中\(on ? "进入" : "退出")：\(before.id) 不动 \(before.fromBottom) → \(after.fromBottom)")
    }
    for _ in 0..<300 where reader.status == .running { try? await Task.sleep(for: .milliseconds(100)) }
    try? await Task.sleep(for: .milliseconds(500))
    let nodes = await Smoke.zhNodes(reader)
    Smoke.check(reader.status == .done && nodes.contains("\"bad\":[]"), "翻完后译文都在：\(nodes)")
  }

  private static func neighbors(_ app: AppStore) async {
    let bridge = app.reader.bridge
    let rows = app.list.rows
    app.list.select(rows[1].id)
    await opened(app, rows[1].id)
    let plain = await endText(app)
    Smoke.check(plain.isEmpty, "平时「全部」里没有文末导航")
    app.focus.enter()
    try? await Task.sleep(for: .milliseconds(300))
    let text = await endText(app)
    Smoke.check(text.contains(rows[0].primaryTitle) && text.contains(rows[2].primaryTitle) && text.contains(rows[2].feedTitle), "专注时文末是前后两篇，标出订阅：\(text)")
    await bridge.call("document.querySelector('.verso-end-next').click()")
    await opened(app, rows[2].id)
    Smoke.check(app.reader.article?.id == rows[2].id && app.focus.isActive, "点下一篇，仍在专注")
    // 已加载的最后一行：不能说没有了，要自己取下一页
    let count = app.list.rows.count
    let edge = app.list.rows[count - 1]
    app.list.select(edge.id)
    await opened(app, edge.id)
    await Smoke.waitUntil { app.list.rows.count > count }
    try? await Task.sleep(for: .milliseconds(300))
    let more = await endText(app)
    Smoke.check(app.list.rows.count > count && more.contains(app.list.rows[count].primaryTitle), "快到末尾时自动取下一页：\(count) → \(app.list.rows.count)")
    app.focus.exit()
    try? await Task.sleep(for: .milliseconds(300))
    let gone = await endText(app)
    Smoke.check(gone.isEmpty, "退出后去掉文末导航")
  }

  /// 工作库里每个源都有上百篇：挑最小的，一页一页取到头
  private static func lastArticle(_ app: AppStore, _ window: NSWindow) async {
    guard let feed = app.tree.feeds.min(by: { app.unread(feed: $0) < app.unread(feed: $1) }) else { return Smoke.fail("没有源") }
    app.select(.feed(feed.id))
    await Smoke.waitUntil { !app.list.loading && app.list.rows.first?.feedId == feed.id }
    var count = 0
    while app.list.rows.count > count {
      count = app.list.rows.count
      app.list.loadMore()
      await Smoke.waitUntil { !app.list.loading }
    }
    guard let last = app.list.rows.last?.id else { return Smoke.fail("列表是空的") }
    app.list.select(last)
    await opened(app, last)
    app.focus.enter()
    try? await Task.sleep(for: .milliseconds(800))
    await app.reader.bridge.call("window.dispatchEvent(new Event('wheel')); window.scrollTo(0, 1e7)")
    try? await Task.sleep(for: .milliseconds(500))
    let text = await endText(app)
    Smoke.check(text == "后面没有了这是“\(feed.title)”列表的最后一篇。回到列表", text)
    Smoke.check(app.reader.scrollPercent == 100, "读到底进度 100%")
    await app.reader.bridge.call("document.querySelector('.verso-end-last button').click()")
    await Smoke.waitUntil { !app.focus.isActive }
    try? await Task.sleep(for: .milliseconds(800))
    Smoke.check(!app.focus.isActive && app.reader.article?.id == last && selectedRowVisible(window), "回到列表：退出专注，选中这篇")
  }
}
