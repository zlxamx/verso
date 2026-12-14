// make smoke-p3（笔记 Phase 3 的真实界面自查，在 .local/work.db 副本上打开文章 113）：
// N3-01 本文笔记抽屉——用 JS 造选区存两条摘录 + 一条找不到原句的，打开抽屉核对条目、排序、「找不到原句」，
// 点一条正文滚过去、点找不到的提示，抽屉里改想法 / 换色落库并重画，换文章时内容跟着换，抽屉真的占了正文栏右侧。
// N3-02 双语摘录——往两段里塞假译文（只改页面，不写库），划原文带上译文、划译文带上整段原文，存库后两侧都在；
// 只看译文模式下译文侧的高亮上色，对照模式下不上色。
// 任何一项不过退出码 1。开始和结束时删掉这篇文章上的摘录。

import AppKit
import VersoModels

enum SmokeP3 {
  static let missingQuote = "SP3 这句话不在正文里"

  static func run(_ app: AppStore) async {
    guard let svc = app.env.notes, let articleId = app.reader.article?.id else { return fail("没有打开文章或没有笔记服务") }
    await cleanup(app, svc, articleId)
    await n301(app, svc, articleId: articleId)
    await cleanup(app, svc, articleId)
    await n302(app, svc, articleId: articleId)
    await cleanup(app, svc, articleId)
  }

  // MARK: - N3-01 本文笔记抽屉

  private static func n301(_ app: AppStore, _ svc: any NoteService, articleId: Int64) async {
    let drawer = app.articleNotes
    let rn = app.readerNotes
    guard await SmokeNotes.select(app, block: 6) != nil, rn.selection != nil else { return fail("造不出选区（后）") }
    rn.thought = "SP3 想法"
    await rn.saveThought()
    try? await Task.sleep(for: .milliseconds(300))
    guard await SmokeNotes.select(app, block: 1) != nil, rn.selection != nil else { return fail("造不出选区（前）") }
    await rn.highlightSelection()
    guard ((try? await svc.excerpts(forArticle: articleId)) ?? []).count == 2 else { return fail("划词存的摘录不是 2 条") }
    guard let lost = try? await svc.createExcerpt(NewExcerpt(articleId: articleId, anchor: ExcerptAnchor(quoteText: missingQuote))) else {
      return fail("建找不到原句的摘录失败")
    }
    await app.reader.refreshHighlights()
    let web = app.reader.bridge.webView
    let widthBefore = web.frame.width

    if drawer.isOpen { drawer.close() }
    drawer.toggle()
    await Smoke.waitUntil { drawer.rows.count == 3 && drawer.rows.contains { $0.missing } }
    guard drawer.rows.count == 3 else {
      let all = ((try? await svc.excerpts(forArticle: articleId)) ?? []).map { "\($0.id):\($0.anchor.quoteText.prefix(12))" }
      return fail("抽屉条目数不对：\(drawer.rows.map { "\($0.id):\($0.quote.prefix(12)):\($0.missing)" })，库里 \(all)，找不到 \(app.reader.missingHighlightIds)")
    }
    guard drawer.rows.last?.id == lost.id, drawer.rows.last?.missing == true, drawer.rows.filter(\.missing).count == 1 else {
      return fail("找不到原句的那条没有标出或没排在最后：\(drawer.rows.map { ($0.id, $0.missing) })")
    }
    let quotes = drawer.rows.map(\.quote)
    guard drawer.rows[1].note == "SP3 想法" else { return fail("按文中先后排序不对：\(quotes)") }
    layout()
    try? await Task.sleep(for: .milliseconds(200))
    layout()
    guard widthBefore - web.frame.width > 250 else { return fail("抽屉没有占住正文栏右侧：正文宽 \(widthBefore) → \(web.frame.width)") }
    pass("抽屉：3 条按文中先后，找不到原句的标出并排最后，正文栏让出 \(Int(widthBefore - web.frame.width))pt")
    await snapshot(app, "drawer")

    // 点一条：正文滚到对应高亮
    await app.reader.bridge.call("window.scrollTo(0, 0)")
    try? await Task.sleep(for: .milliseconds(200))
    let target = drawer.rows[1].id
    await drawer.select(target)
    try? await Task.sleep(for: .milliseconds(700))
    let y = (await app.reader.bridge.call("return window.scrollY") as? NSNumber)?.doubleValue ?? 0
    let inView = await app.reader.bridge.call("""
      var m = document.querySelector('mark.verso-hl[data-excerpt-id="\(target)"]'); if (!m) return false;
      var r = m.getBoundingClientRect(); return r.top >= 0 && r.bottom <= window.innerHeight
      """) as? Bool
    guard y > 50, inView == true else { return fail("点抽屉里的摘录没有滚到高亮处（y=\(Int(y))，在视口内 \(String(describing: inView))）") }
    guard drawer.selectedId == target, drawer.noteDraft == "SP3 想法" else { return fail("点的那条没有展开编辑") }
    pass("点一条：正文滚到 y=\(Int(y))，高亮在视口内，这一条展开编辑")

    // 点找不到原句的：提示
    await drawer.select(lost.id)
    guard app.toast?.message == ArticleNotesStore.missingText else { return fail("点找不到原句的没有提示（\(app.toast?.message ?? "-")）") }
    pass("点找不到原句的：提示「\(ArticleNotesStore.missingText)」")

    // 抽屉里改想法、换色：落库并重画
    await drawer.select(target)
    drawer.noteEdited("SP3 抽屉里改的想法")
    if let e = drawer.selectedExcerpt { await drawer.setColor(e, .blue) }
    try? await Task.sleep(for: .milliseconds(800))
    let saved = try? await svc.excerpt(target)
    let blue = (await app.reader.bridge.call("return document.querySelectorAll('mark.verso-hl-blue[data-excerpt-id=\"\(target)\"]').length") as? NSNumber)?.intValue ?? 0
    guard saved?.note == "SP3 抽屉里改的想法", saved?.color == .blue, blue > 0 else {
      return fail("抽屉里的编辑没生效：想法「\(saved?.note ?? "-")」颜色 \(saved?.color.rawValue ?? "-")，页面蓝色 mark \(blue)")
    }
    pass("抽屉里改想法（自动保存）、换成蓝色：落库，正文重画")
    await snapshot(app, "drawer-edit")

    // 换文章：内容跟着换；换回来恢复
    guard let other = app.list.rows.first(where: { $0.id != articleId })?.id else { return fail("列表里没有别的文章") }
    let otherCount = ((try? await svc.excerpts(forArticle: other)) ?? []).count
    app.list.select(other)
    await Smoke.waitUntil { app.reader.article?.id == other && drawer.articleId == other && drawer.loaded }
    guard drawer.articleId == other, drawer.rows.count == otherCount, drawer.rows.allSatisfy({ !quotes.contains($0.quote) }) else {
      return fail("换文章后抽屉没跟着换（\(drawer.rows.count) 条，应为 \(otherCount)）")
    }
    if otherCount == 0 { await snapshot(app, "drawer-empty") }
    app.list.select(articleId)
    await Smoke.waitUntil { app.reader.article?.id == articleId && drawer.rows.count == 3 }
    guard drawer.rows.count == 3 else { return fail("换回来后抽屉没恢复") }
    pass("换文章：抽屉换成那篇的 \(otherCount) 条，换回来恢复 3 条")
    drawer.close()
  }

