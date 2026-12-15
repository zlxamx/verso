// make smoke-notes 的 N6-02 / N6-03 部分（在 .local/work.db 副本上）：
// 写成卡片 = 搬家（划词浮层、高亮面板、待整理顶栏三个入口：摘录想法为空、卡片正文含原想法、高亮上的想法小点消失）；
// 程序方式触发摘录行、卡片行菜单项；在阅读页用 JS 往高亮上派发 contextmenu，确认 Swift 收到 excerptId，并执行换色和删除。
// 真正弹出的 NSMenu 要人点，这里把弹出换成记下请求（ReaderNotesStore.highlightMenuHook）。卡片标题都以「N6·」开头，开始和结束时删掉。

import AppKit
import VersoModels

enum SmokeMenus {
  static let prefix = "N6·"

  static func run(_ app: AppStore, articleId: Int64) async {
    guard let svc = app.env.notes else { return fail("没有笔记服务") }
    await cleanup(svc)
    let stamp = Int(Date().timeIntervalSince1970)
    await openArticle(app, articleId)
    await moveFromSelection(app, svc: svc, articleId: articleId, stamp: stamp)
    await moveFromHighlightPanel(app, svc: svc, articleId: articleId, stamp: stamp)
    await moveWithDrawerDraft(app, svc: svc, articleId: articleId, stamp: stamp)
    await moveFromInbox(app, svc: svc, articleId: articleId, stamp: stamp)
    await excerptRowMenu(app, svc: svc, articleId: articleId)
    await cardRowMenu(app, svc: svc, stamp: stamp)
    await openArticle(app, articleId)
    await highlightMenu(app, svc: svc, articleId: articleId)
    await cleanup(svc)
  }

  // MARK: - N6-02 写成卡片 = 搬家

  /// 划词浮层：「记想法」里打的字带进写成卡片，新摘录的想法为空
  private static func moveFromSelection(_ app: AppStore, svc: any NoteService, articleId: Int64, stamp: Int) async {
    let rn = app.readerNotes
    guard await SmokeNotes.select(app, block: 4) != nil else { return fail("划词：造不出选区") }
    rn.open(.thought)
    rn.thought = "划词时的想法"
    rn.open(.writeCard)
    if rn.cardBody != "划词时的想法" { return fail("划词写成卡片：正文没有预填想法（\(rn.cardBody)）") }
    do throws(VersoError) {
      try await rn.writeCard(title: "\(prefix)划词 \(stamp)", body: rn.cardBody)
    } catch {
      return fail("划词写成卡片失败：\(error.message)")
    }
    guard let id = try? await svc.cardId(titled: "\(prefix)划词 \(stamp)"), let d = try? await svc.card(id),
      d.card.body == "划词时的想法", let e = d.excerpts.first
    else { return fail("划词写成卡片：卡片或正文不对") }
    if !e.note.isEmpty || e.status != .archived { return fail("划词写成卡片：摘录的想法应为空（「\(e.note)」）、已整理（\(e.status)）") }
    pass("划词浮层写成卡片：想法只进卡片正文，摘录想法为空、已整理")
  }

