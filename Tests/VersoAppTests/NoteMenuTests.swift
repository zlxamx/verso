// N6-03：右键菜单的 store 部分（摘录行 / 卡片行 / 阅读页高亮）：菜单项调用的是顶栏 / 面板按钮的同一套方法。
// 等并发结果用 yield 循环等状态（yieldUntil 在 ThoughtMoveTests.swift），不靠固定睡眠。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct NoteMenuTests {
  private func makeNotes() -> (NotesStore, FakeNoteService) {
    let svc = FakeNoteService()
    let defaults = UserDefaults(suiteName: "verso.tests.\(UUID().uuidString)")!
    return (NotesStore(service: svc, defaults: defaults), svc)
  }

  private let rect = ReaderBridge.Rect(x: 0, y: 0, width: 10, height: 10)

  // MARK: - N6-03 摘录行菜单

  @Test func excerptRowMenuWriteCardSelectsRowThenToolbarTakesRequest() async throws {
    let (store, svc) = makeNotes()
    let a = await svc.seedExcerpt("alpha")
    let b = await svc.seedExcerpt("bravo", note: "b 的想法")
    await store.reload()
    #expect(store.selectedId == b)
    store.requestExcerptToolbar(.linkCard, for: a)
    #expect(store.selectedId == a, "要用顶栏的弹出框：先选中这一条")
    #expect(store.takeExcerptToolbarRequest(for: b) == nil, "别的摘录的顶栏接不到")
    #expect(store.takeExcerptToolbarRequest(for: a) == .linkCard)
    #expect(store.takeExcerptToolbarRequest(for: a) == nil, "接住一次就清掉")
  }

  @Test func excerptRowMenuOtherActionsKeepSelection() async throws {
    let (store, svc) = makeNotes()
    let a = await svc.seedExcerpt("alpha")
    let b = await svc.seedExcerpt("bravo", note: "有想法")
    let c = await svc.seedExcerpt("charlie")
    await store.reload()
    store.select(c)
    // 右键 a「标为已整理」：a 离开待整理，选中的 c 不变
    await store.toggleProcessed(try #require(store.listedExcerpt(a)))
    #expect(store.selectedId == c)
    #expect(!store.excerpts.contains { $0.id == a })
    // 右键 b「删除」：带想法，先确认；选中的 c 不变
    await store.requestDelete(try #require(store.listedExcerpt(b)))
    #expect(store.confirmingDelete == .confirmExcerpt)
    await store.confirmDelete()
    #expect(await svc.excerptsById[b] == nil)
    #expect(store.selectedId == c)
  }

  // MARK: - 确认框「删除」按钮（12-15 用户报：确认后删不掉）

  /// 真实顺序：按钮动作先跑 → 确认框关闭、isPresented 的 setter 调 cancelDelete() → 异步任务才开始。
  /// 原来按钮里写 `Task { await confirmDelete() }`，任务开始时目标已被清空，删除悄悄不做
  @Test func confirmButtonDeletesCardEvenThoughDialogClearsStateFirst() async throws {
    let (store, svc) = makeNotes()
    let a = await svc.seedCard("甲")
    await store.showCard(a)
    let detail = try #require(store.cardDetail)
    store.requestDelete(detail)
    store.confirmDeleteTapped()
    store.cancelDelete()  // 确认框关闭时 binding 的 setter
    await yieldUntil { await svc.cardsById[a] == nil }
    #expect(await svc.cardsById[a] == nil)
  }

  @Test func confirmButtonDeletesExcerptEvenThoughDialogClearsStateFirst() async throws {
    let (store, svc) = makeNotes()
    let b = await svc.seedExcerpt("bravo", note: "有想法")
    await store.reload()
    await store.requestDelete(try #require(store.listedExcerpt(b)))
    #expect(store.confirmingDelete == .confirmExcerpt)
    store.confirmDeleteTapped()
    store.cancelDelete()
    await yieldUntil { await svc.excerptsById[b] == nil }
    #expect(await svc.excerptsById[b] == nil)
  }

  // MARK: - N6-03 卡片行菜单

  @Test func cardRowMenuDeleteConfirmsWithoutChangingSelection() async throws {
    let (store, svc) = makeNotes()
    let a = await svc.seedCard("甲")
    let b = await svc.seedCard("乙")
    let e = await svc.seedExcerpt("原文")
    try await svc.link(excerptId: e, cardId: b)
    await store.showCard(a)
    await store.requestDeleteCard(b)
    #expect(store.confirmingDelete == .confirmCard(title: "乙", excerptCount: 1))
    #expect(store.selectedId == a)
    await store.confirmDelete()
    #expect(await svc.cardsById[b] == nil)
    #expect(store.selectedId == a)
    #expect(await svc.excerptsById[e] != nil, "挂在它下面的摘录保留")
  }

  @Test func cardRowMenuShareReadsThatCardWithoutSelectingIt() async throws {
    let (store, svc) = makeNotes()
    let a = await svc.seedCard("甲", body: "甲的正文")
    let b = await svc.seedCard("乙", body: "乙的正文")
    await store.showCard(a)
    let source = await store.cardShareSource(b)
    #expect(source == .card(title: "乙", body: "乙的正文", excerpts: []))
    #expect(store.selectedId == a)
  }

  @Test func cardRowMenuChainOnlyForChainableCards() async throws {
    let (store, svc) = makeNotes()
    await svc.setCountsLinks(true)
    let a = await svc.seedCard("起点", body: "先读 [[第二张]]")
    _ = await svc.seedCard("第二张", body: "末端")
    let lone = await svc.seedCard("孤立", body: "没有链接")
    await store.showCard(lone)
    await yieldUntil { store.chainableIds == [a] }
    #expect(store.chainableIds == [a], "只链进来、不链出去的卡片不能连读")
    await store.chainFromRow(lone)
    #expect(store.chain == nil && store.selectedId == lone)
    await store.chainFromRow(a)
    #expect(store.selectedId == a, "连读只从选中的卡片出发：先选中")
    #expect(store.chain?.startId == a)
    #expect(store.chain?.sections.count == 2)
  }

  @Test func noLinkCountsSkipReadingAllCards() async throws {
    let (store, svc) = makeNotes()
    let a = await svc.seedCard("甲")
    await store.showCard(a)
    await store.refreshChainableIds()
    #expect(store.chainableIds.isEmpty)
    #expect(!(await svc.calls).contains("allCards"), "「链接 N」都是 0：不读全部卡片")
  }

  // MARK: - N6-03 阅读页高亮右键菜单

  @Test func highlightMenuReceivesExcerptAndRunsActions() async throws {
    let svc = FakeNoteService()
    let plain = await svc.seedExcerpt("纯高亮")
    let noted = await svc.seedExcerpt("带想法", note: "想法")
    let rn = ReaderNotesStore(service: svc)
    var got: [ReaderNotesStore.HighlightMenuRequest] = []
    rn.highlightMenuHook = { got.append($0) }
    rn.highlightContextMenu(plain, at: CGPoint(x: 30, y: 40), rect: rect)
    await yieldUntil { !got.isEmpty }
    let req = try #require(got.first)
    #expect(req.excerpt.id == plain && req.point == CGPoint(x: 30, y: 40))
    #expect(rn.lastHighlightMenu == req)

    await rn.performHighlightMenu(.color(.green), req)
    #expect(await svc.excerptsById[plain]?.color == .green)

    await rn.performHighlightMenu(.writeCard, req)
    await yieldUntil { rn.highlight != nil }
    #expect(rn.highlight?.id == plain && rn.highlightMode == .writeCard)
    rn.closeHighlightPanel()

    await rn.performHighlightMenu(.thought, req)
    await yieldUntil { rn.highlight != nil }
    #expect(rn.highlightMode == .main && rn.wantsNoteFocus)
    rn.closeHighlightPanel()

    // 删除分级：纯高亮直接删；带想法的先确认
    await rn.performHighlightMenu(.delete, req)
    #expect(await svc.excerptsById[plain] == nil)
    #expect(!rn.confirmDelete)
    got = []
    rn.highlightContextMenu(noted, at: .zero, rect: rect)
    await yieldUntil { !got.isEmpty }
    await rn.performHighlightMenu(.delete, try #require(got.first))
    #expect(rn.confirmDelete)
    #expect(await svc.excerptsById[noted] != nil)
    await rn.confirmPendingDelete()
    #expect(await svc.excerptsById[noted] == nil)
  }

  @Test func laterRightClickWins() async throws {
    let svc = FakeNoteService()
    let a = await svc.seedExcerpt("甲")
    let b = await svc.seedExcerpt("乙")
    let rn = ReaderNotesStore(service: svc)
    var got: [Int64] = []
    rn.highlightMenuHook = { got.append($0.excerpt.id) }
    rn.highlightContextMenu(a, at: .zero, rect: rect)
    rn.highlightContextMenu(b, at: .zero, rect: rect)
    await yieldUntil { !got.isEmpty }
    for _ in 0..<50 { await Task.yield() }
    #expect(got == [b])
  }
}
