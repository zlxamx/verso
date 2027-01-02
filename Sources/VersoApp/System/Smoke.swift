// make smoke：启动 → 等列表加载 → 打开第一篇 → 把窗口（含 WKWebView 内容）画到 PNG → 退出。
// VERSO_SMOKE_ARTICLE=<id> 打开指定文章；VERSO_SMOKE_SWITCH=1 轮流切换范围和文章，日志里记耗时（S2-07 / S2-16）；
// VERSO_SMOKE_SKIM=1 截速览模式；VERSO_SMOKE_SCHEME=dark 截深色。
// VERSO_MOCK_DEEPSEEK=<本地模拟地址>（make smoke-translate）：清掉这篇的译文后流式翻译整篇，核对首段时间、视口优先、
// 进度、模式切换时锚点不动、切走再切回直接显示译文；任何一项不过退出码 1。
// VERSO_SMOKE_PDF=<路径>（make smoke-pdf）：深色下导出 PDF，检查 A4、浅色、外观恢复。
// VERSO_SMOKE_NOTES=1 / VERSO_SMOKE_CARDS=1（make smoke-notes / smoke-cards）：笔记与卡片的真实界面自查，见 SmokeNotes / SmokeCards。
// VERSO_SMOKE_P3=1（make smoke-p3）：笔记 Phase 3（本文笔记抽屉、双语摘录、Markdown 导出），见 SmokeP3。
// VERSO_SMOKE_CHAIN=1（make smoke-chain）：笔记改版与思维链连读（卡片阅读 / 连读 / 待整理，浅色和深色截图），见 SmokeChain。
// VERSO_SMOKE_SHARE=<目录>（make smoke-share）：分享为图片，各种组合直接写成 PNG、截两种面板，见 SmokeShare。
// VERSO_SMOKE_FULLTEXT=1（make smoke-fulltext）：翻译途中换成全文、网页进程退出后恢复，见 SmokeFullText。
// VERSO_SMOKE_READING=1（make smoke-reading）：文末上一篇 / 下一篇、阅读位置的保存与恢复、缩略图开关，见 SmokeReading。
// VERSO_SMOKE_FOCUS=1（make smoke-focus）：专注模式，见 SmokeFocus。
// VERSO_SMOKE_BOOK=<epub>（make smoke-book）：图书阅读页的图片通道、CSP、书内链接、章内定位，见 SmokeBook。
// VERSO_SMOKE_SHELF=both|only|restore（make smoke-shelf）：书架、侧栏、导入、首次打开，见 SmokeShelf。
// VERSO_SMOKE_BOOK_READER=<epub>（make smoke-book-reader）：图书阅读视图走一遍，见 SmokeBookReader。
// VERSO_SMOKE_BOOK_SPREAD=<目录>（make smoke-book-spread）：双页版式，见 SmokeBookSpread。
// VERSO_SMOKE_REAL_BOOKS=<目录>（make book-spread）：真实的书排成双页有没有毛病，见 SmokeRealBooks。
// VERSO_SMOKE_BOOKS=read|restart（make smoke-books）：从导入到读完、删除的整条主流程，见 SmokeBooks。
// VERSO_SMOKE_BOOK_NOTES=<目录>（make smoke-book-notes）：笔记按书、按章整理，见 SmokeBookNotes。
// VERSO_SMOKE_FEED_REVIEW=1（make smoke-feed-review）：整理订阅的面板，见 SmokeFeedReview。
// VERSO_SMOKE_UPDATE=<结果文件>（make smoke-update）：应用内更新从检查到重启，见 SmokeUpdate。
// VERSO_SMOKE_QUIT=1（make smoke-quit）：卡片正文输入后立即退出，Makefile 查库确认退出前存掉了。

import AppKit
import PDFKit
import WebKit

