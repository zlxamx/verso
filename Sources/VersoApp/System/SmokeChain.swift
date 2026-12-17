// make smoke-chain（N4-01 / N4-02 的真实界面自查，在 .local/work.db 副本上）：照改版稿建 5 张互相链接的卡片和几条摘录，
// 截卡片阅读（预览 / 编辑）、连读、待整理三种状态，再切到深色各截一张；核对提示条的张数和路线、连读的顺序和经由、
// 继续展开、连读里点双链回到普通页面并进返回栈。截图 build/smoke-chain-*.png。任何一项不过退出码 1。
// 用到的卡片按标题、摘录按原文认（开始和结束时删掉，只在 .local 副本上）。

import AppKit
import SwiftUI
import VersoModels

enum SmokeChain {
  static let titles = [
    "笔记是思考的工具，不是仓库", "用自己的话复述，才算真的懂", "主动回忆胜过反复重读", "间隔重复让记忆变长", "输出倒逼输入", "连读长链起点",
  ]
  static let longTitles = (1...14).map { "连读长链 \($0)" }
  static let bodies = [
    "存下来的不会自己变成理解。每张卡片都该是一次回答，而不是一次收藏。\n\n回答的方式只有一种：[[用自己的话复述，才算真的懂]]。复述又离不开回忆，见 [[主动回忆胜过反复重读]]；而让人愿意复述的动力，常常来自 [[输出倒逼输入]]。",
    "读懂和记住之间隔着一步：合上原文，用自己的话把它讲一遍。讲不出来的部分，就是还没懂的部分。\n\n这和 [[主动回忆胜过反复重读]] 是一回事的两面：复述本身就是一次回忆。",
    "重读制造熟悉感，回忆才真正加固记忆。合上书，先试着复述一遍，再翻回去对答案。隔多久再回忆一次，见 [[间隔重复让记忆变长]]。",
    "快要忘的时候再想起一次，比天天看更有效。卡片不是仓库，是复习的入口：[[笔记是思考的工具，不是仓库]]。",
    "最好的输入方式，是准备一次输出。知道要讲给谁听，读的时候就知道该抓什么。升级为卡片才发现，[[笔记是思考的工具，不是仓库]]。",
    longTitles.map { "[[\($0)]]" }.joined(separator: " "),
  ]
  static let quotes: [(String, String?, String)] = [
    ("Writing is not the output of thinking; it is the thinking.", "写下来的时候，才发现自己原来没想清楚。", ""),
    ("If you can’t explain it in your own words, you have only borrowed the idea.", "如果你没法用自己的话讲出来，你只是借来了这个想法。", ""),
    ("Retrieval practice beats rereading.", nil, ""),
    ("Explaining is a test you can give yourself.", nil, ""),
    ("Most people don’t run out of ideas; they run out of places to put them.", "大多数人不缺想法，缺的是放想法的地方。", "借来的想法会被「还回去」——只有自己写下的那句才留得住。"),
  ]

