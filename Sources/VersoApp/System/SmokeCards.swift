// make smoke-cards（N2-01 ~ N2-04 的真实界面自查，在 .local/work.db 副本上）：不点鼠标，往真实的 NSTextView / 标题输入框里
// 插文字、给窗口发按键事件、按菜单快捷键，核对存库、焦点、编辑器长高、[[ 补全、双链与返回栈、改名同步、升级为卡片后的流转，
// 以及 N6-01 的 #标签（# 补全、预览里点标签筛选、搜索框 #标签、导出的 tags）。
// 任何一项不过退出码 1。卡片标题都以「SC·」开头，开始和结束时删掉（只在 .local 副本上）。

import AppKit
import VersoModels

enum SmokeCards {
  static let prefix = "SC·"

  static func run(_ app: AppStore) async {
    guard let svc = app.env.notes, let articleId = app.reader.article?.id else { return fail("没有打开文章或没有笔记服务") }
    await cleanup(svc, articleId: articleId)
    await n201(app, svc)
    await n202(app, svc, articleId: articleId)
    await n203(app, svc)
    await n204(app, svc)
    await n601(app, svc)
    await cleanup(svc, articleId: articleId)
  }

  // MARK: - ⌘Q 前存掉防抖中的正文（make smoke-quit）

  static let quitTitle = prefix + "退出前保存"
  static let quitBody = "退出前最后一句"