enum Smoke {
  static func run(app: AppStore, output: String) async {
    let env = ProcessInfo.processInfo.environment
    if env["VERSO_SMOKE_SCHEME"] == "dark" { NSApp.appearance = NSAppearance(named: .darkAqua) }
    if let mode = env["VERSO_SMOKE_SHELF"] { await SmokeShelf.run(app, mode: mode) }
    if let mode = env["VERSO_SMOKE_BOOKS"] { await SmokeBooks.run(app, mode: mode) }
    if let dir = env["VERSO_SMOKE_REAL_BOOKS"] { await SmokeRealBooks.run(app, dir: URL(filePath: dir)) }
    if let dir = env["VERSO_SMOKE_BOOK_SPREAD"] { await SmokeBookSpread.run(app, dir: URL(filePath: dir)) }
    await waitUntil { app.list.loadedOnce && app.treeLoaded }
    if env["VERSO_SMOKE_SCHEME"] == "dark" { NSApp.appearance = NSAppearance(named: .darkAqua) }
    // VERSO_SMOKE_IDLE=1（S5 迁移演练）：只等列表上屏就退出，不打开文章（打开会标已读，改变计数）
    if env["VERSO_SMOKE_IDLE"] != nil {
      Log.info(String(format: "smoke 内存：启动后空闲 %.1f MB", footprintMB()))
      Log.info(String(format: "smoke-idle：列表 %d 行，订阅 %d 个，未读 %d；进程启动后 %.0f ms，首次列表上屏 %.0f ms", app.list.rows.count, app.tree.feeds.count, app.counts.unread, msSinceProcessStart(), app.firstListRenderedMs ?? -1))
      exit(app.env.startupError == nil && !app.list.rows.isEmpty ? 0 : 1)
    }
    if let book = env["VERSO_SMOKE_BOOK"] { await SmokeBook.run(app, book: URL(filePath: book)) }
    if let book = env["VERSO_SMOKE_BOOK_READER"] { await SmokeBookReader.run(app, book: URL(filePath: book)) }
    if let dir = env["VERSO_SMOKE_BOOK_NOTES"] { await SmokeBookNotes.run(app, dir: URL(filePath: dir)) }
    if let file = env["VERSO_SMOKE_UPDATE"] { return await SmokeUpdate.run(app, result: URL(filePath: file)) }
    if env["VERSO_SMOKE_FEED_REVIEW"] != nil { await SmokeFeedReview.run(app) }
    if let book = env["VERSO_SMOKE_SEARCH"] { await SmokeSearch.run(app, book: URL(filePath: book)) }
    if env["VERSO_SMOKE_SWITCH"] != nil { await switchAround(app) }
    if let ids = env["VERSO_SMOKE_OPEN_IDS"] { await openTranslated(app, ids.split(separator: ",").compactMap { Int64($0) }) }
    if let id = env["VERSO_SMOKE_ARTICLE"].flatMap(Int64.init) {
      app.list.select(id)
    } else if let first = app.list.rows.first {
      app.list.select(first.id)
    }
    await app.reader.bridge.waitUntilReady()
    await waitUntil { app.reader.article != nil || app.reader.error != nil }
    if env["VERSO_SMOKE_SKIM"] != nil { app.skimMode = true }
    #if DEBUG
      if env["VERSO_SMOKE_FULLTEXT"] != nil { await fullText(app) }
    #endif
    if env["VERSO_SMOKE_FOCUS"] != nil { await SmokeFocus.run(app) } else if env["VERSO_MOCK_DEEPSEEK"] != nil { await translate(app) }
    if let pdf = env["VERSO_SMOKE_PDF"] { await exportPDF(app, to: URL(filePath: pdf)) }
    if env["VERSO_SMOKE_SYSTEM"] != nil { await SmokeSystem.run(app) }
    if env["VERSO_SMOKE_NOTES"] != nil { await SmokeNotes.run(app) }
    if env["VERSO_SMOKE_CARDS"] != nil { await SmokeCards.run(app) }
    if env["VERSO_SMOKE_READING"] != nil { await SmokeReading.run(app) }
    if env["VERSO_SMOKE_QUIT"] != nil { await SmokeCards.quit(app) }
    if env["VERSO_SMOKE_P3"] != nil { await SmokeP3.run(app) }
    if env["VERSO_SMOKE_CHAIN"] != nil { await SmokeChain.run(app) }
    if let dir = env["VERSO_SMOKE_SHARE"] { await SmokeShare.run(app, dir: dir) }
    try? await Task.sleep(for: .seconds(2))
    await capture(app: app, output: output)
  }

