// make book-spread F=<放着几本书的目录>：真实的书排成双页有没有毛病——每本挑几章，逐行量位置：字和图不出页、不被切掉、没有空白页、每页都翻得到。
// 只读这些文件，导入到临时库。

import AppKit
import VersoModels

enum SmokeRealBooks {
  static func run(_ app: AppStore, dir: URL) async {
    guard let books = app.env.books, let window = KeyboardShortcuts.shared.mainWindow else { return Smoke.fail("库没打开或没有窗口") }
    window.setContentSize(NSSize(width: 1440, height: 900))
    await Smoke.waitUntil { app.treeLoaded && app.shelf.loaded }
    app.updateSettings { $0.bookLayout = .spread }
    let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
      .filter { ["epub", "txt"].contains($0.pathExtension.lowercased()) }.sorted { $0.path < $1.path }
    for f in files {
      do { try await one(app, books, f) } catch { Smoke.check(false, "\(f.lastPathComponent)：\(error)") }
    }
    Smoke.exitIfFailed()
    exit(0)
  }

  private static func one(_ app: AppStore, _ books: any BookService, _ url: URL) async throws {
    var item: BookImportItem?
    for await i in books.previewImport([url]) { item = i }
    guard let item, case .added(let book) = try await books.importBook(item, keepBoth: true) else { throw VersoError(.validation, "没有导入成功") }
    let chapters = try await books.outline(book.id).chapters
    // 最长的 4 章，加上均匀取的 6 章（书名页、图多的、注释）
    let long = chapters.sorted { $0.charCount > $1.charCount }.prefix(4).map(\.id)
    let some = stride(from: 0, to: chapters.count, by: max(1, chapters.count / 6)).map { chapters[$0].id }
    var bad = 0
    for id in Array(Set(long + some)).sorted() {
      app.openBook(book.id, chapterId: id, excerptId: nil)
      await Smoke.waitUntil { app.bookReader.map { $0.chapter?.id == id && !$0.loading && $0.pages != nil } ?? false }
      try? await Task.sleep(for: .milliseconds(400))
      let r = await SmokeBookReader.js(app, check) as? [String: Any] ?? [:]
      let issues = r["issues"] as? [String] ?? ["没有结果"]
      let c = chapters.first { $0.id == id }!
      Log.info("\(url.lastPathComponent)「\(c.title.prefix(20))」\(c.charCount) 字，\(r["pages"] ?? "-") 页，来 5 段译文 \(r["ms"] ?? "-") ms\(issues.isEmpty ? "" : "：" + issues.joined(separator: "；"))")
      if !issues.isEmpty { bad += 1 }
      if id == long.first || !issues.isEmpty { await snap(app, "\(url.deletingPathExtension().lastPathComponent)-\(c.index)") }
    }
    app.leaveBook()
    Smoke.check(bad == 0, "\(url.lastPathComponent)：\(bad) 章有毛病")
  }

  private static func snap(_ app: AppStore, _ name: String) async {
    guard let out = app.env.smokePath else { return }
    let p = Process()
    p.executableURL = URL(filePath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "-o", "-l\(KeyboardShortcuts.shared.mainWindow?.windowNumber ?? 0)", URL(filePath: out).deletingLastPathComponent().appending(path: "\(name).png").path]
    try? p.run()
    while p.isRunning { try? await Task.sleep(for: .milliseconds(30)) }
  }

  private static let check = #"""
    var css = getComputedStyle(document.documentElement), num = function (k) { return parseFloat(css.getPropertyValue(k)) }
    var flow = document.getElementById('verso-flow'), root = document.getElementById('verso-article')
    var W = num('--pg-page'), H = num('--pg-height'), G = num('--pg-gap'), at = flow.getBoundingClientRect(), step = W + G
    var used = {}, issues = [], count = {}
    function note(kind, what) { count[kind] = (count[kind] || 0) + 1; if (count[kind] === 1) issues.push(kind + '「' + what + '」') }
    function look(r, what, kind) {
      if (r.width < 1 || r.height < 1) return
      var k = Math.floor((r.left - at.left + 1) / step), x = r.left - at.left - k * step, y = r.top - at.top
      used[k] = true
      if (x < -2 || x + r.width > W + 2) note(kind + '横向出页 ' + Math.round(x + r.width - W), what)
      if (y < -3 || y + r.height > H + 3) note(kind + '上下被切 ' + Math.round(Math.max(-y, y + r.height - H)), what)
    }
    var walk = document.createTreeWalker(flow, 4), g = document.createRange()
    for (var n = walk.nextNode(); n; n = walk.nextNode()) {
      if (!n.nodeValue.trim() || n.parentElement.closest('.katex, sup, sub, rt')) continue
      g.selectNodeContents(n)
      // 行首的全角空格会退到页外，看不见，不算
      g.setStart(n, n.nodeValue.search(/\S/))
      Array.from(g.getClientRects()).forEach(function (r) { look(r, n.nodeValue.trim().slice(0, 12), '字') })
    }
    Array.from(root.querySelectorAll('img')).forEach(function (i) { Array.from(i.getClientRects()).forEach(function (r) { look(r, (i.getAttribute('src') || '').slice(-24), '图') }) })
    var ks = Object.keys(used).map(Number), last = Math.max.apply(null, ks.concat(0)), blank = 0
    for (var k = 0; k < last; k++) if (!used[k]) blank++
    if (blank) note('空白页 ' + blank, '')
    // 来几段译文要多久；resize 让攒着的马上排
    var t = performance.now(), some = Array.from(root.querySelectorAll('[data-block-id]')).slice(0, 5)
    some.forEach(function (e) { VersoReader.applyBlock(e.getAttribute('data-block-id'), { status: 'done', html: '译文'.repeat(40) }, true) })
    window.dispatchEvent(new Event('resize'))
    var ms = Math.round(performance.now() - t)
    for (var key in count) if (count[key] > 1) issues.push(key + ' 共 ' + count[key])
    return { issues: issues, pages: last + 1, ms: ms }
    """#
}