  static func run(_ app: AppStore) async {
    guard let svc = app.env.notes, let articleId = app.reader.article?.id else { return fail("没有打开文章或没有笔记服务") }
    await cleanup(svc, articleId: articleId)
    guard let ids = await seed(svc, articleId: articleId) else { return fail("造数据失败") }
    let notes = app.notes
    app.select(.notes)

    // 卡片阅读：提示条
    await notes.showCard(ids[0])
    await notes.setCardMode(.preview)
    await Smoke.waitUntil { notes.chainPreview?.cardId == ids[0] }
    guard let p = notes.chainPreview, p.total == 5, p.names == ["用自己的话复述", "主动回忆胜过反复…", "间隔重复让记忆变…"], p.route.hasSuffix(" …") else {
      return fail("提示条不对：\(String(describing: notes.chainPreview))")
    }
    pass("提示条：从这里出发能连读 \(p.total) 张卡片 · \(p.route)")
    await snapshot(app, "card")
    await notes.setCardMode(.edit)
    await snapshot(app, "card-edit")
    // 编辑器按自己的宽度折行（SwiftUI 拿别的宽度试探着量过以后，容器宽度要放回来），高度刚好装下正文
    guard let tv = SmokeCards.bodyEditor(app), let box = tv.textContainer?.containerSize, abs(box.width - tv.frame.width) < 1,
      abs(tv.frame.height - tv.height(forWidth: tv.frame.width)) < 2
    else {
      return fail("编辑器折行宽度和框不一致（\(String(describing: SmokeCards.bodyEditor(app)?.frame))，容器 \(String(describing: SmokeCards.bodyEditor(app)?.textContainer?.containerSize))）")
    }
    pass("编辑态：正文按 \(Int(tv.frame.width))pt 折行，与预览同宽同字体")
    if let problem = await checkTitleHeight(notes) { return fail(problem) }
    await notes.setCardMode(.preview)

    // 连读：深度优先、经由、序号
    await notes.openChain()
    guard let c = notes.chain else { return fail("没有打开连读") }
    let order = c.sections.map(\.id)
    guard order == [ids[0], ids[1], ids[2], ids[3], ids[4]], c.sections.map(\.depth) == [0, 1, 2, 3, 1],
      c.sections.map(\.viaTitle) == [nil, titles[0], titles[2 - 1], titles[2], titles[0]]
    else { return fail("连读顺序不对：\(c.sections.map { ($0.title, $0.depth, $0.viaTitle ?? "-") })") }
    guard c.sections[1].firstExcerpt != nil, c.sections[1].moreExcerpts == 2 else { return fail("第 2 张的摘录不对") }
    pass("连读：5 张按 [[链接]] 顺序深度优先，经由正确，第 2 张显示第一条摘录 + 另有 2 条")
    await snapshot(app, "chain")
    // 正文的滚动区铺满路线右边（只留右侧 48pt 边距）：空白处也能滚，滚动条在最右边
    if let cv = KeyboardShortcuts.shared.mainWindow?.contentView {
      func scrolls(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrolls) }
      let right = scrolls(cv).map { $0.convert($0.bounds, to: nil).maxX }.max() ?? 0
      guard right >= cv.bounds.width - 48 - 1 else { return fail("连读正文的滚动区没有铺满（右边到 \(right)，窗口宽 \(cv.bounds.width)）") }
      pass("连读：正文滚动区铺到窗口右侧 48pt 处")
    }

    // 连读里点双链：退出连读，普通页面打开那张卡片，起点进返回栈
    _ = notes.openChainLink(CardLinkSyntax.url(.card(ids[2])))
    await Smoke.waitUntil { notes.selectedId == ids[2] && notes.cardDetail?.id == ids[2] }
    guard notes.chain == nil, notes.selectedId == ids[2], notes.backStack == [ids[0]] else {
      return fail("连读里点双链没有回到普通页面（\(String(describing: notes.selectedId))，返回栈 \(notes.backStack)）")
    }
    pass("连读里点双链：退出连读、打开那张卡片、起点进返回栈")

    // 上限与继续展开：起点链到 14 张 → 先 12 张、还有 3 张，继续展开后全部
    await notes.showCard(ids[5])
    await notes.openChain()
    guard notes.chain?.sections.count == 12, notes.chain?.hidden == 3 else { return fail("长链第一批不对：\(notes.chain?.sections.count ?? -1) / \(notes.chain?.hidden ?? -1)") }
    await notes.continueChain()
    guard notes.chain?.sections.count == 15, notes.chain?.hidden == 0, notes.chain?.sections.last?.index == 15 else {
      return fail("继续展开不对：\(notes.chain?.sections.count ?? -1)")
    }
    pass("长链：先展开 12 张、末尾「还有 3 张没展开」，继续展开后 15 张")
    notes.exitChain()

    // 待整理
    await notes.setSegment(.excerpts)
    guard let inbox = notes.excerpts.first(where: { $0.anchor.quoteText == quotes[4].0 }) else { return fail("待整理里没有那条摘录") }
    notes.select(inbox.id)
    await Smoke.waitUntil { notes.selectedExcerpt?.id == inbox.id }
    await snapshot(app, "inbox")
    pass("待整理：选中带译文和想法的摘录")
    if let problem = await checkNoteEditor(notes) { return fail(problem) }

