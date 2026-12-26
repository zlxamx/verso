// make smoke-book：图书阅读页的底层通道在真的 WKWebView 里走一遍（还没有图书界面，用一个不上屏的 ReaderBridge）。
// 书内图片能显示；远程图片、代理、别的书的图片都拦下；脚本不执行；书内链接、注释、章内定位、按章翻译。

import AppKit
import VersoModels
import WebKit

enum SmokeBook {
  static func run(_ app: AppStore, book url: URL) async {
    guard let books = app.env.books, let t = app.env.translation else { return Smoke.fail("库没打开") }
    do {
      var item: BookImportItem?
      for await i in books.previewImport([url]) { item = i }
      guard let item, case .added(let book) = try await books.importBook(item, keepBoth: true) else { return Smoke.fail("没有导入成功") }
      Smoke.check(book.chapterCount == 2 && book.coverURL.map { NSImage(contentsOf: $0) != nil } == true, "导入：2 章，封面能打开")
      let outline = try await books.outline(book.id)
      let bridge = ReaderBridge(book: (book.id, books))
      bridge.webView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
      var links: [BookLink] = []
      var opened: [String] = []
      bridge.onMessage = { m in
        if case .openBookLink(let l, _) = m { links.append(l) }
        if case .openImage(let src, _, _) = m { opened.append(src) }
      }

      let first = outline.chapters[0]
      try await books.openChapter(first.id)
      await load(bridge, try await t.view(.chapter(first.id)), book: book.id)
      await Smoke.waitUntil { true }
      try? await Task.sleep(for: .milliseconds(600))
      let r = await bridge.call(
        """
        var blocked = []
        document.addEventListener('securitypolicyviolation', function (e) { blocked.push(e.blockedURI.split(':')[0]) })
        var imgs = Array.from(document.querySelectorAll('#verso-article img'))
        async function tries(src) { var i = new Image(); return await new Promise(function (ok) { i.onload = function () { ok(true) }; i.onerror = function () { ok(false) }; i.src = src }) }
        var remote = await tries('http://127.0.0.1:8768/evil.png')
        var data = await tries('data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw==')
        return { width: imgs[0] ? imgs[0].naturalWidth : 0, count: imgs.filter(function (i) { return i.hasAttribute('src') }).length,
          pwned: window.__pwned || 0, scripts: document.querySelectorAll('#verso-article script').length,
          remote: remote, blocked: blocked.sort().join(), proxy: await tries('verso-reader://app/image-proxy?url=http%3A%2F%2F127.0.0.1%3A8768%2Fevil.png'),
          data: data,
          mine: await tries('verso-reader://app/book/\(book.id)/OEBPS/images/cover.png'),
          other: await tries('verso-reader://app/book/\(book.id + 1)/OEBPS/images/cover.png'),
          opf: await tries('verso-reader://app/book/\(book.id)/OEBPS/content.opf') }
        """) as? [String: Any] ?? [:]
      func n(_ k: String) -> Int { (r[k] as? NSNumber)?.intValue ?? -1 }
      Log.info("smoke-book：\(r)")
      Smoke.check(n("width") == 40 && n("count") == 1, "书内图片显示出来，远程图片没有地址")
      Smoke.check(n("pwned") == 0 && n("scripts") == 0, "书里的脚本没有执行")
      Smoke.check(n("mine") == 1 && n("remote") == 0 && n("proxy") == 0 && n("data") == 0 && n("other") == 0 && n("opf") == 0, "只有这本书的图片能取")

      Smoke.check(r["blocked"] as? String == "data,http", "远程图片和 data: 是被 CSP 拦下的")

      await bridge.call("document.querySelectorAll('#verso-article a[href]').forEach(function (a) { a.click() }); document.querySelector('#verso-article img').click()")
      try? await Task.sleep(for: .milliseconds(200))
      Smoke.check(links.count == 2 && links.first?.isNote == true && links.last?.isNote == false, "点书内链接通知了 App，注释号认出来了")
      Smoke.check(opened == [BookImageURL.make(bookId: book.id, path: "OEBPS/images/a b.png")], "点图片给出书内地址")
      if let note = links.first, let html = try await books.footnote(note, in: book.id) {
        Smoke.check(html.contains("local fishermen"), "注释内容取到了")
      } else {
        Smoke.check(false, "注释内容取到了")
      }

      try await t.start(.chapter(first.id), mode: .continue, priorityBlockIds: [])
      await waitDone(t, first.id)
      let done = try await t.view(.chapter(first.id))
      Smoke.check(done.status == .done && done.counts.total > 0, "这一章翻译完，译文存下了（\(done.counts.done)/\(done.counts.total)）")

      if let l = links.last, let target = try await books.resolve(l, in: book.id), let anchor = target.anchor {
        await load(bridge, try await t.view(.chapter(target.chapterId)), book: book.id)
        let ok = await bridge.scrollToAnchor(anchor)
        let y = (await bridge.call("return document.querySelector('[data-verso-anchor=\"' + a + '\"]').getBoundingClientRect().top", ["a": anchor]) as? NSNumber)?.doubleValue ?? -1
        Smoke.check(ok && target.chapterId == outline.chapters[1].id && (0...60).contains(y), "书内链接跳到第 2 章第 40 段（离顶 \(Int(y))）")
      } else {
        Smoke.check(false, "书内链接有去处")
      }
    } catch {
      Smoke.fail("\(error)")
    }
    Smoke.exitIfFailed()
    exit(0)
  }

  private static func waitDone(_ t: any TranslationService, _ id: Int64) async {
    for _ in 0..<100 {
      if let v = try? await t.view(.chapter(id)), v.status != .running { return }
      try? await Task.sleep(for: .milliseconds(100))
    }
  }

  private static func load(_ bridge: ReaderBridge, _ v: TranslationView, book: Int64) async {
    await bridge.loadArticle(
      .init(
        articleId: v.content.chapterId ?? 0, segmentedHtml: v.segmentedHtml, blocks: v.blocks, running: false, mode: "bilingual", lang: "en",
        header: nil, nav: nil, blockHashes: [:], restore: nil, reload: false, book: book))
  }
}
