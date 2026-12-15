// make smoke-notes（N1-03 / N1-04 的真实界面自查，在 .local/work.db 副本上）：不点鼠标，用 JS 在正文里造选区，
// 走真实的 selectionChanged → 浮层状态 → NoteService → 重画高亮 → 笔记页 → 跳回原文整条链路；任何一项不过退出码 1。

import AppKit
import VersoModels

enum SmokeNotes {
  static func run(_ app: AppStore) async {
    guard let svc = app.env.notes, let articleId = app.reader.article?.id else { return fail("没有打开文章或没有笔记服务") }
    let rn = app.readerNotes
    let bridge = app.reader.bridge
    // 上一次自查留下的摘录先删掉（只在这篇文章、只在 .local 副本上），保证每次从干净的正文开始
    for e in (try? await svc.excerpts(forArticle: articleId)) ?? [] { try? await svc.deleteExcerpt(e.id) }
    await app.reader.refreshHighlights()

    // 1. 选区 → 浮层出现 → 「高亮」一次完成、默认色
    guard let q1 = await select(app, block: 0) else { return fail("造不出选区") }
    if rn.selection?.quoteText != q1 { return fail("浮层缓存的选区不对：\(rn.selection?.quoteText ?? "nil") ≠ \(q1)") }
    try? await Task.sleep(for: .milliseconds(300))
    if let out = ProcessInfo.processInfo.environment["VERSO_SMOKE"] {
      _ = await Smoke.snapshot(app: app, output: out.replacingOccurrences(of: ".png", with: "-popover.png"))
    }
    if rn.selection == nil { return fail("截图前后浮层的选区丢了") }
    checkOverlayGeometry(app)
    await rn.highlightSelection()
    await Smoke.waitUntil { rn.selection == nil }
    if let t = app.toast?.message { Log.info("smoke-notes：提示条「\(t)」") }
    var marks1 = 0
    for _ in 0..<30 where marks1 == 0 {
      try? await Task.sleep(for: .milliseconds(100))
      marks1 = await count(bridge, "mark.verso-hl.verso-hl-yellow")
    }
    let saved = try? await svc.excerpts(forArticle: articleId).last
    guard let e1 = saved, e1.anchor.quoteText == q1, e1.color == .yellow, marks1 > 0 else {
      return fail("高亮没有保存或没画出来（mark \(marks1)，存的是「\(saved?.anchor.quoteText ?? "nil")」，选的是「\(q1)」）")
    }
    pass("高亮：一次完成，默认黄色，画出 \(marks1) 个 mark")

    // 2. 记想法：展开输入框后网页选区消失（失焦）也保存当初的选区
    guard let q2 = await select(app, block: 1) else { return fail("第二个选区") }
    rn.open(.thought)
    await bridge.call("window.getSelection().removeAllRanges()")
    try? await Task.sleep(for: .milliseconds(300))
    if rn.selection == nil { return fail("面板展开时选区消失把浮层关掉了") }
    rn.thought = "回一句"
    await rn.saveThought()
    guard let e2 = try? await svc.excerpts(forArticle: articleId).last, e2.anchor.quoteText == q2, e2.note == "回一句" else {
      return fail("记想法没有按当初的选区保存")
    }
    pass("记想法：WebView 失去选区后仍按缓存的选区保存")

    // 3. 草稿不丢：输入后点外面（收起），再选中同一段，面板和草稿都回来
    guard await select(app, block: 2) != nil else { return fail("第三个选区") }
    rn.open(.picker)
    rn.pickerNote = "草稿"
    rn.dismissForOutsideAction()
    await bridge.call("window.getSelection().removeAllRanges()")
    try? await Task.sleep(for: .milliseconds(250))
    guard await select(app, block: 2) != nil, rn.panel == .picker, rn.pickerNote == "草稿" else {
      return fail("草稿没有恢复（panel \(rn.panel)，note \(rn.pickerNote)）")
    }
    pass("收起后再选中同一段：面板和草稿恢复")

    // 4. 关联卡片：挂进已有卡片，摘录变已整理
    let cardTitle = "smoke 卡片 \(Int(Date().timeIntervalSince1970))"
    guard let card = try? await svc.createCard(title: cardTitle, body: "正文", excerptId: nil) else { return fail("建卡失败") }
    await rn.link(to: CardRef(id: card.id, title: card.title))
    guard let linked = try? await svc.card(card.id), linked.excerpts.count == 1, linked.excerpts[0].status == .archived,
      linked.excerpts[0].note == "草稿"
    else { return fail("关联卡片没有生效") }
    pass("关联卡片：摘录挂进卡片、已整理、带上草稿里的想法")

    // 5. 写成卡片：撞名报 DUPLICATE，换名后建好
    guard await select(app, block: 3) != nil else { return fail("第四个选区") }
    rn.open(.writeCard)
    do throws(VersoError) {
      try await rn.writeCard(title: cardTitle.uppercased(), body: "")
      return fail("撞名没有拦下")
    } catch {
      if error.code != .duplicate { return fail("撞名错误码不对：\(error.code)") }
    }
    do throws(VersoError) { try await rn.writeCard(title: cardTitle + " 2", body: "自己的话") } catch { return fail("写成卡片失败：\(error.message)") }
    pass("写成卡片：撞名提示，换名后创建")

    // 6. 点已有高亮 → 面板；换色后重开文章颜色保持；解除关联
    // 上一步保存后网页选区是异步清掉的；选区没收起时的 click 按「拖选结束」处理，等一拍
    try? await Task.sleep(for: .milliseconds(300))
    // 链接里的高亮按链接处理（会打开浏览器），只点不在链接里的
    let clicked = await bridge.call(
      "var m = document.querySelector('mark.verso-hl[data-excerpt-id=\"\(e1.id)\"]'); if (!m || m.closest('a')) return false; m.click(); return true")
    if (clicked as? Bool) != true { return fail("第一条高亮不在页面上或在链接里") }
    await Smoke.waitUntil { rn.highlight?.id == e1.id }
    if rn.highlight?.id != e1.id {
      return fail("点高亮没有打开面板（clicked \(String(describing: app.reader.clickedHighlight))，panel \(String(describing: rn.highlight?.id))）")
    }
    await rn.setHighlightColor(.green)
    rn.closeHighlightPanel()
    app.list.select(nil)
    app.list.select(articleId)
    await Smoke.waitUntil { app.reader.article?.id == articleId && app.reader.loadingId == nil }
    try? await Task.sleep(for: .milliseconds(400))
    let green = await count(bridge, "mark.verso-hl-green[data-excerpt-id=\"\(e1.id)\"]")
    if green == 0 { return fail("换色后重开文章颜色没保持") }
    pass("高亮面板：换成绿色，重开文章后仍是绿色")

    await notesPage(app, svc: svc, e1: e1, cardId: card.id)
    // N6-02 / N6-03：写成卡片 = 搬家、右键菜单（SmokeMenus）
    await SmokeMenus.run(app, articleId: articleId)
  }