    // 深色
    NSApp.appearance = NSAppearance(named: .darkAqua)
    try? await Task.sleep(for: .milliseconds(300))
    await snapshot(app, "inbox-dark")
    await notes.showCard(ids[0])
    await notes.setCardMode(.preview)
    await Smoke.waitUntil { notes.chainPreview?.cardId == ids[0] }
    await snapshot(app, "card-dark")
    await notes.openChain()
    await snapshot(app, "chain-dark")
    notes.exitChain()
    NSApp.appearance = nil
    pass("深色：待整理、卡片、连读各截一张")
    await cleanup(svc, articleId: articleId)
  }

  /// 编辑态标题框和预览的标题一样高：短标题一行，长标题折成同样的行数（不提交，量完改回原标题）。
  /// 输入框不认 lineSpacing，多出的每一行比预览矮一份行距（32pt 标题约 2pt），允许这点差
  private static func checkTitleHeight(_ notes: NotesStore) async -> String? {
    let original = notes.titleDraft
    defer { notes.titleEdited(original) }
    for title in [original, String(repeating: "长标题在编辑态也要折行", count: 4)] {
      notes.titleEdited(title)
      await settle()
      guard let field = titleField() else { return "找不到标题输入框" }
      let preview = NSHostingView(
        rootView: Text(title).font(NoteType.serif(NoteType.titleSize, .semibold))
          .lineSpacing(NoteType.lineSpacing(NoteType.titleSize, 1.3, .semibold)).fixedSize(horizontal: false, vertical: true)
          .frame(width: NoteType.columnWidth, alignment: .leading))
      let want = preview.fittingSize.height
      let line = NoteType.naturalLineHeight(NoteType.titleSize, .semibold)
      let slack = 1 + NoteType.lineSpacing(NoteType.titleSize, 1.3, .semibold) * max(0, (want / line).rounded(.down) - 1)
      Log.info("smoke-chain 标题框高 \(field.frame.height)，预览 \(want)（框宽 \(field.frame.width)）")
      guard abs(field.frame.height - want) <= slack else { return "编辑态标题框高 \(field.frame.height)，预览标题高 \(want)：切换会跳" }
    }
    pass("编辑态标题：短标题、折成多行的长标题都和预览一样高")
    return nil
  }

  private static func titleField() -> NSTextField? {
    func find(_ v: NSView) -> NSTextField? {
      if let f = v as? NSTextField, f.placeholderString == SmokeCards.titlePrompt { return f }
      for s in v.subviews { if let hit = find(s) { return hit } }
      return nil
    }
    return KeyboardShortcuts.shared.mainWindow?.contentView.flatMap(find)
  }

  /// 「我的想法」：多行时输入框跟着长高（外层只有一个滚动），输入法组字时占位文字不和拼音叠在一起
  private static func checkNoteEditor(_ notes: NotesStore) async -> String? {
    guard let tv = noteEditor() else { return "找不到「我的想法」输入框" }
    let before = tv.frame.height
    tv.window?.makeFirstResponder(tv)
    tv.selectAll(nil)
    tv.insertText((1...8).map { "第 \($0) 行想法，写得长一点看看会不会跟着长高。" }.joined(separator: "\n"), replacementRange: tv.selectedRange())
    await Smoke.waitUntil { notes.noteDraft.hasPrefix("第 1 行") }
    await settle()
    guard let tv = noteEditor(), let lm = tv.layoutManager, let tc = tv.textContainer else { return "输入后找不到「我的想法」输入框" }
    lm.ensureLayout(for: tc)
    let used = lm.usedRect(for: tc).height
    let box = tv.frame.height
    Log.info("smoke-chain 我的想法：输入前框高 \(before)，8 行后框高 \(box)，文字高 \(used)")
    guard box + 2 >= used, box > before + 50 else { return "「我的想法」没有跟着内容长高（框 \(box)，文字 \(used)，输入前 \(before)）" }
    pass("我的想法：8 行时输入框长到 \(Int(box))pt，装得下文字（\(Int(used))pt）")

    // 清空后用输入法组字：拼音还没上屏时占位文字要隐藏
    tv.selectAll(nil)
    tv.delete(nil)
    await Smoke.waitUntil { notes.noteDraft.isEmpty }
    tv.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    await settle()
    let placeholder = notes.showsNotePlaceholder
    Log.info("smoke-chain 我的想法组字中：草稿「\(notes.noteDraft)」，显示占位 \(placeholder)")
    tv.unmarkText()
    tv.selectAll(nil)
    tv.delete(nil)
    guard !placeholder else { return "「我的想法」组字时占位文字没有隐藏" }
    pass("我的想法：输入法组字时占位文字隐藏")
    return nil
  }

  private static func settle() async {
    let w = KeyboardShortcuts.shared.mainWindow
    for _ in 0..<3 {
      w?.contentView?.layoutSubtreeIfNeeded()
      w?.displayIfNeeded()
      try? await Task.sleep(for: .milliseconds(150))
    }
  }

  /// 待整理详情里「我的想法」的编辑器
  private static func noteEditor() -> NSTextView? {
    func find(_ v: NSView) -> NSTextView? {
      if let tv = v as? CardTextView, tv.identifier?.rawValue == "verso.excerptNote" { return tv }
      for s in v.subviews { if let hit = find(s) { return hit } }
      return nil
    }
    return KeyboardShortcuts.shared.mainWindow?.contentView.flatMap(find)
  }

  /// 5 张互相链接的卡片 + 长链 + 摘录（第 1 张 1 条、第 2 张 3 条、待整理 1 条带译文和想法）
  private static func seed(_ svc: any NoteService, articleId: Int64) async -> [Int64]? {
    for t in longTitles { guard (try? await svc.createCard(title: t, body: "长链里的一张。", excerptId: nil)) != nil else { return nil } }
    var ids: [Int64] = []
    for (t, b) in zip(titles, bodies) {
      guard let card = try? await svc.createCard(title: t, body: b, excerptId: nil) else { return nil }
      ids.append(card.id)
    }
    // 正文里的 [[ ]] 指向后建的卡片：建完再存一遍，出链才全
    for (id, (t, b)) in zip(ids, zip(titles, bodies)) { _ = try? await svc.saveCard(id, title: t, body: b) }
    var excerpts: [Int64] = []
    for (q, zh, note) in quotes {
      let input = NewExcerpt(articleId: articleId, anchor: ExcerptAnchor(quoteText: q), quoteTranslated: zh, note: note, color: q.hasPrefix("Most") ? .blue : .yellow)
      guard let e = try? await svc.createExcerpt(input) else { return nil }
      excerpts.append(e.id)
    }
    for (e, card) in [(excerpts[0], ids[0]), (excerpts[1], ids[1]), (excerpts[2], ids[1]), (excerpts[3], ids[1])] {
      try? await svc.link(excerptId: e, cardId: card)
    }
    return ids
  }

  private static func cleanup(_ svc: any NoteService, articleId: Int64) async {
    let names = Set(titles + longTitles)
    for c in (try? await svc.cards()) ?? [] where names.contains(c.title) { try? await svc.deleteCard(c.id) }
    let qs = Set(quotes.map(\.0))
    for e in (try? await svc.excerpts(forArticle: articleId)) ?? [] where qs.contains(e.anchor.quoteText) { try? await svc.deleteExcerpt(e.id) }
  }

  /// 先走一遍布局和绘制（窗口被挡住时 SwiftUI 不建新视图，见 PROGRESS「坑」），再截图
  private static func snapshot(_ app: AppStore, _ name: String) async {
    guard let out = ProcessInfo.processInfo.environment["VERSO_SMOKE"] else { return }
    let w = KeyboardShortcuts.shared.mainWindow
    for _ in 0..<3 {
      w?.contentView?.layoutSubtreeIfNeeded()
      w?.displayIfNeeded()
      try? await Task.sleep(for: .milliseconds(200))
    }
    _ = await Smoke.snapshot(app: app, output: out.replacingOccurrences(of: ".png", with: "-\(name).png"))
  }

  private static func pass(_ s: String) { Log.info("smoke-chain 通过：\(s)") }

  private static func fail(_ s: String) {
    Log.error("smoke-chain 失败：\(s)")
    exit(1)
  }
}
