// make smoke-share（N5-01 / N5-02 的真实界面自查，在 .local/work.db 副本上）：照设计稿建一条摘录、5 张互相链接的卡片（带摘录），
// 从各个入口打开分享面板，按不同组合把图片直接写成 PNG（不弹存储面板），截单张和连读两种面板；
// 核对尺寸（1080 宽、3:4 = 1440 高）、卡片没有摘录色和想法 / 译文开关、连读的「承接自」和节选淡出、
// ⌘C 写进剪贴板（私有剪贴板，不动用户的）、Esc 关闭面板；极端内容（超长摘录 + 想法 + 译文、超长卡片）在竖版、方形下
// 出处和页脚完整留在画布内（N5-fix #1 #2）。输出到 VERSO_SMOKE_SHARE 目录。任何一项不过退出码 1。
// 用到的卡片按标题、摘录按原文认（开始和结束时删掉，只在 .local 副本上）；改过的「上次的样式 / 尺寸」结束时改回去。

import AppKit
import SwiftUI
import VersoModels

enum SmokeShare {
  static let titles = SmokeChain.titles.prefix(5).map { $0 }
  static let bodies = [
    SmokeChain.bodies[0],
    "读懂和记住之间隔着一步：合上原文，用自己的话把它讲一遍。讲不出来的部分，就是还没懂的部分。这和[[主动回忆胜过反复重读]]是一回事的两面。",
    "重读制造熟悉感，回忆才真正加固记忆。合上书，先试着复述一遍，再翻回去对答案。答不上来的那一段，正好告诉你该回去看哪里；而隔一段时间再做一次，效果比当天连做三次更好，见[[间隔重复让记忆变长]]。",
    "快要忘的时候再想起一次，比天天看更有效。`[[代码里的不算]]`",
    "最好的输入方式，是准备一次输出。知道要讲给谁听，读的时候就知道该抓什么。升级为卡片才发现，[[笔记是思考的工具，不是仓库]]——它逼着你在读的时候就开始回答。",
  ]
  /// (原文, 译文, 想法, 挂到第几张卡片)
  static let quotes: [(String, String?, String, Int?)] = [
    (
      "提取比存储更重要：每一次回想，都在加固那条记忆的路径。", "Retrieval matters more than storage: every act of recall strengthens the path.",
      "重读让人觉得熟悉，熟悉不是记住。合上书先讲一遍，讲不出的地方才是该回去看的地方。", nil
    ),
    ("写下来的时候，才发现自己原来没想清楚。", nil, "", 0),
    ("如果你没法用自己的话讲出来，你只是借来了这个想法。", nil, "", 1),
  ]
  /// 极端内容：超长摘录（原文、译文、想法都很长）和超长卡片（挂上这条摘录）
  static let longQuote = String(repeating: "每一次回想都是一次重建：我们并不是把记忆原样取出来，而是按当下的线索把它重新拼起来。", count: 6)
  static let longTranslation = String(
    repeating: "Every act of recall is a reconstruction: we do not take a memory out intact, we rebuild it from the cues at hand. ", count: 6)
  static let longThought = String(repeating: "所以复述不只是检查自己记住没有，它本身就在改写记忆；讲得越多，路径越牢，也越像自己的话。", count: 6)
  static let longCardTitle = "SS·超长卡片：一张写得很长很长、标题也要折好几行才放得下的卡片，用来看分享图装不下时怎么办"
  static let longCardBody = (1...8).map { i in
    "## 第 \(i) 节\n\n" + String(repeating: "读懂和记住之间隔着一步：合上原文，用自己的话把它讲一遍。讲不出来的部分，就是还没懂的部分。", count: 3)
      + "\n\n- 列表第一项 [[主动回忆胜过反复重读]]\n- 列表第二项\n\n> 引用一段话，看看引用块会不会把页脚挤出去。"
  }.joined(separator: "\n\n")

  static let keys = [
    ShareStore.Key.look, ShareStore.Key.excerptSize, ShareStore.Key.excerptLanguage, ShareStore.Key.cardSize, ShareStore.Key.chainLook,
    ShareStore.Key.chainBody,
  ]