  /// 高亮面板：带想法的高亮（有想法小点）→ 面板里改想法（还在排队保存）→ 写成卡片 → 摘录想法为空、小点消失
  private static func moveFromHighlightPanel(_ app: AppStore, svc: any NoteService, articleId: Int64, stamp: Int) async {
    let rn = app.readerNotes
    await openArticle(app, articleId)
    guard await SmokeNotes.select(app, block: 5) != nil else { return fail("高亮面板：造不出选区") }
    rn.open(.thought)
    rn.thought = "面板前的想法"
    await rn.saveThought()
    guard let e = ((try? await svc.excerpts(forArticle: articleId)) ?? []).last, e.note == "面板前的想法" else {
      return fail("高亮面板：带想法的摘录没存上")
    }
    await waitForDOM(app, "return document.querySelectorAll('mark.verso-hl[data-excerpt-id=\"\(e.id)\"] .verso-hl-note').length > 0")
    if await domInt(app, "return document.querySelectorAll('mark.verso-hl[data-excerpt-id=\"\(e.id)\"] .verso-hl-note').length") == 0 {
      return fail("高亮面板：有想法的高亮没有小点")
    }
    try? await Task.sleep(for: .milliseconds(300))
    rn.highlightClicked(e.id, rect: .init(x: 40, y: 40, width: 100, height: 20))
    await Smoke.waitUntil { rn.highlight?.id == e.id }
    if rn.highlight?.id != e.id { return fail("高亮面板没打开") }
    rn.highlightNote = "面板里改过的想法"
    rn.highlightNoteEdited(rn.highlightNote)
    rn.highlightModeChange(.writeCard)
    do throws(VersoError) {
      try await rn.writeCardFromHighlight(title: "\(prefix)面板 \(stamp)", body: rn.highlightCardBody)
    } catch {
      return fail("高亮面板写成卡片失败：\(error.message)")
    }
    // 防抖时间过去以后再看：排队的旧想法没有写回去
    try? await Task.sleep(for: .milliseconds(800))
    guard let after = try? await svc.excerpt(e.id), let id = try? await svc.cardId(titled: "\(prefix)面板 \(stamp)"),
      let card = try? await svc.card(id)
    else { return fail("高亮面板写成卡片：读不回来") }
    if !after.note.isEmpty { return fail("高亮面板写成卡片：摘录想法没清空（「\(after.note)」）") }
    if card.card.body != "面板里改过的想法" { return fail("高亮面板写成卡片：卡片正文「\(card.card.body)」") }
    if card.excerpts.map(\.id) != [e.id] || after.status != .archived { return fail("高亮面板写成卡片：没挂上或没标为已整理") }
    if rn.highlight != nil || !rn.highlightNote.isEmpty { return fail("高亮面板写成卡片：面板的想法框没清空") }
    let dots = await domInt(app, "return document.querySelectorAll('mark.verso-hl[data-excerpt-id=\"\(e.id)\"] .verso-hl-note').length")
    if dots != 0 { return fail("高亮面板写成卡片：阅读页高亮上的想法小点还在（\(dots ?? -1)）") }
    pass("高亮面板写成卡片：正文是面板里改过的想法，摘录想法清空且防抖后没写回，想法小点消失")
  }

  /// Gemini N6b #8：本文笔记抽屉里刚改了想法（还在防抖），马上点开同一条高亮写成卡片：面板读到的是抽屉里改过的想法，
  /// 卡片正文就是它；原来面板只存自己排队的想法就去读库，拿到旧想法，抽屉的新想法存进去后又被搬家事务清空，丢了
  private static func moveWithDrawerDraft(_ app: AppStore, svc: any NoteService, articleId: Int64, stamp: Int) async {
    let rn = app.readerNotes, drawer = app.articleNotes
    guard let e = await newExcerpt(app, svc: svc, articleId: articleId, block: 11, note: "抽屉前的想法") else {
      return fail("抽屉草稿：建不出摘录")
    }
    await drawer.open()
    await Smoke.waitUntil { drawer.rows.contains { $0.id == e.id } }
    await drawer.select(e.id)
    if drawer.noteDraft != "抽屉前的想法" { return fail("抽屉草稿：抽屉的想法不对（\(drawer.noteDraft)）") }
    drawer.noteEdited("抽屉里刚改的想法")
    rn.highlightClicked(e.id, rect: .init(x: 40, y: 40, width: 100, height: 20), mode: .writeCard)
    await Smoke.waitUntil { rn.highlight?.id == e.id }
    if rn.highlight?.id != e.id { return fail("抽屉草稿：高亮面板没打开") }
    if rn.highlightCardBody != "抽屉里刚改的想法" {
      return fail("抽屉草稿：写成卡片预填的不是抽屉里刚改的想法（「\(rn.highlightCardBody)」）")
    }
    do throws(VersoError) {
      try await rn.writeCardFromHighlight(title: "\(prefix)抽屉 \(stamp)", body: rn.highlightCardBody)
    } catch {
      return fail("抽屉草稿写成卡片失败：\(error.message)")
    }
    try? await Task.sleep(for: .milliseconds(800))
    guard let after = try? await svc.excerpt(e.id), let id = try? await svc.cardId(titled: "\(prefix)抽屉 \(stamp)"),
      let card = try? await svc.card(id)
    else { return fail("抽屉草稿写成卡片：读不回来") }
    if !after.note.isEmpty || card.card.body != "抽屉里刚改的想法" {
      return fail("抽屉草稿写成卡片：摘录想法「\(after.note)」，卡片正文「\(card.card.body)」")
    }
    if !drawer.noteDraft.isEmpty { return fail("抽屉草稿写成卡片：抽屉的想法框没清空") }
    drawer.close()
    // 这条摘录不留在副本里（后面高亮右键那项按段落序号选词，多出来的高亮会改变可选的段落）
    try? await svc.deleteExcerpt(e.id)
    pass("抽屉里还在防抖的想法：点开同一条高亮写成卡片，正文就是它，摘录想法清空、抽屉清空")
  }