  /// 往真实的正文编辑器里打一句，不等 500ms 的停顿就 NSApp.terminate；Makefile 在进程退出后用 sqlite3 查库
  static func quit(_ app: AppStore) async {
    guard let svc = app.env.notes else { return fail("没有笔记服务") }
    if let old = try? await svc.cardId(titled: quitTitle) { try? await svc.deleteCard(old) }
    guard let card = try? await svc.createCard(title: quitTitle, body: "", excerptId: nil) else { return fail("建卡片失败") }
    app.select(.notes)
    await app.notes.showCard(card.id, editing: true, focus: .bodyEnd)
    await Smoke.waitUntil { bodyEditor(app) != nil }
    guard let tv = bodyEditor(app) else { return fail("没有正文编辑器") }
    tv.insertText(quitBody, replacementRange: tv.selectedRange())
    guard app.notes.cardSaver.hasPending else { return fail("正文没有进防抖队列") }
    Log.info("smoke-quit：输入后立即按 ⌘Q")
    // 和真的按 ⌘Q 一样走事件队列 → 菜单「退出」（在这个任务里直接 terminate 会占着主队列，见 AppDelegate）
    guard let w = window,
      let q = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: w.windowNumber, context: nil, characters: "q", charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12)
    else { return fail("造不出 ⌘Q 事件") }
    NSApp.postEvent(q, atStart: false)
    // 退出被推迟（.terminateLater）；10 秒还没退出就算失败
    try? await Task.sleep(for: .seconds(10))
    fail("10 秒内没有退出")
  }

  // MARK: - N2-01 卡片模式 A

  private static func n201(_ app: AppStore, _ svc: any NoteService) async {
    let notes = app.notes
    app.select(.notes)
    await notes.newCard()
    guard notes.segment == .cards, notes.cardMode == .edit, notes.titleDraft.hasPrefix(CardTitle.untitled) else {
      return fail("新建卡片没有进编辑态（分段 \(notes.segment)，模式 \(notes.cardMode)，标题 \(notes.titleDraft)）")
    }
    // 光标在正文（不再选中标题）；正文停顿后标题跟着第一句走
    await Smoke.waitUntil { bodyEditor(app)?.window?.firstResponder === bodyEditor(app) }
    guard let tv = bodyEditor(app), tv.window?.firstResponder === tv else {
      return fail("新建卡片后焦点不在正文（\(String(describing: window?.firstResponder))）")
    }
    tv.insertText(prefix + "卡片甲。用自己的话复述。", replacementRange: tv.selectedRange())
    await waitFor { (try? await svc.cardId(titled: prefix + "卡片甲")) != nil }
    guard let idA = try? await svc.cardId(titled: prefix + "卡片甲"), idA == notes.editingCardId else { return fail("标题没有跟着正文第一句走") }
    await Smoke.waitUntil { notes.titleDraft == prefix + "卡片甲" }
    if notes.titleDraft != prefix + "卡片甲" { return fail("标题框没跟着改：\(notes.titleDraft)") }
    pass("新建卡片：标题「\(CardTitle.untitled)」、编辑态、光标在正文；正文停顿后标题跟着第一句改成「\(prefix)卡片甲」")

    // 在标题框里打字：标题固定下来，再改正文不跟；回车提交并进正文
    guard let fe = await focusTitle(app) else { return fail("标题框拿不到焦点（\(String(describing: window?.firstResponder))）") }
    fe.insertText(prefix + "手填", replacementRange: NSRange(location: 0, length: (fe.string as NSString).length))
    press(36, "\r")
    await Smoke.waitUntil { tv.window?.firstResponder === tv }
    guard tv.window?.firstResponder === tv else { return fail("标题回车后焦点没进正文") }
    await waitFor { (try? await svc.card(idA))?.card.title == prefix + "手填" }
    tv.insertText("\n改正文不改标题", replacementRange: tv.selectedRange())
    await waitFor { (try? await svc.card(idA))?.card.body.hasSuffix("改正文不改标题") == true }
    guard let typed = try? await svc.card(idA).card, typed.title == prefix + "手填", typed.body.hasSuffix("改正文不改标题") else {
      return fail("打过的标题被正文改掉了，或正文没存")
    }
    // 清空标题回车：按正文第一句重新派生，之后又跟着正文走；清空时显示占位文字
    guard let fe2 = await focusTitle(app) else { return fail("标题框拿不到焦点") }
    fe2.insertText("", replacementRange: NSRange(location: 0, length: (fe2.string as NSString).length))
    guard notes.titleDraft.isEmpty, (fe2.delegate as? NSTextField)?.placeholderString == titlePrompt else { return fail("清空标题后没有占位文字") }
    press(36, "\r")
    await waitFor { (try? await svc.card(idA))?.card.title == prefix + "卡片甲" }
    await Smoke.waitUntil { notes.titleDraft == prefix + "卡片甲" && tv.window?.firstResponder === tv }
    guard notes.titleDraft == prefix + "卡片甲", notes.titleProblem == nil, tv.window?.firstResponder === tv else {
      return fail("清空标题提交后没有按正文派生（\(notes.titleDraft)，\(String(describing: notes.titleProblem))）")
    }
    pass("打过标题后不跟正文；清空标题回车按正文第一句派生、不报「标题不能为空」，占位「\(titlePrompt)」")

    // 正文：随内容长高，不在框内滚动（外层滚动容器只有一个）
    let h0 = tv.frame.height
    tv.insertText((1...30).map { "第 \($0) 行：用自己的话复述。" }.joined(separator: "\n"), replacementRange: tv.selectedRange())
    try? await Task.sleep(for: .milliseconds(300))
    let need = tv.height(forWidth: tv.frame.width)
    guard tv.frame.height > h0 + 300, abs(tv.frame.height - need) < 2 else {
      return fail("正文没有随内容长高（之前 \(h0)，现在 \(tv.frame.height)，内容需要 \(need)）")
    }
    guard let outer = tv.enclosingScrollView, outer.documentView !== tv, tv.enclosingScrollView?.enclosingScrollView == nil else {
      return fail("正文外面的滚动容器不对：\(String(describing: tv.enclosingScrollView))")
    }
    pass("正文编辑器随内容长高到 \(Int(tv.frame.height))pt，只在外层滚动")
    await waitFor { (try? await svc.card(idA))?.card.body.hasSuffix("第 30 行：用自己的话复述。") == true }
    guard (try? await svc.card(idA))?.card.body.hasSuffix("第 30 行：用自己的话复述。") == true else { return fail("停顿 500ms 没有自动保存") }
    tv.insertText("\n⌘S 立即保存", replacementRange: tv.selectedRange())
    guard await menuKey("s") else { return fail("⌘S 没有对应的菜单项") }
    try? await Task.sleep(for: .milliseconds(150))
    guard (try? await svc.card(idA))?.card.body.hasSuffix("⌘S 立即保存") == true else { return fail("⌘S 没有立即保存") }
    pass("正文停顿后自动保存，⌘S 立即保存")

    // 改名撞名：提示「已有同名卡片」，库里不变；改回来提示消失
    guard (try? await svc.createCard(title: prefix + "卡片乙", body: "", excerptId: nil)) != nil else { return fail("建卡片乙失败") }
    notes.titleEdited((prefix + "卡片乙").uppercased())
    await notes.commitTitle()
    guard notes.titleProblem == .duplicate((prefix + "卡片乙").uppercased()), (try? await svc.card(idA))?.card.title == prefix + "卡片甲" else {
      return fail("撞名没有提示（\(String(describing: notes.titleProblem))）")
    }
    notes.titleEdited(prefix + "卡片甲")
    await notes.commitTitle()
    if notes.titleProblem != nil { return fail("改回原名后提示没消失") }
    pass("改名撞名（大小写不同）提示「已有同名卡片」，库里不变")

    // 预览：Markdown 渲染，标题只读；截图
    await notes.setCardMode(.preview)
    guard notes.cardMode == .preview, bodyEditor(app) == nil, titleEditor(app) == nil else { return fail("切到预览后还有编辑器") }
    await snapshot(app, "preview")
    await notes.setCardMode(.edit)
    await Smoke.waitUntil { bodyEditor(app)?.window?.firstResponder === bodyEditor(app) }
    guard let tv2 = bodyEditor(app), tv2.window?.firstResponder === tv2, tv2.selectedRange().location == (tv2.string as NSString).length else {
      let tv = bodyEditor(app)
      return fail("切回编辑后光标不在正文末尾（编辑器 \(tv != nil)，焦点 \(String(describing: window?.firstResponder))，选区 \(String(describing: tv?.selectedRange())) / \((tv?.string as NSString?)?.length ?? -1)）")
    }
    await snapshot(app, "edit")
    pass("编辑 / 预览切换：预览只读，切回编辑光标在正文末尾")
  }

  // MARK: - N2-02 升级为卡片、卡片底部摘录

  private static func n202(_ app: AppStore, _ svc: any NoteService, articleId: Int64) async {
    let notes = app.notes
    // 阅读页划词浮层「升级为卡片」：建好后切到卡片分段的编辑态，光标在正文末尾
    app.select(app.lastArticleScope)
    app.list.select(articleId)
    await Smoke.waitUntil { app.reader.article?.id == articleId && app.reader.loadingId == nil }
    try? await Task.sleep(for: .milliseconds(500))
    guard await SmokeNotes.select(app, block: 0) != nil else { return fail("造不出选区") }
    app.readerNotes.open(.writeCard)
    do throws(VersoError) { try await app.readerNotes.writeCard(title: prefix + "升级为卡片", body: "自己的话") } catch { return fail("升级为卡片失败：\(error.message)") }
    if let failure = await expectEditingAtBodyEnd(app, title: prefix + "升级为卡片") { return fail("浮层升级为卡片后：" + failure) }
    pass("划词浮层升级为卡片：切到卡片分段、编辑态、光标在正文末尾")

    // 待整理顶栏「升级为卡片」
    guard let e2 = try? await svc.createExcerpt(NewExcerpt(articleId: articleId, anchor: ExcerptAnchor(quoteText: "SC 待整理里的一句"), note: "SC 待整理的想法")) else {
      return fail("建摘录失败")
    }
    await notes.setSegment(.excerpts)
    notes.select(e2.id)
    // 标题不填：取正文第一句
    do throws(VersoError) { try await notes.writeCard(from: e2, title: " ", body: prefix + "从待整理！接着写") } catch {
      return fail("待整理升级为卡片失败：\(error.message)")
    }
    if let failure = await expectEditingAtBodyEnd(app, title: prefix + "从待整理") { return fail("待整理升级为卡片后：" + failure) }
    // N6-02 搬家：升级为卡片后摘录上的想法清空
    if (try? await svc.excerpt(e2.id))?.note != "" { return fail("待整理升级为卡片后摘录的想法没清空") }
    pass("待整理顶栏升级为卡片（标题不填，取正文第一句）：同上，摘录想法清空")

    // 卡片里「+ 关联已有摘录」：按关联时间排在后面
    guard let cardId = notes.selectedId, let first = notes.cardDetail?.excerpts.first else { return fail("卡片里没有摘录") }
    // 关联（不是升级为卡片）的摘录想法留在摘录上：下面按它搜卡片
    guard let other = try? await svc.createExcerpt(NewExcerpt(articleId: articleId, anchor: ExcerptAnchor(quoteText: "SC 另一篇的印证"), note: "SC 想法")) else {
      return fail("建第二条摘录失败")
    }
    let candidates = await notes.searchExcerptsForCard("SC 另一篇")
    guard candidates.map(\.id) == [other.id] else { return fail("选择器没搜到摘录：\(candidates.map(\.id))") }
    await notes.linkExcerptToCurrentCard(other)
    await Smoke.waitUntil { notes.cardDetail?.excerpts.count == 2 }
    guard notes.cardDetail?.excerpts.map(\.id) == [first.id, other.id] else { return fail("关联已有摘录后顺序不对") }
    pass("卡片里关联已有摘录：按关联时间排在后面")

    // 卡片分段搜索：摘录原文、想法都能找到卡片
    for q in ["另一篇的印证", "SC 想法"] {
      notes.query = q
      await notes.reload()
      guard notes.cards.contains(where: { $0.id == cardId }) else { return fail("卡片分段搜「\(q)」没找到卡片") }
    }
    notes.query = ""
    await notes.reload()
    pass("卡片分段搜索：通过摘录原文、想法找到卡片")
  }

  private static func expectEditingAtBodyEnd(_ app: AppStore, title: String) async -> String? {
    let notes = app.notes
    await Smoke.waitUntil { app.selection == .notes && notes.titleDraft == title }
    await Smoke.waitUntil { bodyEditor(app)?.window?.firstResponder === bodyEditor(app) }
    guard app.selection == .notes, notes.segment == .cards, notes.cardMode == .edit, notes.titleDraft == title else {
      return "没有打开新卡片的编辑态（页面 \(app.selection)，分段 \(notes.segment)，模式 \(notes.cardMode)，标题 \(notes.titleDraft)）"
    }
    guard let tv = bodyEditor(app), tv.window?.firstResponder === tv else {
      return "焦点不在正文（编辑器 \(bodyEditor(app) != nil)，焦点 \(String(describing: window?.firstResponder))，待放焦点 \(String(describing: notes.pendingFocus))，页面 \(app.selection)，选中 \(String(describing: notes.selectedId))，详情 \(String(describing: notes.cardDetail?.id))，编辑中 \(String(describing: notes.editingCardId))，模式 \(notes.cardMode)，窗口可见 \(window?.occlusionState.contains(.visible) ?? false)）"
    }
    guard tv.selectedRange().location == (tv.string as NSString).length else { return "光标不在正文末尾（\(tv.selectedRange())）" }
    return nil
  }

  // MARK: - N2-03 双链

  private static func n203(_ app: AppStore, _ svc: any NoteService) async {
    let notes = app.notes
    guard let idA = try? await svc.cardId(titled: prefix + "卡片甲"), let idB = try? await svc.cardId(titled: prefix + "卡片乙") else {
      return fail("找不到卡片甲、乙")
    }
    await notes.showCard(idB, editing: true, focus: .bodyEnd)
    await Smoke.waitUntil { bodyEditor(app)?.window?.firstResponder === bodyEditor(app) }
    guard let tv = bodyEditor(app) else { return fail("卡片乙没有编辑器") }
    // 输入 [[ 弹出补全，↩ 插入 [[标题]]
    tv.insertText("见 [[" + prefix + "卡片", replacementRange: tv.selectedRange())
    try? await Task.sleep(for: .milliseconds(200))
    await snapshot(app, "completion")
    press(125, "\u{F701}")  // ↓：候选里切一下再切回来（只有一张时停在原处）
    press(126, "\u{F700}")
    press(36, "\r")
    try? await Task.sleep(for: .milliseconds(200))
    guard tv.string.hasSuffix("见 [[" + prefix + "卡片甲]]") else { return fail("↩ 没有插入 [[标题]]：「\(tv.string)」") }
    // Esc 关掉补全后 ↩ 是换行
    tv.insertText("，以及 [[sc·卡片甲]] 和 [[" + prefix + "悬空]] [[不补", replacementRange: tv.selectedRange())
    press(53, "\u{1B}")
    press(36, "\r")
    try? await Task.sleep(for: .milliseconds(200))
    guard tv.string.hasSuffix("[[不补\n") else { return fail("Esc 关掉补全后 ↩ 不是换行：「\(tv.string.suffix(20))」") }
    pass("[[ 补全：↓↑ 选择、↩ 插入 [[标题]]，Esc 关闭后 ↩ 换行")

    // 预览：能解析的是链接、悬空的是淡色链接；点双链跳转、返回栈
    await notes.setCardMode(.preview)
    await Smoke.waitUntil { notes.cardMode == .preview && notes.cardDetail?.links.isEmpty == false }
    guard notes.cardMode == .preview, let d = notes.cardDetail, d.links.map(\.id) == [idA] else {
      return fail("没进预览或双链没解析（\(String(describing: notes.cardDetail?.links))）")
    }
    await snapshot(app, "links")
    let md = CardLinkSyntax.previewInline(notes.bodyDraft, links: d.links)
    guard md.contains("[\(prefix)卡片甲](verso-card://\(idA))"), md.contains("[sc·卡片甲](verso-card://\(idA))"), md.contains("verso-card-new:") else {
      return fail("预览改写不对：\(md.suffix(160))")
    }
    if !notes.backStack.isEmpty { return fail("直接打开的卡片不该有返回") }
    notes.openCardLink(CardLinkSyntax.url(.card(idA)))
    await Smoke.waitUntil { notes.selectedId == idA && notes.cardDetail?.id == idA }
    guard notes.backStack == [idB], notes.cardDetail?.backlinks.map(\.sourceCardId) == [idB] else {
      return fail("点双链后返回栈 / 反链不对（\(notes.backStack)，\(String(describing: notes.cardDetail?.backlinks.map(\.sourceCardId)))）")
    }
    await snapshot(app, "backlinks")
    await notes.followLink(to: idB)
    guard notes.selectedId == idB, notes.backStack == [idB, idA] else { return fail("点反链没进返回栈") }
    await notes.goBack()
    await notes.goBack()
    guard notes.selectedId == idB, notes.backStack.isEmpty else { return fail("返回没有回到卡片乙") }
    pass("预览双链：跳转、反链直达、返回栈")

    // 改名同步（含大小写不同的写法），反链不丢
    await notes.showCard(idA, editing: true)
    notes.titleEdited(prefix + "卡片丙")
    await notes.commitTitle()
    guard let bodyB = try? await svc.card(idB).card.body, !bodyB.contains("卡片甲"), bodyB.components(separatedBy: "[[" + prefix + "卡片丙]]").count == 3,
      (try? await svc.card(idA))?.backlinks.map(\.sourceCardId) == [idB]
    else { return fail("改名没有同步引用处") }
    pass("改名后引用处的 [[旧标题]]（含大小写不同）都换成新标题，反链不丢")

    // 悬空链接：点击以它为标题新建卡片，反链立刻出现
    await notes.showCard(idB)
    notes.openCardLink(CardLinkSyntax.url(.newCard(prefix + "悬空")))
    await Smoke.waitUntil { notes.titleDraft == prefix + "悬空" && notes.cardDetail?.card.title == prefix + "悬空" }
    guard notes.cardMode == .edit, notes.backStack == [idB], notes.cardDetail?.backlinks.map(\.sourceCardId) == [idB] else {
      return fail("点悬空链接没有新建卡片（\(notes.titleDraft)，\(notes.cardMode)，\(notes.backStack)）")
    }
    pass("点悬空链接：以它为标题新建卡片、进编辑态，反链立刻出现")

    // 删卡后引用处正文不变，预览里变回悬空
    let before = try? await svc.card(idB).card.body
    try? await svc.deleteCard(idA)
    guard let after = try? await svc.card(idB), after.card.body == before, !after.links.contains(where: { $0.id == idA }),
      CardLinkSyntax.previewInline(after.card.body, links: after.links).contains("verso-card-new:")
    else { return fail("删卡后引用处变了或没有变成悬空") }
    pass("删卡后引用它的正文不变，预览里显示为悬空链接")
  }

  // MARK: - N2-04 快捷键与随机重温

  private static func n204(_ app: AppStore, _ svc: any NoteService) async {
    let notes = app.notes
    // ⌘N、⇧⌘E 仍是原来的功能；⌘E 只有一个菜单项
    guard menuItem("n", [.command])?.title == "添加订阅…", menuItem("e", [.command, .shift])?.title == "导出 PDF…" else {
      return fail("⌘N / ⇧⌘E 被改了")
    }
    let cmdE = menuItems("e", [.command])
    guard cmdE.count == 1 else { return fail("⌘E 有 \(cmdE.count) 个菜单项：\(cmdE.map(\.title))") }
    // ⇧⌘N：在阅读页按，切到笔记页并进新卡片的编辑态
    app.select(app.lastArticleScope)
    guard await menuKey("n", [.command, .shift]) else { return fail("⇧⌘N 没有对应的菜单项") }
    await Smoke.waitUntil { app.selection == .notes && notes.cardMode == .edit && notes.titleDraft.hasPrefix(CardTitle.untitled) }
    await Smoke.waitUntil { bodyEditor(app)?.window?.firstResponder === bodyEditor(app) }
    guard app.selection == .notes, notes.cardMode == .edit, let tv = bodyEditor(app), tv.window?.firstResponder === tv else {
      return fail("⇧⌘N 没有切到笔记页新建卡片、光标在正文")
    }
    notes.titleEdited(prefix + "快捷新建")
    await notes.commitTitle()
    pass("⇧⌘N 在阅读页新建卡片：切到笔记页、编辑态、光标在正文；⌘N / ⇧⌘E 不变")

    // ⌘E 来回切换
    guard await menuKey("e") else { return fail("⌘E 不可用") }
    await Smoke.waitUntil { notes.cardMode == .preview }
    guard await menuKey("e") else { return fail("⌘E 不可用") }
    await Smoke.waitUntil { notes.cardMode == .edit }
    if notes.cardMode != .edit { return fail("⌘E 没有切回编辑") }
    pass("⌘E 在笔记页切换编辑 / 预览")

    // 随机重温：打开另一张
    let current = notes.selectedId
    await notes.randomCard()
    guard let picked = notes.selectedId, picked != current, notes.cardDetail?.id == picked else { return fail("随机重温没有打开另一张") }
    pass("随机重温：打开了另一张卡片（\(picked)）")
  }

  // MARK: - N6-01 标签

  private static func n601(_ app: AppStore, _ svc: any NoteService) async {
    let notes = app.notes
    // 库里已有标签的卡片（补全的候选从这里来）；标签都以 SC 开头，不和库里原有的混
    guard let source = try? await svc.createCard(title: prefix + "标签源", body: "旧卡片 #SC读书/认知科学 和 #SCAI", excerptId: nil),
      let card = try? await svc.createCard(title: prefix + "标签甲", body: "", excerptId: nil)
    else { return fail("建标签卡片失败") }
    app.select(.notes)
    await notes.showCard(card.id, editing: true, focus: .bodyEnd)
    await Smoke.waitUntil { bodyEditor(app)?.window?.firstResponder === bodyEditor(app) }
    guard let tv = bodyEditor(app), let completion = (tv.delegate as? CardBodyEditor.Coordinator)?.parent.completion else {
      return fail("标签卡片没有编辑器")
    }

    // 敲 # 弹出补全；输入法组字时不弹，上屏后按已输入的词筛
    tv.insertText("写下标签 #", replacementRange: tv.selectedRange())
    await Smoke.waitUntil { completion.active && completion.kind == .tag && !notes.tagPool.isEmpty }
    guard completion.active, completion.kind == .tag, completion.query.isEmpty else { return fail("敲 # 没有弹出标签补全") }
    tv.setMarkedText("du", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    try? await Task.sleep(for: .milliseconds(100))
    guard !completion.active else { return fail("输入法组字时弹出了标签补全") }
    tv.insertText("SC读", replacementRange: NSRange(location: NSNotFound, length: 0))
    await Smoke.waitUntil { completion.active && completion.query == "SC读" }
    let shown = notes.tagSuggestions(completion.query, at: completion.start).map(\.name)
    guard completion.active, shown == ["SC读书/认知科学"] else { return fail("上屏后补全不对（\(completion.active)，\(shown)）") }
    await snapshot(app, "tags-completion")
    press(36, "\r")
    try? await Task.sleep(for: .milliseconds(200))
    guard tv.string == "写下标签 #SC读书/认知科学 " else { return fail("↩ 没有换成 #标签：「\(tv.string)」") }
    pass("敲 # 弹出已有标签补全（组字时不弹），↩ 换成 #SC读书/认知科学 并补空格")

    // `# ` 是标题不弹；已经写完整的标签按 ↩ 是换行
    tv.insertText("\n# 小标题", replacementRange: tv.selectedRange())
    guard !completion.active else { return fail("「# 」后面弹出了补全") }
    press(36, "\r")
    tv.insertText("#SCAI", replacementRange: tv.selectedRange())
    await Smoke.waitUntil { completion.active && completion.query == "SCAI" }
    press(36, "\r")
    tv.insertText("末行 #SCAI", replacementRange: tv.selectedRange())
    try? await Task.sleep(for: .milliseconds(200))
    guard tv.string == "写下标签 #SC读书/认知科学 \n# 小标题\n#SCAI\n末行 #SCAI" else { return fail("标题 / 写完整的标签后 ↩ 不是换行：「\(tv.string)」") }
    pass("「# 标题」不弹补全；标签已写完整时 ↩ 换行")

    // 预览：标签是可点的淡色小字；点它在卡片分段按标签筛选（含下级）
    await notes.setCardMode(.preview)
    await Smoke.waitUntil { notes.cardMode == .preview }
    guard (try? await svc.card(card.id))?.card.body == tv.string || notes.bodyDraft.contains("#SCAI") else { return fail("切预览前正文没存") }
    let md = CardTagSyntax.previewInline("末行 #SCAI 与 `#SCAI`")
    guard md == "末行 [#SCAI](verso-tag:SCAI) 与 `#SCAI`" else { return fail("预览改写不对：\(md)") }
    await snapshot(app, "tags-preview")
    guard notes.openCardLink(CardTagSyntax.url("SC读书")) else { return fail("预览不认标签链接") }
    await Smoke.waitUntil { notes.query == "#SC读书" && Set(notes.cards.map(\.id)) == [source.id, card.id] }
    guard notes.segment == .cards, notes.query == "#SC读书", Set(notes.cards.map(\.id)) == [source.id, card.id], notes.selectedId == card.id else {
      return fail("点标签没有按它筛选（\(notes.query)，\(notes.cards.map(\.title))，选中 \(String(describing: notes.selectedId))）")
    }
    pass("预览里点 #SC读书：卡片分段按标签筛选（含 #SC读书/认知科学），当前卡片仍选中")

    // 搜索框输入 #标签（可加普通词，AND）
    guard let search = await focusSearch() else { return fail("搜索框拿不到焦点") }
    search.insertText("#scai 标签源", replacementRange: NSRange(location: 0, length: (search.string as NSString).length))
    await Smoke.waitUntil { notes.query == "#scai 标签源" && notes.cards.map(\.id) == [source.id] }
    guard notes.cards.map(\.id) == [source.id] else { return fail("搜索框 #scai 标签源 结果不对：\(notes.cards.map(\.title))") }
    search.insertText("#SCAI", replacementRange: NSRange(location: 0, length: (search.string as NSString).length))
    await Smoke.waitUntil { Set(notes.cards.map(\.id)) == [source.id, card.id] }
    guard Set(notes.cards.map(\.id)) == [source.id, card.id] else { return fail("搜索框 #SCAI 结果不对：\(notes.cards.map(\.title))") }
    await snapshot(app, "tags-search")
    notes.query = ""
    pass("搜索框输入 #标签 按标签筛选（不区分大小写），和普通词一起用取 AND")

    // 导出 Markdown：frontmatter 里有 tags，正文原样
    let out = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["VERSO_SMOKE"] ?? NSTemporaryDirectory() + "smoke-cards.png")
      .replacingOccurrences(of: ".png", with: "-tags.md"))
    try? FileManager.default.removeItem(at: out)
    await app.exportCardMarkdown(card.id, to: out)
    guard let text = try? String(contentsOf: out, encoding: .utf8), text.contains("\ntags: [\"SC读书/认知科学\", \"SCAI\"]\n"),
      text.contains("写下标签 #SC读书/认知科学")
    else { return fail("导出的 Markdown 没有 tags：\((try? String(contentsOf: out, encoding: .utf8)) ?? "（没写出文件）")") }
    pass("导出 Markdown：frontmatter 有 tags: [\"SC读书/认知科学\", \"SCAI\"]，正文里的 #标签 原样")
  }

  /// 把焦点放到中栏搜索框，返回字段编辑器
  private static func focusSearch() async -> NSTextView? {
    func find(_ v: NSView) -> NSTextField? {
      if let f = v as? NSTextField, let p = f.placeholderString, p.hasPrefix("在 "), p.hasSuffix("中搜索") { return f }
      for s in v.subviews { if let hit = find(s) { return hit } }
      return nil
    }
    guard let field = window?.contentView.flatMap(find) else { return nil }
    window?.makeFirstResponder(field)
    await Smoke.waitUntil { (window?.firstResponder as? NSTextView)?.delegate as? NSTextField === field }
    return (window?.firstResponder as? NSTextView).flatMap { ($0.delegate as? NSTextField) === field ? $0 : nil }
  }

  // MARK: - 辅助

  private static var window: NSWindow? { KeyboardShortcuts.shared.mainWindow }

  /// 卡片标题框的占位文字（CardEditorView 的 prompt）
  static let titlePrompt = "不填就取正文第一句"

  /// 当前焦点在卡片标题输入框上时返回它的字段编辑器
  private static func titleEditor(_ app: AppStore) -> NSTextView? {
    guard let fe = window?.firstResponder as? NSTextView, let field = fe.delegate as? NSTextField, field.placeholderString == titlePrompt else {
      return nil
    }
    return fe
  }

  /// 把焦点放到卡片标题框（代替鼠标点它），返回字段编辑器
  private static func focusTitle(_ app: AppStore) async -> NSTextView? {
    guard let field = window?.contentView.flatMap({ findField($0) }) else { return nil }
    window?.makeFirstResponder(field)
    await Smoke.waitUntil { titleEditor(app) != nil }
    return titleEditor(app)
  }

  private static func findField(_ v: NSView) -> NSTextField? {
    if let f = v as? NSTextField, f.placeholderString == titlePrompt { return f }
    for s in v.subviews { if let hit = findField(s) { return hit } }
    return nil
  }

  /// 先走一遍布局和绘制：窗口被别的窗口完全挡住时 AppKit 会跳过绘制，SwiftUI 跟着不建新视图（同坑 30）
  static func bodyEditor(_ app: AppStore) -> CardTextView? {
    window?.contentView?.layoutSubtreeIfNeeded()
    window?.displayIfNeeded()
    return window?.contentView.flatMap { find($0) }
  }

  private static func find(_ v: NSView) -> CardTextView? {
    if let tv = v as? CardTextView, tv.identifier?.rawValue == "verso.cardBody" { return tv }
    for s in v.subviews { if let hit = find(s) { return hit } }
    return nil
  }

  /// 给主窗口发一个按键（走真实的 keyDown → interpretKeyEvents → doCommandBy）
  private static func press(_ code: UInt16, _ chars: String) {
    guard let w = window,
      let e = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
        context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)
    else { return }
    w.sendEvent(e)
  }

  /// 按快捷键：走 NSApp.sendEvent（与真实按键同一条路：本地事件监视器 → 窗口 → 菜单栏）
  private static func menuKey(_ key: String, _ mods: NSEvent.ModifierFlags = [.command]) async -> Bool {
    let codes: [String: UInt16] = ["s": 1, "e": 14, "n": 45]
    guard let w = window, let code = codes[key],
      let e = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
        context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)
    else { return false }
    NSApp.sendEvent(e)
    try? await Task.sleep(for: .milliseconds(50))
    return true
  }

  private static func menuItems(_ key: String, _ mods: NSEvent.ModifierFlags) -> [NSMenuItem] {
    func walk(_ m: NSMenu) -> [NSMenuItem] {
      m.items.flatMap { item in
        (item.keyEquivalent.lowercased() == key && item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == mods ? [item] : [])
          + (item.submenu.map(walk) ?? [])
      }
    }
    return NSApp.mainMenu.map(walk) ?? []
  }

  private static func menuItem(_ key: String, _ mods: NSEvent.ModifierFlags) -> NSMenuItem? { menuItems(key, mods).first }

  private static func waitFor(_ cond: () async -> Bool) async {
    for _ in 0..<30 where !(await cond()) { try? await Task.sleep(for: .milliseconds(100)) }
  }

  private static func snapshot(_ app: AppStore, _ name: String) async {
    guard let out = ProcessInfo.processInfo.environment["VERSO_SMOKE"] else { return }
    try? await Task.sleep(for: .milliseconds(300))
    _ = await Smoke.snapshot(app: app, output: out.replacingOccurrences(of: ".png", with: "-\(name).png"))
  }

  /// 删掉上次（和这次）留下的 SC· 卡片，以及它们下面的摘录、这篇文章上 SC 开头的摘录
  private static func cleanup(_ svc: any NoteService, articleId: Int64) async {
    for c in (try? await svc.cards()) ?? [] where c.title.hasPrefix(prefix) || c.title.hasPrefix(CardTitle.untitled) {
      if let d = try? await svc.card(c.id) { for e in d.excerpts { try? await svc.deleteExcerpt(e.id) } }
      try? await svc.deleteCard(c.id)
    }
    for e in (try? await svc.excerpts(forArticle: articleId)) ?? [] where e.anchor.quoteText.hasPrefix("SC ") { try? await svc.deleteExcerpt(e.id) }
  }

  private static func pass(_ s: String) { Log.info("smoke-cards 通过：\(s)") }

  private static func fail(_ s: String) {
    Log.error("smoke-cards 失败：\(s)")
    exit(1)
  }
}