  static func run(_ app: AppStore, dir: String) async {
    guard let svc = app.env.notes, let articleId = app.reader.article?.id else { return fail("没有打开文章或没有笔记服务") }
    let out = URL(filePath: dir, directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let saved = keys.map { app.share.defaults.object(forKey: $0) }
    let defaults = app.share.defaults
    // 失败时 fail() 直接 exit(1)，defer 不会执行：还原偏好也交给 fail()
    restoreDefaults = { for (k, v) in zip(keys, saved) { defaults.set(v, forKey: k) } }
    defer {
      restoreDefaults?()
      restoreDefaults = nil
    }
    let pasteboard = NSPasteboard(name: .init("local.verso.smoke.share"))
    app.share.pasteboard = pasteboard
    await cleanup(svc, articleId: articleId)
    guard let ids = await seed(svc, articleId: articleId) else { return fail("造数据失败") }
    let notes = app.notes
    let share = app.share
    // 阅读页高亮面板入口：点已有高亮 → 面板里「分享为图片」（想法取面板里正在写的）
    guard let hx = try? await svc.excerpts(forArticle: articleId).first(where: { $0.anchor.quoteText == quotes[0].0 }) else { return fail("没有摘录") }
    app.readerNotes.highlightClicked(hx.id, rect: .init(x: 40, y: 40, width: 100, height: 20))
    await Smoke.waitUntil { app.readerNotes.highlight?.id == hx.id }
    app.readerNotes.highlightNote = "面板里还没存的想法"
    app.readerNotes.shareHighlight()
    guard case .excerpt(let he, let thought)? = share.source, he.id == hx.id, thought == "面板里还没存的想法", app.readerNotes.highlight == nil else {
      return fail("高亮面板的「分享为图片」不对")
    }
    share.dismiss()
    app.readerNotes.highlightNote = ""
    pass("阅读页高亮面板：收起面板、带上正在写的想法打开分享")

    app.select(.notes)

    // 摘录：从待整理详情顶栏打开
    await notes.setSegment(.excerpts)
    await Smoke.waitUntil { notes.excerpts.contains { $0.anchor.quoteText == quotes[0].0 } }
    guard let e = notes.excerpts.first(where: { $0.anchor.quoteText == quotes[0].0 }) else { return fail("待整理里没有那条摘录") }
    notes.select(e.id)
    await Smoke.waitUntil { notes.selectedExcerpt?.id == e.id }
    notes.shareExcerpt(e)
    guard share.source != nil, share.kind == .excerpt, share.looks == [.paper, .night, .tint], share.toggles == [.thought, .source], share.hasBilingual else {
      return fail("摘录的分享面板选项不对：\(share.looks) \(share.toggles)")
    }
    share.setSize(.portrait)
    share.setLanguage(.original)
    share.setLook(.paper)
    guard size(share) == (1080, 1440) else { return fail("竖版 3:4 不是 1080 × 1440：\(size(share))") }
    if !write(share, out, "excerpt-paper") { return }
    await panelShot(share, out.appending(path: "panel.png"))
    pass("摘录：竖版 1080 × 1440，纸张；单张分享面板已截图")
    guard await copyByKey(share, pasteboard) else { return fail("⌘C 没有把 PNG 和 TIFF 写进剪贴板") }
    pass("⌘C：剪贴板里有 public.png 和 TIFF")
    share.setLook(.night)
    if !write(share, out, "excerpt-night") { return }
    share.setLook(.tint)
    share.setLanguage(.bilingual)
    if !write(share, out, "excerpt-tint") { return }
    share.setSize(.square)
    guard size(share) == (1080, 1080) else { return fail("方形不是 1080 × 1080：\(size(share))") }
    if !write(share, out, "excerpt-square") { return }
    share.setSize(.portrait)
    guard await escCloses(share) else { return fail("Esc 没有关掉分享面板") }
    pass("摘录：夜色、摘录色（带译文）、方形已导出；Esc 关闭面板")

    // 极端内容：超长摘录 + 超长想法 + 对照模式，打开默认切到长图；切回竖版和方形都要把出处和页脚完整留在画布内
    guard let longE = try? await svc.excerpts(forArticle: articleId).first(where: { $0.anchor.quoteText == longQuote }) else {
      return fail("没有超长摘录")
    }
    share.present(.excerpt(longE, thought: longThought))
    share.setLook(.paper)
    share.setLanguage(.bilingual)
    guard share.options.language == .bilingual, share.isOn(.thought) else { return fail("超长摘录的对照 / 想法没打开") }
    for size in [ShareSize.portrait, .square] {
      share.setSize(size)
      if !write(share, out, "overflow-excerpt-\(size.rawValue)") { return }
      guard footerIntact(share.image) else { return fail("超长摘录 \(size.title)：页脚被裁掉或底部留白里有字") }
    }
    share.setSize(.portrait)
    share.setLanguage(.original)
    share.dismiss()
    pass("超长摘录 + 想法 + 译文：竖版、方形的出处和页脚完整")

    // 卡片：从卡片顶栏打开
    await notes.setSegment(.cards)
    await notes.showCard(ids[0])
    await notes.setCardMode(.preview)
    await notes.shareCurrentCard()
    guard share.kind == .card, share.looks == [.paper, .night, .tint], share.toggles == [.source] else {
      return fail("卡片的分享面板选项不对：\(share.looks) \(share.toggles)")
    }
    share.setLook(.paper)
    share.setSize(.long)
    guard let w = share.image?.width, w == 1080 else { return fail("卡片长图宽度不是 1080") }
    if !write(share, out, "card-long") { return }
    share.setLook(.night)
    if !write(share, out, "card-long-night") { return }
    share.setSize(.portrait)
    if !write(share, out, "card-portrait") { return }
    share.setSize(.long)
    share.dismiss()
    pass("卡片：没有摘录色、只有「来源」开关；纸张 / 夜色长图、竖版已导出")

    // 极端内容：超长卡片（长标题、8 节正文、挂着超长摘录）
    guard let longCard = try? await svc.createCard(title: longCardTitle, body: longCardBody, excerptId: longE.id) else { return fail("建超长卡片失败") }
    await notes.showCard(longCard.id)
    await notes.shareCurrentCard()
    guard share.kind == .card, case .card(_, _, let ex)? = share.source, ex.first?.id == longE.id else { return fail("超长卡片的分享面板不对") }
    share.setLook(.paper)
    for size in [ShareSize.portrait, .square] {
      share.setSize(size)
      if !write(share, out, "overflow-card-\(size.rawValue)") { return }
      guard footerIntact(share.image) else { return fail("超长卡片 \(size.title)：页脚被裁掉或底部留白里有字") }
    }
    share.setSize(.long)
    share.dismiss()
    pass("超长卡片（附超长摘录）：竖版、方形的页脚完整")
    await notes.showCard(ids[0])

    // 连读：从连读页顶栏打开
    await notes.openChain()
    guard notes.chain?.sections.count == 5 else { return fail("连读没有展开 5 张：\(notes.chain?.sections.count ?? -1)") }
    notes.shareChain()
    guard share.isChain, share.chainCount == 5, share.looks == [.paper, .night] else { return fail("连读的分享面板不对") }
    share.setLook(.paper)
    share.setChainBody(.brief)
    share.setChainExcerpts(true)
    if case .chain(let cards) = share.source {
      let c = ShareContent.chain(cards, options: share.chainOptions, lines: ShareMeasure.lines)
      let joins = c.tiles.map { $0.join?.label ?? "-" }
      guard joins == ["-", "↓", "↓", "↓", "承接自「\(titles[0])」"] else { return fail("连接处不对：\(joins)") }
      guard c.tiles[2].faded, !c.tiles[3].faded else { return fail("节选淡出不对：\(c.tiles.map(\.faded))") }
      guard c.tiles[0].excerpt != nil, c.tiles[1].excerpt != nil, c.tiles[2].excerpt == nil else { return fail("附上的摘录不对") }
      pass("连读：「承接自」只在第 5 张前，第 3 张节选淡出，第 1、2 张附摘录")
    }
    if !write(share, out, "chain-paper-brief") { return }
    await panelShot(share, out.appending(path: "chain-panel.png"))
    share.setLook(.night)
    share.setChainBody(.full)
    share.setChainExcerpts(false)
    if !write(share, out, "chain-night-full") { return }
    share.dismiss()
    notes.exitChain()
    pass("连读：纸张节选、夜色全文已导出；连读分享面板已截图")

    await cleanup(svc, articleId: articleId)
  }

  /// 固定尺寸的图：最底下 30pt（页脚下方留白 40pt 里）全是底色，没有被裁到边上的字；再往上 35pt 里有页脚「Verso」的笔画
  /// （单元测试也用它核对渲染结果）
  static func footerIntact(_ image: CGImage?) -> Bool {
    guard let cg = image else { return false }
    let w = cg.width
    let h = cg.height
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let drawn = px.withUnsafeMutableBytes { buf -> Bool in
      guard
        let ctx = CGContext(
          data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    guard drawn else { return false }
    // 内存里第 0 行是图片最上面一行
    func differs(_ x: Int, _ y: Int) -> Bool {
      let i = (y * w + x) * 4
      let j = (4 * w + 4) * 4  // 左上角的底色
      return (0..<3).contains { abs(Int(px[i + $0]) - Int(px[j + $0])) > 24 }
    }
    let s = Int(ShareLayout.scale)
    let bottomClear = (h - 30 * s..<h).allSatisfy { y in (0..<w).allSatisfy { !differs($0, y) } }
    let footerInk = (h - 75 * s..<h - 40 * s).contains { y in (0..<w).contains { differs($0, y) } }
    if !bottomClear || !footerInk { Log.error("smoke-share 页脚检查：底部留白干净=\(bottomClear) 页脚有字=\(footerInk)") }
    return bottomClear && footerInk
  }

  private static func size(_ share: ShareStore) -> (Int, Int) {
    (share.image?.width ?? 0, share.image?.height ?? 0)
  }

  private static func write(_ share: ShareStore, _ dir: URL, _ name: String) -> Bool {
    let url = dir.appending(path: "\(name).png")
    do {
      try share.write(to: url)
      Log.info("smoke-share 导出：\(url.lastPathComponent)（\(size(share).0) × \(size(share).1)）")
      return true
    } catch {
      fail("写 \(name).png 失败：\(error)")
      return false
    }
  }

  /// 分享面板（主窗口上的 sheet）：先走几遍布局和绘制（窗口被挡住时 SwiftUI 不建新视图），再画到 PNG
  private static func panelShot(_ share: ShareStore, _ url: URL) async {
    await Smoke.waitUntil { KeyboardShortcuts.shared.mainWindow?.attachedSheet != nil }
    guard let sheet = KeyboardShortcuts.shared.mainWindow?.attachedSheet, let content = sheet.contentView else { return fail("分享面板没有出现") }
    for _ in 0..<4 {
      content.layoutSubtreeIfNeeded()
      sheet.displayIfNeeded()
      try? await Task.sleep(for: .milliseconds(200))
    }
    guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return fail("截不了分享面板") }
    content.cacheDisplay(in: content.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: url)
    Log.info("smoke-share 面板截图：\(url.lastPathComponent)（\(Int(content.bounds.width)) × \(Int(content.bounds.height))）")
  }

  /// 在分享面板上按 ⌘C
  private static func copyByKey(_ share: ShareStore, _ pb: NSPasteboard) async -> Bool {
    pb.clearContents()
    if NSApp.isActive, let sheet = KeyboardShortcuts.shared.mainWindow?.attachedSheet {
      sheet.makeKey()
      press(sheet, "c", code: 8, modifiers: .command)
    } else {
      // 应用不在前台（后台跑 smoke、用户在用别的程序）时合成的 ⌘C 送不到面板的按钮快捷键；
      // 不抢前台焦点，直接调拷贝动作，照样检查剪贴板内容
      Log.info("smoke-share：应用不在前台，⌘C 按键这步改为直接调用拷贝", "notes")
      share.copy()
    }
    await Smoke.waitUntil { pb.types?.contains(.png) == true }
    let types = pb.types ?? []
    return types.contains(.png) && types.contains(.tiff) && (pb.data(forType: .png)?.count ?? 0) > 1000
  }

  private static func escCloses(_ share: ShareStore) async -> Bool {
    if NSApp.isActive, let sheet = KeyboardShortcuts.shared.mainWindow?.attachedSheet {
      sheet.makeKey()
      press(sheet, "\u{1b}", code: 53, modifiers: [])
    } else {
      Log.info("smoke-share：应用不在前台，Esc 按键这步改为直接关闭", "notes")
      share.dismiss()
    }
    await Smoke.waitUntil { share.source == nil }
    return share.source == nil
  }

  private static func press(_ window: NSWindow, _ chars: String, code: UInt16, modifiers: NSEvent.ModifierFlags) {
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      guard
        let e = NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)
      else { continue }
      NSApp.sendEvent(e)
    }
  }

