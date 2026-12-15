// make smoke-share（N5-01 / N5-02 的真实界面自查，在 .local/work.db 副本上）：照设计稿建一条摘录、5 张互相链接的卡片（带摘录），
// 从各个入口打开分享面板，按不同组合把图片直接写成 PNG（不弹存储面板），截单张和连读两种面板；
// 核对尺寸（1080 宽、3:4 = 1440 高）、卡片没有摘录色和想法 / 译文开关、连读的「承接自」和节选淡出、
// ⌘C 写进剪贴板（私有剪贴板，不动用户的）、Esc 关闭面板。输出到 VERSO_SMOKE_SHARE 目录。任何一项不过退出码 1。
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
    "最好的输入方式，是准备一次输出。知道要讲给谁听，读的时候就知道该抓什么。写成卡片才发现，[[笔记是思考的工具，不是仓库]]——它逼着你在读的时候就开始回答。",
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
  static let keys = [ShareStore.Key.look, ShareStore.Key.excerptSize, ShareStore.Key.cardSize, ShareStore.Key.chainLook, ShareStore.Key.chainBody]

  static func run(_ app: AppStore, dir: String) async {
    guard let svc = app.env.notes, let articleId = app.reader.article?.id else { return fail("没有打开文章或没有笔记服务") }
    let out = URL(filePath: dir, directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let saved = keys.map { app.share.defaults.object(forKey: $0) }
    defer { for (k, v) in zip(keys, saved) { app.share.defaults.set(v, forKey: k) } }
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
    await notes.setSegment(.inbox)
    await Smoke.waitUntil { notes.excerpts.contains { $0.anchor.quoteText == quotes[0].0 } }
    guard let e = notes.excerpts.first(where: { $0.anchor.quoteText == quotes[0].0 }) else { return fail("待整理里没有那条摘录") }
    notes.select(e.id)
    await Smoke.waitUntil { notes.selectedExcerpt?.id == e.id }
    notes.shareExcerpt(e)
    guard share.source != nil, share.kind == .excerpt, share.looks == [.paper, .night, .tint], share.toggles == [.thought, .translation, .source] else {
      return fail("摘录的分享面板选项不对：\(share.looks) \(share.toggles)")
    }
    share.setSize(.portrait)
    share.setToggle(.translation, false)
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
    share.setToggle(.translation, true)
    if !write(share, out, "excerpt-tint") { return }
    share.setSize(.square)
    guard size(share) == (1080, 1080) else { return fail("方形不是 1080 × 1080：\(size(share))") }
    if !write(share, out, "excerpt-square") { return }
    share.setSize(.portrait)
    guard await escCloses(share) else { return fail("Esc 没有关掉分享面板") }
    pass("摘录：夜色、摘录色（带译文）、方形已导出；Esc 关闭面板")

    // 卡片：从卡片顶栏打开
    await notes.setSegment(.cards)
    await notes.showCard(ids[0])
    await notes.setCardMode(.preview)
    await notes.shareCurrentCard()
    guard share.kind == .card, share.looks == [.paper, .night], share.toggles == [.source] else {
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
    guard let sheet = KeyboardShortcuts.shared.mainWindow?.attachedSheet else { return false }
    sheet.makeKey()
    press(sheet, "c", code: 8, modifiers: .command)
    await Smoke.waitUntil { pb.types?.contains(.png) == true }
    let types = pb.types ?? []
    return types.contains(.png) && types.contains(.tiff) && (pb.data(forType: .png)?.count ?? 0) > 1000
  }

  private static func escCloses(_ share: ShareStore) async -> Bool {
    guard let sheet = KeyboardShortcuts.shared.mainWindow?.attachedSheet else { return false }
    sheet.makeKey()
    press(sheet, "\u{1b}", code: 53, modifiers: [])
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
    return ids
  }

  private static func cleanup(_ svc: any NoteService, articleId: Int64) async {
    let names = Set(titles)
    for c in (try? await svc.cards()) ?? [] where names.contains(c.title) { try? await svc.deleteCard(c.id) }
    let qs = Set(quotes.map(\.0))
    for e in (try? await svc.excerpts(forArticle: articleId)) ?? [] where qs.contains(e.anchor.quoteText) { try? await svc.deleteExcerpt(e.id) }
  }

  private static func pass(_ s: String) { Log.info("smoke-share 通过：\(s)") }

  private static func fail(_ s: String) {
    Log.error("smoke-share 失败：\(s)")
    exit(1)
  }
}
