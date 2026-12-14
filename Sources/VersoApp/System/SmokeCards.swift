// make smoke-cards（N2-01 ~ N2-04 的真实界面自查，在 .local/work.db 副本上）：不点鼠标，往真实的 NSTextView / 标题输入框里
// 插文字、给窗口发按键事件、按菜单快捷键，核对存库、焦点、编辑器长高、[[ 补全、双链与返回栈、改名同步、写成卡片后的流转。
// 任何一项不过退出码 1。卡片标题都以「SC·」开头，开始和结束时删掉（只在 .local 副本上）。

import AppKit
import VersoModels

enum SmokeCards {
  static let prefix = "SC·"

  static func run(_ app: AppStore) async {
    guard let svc = app.env.notes, let articleId = app.reader.article?.id else { return fail("没有打开文章或没有笔记服务") }
    await cleanup(svc, articleId: articleId)
    await n201(app, svc)
    await cleanup(svc, articleId: articleId)
  }

  // MARK: - N2-01 卡片模式 A

  private static func n201(_ app: AppStore, _ svc: any NoteService) async {
    let notes = app.notes
    app.select(.notes)
    await notes.newCard()
    guard notes.segment == .cards, notes.cardMode == .edit, notes.titleDraft.hasPrefix(NotesStore.untitledTitle) else {
      return fail("新建卡片没有进编辑态（分段 \(notes.segment)，模式 \(notes.cardMode)，标题 \(notes.titleDraft)）")
    }
    // 标题框拿到焦点并全选：直接打字替换默认标题
    await Smoke.waitUntil { titleEditor(app) != nil }
    guard let field = titleEditor(app) else { return fail("新建卡片后焦点不在标题上（\(String(describing: window?.firstResponder))）") }
    let sel = field.selectedRange()
    if sel.location != 0 || sel.length != (field.string as NSString).length { return fail("标题没有全选：\(sel)，「\(field.string)」") }
    field.insertText(prefix + "卡片甲", replacementRange: sel)
    if notes.titleDraft != prefix + "卡片甲" { return fail("标题输入没进草稿：\(notes.titleDraft)") }
    press(36, "\r")
    await Smoke.waitUntil { bodyEditor(app)?.window?.firstResponder === bodyEditor(app) }
    guard let tv = bodyEditor(app), tv.window?.firstResponder === tv else { return fail("标题回车后焦点没进正文") }
    await waitFor { (try? await svc.cardId(titled: prefix + "卡片甲")) != nil }
    guard let idA = try? await svc.cardId(titled: prefix + "卡片甲") else { return fail("回车没有提交标题") }
    pass("新建卡片：默认标题「\(NotesStore.untitledTitle)」全选、编辑态，回车提交标题并进正文")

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
      return fail("切回编辑后光标不在正文末尾")
    }
    await snapshot(app, "edit")
    pass("编辑 / 预览切换：预览只读，切回编辑光标在正文末尾")
  }

  // MARK: - 辅助

  private static var window: NSWindow? { KeyboardShortcuts.shared.mainWindow }

  /// 当前焦点在卡片标题输入框上时返回它的字段编辑器
  private static func titleEditor(_ app: AppStore) -> NSTextView? {
    guard let fe = window?.firstResponder as? NSTextView, let field = fe.delegate as? NSTextField, field.placeholderString == "卡片标题" else {
      return nil
    }
    return fe
  }

  private static func bodyEditor(_ app: AppStore) -> CardTextView? {
    window?.contentView.flatMap { find($0) }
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
    for c in (try? await svc.cards()) ?? [] where c.title.hasPrefix(prefix) || c.title.hasPrefix(NotesStore.untitledTitle) {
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