  /// 待整理顶栏：想法框里改了还没存就写成卡片 → 摘录想法为空、草稿清空
  private static func moveFromInbox(_ app: AppStore, svc: any NoteService, articleId: Int64, stamp: Int) async {
    let notes = app.notes
    guard let e = await newExcerpt(app, svc: svc, articleId: articleId, block: 6, note: "待整理里的想法") else {
      return fail("待整理：建不出摘录")
    }
    app.select(.notes)
    await notes.setSegment(.inbox)
    await Smoke.waitUntil { notes.excerpts.contains { $0.id == e.id } }
    notes.select(e.id)
    if notes.noteDraft != "待整理里的想法" { return fail("待整理：想法草稿不对（\(notes.noteDraft)）") }
    notes.noteEdited("待整理里改过的想法")
    guard let x = notes.selectedExcerpt else { return fail("待整理：没选中") }
    let body = NotesStore.cardBodySeed(notes.thought(of: x))
    do throws(VersoError) {
      try await notes.writeCard(from: x, title: "\(prefix)待整理 \(stamp)", body: body)
    } catch {
      return fail("待整理写成卡片失败：\(error.message)")
    }
    try? await Task.sleep(for: .milliseconds(800))
    guard let after = try? await svc.excerpt(e.id), let id = try? await svc.cardId(titled: "\(prefix)待整理 \(stamp)"),
      let card = try? await svc.card(id)
    else { return fail("待整理写成卡片：读不回来") }
    if !after.note.isEmpty || card.card.body != "待整理里改过的想法" {
      return fail("待整理写成卡片：摘录想法「\(after.note)」，卡片正文「\(card.card.body)」")
    }
    if notes.noteDraft != "" { return fail("待整理写成卡片：想法草稿没清空") }
    if notes.cardDetail?.id != id || notes.cardMode != .edit { return fail("待整理写成卡片：没有打开新卡片的编辑态") }
    pass("待整理写成卡片：正文含还没存的想法，摘录想法清空、草稿清空，打开新卡片编辑态")
  }

  // MARK: - N6-03 摘录行 / 卡片行菜单