  // MARK: - N3-02 双语摘录联动

  private static func n302(_ app: AppStore, _ svc: any NoteService, articleId: Int64) async {
    let rn = app.readerNotes
    let bridge = app.reader.bridge
    // 与 SmokeNotes.select 同一套「够长的段落」，第 7、8 段塞上假译文
    let inject = """
      function longest(b) {
        var w = document.createTreeWalker(b, NodeFilter.SHOW_TEXT), t = null, x;
        while ((x = w.nextNode())) { if (!x.parentElement.closest('[data-verso-for], a, mark') && (!t || x.data.length > t.data.length)) t = x }
        return t && t.data.length >= 40 ? t : null;
      }
      var blocks = Array.from(document.querySelectorAll('#verso-article [data-block-id]'))
        .filter(function (b) { return !b.closest('[data-verso-for]') && longest(b) });
      var ids = [blocks[7], blocks[8]].map(function (b) { return b.getAttribute('data-block-id') });
      VersoReader.applyBlock(ids[0], { status: 'done', html: 'SP3 第一段译文，用来核对划原文时带上译文。' }, false);
      VersoReader.applyBlock(ids[1], { status: 'done', html: 'SP3 第二段译文，<strong>选中这一句</strong>看原文。' }, false);
      return ids.join(',');
      """
    guard let ids = (await bridge.call(inject) as? String)?.split(separator: ",").map(String.init), ids.count == 2 else {
      return fail("塞不进假译文")
    }
    // 划原文：带上那一段的整段译文
    guard let q1 = await SmokeNotes.select(app, block: 7), rn.selection != nil else { return fail("造不出原文选区") }
    guard rn.selection?.quoteTranslated == "SP3 第一段译文，用来核对划原文时带上译文。" else {
      return fail("划原文没有带上译文：\(rn.selection?.quoteTranslated ?? "nil")")
    }
    await rn.highlightSelection()
    try? await Task.sleep(for: .milliseconds(300))
    // 划译文：带上整段原文
    let selZh = """
      var zh = document.querySelector('[data-verso-for="\(ids[1])"] strong'); var t = zh.firstChild;
      zh.scrollIntoView({ block: 'center' });
      var r = document.createRange(); r.setStart(t, 0); r.setEnd(t, t.data.length);
      var s = window.getSelection(); s.removeAllRanges(); s.addRange(r);
      return document.querySelector('[data-block-id="\(ids[1])"]').textContent.replace(/\\s+/g, ' ').trim().slice(0, 20);
      """
    let before = rn.selection
    guard let origHead = await bridge.call(selZh) as? String else { return fail("造不出译文选区") }
    await Smoke.waitUntil { rn.selection != nil && rn.selection != before }
    try? await Task.sleep(for: .milliseconds(450))
    await Smoke.waitUntil { rn.selection != nil }
    guard let s2 = rn.selection, s2.quoteTranslated == "选中这一句", s2.quoteText.hasPrefix(origHead), s2.startOffset == 0 else {
      return fail("划译文没有带上整段原文：\(rn.selection.map { "\($0.quoteText.prefix(30)) / \($0.quoteTranslated ?? "nil")" } ?? "nil")（原文开头 \(origHead)）")
    }
    await rn.highlightSelection()
    let saved = ((try? await svc.excerpts(forArticle: articleId)) ?? [])
    guard saved.count == 2, saved[0].anchor.quoteText == q1, saved[0].quoteTranslated?.hasPrefix("SP3 第一段译文") == true,
      saved[1].quoteTranslated == "选中这一句", saved[1].anchor.quoteText.hasPrefix(origHead)
    else { return fail("存库的两侧不对：\(saved.map { "\($0.anchor.quoteText.prefix(16)) / \($0.quoteTranslated ?? "nil")" })") }
    pass("划原文带上整段译文、划译文带上整段原文，存库两侧都在")

    // 译文侧高亮：只看译文模式下上色，对照模式下透明
    await app.reader.refreshHighlights()
    let probe = """
      var m = document.querySelector('[data-verso-for] mark.verso-hl[data-excerpt-id="\(saved[1].id)"]');
      return m ? getComputedStyle(m).backgroundColor : 'none';
      """
    let bilingualBg = await bridge.call(probe) as? String ?? "none"
    await bridge.call("VersoReader.setMode('zh')")
    let zhBg = await bridge.call(probe) as? String ?? "none"
    await bridge.call("VersoReader.setMode('bilingual')")
    let transparent = ["rgba(0, 0, 0, 0)", "transparent"]
    guard zhBg != "none", !transparent.contains(zhBg), transparent.contains(bilingualBg) else {
      return fail("译文侧高亮不对：对照模式 \(bilingualBg)，只看译文 \(zhBg)")
    }
    pass("译文侧高亮：只看译文模式下上色（\(zhBg)），对照模式下透明")
    // 抽屉里两侧都显示
    await app.articleNotes.open()
    await Smoke.waitUntil { app.articleNotes.rows.count == 2 }
    guard app.articleNotes.rows.allSatisfy({ $0.translation != nil && !$0.translatedOnly }) else { return fail("抽屉没有显示译文") }
    await snapshot(app, "bilingual")
    app.articleNotes.close()
    pass("本文笔记抽屉里原文、译文都显示")
    // 重开文章去掉假译文
    app.list.select(nil)
    app.list.select(articleId)
    await Smoke.waitUntil { app.reader.article?.id == articleId && app.reader.loadingId == nil }
  }

  // MARK: - 辅助

  private static func layout() {
    let w = KeyboardShortcuts.shared.mainWindow
    w?.contentView?.layoutSubtreeIfNeeded()
    w?.displayIfNeeded()
  }

  private static func snapshot(_ app: AppStore, _ name: String) async {
    layout()
    try? await Task.sleep(for: .milliseconds(300))
    if let out = ProcessInfo.processInfo.environment["VERSO_SMOKE"] {
      _ = await Smoke.snapshot(app: app, output: out.replacingOccurrences(of: ".png", with: "-\(name).png"))
    }
  }

  private static func cleanup(_ app: AppStore, _ svc: any NoteService, _ articleId: Int64) async {
    for e in (try? await svc.excerpts(forArticle: articleId)) ?? [] { try? await svc.deleteExcerpt(e.id) }
    await app.reader.refreshHighlights()
  }

  private static func pass(_ s: String) { Log.info("smoke-p3 通过：\(s)") }

  private static func fail(_ s: String) {
    Log.error("smoke-p3 失败：\(s)")
    exit(1)
  }
}