  static func waitUntil(_ cond: () -> Bool) async {
    for _ in 0..<100 where !cond() { try? await Task.sleep(for: .milliseconds(100)) }
  }

  /// 轮流切换范围（全部 / 未读 / 星标 / 前几个源）和相邻文章，每次等列表或正文上屏
  static func switchAround(_ app: AppStore) async {
    let feeds = app.tree.feeds.prefix(5).map { SidebarItem.feed($0.id) }
    for item in [SidebarItem.unread, .starred] + feeds + [.all] {
      app.select(item)
      await waitUntil { !app.list.loading }
      try? await Task.sleep(for: .milliseconds(300))
    }
    // 顺序往下（J）：下一篇在打开上一篇后已预切段；再回看前 3 篇（缓存）
    let rows = Array(app.list.rows.prefix(8))
    for row in rows + Array(rows.prefix(3)) {
      app.list.select(row.id)
      await waitUntil { app.reader.article?.id == row.id }
      try? await Task.sleep(for: .milliseconds(300))
    }
  }

  /// make smoke-translate 的检查项
  static func translate(_ app: AppStore) async {
    let reader = app.reader
    guard let id = reader.article?.id, let t = app.env.translation else { return fail("没有打开文章") }
    try? await t.clear(id)
    app.list.select(nil)
    app.list.select(id)
    await waitUntil { reader.article?.id == id && reader.status == .none }
    try? await Task.sleep(for: .milliseconds(300))
    await reader.bridge.call("window.scrollTo(0, 600)")
    try? await Task.sleep(for: .milliseconds(200))
    let visible = await reader.bridge.visibleBlockIds()
    let t0 = ContinuousClock.now
    reader.translate()
    if reader.confirmLong { reader.confirmLong = false; reader.start(.continue) }
    await waitUntil { reader.counts.done > 0 }
    let firstMs = millis(since: t0)
    let first = reader.firstDoneBlockId ?? "-"
    Log.info(String(format: "smoke-translate：首段 %@ %.0f ms，视口内段落 %@", first, firstMs, visible.prefix(6).joined(separator: ",")))
    check(firstMs < 4000, "首段在 4 秒内出现")
    check(visible.contains(first), "首段在视口内")
    check(reader.status == .running, "顶栏处于翻译中")
    // 翻到一半停止：已翻段落都还在页面上（有字、不透明），没有残留骨架；再继续翻完
    await waitUntil { reader.counts.done >= 20 }
    reader.stop()
    await waitUntil { reader.status != .running }
    try? await Task.sleep(for: .milliseconds(500))
    let dom = await zhNodes(reader)
    Log.info("smoke-translate：停止后 \(reader.status.rawValue) \(reader.counts.done)/\(reader.counts.total)，页面 \(dom)")
    check(reader.status == .partial, "停止后是部分已译")
    check(dom.contains("\"bad\":[]"), "停止后已翻段落仍显示、无残留骨架")
    reader.translate()
    await waitUntil { reader.status == .running }
    for _ in 0..<600 where reader.status == .running { try? await Task.sleep(for: .milliseconds(100)) }
    try? await Task.sleep(for: .milliseconds(500))  // 等最后几段的淡入动画（0.18 s）走完
    let domDone = await zhNodes(reader)
    Log.info("smoke-translate：翻完后页面 \(domDone)")
    check(domDone.contains("\"bad\":[]"), "翻完后全部译文显示")
    Log.info("smoke-translate：结束 \(reader.status.rawValue) \(reader.counts.done)/\(reader.counts.total)，用时 \(Int(millis(since: t0))) ms")
    check(reader.status == .done, "整篇翻完")
    for mode in ["zh", "original", "bilingual"] {
      let before = await reader.bridge.call("return VersoReader.anchor()") as? [String: Any]
      reader.cycleMode()
      try? await Task.sleep(for: .milliseconds(300))
      guard let aid = before?["id"] as? String, let top = (before?["top"] as? NSNumber)?.doubleValue else { continue }
      let after = (await reader.bridge.call("return VersoReader.anchorTopOf(id)", ["id": aid]) as? NSNumber)?.doubleValue ?? .nan
      Log.info(String(format: "smoke-translate：切到 %@，锚点 %@ 位置 %.1f → %.1f", mode, aid, top, after))
      check(abs(after - top) < 2, "切到 \(mode) 时锚点不动")
    }
    // 切走再切回：直接显示译文（缓存）
    if let other = app.list.rows.first(where: { $0.id != id })?.id {
      app.list.select(other)
      await waitUntil { reader.article?.id == other }
      let t1 = ContinuousClock.now
      app.list.select(id)
      await waitUntil { reader.article?.id == id }
      Log.info(String(format: "smoke-translate：切回 %.0f ms，状态 %@", millis(since: t1), reader.status.rawValue))
      check(reader.status == .done && reader.counts.done == reader.counts.total, "切回后译文直接显示")
    }
    if failed { exit(1) }
  }

