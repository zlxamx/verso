// N6-02：写成卡片 = 搬家，不复制（设计方案 §4.11）。正文框预填摘录的想法，建好卡片后摘录上的想法清空、挂到新卡片下、标为已整理；
// 想法草稿的防抖保存（排队中的、正在写的）都不能在清空之后把旧内容写回去。等并发结果一律用 yield 循环等状态，不靠固定睡眠。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

/// 让出执行权直到条件成立（最多 2000 次）
@MainActor
func yieldUntil(_ cond: () async -> Bool) async {
  for _ in 0..<2000 {
    if await cond() { return }
    await Task.yield()
  }
}

@MainActor
struct ThoughtMoveTests {
  private func makeNotes() -> (NotesStore, FakeNoteService) {
    let svc = FakeNoteService()
    let defaults = UserDefaults(suiteName: "verso.tests.\(UUID().uuidString)")!
    return (NotesStore(service: svc, defaults: defaults), svc)
  }

  private let rect = ReaderBridge.Rect(x: 0, y: 0, width: 10, height: 10)

  /// 「写成卡片」之后，calls 里不能再出现改摘录的写入（旧想法写回去）
  private func noWritesAfterMove(_ svc: FakeNoteService) async -> Bool {
    let calls = await svc.calls
    guard let i = calls.lastIndex(of: "writeCard(fromExcerpt:)") else { return false }
    return !calls[(i + 1)...].contains("updateExcerpt")
  }

  // MARK: - 笔记页待整理顶栏

  @Test func writeCardMovesThoughtIntoCardAndClearsExcerpt() async throws {
    let (store, svc) = makeNotes()
    let e = await svc.seedExcerpt("原文", note: "旧想法")
    await store.reload()
    #expect(store.selectedId == e)
    // 停顿 500ms 的自动保存还在排队
    store.noteEdited("刚改的想法")
    #expect(store.noteSaver.hasPending)
    let x = try #require(store.selectedExcerpt)
    let body = NotesStore.cardBodySeed(store.thought(of: x))
    #expect(body == "刚改的想法", "正文框预填还没存的草稿")
    try await store.writeCard(from: x, title: "", body: body)

    let moved = try #require(await svc.excerptsById[e])
    #expect(moved.note == "", "想法搬进了卡片，摘录上清空")
    #expect(moved.status == .archived)
    let card = try #require(await svc.cardsById.values.first)
    #expect(card.body == "刚改的想法")
    #expect(store.cardDetail?.excerpts.map(\.id) == [e], "摘录挂到新卡片下")
    #expect(store.noteDraft == "", "想法草稿跟着清空")
    #expect(!store.noteSaver.isBusy, "排队的保存已经存掉，没有再排")
    #expect(await noWritesAfterMove(svc))
    // 回到摘录分段选中它：想法框是空的
    await store.setSegment(.excerpts)
    store.select(e)
    #expect(store.noteDraft == "")
    #expect(store.excerptRows.first { $0.id == e }?.note == "")
  }

  @Test func saveAlreadyWritingFinishesBeforeTheMove() async throws {
    let (store, svc) = makeNotes()
    let e = await svc.seedExcerpt("原文", note: "")
    await store.reload()
    await svc.setWriteDelay(.milliseconds(80))
    store.noteEdited("慢慢存的想法")
    // 保存已经发出去、还没写完（不等它）
    store.noteSaver.flushSoon()
    await yieldUntil { store.noteSaver.isRunning }
    #expect(store.noteSaver.isRunning)
    let x = try #require(store.selectedExcerpt)
    try await store.writeCard(from: x, title: "慢", body: "慢慢存的想法")
    // 等那次慢的保存真的写完（settle 等正在执行的），再看库里
    await store.noteSaver.settle()
    #expect(await svc.excerptsById[e]?.note == "", "那次慢的保存先写完，再清空；不会在清空之后写回去")
    #expect(await noWritesAfterMove(svc))
  }

  @Test func writeCardWithEmptyThought() async throws {
    let (store, svc) = makeNotes()
    let e = await svc.seedExcerpt("原文")
    await store.reload()
    try await store.writeCard(from: try #require(store.selectedExcerpt), title: "没有想法", body: "")
    #expect(await svc.excerptsById[e]?.note == "")
    #expect(await svc.excerptsById[e]?.status == .archived)
    #expect(store.cardDetail?.card.title == "没有想法")
  }

  @Test func failedWriteKeepsThought() async throws {
    let (store, svc) = makeNotes()
    _ = await svc.seedCard("已有")
    let e = await svc.seedExcerpt("原文", note: "")
    await store.reload()
    store.select(e)
    store.noteEdited("留着的想法")
    let x = try #require(store.selectedExcerpt)
    await #expect(throws: VersoError.self) { try await store.writeCard(from: x, title: "已有", body: "留着的想法") }
    #expect(await svc.excerptsById[e]?.note == "留着的想法", "撞名没建成：想法已经存好，不丢")
    #expect(store.noteDraft == "留着的想法")
  }

  // MARK: - 阅读页高亮面板

  @Test func highlightPanelWriteCardMovesThought() async throws {
    let svc = FakeNoteService()
    let e = await svc.seedExcerpt("原文", note: "面板里的想法")
    let rn = ReaderNotesStore(service: svc)
    rn.highlightClicked(e, rect: rect)
    await yieldUntil { rn.highlight != nil }
    rn.highlightNote = "面板里改过的想法"
    rn.highlightNoteEdited(rn.highlightNote)
    #expect(rn.noteSaver.hasPending)
    rn.highlightModeChange(.writeCard)
    #expect(rn.highlightCardBody == "面板里改过的想法")
    try await rn.writeCardFromHighlight(title: "", body: rn.highlightCardBody)
    #expect(await svc.excerptsById[e]?.note == "")
    #expect(await svc.cardsById.values.map(\.body) == ["面板里改过的想法"])
    #expect(rn.highlight == nil && rn.highlightNote == "")
    #expect(!rn.noteSaver.isBusy)
    #expect(await noWritesAfterMove(svc))
    // 再点开这条高亮：想法框是空的
    rn.highlightClicked(e, rect: rect)
    await yieldUntil { rn.highlight != nil }
    #expect(rn.highlightNote == "")
  }

  @Test func thoughtMovedClearsOpenPanelAndDrawer() async throws {
    let svc = FakeNoteService()
    let e = await svc.seedExcerpt("原文", note: "想法")
    let rn = ReaderNotesStore(service: svc)
    rn.highlightClicked(e, rect: rect)
    await yieldUntil { rn.highlight != nil }
    rn.highlightNoteEdited("还在排队")
    rn.thoughtMoved(e)
    #expect(rn.highlightNote == "" && rn.highlight?.note == "")
    #expect(!rn.noteSaver.hasPending, "排队的保存作废")
    rn.thoughtMoved(e + 100)
    #expect(rn.highlight?.id == e, "别的摘录不受影响")
  }
}