  /// 笔记页：分段、占位符、处理后选下一条、撤销、跳回原文
  private static func notesPage(_ app: AppStore, svc: any NoteService, e1: Excerpt, cardId: Int64) async {
    let notes = app.notes
    app.select(.notes)
    await Smoke.waitUntil { notes.loadedOnce }
    await notes.setSegment(.inbox)
    let totals = (try? await svc.totals()) ?? NoteTotals(inbox: -1, cards: -1, excerpts: -1)
    if notes.placeholder != "在 \(totals.inbox) 条待整理中搜索" { return fail("占位符不对：\(notes.placeholder)") }
    guard notes.excerpts.count >= 2, let first = notes.selectedExcerpt else { return fail("待整理列表不对（\(notes.excerpts.count) 条）") }
    let second = notes.excerpts[1].id
    await notes.toggleProcessed(first)
    if notes.selectedId != second {
      return fail("标为已整理后没有选中下一条（之前 \(first.id) 下一条 \(second)，现在选中 \(String(describing: notes.selectedId))，列表 \(notes.excerpts.prefix(4).map(\.id))）")
    }
    await notes.undo()
    if notes.selectedId != first.id {
      return fail("撤销后没有选回原来那条（应为 \(first.id)，现在 \(String(describing: notes.selectedId))，列表 \(notes.excerpts.prefix(4).map(\.id))，toast \(app.toast?.message ?? "-")）")
    }
    pass("笔记页：占位符「\(notes.placeholder)」、标为已整理后选下一条、撤销恢复")

    await notes.showCard(cardId)
    // 标为已整理、撤销触发的重读可能还在路上，会把这次读详情顶掉、再读一次：等它上屏
    await Smoke.waitUntil { notes.cardDetail?.id == cardId }
    if notes.cardDetail?.id != cardId { return fail("卡片分段没有选中卡片") }
    try? await Task.sleep(for: .milliseconds(300))
    if let out = ProcessInfo.processInfo.environment["VERSO_SMOKE"] {
      _ = await Smoke.snapshot(app: app, output: out.replacingOccurrences(of: ".png", with: "-cards.png"))
    }
    await notes.setSegment(.excerpts)
    try? await Task.sleep(for: .milliseconds(300))
    if let out = ProcessInfo.processInfo.environment["VERSO_SMOKE"] {
      _ = await Smoke.snapshot(app: app, output: out.replacingOccurrences(of: ".png", with: "-excerpts.png"))
    }

    // 跳回原文：回到文章范围、打开文章、滚到高亮处（找得到就不提示）
    let other = app.list.rows.first { $0.id != e1.articleId }?.id
    if let other { app.list.select(other) }
    // 跳到最靠后的那条（第一条在文章开头，滚不滚看不出来）
    let target = ((try? await svc.excerpts(forArticle: e1.articleId ?? 0)) ?? []).last ?? e1
    app.select(.notes)
    app.jumpToSource(target)
    await Smoke.waitUntil { app.selection != .notes && app.reader.article?.id == e1.articleId && app.reader.loadingId == nil }
    try? await Task.sleep(for: .milliseconds(900))
    if app.toast?.message == "原文已变更，找不到这段了" { return fail("跳回原文找不到高亮") }
    let y = await app.reader.bridge.call("return window.scrollY") as? Double ?? 0
    if y < 50 { return fail("跳回原文没有滚到高亮处（y=\(Int(y))）") }
    pass("跳回原文：回到「\(app.title(for: app.selection))」并打开文章，滚到 y=\(Int(y))")
  }