  private static func excerptRowMenu(_ app: AppStore, svc: any NoteService, articleId: Int64) async {
    let notes = app.notes
    guard let a = await newExcerpt(app, svc: svc, articleId: articleId, block: 7, note: ""),
      let b = await newExcerpt(app, svc: svc, articleId: articleId, block: 8, note: "")
    else { return fail("摘录行菜单：建不出摘录") }
    app.select(.notes)
    await notes.setSegment(.inbox)
    await Smoke.waitUntil { notes.excerpts.contains { $0.id == a.id } && notes.excerpts.contains { $0.id == b.id } }
    notes.select(a.id)
    // 「写成卡片」「关联卡片…」：选中那一行，它的顶栏接住请求（弹出框是顶栏按钮的同一个）
    for action in [ExcerptToolbarRequest.Action.writeCard, .linkCard] {
      notes.requestExcerptToolbar(action, for: b.id)
      if notes.selectedId != b.id { return fail("摘录行菜单「\(action)」没有先选中那一行") }
      for _ in 0..<30 where notes.excerptToolbarRequest != nil {
        drawWindow()
        try? await Task.sleep(for: .milliseconds(100))
      }
      if notes.excerptToolbarRequest != nil { return fail("摘录行菜单「\(action)」：顶栏没有接住请求") }
      notes.select(a.id)
      try? await Task.sleep(for: .milliseconds(300))
    }
    // 「标为已整理」：不改变选中
    guard let listedB = notes.listedExcerpt(b.id) else { return fail("摘录行菜单：b 不在列表里") }
    await notes.toggleProcessed(listedB)
    if notes.selectedId != a.id || notes.excerpts.contains(where: { $0.id == b.id }) {
      return fail("摘录行菜单「标为已整理」：选中变了或 b 还在待整理（选中 \(String(describing: notes.selectedId))）")
    }
    // 「分享为图片」
    guard let listedA = notes.listedExcerpt(a.id) else { return fail("摘录行菜单：a 不在列表里") }
    notes.shareExcerpt(listedA)
    await Smoke.waitUntil { app.share.source != nil }
    if case .excerpt(let x, _)? = app.share.source, x.id == a.id {} else { return fail("摘录行菜单「分享为图片」没打开分享面板") }
    app.share.dismiss()
    // 「删除」：纯高亮直接删、可撤销
    await notes.requestDelete(listedA)
    if (try? await svc.excerpt(a.id)) != nil || notes.pendingUndo?.message != "已删除高亮" {
      return fail("摘录行菜单「删除」：纯高亮没有直接删或没有撤销")
    }
    pass("摘录行菜单：写成卡片 / 关联卡片先选中那行并由顶栏接住，标为已整理不改选中，分享为图片、删除（纯高亮直接删可撤销）")
  }

