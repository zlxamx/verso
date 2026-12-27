// make smoke-p3（笔记 Phase 3 的真实界面自查，在 .local/work.db 副本上打开文章 113）：
// N3-01 本文笔记抽屉——用 JS 造选区存两条摘录 + 一条找不到原句的，打开抽屉核对条目、排序、「找不到原句」，
// 点一条正文滚过去、点找不到的提示，抽屉里改想法 / 换色落库并重画，换文章时内容跟着换，抽屉真的占了正文栏右侧。
// N3-02 双语摘录——往两段里塞假译文（只改页面，不写库），划原文带上译文、划译文带上整段原文，存库后两侧都在；
// 只看译文模式下译文侧的高亮上色，对照模式下不上色。
// N3-03 Markdown 导出——不弹保存面板（VERSO_SMOKE_MD_DIR），单张导出带上还没存的正文，全库导出文件名、frontmatter、
// 双链都能在导出文件夹里找到对应文件；截图看卡片顶栏的「导出 Markdown」。
// 任何一项不过退出码 1。开始和结束时删掉这篇文章上的摘录（和「SP3·」开头的卡片）。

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
    await n303(app, svc, articleId: articleId)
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
    await bridge.call("document.querySelector('[data-block-id=\"' + id + '\"]').scrollIntoView({ block: 'center' })", ["id": ids[0]])
    try? await Task.sleep(for: .milliseconds(400))
    await SmokePair.check(bridge, "文章") { await snapshot(app, "pair") }
    Smoke.exitIfFailed()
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

    // 译文侧高亮（2026-12-17）：划译文的那条只画在译文上、对照模式也上色，原文不画；
    // 划原文的那条在译文侧的对应高亮仍只在只看译文模式下上色、对照模式下透明
    await app.reader.refreshHighlights()
    func zhBackground(_ id: Int64) -> String {
      """
      var m = document.querySelector('[data-verso-for] mark.verso-hl[data-excerpt-id="\(id)"]');
      return m ? getComputedStyle(m).backgroundColor : 'none';
      """
    }
    let originalMarks = """
      return document.querySelectorAll('mark.verso-hl[data-excerpt-id="\(saved[1].id)"]:not(.verso-hl-zh)').length;
      """
    let transparent = ["rgba(0, 0, 0, 0)", "transparent"]
    let zhSideBilingual = await bridge.call(zhBackground(saved[1].id)) as? String ?? "none"
    let enSideBilingual = await bridge.call(zhBackground(saved[0].id)) as? String ?? "none"
    let onOriginal = await bridge.call(originalMarks) as? Int ?? -1
    await bridge.call("VersoReader.setMode('zh')")
    let enSideZhMode = await bridge.call(zhBackground(saved[0].id)) as? String ?? "none"
    await bridge.call("VersoReader.setMode('bilingual')")
    guard zhSideBilingual != "none", !transparent.contains(zhSideBilingual), onOriginal == 0 else {
      return fail("划译文的高亮不对：对照模式译文侧 \(zhSideBilingual)，原文侧 mark \(onOriginal) 个")
    }
    guard enSideZhMode != "none", !transparent.contains(enSideZhMode), transparent.contains(enSideBilingual) else {
      return fail("划原文的译文侧高亮不对：对照模式 \(enSideBilingual)，只看译文 \(enSideZhMode)")
    }
    pass("划译文的只画在译文上、对照模式也上色（\(zhSideBilingual)），原文不画；划原文的译文侧仍只在只看译文时上色")
    // 抽屉：划原文的两侧都显示；划译文的只显示划的那句译文
    await app.articleNotes.open()
    await Smoke.waitUntil { app.articleNotes.rows.count == 2 }
    let rows = Dictionary(uniqueKeysWithValues: app.articleNotes.rows.map { ($0.id, $0) })
    guard let r0 = rows[saved[0].id], let r1 = rows[saved[1].id], r0.translation != nil, !r0.translatedOnly,
      r1.translatedOnly, r1.quote == "选中这一句"
    else { return fail("抽屉显示不对：\(app.articleNotes.rows.map { "\($0.quote.prefix(12)) / \($0.translation ?? "nil")" })") }
    await snapshot(app, "bilingual")
    app.articleNotes.close()
    pass("本文笔记抽屉：划原文的原文、译文都显示，划译文的显示划的那句译文")
    // 重开文章去掉假译文
    app.list.select(nil)
    app.list.select(articleId)
    await Smoke.waitUntil { app.reader.article?.id == articleId && app.reader.loadingId == nil }
  }

  // MARK: - N3-03 Markdown 导出

  private static func n303(_ app: AppStore, _ svc: any NoteService, articleId: Int64) async {
    guard let dirPath = ProcessInfo.processInfo.environment["VERSO_SMOKE_MD_DIR"] else { return fail("没有 VERSO_SMOKE_MD_DIR") }
    let dir = URL(filePath: dirPath)
    try? FileManager.default.removeItem(at: dir)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let t1 = cardPrefix + "复述", t2 = cardPrefix + "问/答"
    guard let e = try? await svc.createExcerpt(NewExcerpt(
      articleId: articleId, anchor: ExcerptAnchor(quoteText: "SP3 导出用的原句"), quoteTranslated: "导出用的译文", note: "导出用的想法")),
      let c1 = try? await svc.createCard(title: t1, body: "链到 [[\(t2)]]", excerptId: e.id),
      let c2 = try? await svc.createCard(title: t2, body: "回到 [[\(t1)]]", excerptId: nil)
    else { return fail("建卡片失败") }

    // 单张导出：正在编辑、还没存的正文一起导出
    app.select(.notes)
    await app.notes.showCard(c1.id, editing: true, focus: .bodyEnd)
    await Smoke.waitUntil { SmokeCards.bodyEditor(app) != nil && app.notes.editingCardId == c1.id }
    guard let tv = SmokeCards.bodyEditor(app) else { return fail("卡片正文编辑器没出来") }
    tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
    tv.insertText("\n还没存的一句", replacementRange: tv.selectedRange())
    guard app.notes.cardSaver.hasPending else { return fail("正文没有进防抖队列") }
    await snapshot(app, "card-export")
    let single = dir.appending(path: "single.md")
    await app.exportCardMarkdown(c1.id, to: single)
    guard let text = try? String(contentsOf: single, encoding: .utf8) else { return fail("单张导出没有写出文件") }
    let expect = ["---\ntitle: \"\(t1)\"\n", "excerpts: 1\n", "链到 [[SP3·问／答|\(t2)]]\n还没存的一句", "> SP3 导出用的原句\n>\n> 导出用的译文", "导出用的想法", "— ["]
    guard expect.allSatisfy(text.contains) else { return fail("单张导出内容不对：\n\(text)") }
    pass("单张导出（顶栏按钮见 smoke-p3-card-export.png）：frontmatter、带别名的双链、摘录与出处，还没存的正文先存再导")

    // 全库导出：文件名就是标题（不合法字符换全角），每个双链都有对应文件
    let all = dir.appending(path: "all")
    await app.exportAllCardsMarkdown(to: all)
    let files = Set((try? FileManager.default.contentsOfDirectory(atPath: all.path(percentEncoded: false))) ?? [])
    guard files.contains("\(t1).md"), files.contains("SP3·问／答.md") else { return fail("全库导出的文件名不对：\(files.filter { $0.hasPrefix(cardPrefix) })") }
    for f in ["\(t1).md", "SP3·问／答.md"] {
      let body = (try? String(contentsOf: all.appending(path: f), encoding: .utf8)) ?? ""
      for m in body.matches(of: #/\[\[([^\[\]|]+)(?:\|[^\[\]]+)?\]\]/#) where !files.contains(String(m.1) + ".md") {
        return fail("\(f) 里的 [[\(m.1)]] 在导出文件夹里找不到")
      }
    }
    let totalCards = ((try? await svc.cards()) ?? []).count
    guard files.filter({ $0.hasSuffix(".md") }).count == totalCards else { return fail("全库导出 \(files.count) 个文件，库里 \(totalCards) 张卡片") }
    pass("全库导出：\(totalCards) 张卡片各一个文件，文件名即标题，双链都能找到文件")
    _ = c2
  }

  static let cardPrefix = "SP3·"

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
    for c in (try? await svc.cards()) ?? [] where c.title.hasPrefix(cardPrefix) { try? await svc.deleteCard(c.id) }
    for e in (try? await svc.excerpts(forArticle: articleId)) ?? [] { try? await svc.deleteExcerpt(e.id) }
    await app.reader.refreshHighlights()
  }

  private static func pass(_ s: String) { Log.info("smoke-p3 通过：\(s)") }

  private static func fail(_ s: String) {
    Log.error("smoke-p3 失败：\(s)")
    exit(1)
  }
}