  /// 页面上的译文节点：数量，以及空的、半透明的、残留骨架的（前 5 个）
  static func zhNodes(_ reader: ReaderStore) async -> String {
    let js = """
      var bad = [], n = 0
      document.querySelectorAll('[data-verso-for]').forEach(function (e) {
        n++
        var id = e.getAttribute('data-verso-for'), op = getComputedStyle(e).opacity
        if (e.classList.contains('verso-zh-pending')) bad.push('pending:' + id)
        else if (!e.classList.contains('verso-zh-failed') && !e.textContent.trim()) bad.push('empty:' + id + ':' + e.className)
        else if (op !== '1') bad.push('opacity:' + id + ':' + op)
      })
      return JSON.stringify({ n: n, bad: bad.slice(0, 5) })
      """
    return (await reader.bridge.call(js) as? String) ?? "-"
  }

  /// make smoke-pdf：深色下导出 PDF（不弹保存框），检查 A4 分页、浅色背景、导出后外观恢复
  static func exportPDF(_ app: AppStore, to url: URL) async {
    guard let window = KeyboardShortcuts.shared.mainWindow ?? NSApp.mainWindow else { return fail("没有窗口") }
    let before = app.reader.bridge.webView.appearance
    do { try await PDFExport.export(bridge: app.reader.bridge, to: url, window: window) } catch { return fail("导出 PDF 失败：\(error)") }
    guard let doc = PDFDocument(url: url), let first = doc.page(at: 0) else { return fail("PDF 打不开") }
    let box = first.bounds(for: .mediaBox)
    check(abs(box.width - 595.28) < 2 && abs(box.height - 841.89) < 2, "A4 页面 \(Int(box.width))×\(Int(box.height)) pt")
    check(doc.pageCount >= 1, "共 \(doc.pageCount) 页")
    let text = (first.string ?? "").prefix(40).replacingOccurrences(of: "\n", with: " ")
    check(!text.isEmpty, "第一页有文字：\(text)")
    let thumb = first.thumbnail(of: NSSize(width: 120, height: 170), for: .mediaBox)
    if let tiff = thumb.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let c = rep.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB) {
      check(c.brightnessComponent > 0.9, String(format: "背景是浅色（亮度 %.2f）", c.brightnessComponent))
    } else {
      check(false, "取不到第一页像素")
    }
    check(app.reader.bridge.webView.appearance == before, "导出后阅读页外观恢复")
    let printClass = await app.reader.bridge.call("return document.documentElement.classList.contains('verso-print')") as? Bool
    try? await Task.sleep(for: .milliseconds(200))
    let after = await app.reader.bridge.call("return document.documentElement.classList.contains('verso-print')") as? Bool
    check(after == false, "导出后退出打印模式（导出刚结束时 \(printClass.map(String.init) ?? "-")）")
    if failed { exit(1) }
  }

  @MainActor private static var failed = false

  /// S5-03：逐篇打开 Electron 版翻过的文章，译文应直接显示（状态 done、段落全部 done），不发请求
  /// （脚本把 VERSO_MOCK_DEEPSEEK 指向一个不存在的端口，任何请求都会失败并记进日志）
  static func openTranslated(_ app: AppStore, _ ids: [Int64]) async {
    for id in ids {
      let t0 = ContinuousClock.now
      app.list.select(id)
      await waitUntil { app.reader.article?.id == id }
      let ms = millis(since: t0)
      let r = app.reader
      let shown = await r.bridge.call("return document.querySelectorAll('.verso-zh:not(.verso-zh-pending):not(.verso-zh-failed)').length") as? Int ?? -1
      guard ProcessInfo.processInfo.environment["VERSO_SMOKE_ANY"] == nil else { continue }
      check(r.status == .done && r.counts.done == r.counts.total && shown == r.counts.total,
        String(format: "文章 %lld：%@ %d/%d 段，页面上 %d 段译文，打开 %.0f ms", id, r.status.rawValue, r.counts.done, r.counts.total, shown, ms))
    }
    try? await Task.sleep(for: .seconds(1))
    Log.info(String(format: "smoke 内存：打开 %d 篇后 phys_footprint %.1f MB", ids.count, footprintMB()))
    if let hold = ProcessInfo.processInfo.environment["VERSO_SMOKE_HOLD"].flatMap(Double.init) { try? await Task.sleep(for: .seconds(hold)) }
    exit(failed ? 1 : 0)
  }

  /// 与「活动监视器」「footprint」一致的内存占用
  static func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
  }

  static func exitIfFailed() { if failed { exit(1) } }

  static func check(_ ok: Bool, _ what: String) {
    Log.info("smoke 检查：\(ok ? "通过" : "失败") \(what)")
    if !ok { failed = true }
  }

  static func fail(_ s: String) {
    Log.error("smoke-translate：\(s)")
    exit(1)
  }

  static func capture(app: AppStore, output: String) async {
    exit(await snapshot(app: app, output: output) ? 0 : 1)
  }

  /// 把窗口（含 WKWebView 内容）画到 PNG，不退出
  static func snapshot(app: AppStore, output: String) async -> Bool {
    guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }), let content = window.contentView else {
      Log.error("smoke：没有窗口")
      return false
    }
    guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return false }
    content.cacheDisplay(in: content.bounds, to: rep)
    // cacheDisplay 画不出 WKWebView 的内容，单独截一张再叠上去
    let web = (app.bookReader?.bridge ?? app.reader.bridge).webView
    if web.window != nil, let snap = try? await web.takeSnapshot(configuration: nil) {
      let webInWin = web.convert(web.bounds, to: nil)
      let contentInWin = content.convert(content.bounds, to: nil)
      let rect = webInWin.offsetBy(dx: -contentInWin.minX, dy: -contentInWin.minY)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
      snap.draw(in: rect)
      NSGraphicsContext.restoreGraphicsState()
    }
    let url = URL(filePath: output)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    do {
      try rep.representation(using: .png, properties: [:])?.write(to: url)
      Log.info("smoke 截图：\(output)（\(app.list.rows.count) 行，打开 \(app.reader.lastOpenMs.map { String(format: "%.0f ms", $0) } ?? "-")）")
      return true
    } catch {
      Log.error("smoke 截图失败：\(error)")
      return false
    }
  }
}