  // MARK: - 辅助

  /// 点外收起靠浮层的 .global 坐标判断「点在浮层上」：核对它和 WebView 在窗口里的真实位置一致，浮层在选区下方
  private static func checkOverlayGeometry(_ app: AppStore) {
    let web = app.reader.bridge.webView
    guard let win = web.window, let m = app.readerNotes.overlayMonitor, let sel = app.readerNotes.selection else {
      return fail("浮层监视器没起来")
    }
    let r = web.convert(web.bounds, to: nil)
    let tl = OutsideEventMonitor.topLeft(CGPoint(x: r.minX, y: r.maxY), in: win)
    let c = m.containerFrame
    guard abs(c.minX - tl.x) < 2, abs(c.minY - tl.y) < 2, abs(c.width - r.width) < 2, abs(c.height - r.height) < 2 else {
      return fail("浮层坐标和 WebView 对不上：容器 \(c)，WebView 左上 \(tl) 尺寸 \(r.size)")
    }
    let f = m.selectionFrame
    let expectedTop = c.minY + sel.rect.y + sel.rect.height + 8
    let flipped = abs(f.maxY - (c.minY + sel.rect.y - 8)) < 3
    guard !f.isNull, abs(f.minY - expectedTop) < 3 || flipped else {
      return fail("浮层不在选区下方（也没翻到上方）：浮层 \(f)，选区 \(sel.rect)，容器 \(c)")
    }
    // 浮层中心算「在浮层上」，WebView 左上角附近算「浮层外」
    let center = CGPoint(x: f.midX, y: f.midY)
    let inWin = CGPoint(x: center.x, y: (win.contentView?.bounds.height ?? 0) - center.y)
    let outWin = CGPoint(x: r.minX + 2, y: r.maxY - 2)
    guard m.isOnOverlay(inWin, in: win), !m.isOnOverlay(outWin, in: win) else { return fail("点外判断不对") }
    pass("浮层坐标：容器与 WebView 重合，浮层在选区\(flipped ? "上" : "下")方，点外判断正确")
  }

  /// 在第 n 个够长的正文段落里选中 30 个字符，等浮层收到 selectionChanged；返回选中的文字
  static func select(_ app: AppStore, block n: Int) async -> String? {
    let js = """
      function longest(b) {
        var w = document.createTreeWalker(b, NodeFilter.SHOW_TEXT), t = null, x;
        while ((x = w.nextNode())) { if (!x.parentElement.closest('[data-verso-for], a, mark') && (!t || x.data.length > t.data.length)) t = x }
        return t && t.data.length >= 40 ? t : null;
      }
      var blocks = Array.from(document.querySelectorAll('#verso-article [data-block-id]'))
        .filter(function (b) { return !b.closest('[data-verso-for]') && longest(b) });
      var b = blocks[n]; if (!b) return null;
      var t = longest(b);
      var r = document.createRange(); r.setStart(t, 4); r.setEnd(t, 34);
      b.scrollIntoView({ block: 'center' });
      var s = window.getSelection(); s.removeAllRanges(); s.addRange(r);
      return r.toString();
      """
    let before = app.readerNotes.selection
    guard let text = await app.reader.bridge.call(js.replacingOccurrences(of: "blocks[n]", with: "blocks[\(n)]")) as? String else { return nil }
    await Smoke.waitUntil { app.readerNotes.selection != nil && app.readerNotes.selection != before }
    // 滚动会先收起再重新上报：等稳定
    try? await Task.sleep(for: .milliseconds(450))
    await Smoke.waitUntil { app.readerNotes.selection != nil }
    return app.readerNotes.selection?.quoteText.isEmpty == false ? app.readerNotes.selection?.quoteText : text
  }

  private static func count(_ bridge: ReaderBridge, _ selector: String) async -> Int {
    (await bridge.call("return document.querySelectorAll('\(selector.replacingOccurrences(of: "'", with: "\\'"))').length") as? NSNumber)?.intValue ?? 0
  }

  private static func pass(_ s: String) { Log.info("smoke-notes 通过：\(s)") }

  private static func fail(_ s: String) {
    Log.error("smoke-notes 失败：\(s)")
    exit(1)
  }
}