  private static func cardRowMenu(_ app: AppStore, svc: any NoteService, stamp: Int) async {
    let notes = app.notes
    let tA = "\(prefix)行菜单甲 \(stamp)", tB = "\(prefix)行菜单乙 \(stamp)"
    guard let cardA = try? await svc.createCard(title: tA, body: "甲先读 [[\(tB)]]", excerptId: nil),
      let cardB = try? await svc.createCard(title: tB, body: "乙", excerptId: nil)
    else { return fail("卡片行菜单：建卡失败") }
    app.select(.notes)
    await notes.showCard(cardB.id)
    await Smoke.waitUntil { notes.chainableIds.contains(cardA.id) && notes.cardDetail?.id == cardB.id }
    if !notes.chainableIds.contains(cardA.id) || notes.chainableIds.contains(cardB.id) {
      return fail("卡片行菜单：能连读的卡片不对（\(notes.chainableIds)）")
    }
    // 「分享为图片」：不改变选中
    await notes.shareCard(cardA.id)
    await Smoke.waitUntil { app.share.source != nil }
    guard case .card(let title, _, _)? = app.share.source, title == tA, notes.selectedId == cardB.id else {
      return fail("卡片行菜单「分享为图片」不对（选中 \(String(describing: notes.selectedId))）")
    }
    app.share.dismiss()
    // 「导出 Markdown…」：不弹面板，写到临时目录
    let dir = FileManager.default.temporaryDirectory.appending(path: "verso-smoke-n6-\(stamp)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appending(path: "a.md")
    await app.exportCardMarkdown(cardA.id, to: file)
    let md = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    try? FileManager.default.removeItem(at: dir)
    if !md.contains("甲先读") { return fail("卡片行菜单「导出 Markdown…」没写出文件") }
    // 「从这里连读」：先选中再打开连读页
    await notes.chainFromRow(cardA.id)
    if notes.selectedId != cardA.id || notes.chain?.startId != cardA.id || notes.chain?.sections.count != 2 {
      return fail("卡片行菜单「从这里连读」没打开连读页（选中 \(String(describing: notes.selectedId))）")
    }
    notes.exitChain()
    // 「删除…」：要确认，确认框写清摘录保留；不改变选中
    await notes.requestDeleteCard(cardB.id)
    if notes.confirmingDelete != .confirmCard(title: tB, excerptCount: 0) || notes.selectedId != cardA.id {
      return fail("卡片行菜单「删除…」没有先确认（\(String(describing: notes.confirmingDelete))）")
    }
    await notes.confirmDelete()
    if (try? await svc.card(cardB.id)) != nil || notes.selectedId != cardA.id { return fail("卡片行菜单「删除…」确认后没删或选中变了") }
    pass("卡片行菜单：分享为图片不改选中、导出 Markdown、从这里连读（只对能连读的）、删除先确认")
  }

  // MARK: - N6-03 阅读页高亮右键菜单

  private static func highlightMenu(_ app: AppStore, svc: any NoteService, articleId: Int64) async {
    let rn = app.readerNotes
    var got: ReaderNotesStore.HighlightMenuRequest?
    rn.highlightMenuHook = { got = $0 }
    defer { rn.highlightMenuHook = nil }
    guard let plain = await newExcerpt(app, svc: svc, articleId: articleId, block: 9, note: ""),
      let noted = await newExcerpt(app, svc: svc, articleId: articleId, block: 10, note: "有想法")
    else { return fail("高亮右键：建不出摘录") }
    await app.reader.refreshHighlights()
    await waitForDOM(app, "return !!document.querySelector('mark.verso-hl[data-excerpt-id=\"\(noted.id)\"]')")
    // 不在高亮上：WebKit 默认菜单不受影响，Swift 什么也收不到
    let plainBlock = await dom(app, """
      var p = Array.from(document.querySelectorAll('#verso-article p')).find(function (p) { return !p.querySelector('mark') && !p.closest('[data-verso-for]') });
      if (!p) return null;
      var r = p.getBoundingClientRect();
      var ev = new MouseEvent('contextmenu', { bubbles: true, cancelable: true, button: 2, clientX: r.left + 2, clientY: r.top + 2 });
      p.dispatchEvent(ev); return ev.defaultPrevented
      """) as? Bool
    if plainBlock != false { return fail("不在高亮上的右键被拦了（\(String(describing: plainBlock))）") }
    try? await Task.sleep(for: .milliseconds(300))
    if got != nil { return fail("不在高亮上的右键也报给了 Swift") }

    guard await rightClick(app, plain.id) == true else { return fail("高亮上的右键没有拦下默认菜单") }
    await Smoke.waitUntil { got?.excerpt.id == plain.id }
    guard let req = got, req.excerpt.id == plain.id else { return fail("Swift 没收到右键的 excerptId（\(String(describing: got?.excerpt.id))）") }
    if rn.selection != nil { return fail("高亮上右键后弹出了划词浮层") }
    // 换色
    await rn.performHighlightMenu(.color(.blue), req)
    await waitForDOM(app, "return !!document.querySelector('mark.verso-hl-blue[data-excerpt-id=\"\(plain.id)\"]')")
    if (try? await svc.excerpt(plain.id))?.color != .blue { return fail("右键菜单换色没存上") }
    if await dom(app, "return !!document.querySelector('mark.verso-hl-blue[data-excerpt-id=\"\(plain.id)\"]')") as? Bool != true {
      return fail("右键菜单换色后正文没重画")
    }
    // 删除：纯高亮直接删
    await rn.performHighlightMenu(.delete, req)
    if (try? await svc.excerpt(plain.id)) != nil || rn.confirmDelete { return fail("右键菜单删除纯高亮：没有直接删") }
    await waitForDOM(app, "return !document.querySelector('mark.verso-hl[data-excerpt-id=\"\(plain.id)\"]')")
    if await dom(app, "return !!document.querySelector('mark.verso-hl[data-excerpt-id=\"\(plain.id)\"]')") as? Bool != false {
      return fail("右键菜单删除后高亮还在正文里")
    }
    // 删除：带想法的先确认
    got = nil
    guard await rightClick(app, noted.id) == true else { return fail("带想法的高亮右键没拦下") }
    await Smoke.waitUntil { got?.excerpt.id == noted.id }
    guard let req2 = got else { return fail("Swift 没收到第二次右键") }
    await rn.performHighlightMenu(.delete, req2)
    let stillThere = (try? await svc.excerpt(noted.id)) != nil
    if !rn.confirmDelete || !stillThere { return fail("右键菜单删除带想法的高亮：没有先确认") }
    await rn.confirmPendingDelete()
    rn.confirmDelete = false
    if (try? await svc.excerpt(noted.id)) != nil { return fail("确认后没删") }
    pass("阅读页高亮右键：JS 拦下默认菜单并报 excerptId，不在高亮上的右键不受影响；换色、删除（纯高亮直接删、带想法先确认）生效")
  }

  /// 往这条高亮上派发 mousedown + contextmenu（同 WebKit 的顺序），返回 contextmenu 是否被拦下
  private static func rightClick(_ app: AppStore, _ id: Int64) async -> Bool? {
    await dom(app, """
      var m = document.querySelector('mark.verso-hl[data-excerpt-id="\(id)"]'); if (!m) return null;
      m.scrollIntoView({ block: 'center' });
      var r = m.getClientRects()[0] || m.getBoundingClientRect();
      var opts = { bubbles: true, cancelable: true, button: 2, clientX: r.left + 2, clientY: r.top + 2 };
      m.dispatchEvent(new MouseEvent('mousedown', opts));
      var ev = new MouseEvent('contextmenu', opts);
      m.dispatchEvent(ev); return ev.defaultPrevented
      """) as? Bool
  }

  // MARK: - 辅助

  private static func openArticle(_ app: AppStore, _ id: Int64) async {
    if app.selection == .notes || app.reader.article?.id != id {
      app.select(.all)
      app.list.select(nil)
      app.list.select(id)
    }
    await Smoke.waitUntil { app.selection != .notes && app.reader.article?.id == id && app.reader.loadingId == nil }
    try? await Task.sleep(for: .milliseconds(400))
  }

  /// 用划词浮层「记想法」/「高亮」建一条摘录（走真实选区）
  private static func newExcerpt(_ app: AppStore, svc: any NoteService, articleId: Int64, block: Int, note: String) async -> Excerpt? {
    await openArticle(app, articleId)
    guard await SmokeNotes.select(app, block: block) != nil else { return nil }
    if note.isEmpty {
      await app.readerNotes.highlightSelection()
    } else {
      app.readerNotes.open(.thought)
      app.readerNotes.thought = note
      await app.readerNotes.saveThought()
    }
    try? await Task.sleep(for: .milliseconds(300))
    return ((try? await svc.excerpts(forArticle: articleId)) ?? []).max { $0.id < $1.id }
  }

  private static func dom(_ app: AppStore, _ js: String) async -> Any? {
    await app.reader.bridge.call(js)
  }

  private static func domInt(_ app: AppStore, _ js: String) async -> Int? {
    (await app.reader.bridge.call(js) as? NSNumber)?.intValue
  }

  /// 先走一遍布局和绘制：窗口被挡住时 SwiftUI 不建新视图（同 SmokeCards.bodyEditor）
  private static func drawWindow() {
    let window = NSApp.windows.first { $0.isVisible && $0.contentView != nil }
    window?.contentView?.layoutSubtreeIfNeeded()
    window?.displayIfNeeded()
  }

  private static func waitForDOM(_ app: AppStore, _ js: String) async {
    for _ in 0..<30 {
      if await app.reader.bridge.call(js) as? Bool == true { return }
      try? await Task.sleep(for: .milliseconds(100))
    }
  }

  private static func cleanup(_ svc: any NoteService) async {
    for c in (try? await svc.cards()) ?? [] where c.title.hasPrefix(prefix) { try? await svc.deleteCard(c.id) }
  }

  private static func pass(_ s: String) { Log.info("smoke-notes 通过：\(s)") }

  private static func fail(_ s: String) {
    Log.error("smoke-notes 失败：\(s)")
    exit(1)
  }
}