  private static func seed(_ svc: any NoteService, articleId: Int64) async -> [Int64]? {
    var ids: [Int64] = []
    for (t, b) in zip(titles, bodies) {
      guard let card = try? await svc.createCard(title: t, body: b, excerptId: nil) else { return nil }
      ids.append(card.id)
    }
    for (id, (t, b)) in zip(ids, zip(titles, bodies)) { _ = try? await svc.saveCard(id, title: t, body: b) }
    for (q, tr, note, card) in quotes {
      let input = NewExcerpt(articleId: articleId, anchor: ExcerptAnchor(quoteText: q), quoteTranslated: tr, note: note, color: .yellow)
      guard let e = try? await svc.createExcerpt(input) else { return nil }
      if let card { try? await svc.link(excerptId: e.id, cardId: ids[card]) }
    }
    let long = NewExcerpt(articleId: articleId, anchor: ExcerptAnchor(quoteText: longQuote), quoteTranslated: longTranslation, note: longThought, color: .yellow)
    guard (try? await svc.createExcerpt(long)) != nil else { return nil }
    return ids
  }

  private static func cleanup(_ svc: any NoteService, articleId: Int64) async {
    let names = Set(titles + [longCardTitle])
    for c in (try? await svc.cards()) ?? [] where names.contains(c.title) { try? await svc.deleteCard(c.id) }
    let qs = Set(quotes.map(\.0) + [longQuote])
    for e in (try? await svc.excerpts(forArticle: articleId)) ?? [] where qs.contains(e.anchor.quoteText) { try? await svc.deleteExcerpt(e.id) }
  }

  private static func pass(_ s: String) { Log.info("smoke-share 通过：\(s)") }

  /// 改回「上次的样式 / 尺寸」偏好（run 开始时记下）
  private static var restoreDefaults: (() -> Void)?

  private static func fail(_ s: String) {
    Log.error("smoke-share 失败：\(s)")
    restoreDefaults?()
    exit(1)
  }
}
