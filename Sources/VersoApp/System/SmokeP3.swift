// make smoke-p3（笔记 Phase 3 的真实界面自查，在 .local/work.db 副本上打开文章 113）：
// N3-01 本文笔记抽屉——用 JS 造选区存两条摘录 + 一条找不到原句的，打开抽屉核对条目、排序、「找不到原句」，
// 点一条正文滚过去、点找不到的提示，抽屉里改想法 / 换色落库并重画，换文章时内容跟着换，抽屉真的占了正文栏右侧。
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
