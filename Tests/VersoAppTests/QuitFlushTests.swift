// N2-01 遗留：卡片正文、笔记页想法框、高亮面板想法框都停顿 500ms 才自动保存，⌘Q 前要把挂起的保存都存掉并等它们写完
// （AppDelegate.applicationShouldTerminate → AppStore.flushBeforeQuit → 这里的两个 flushBeforeQuit）。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct QuitFlushTests {
  private func makeNotes() -> (NotesStore, FakeNoteService) {
    let svc = FakeNoteService()
    let defaults = UserDefaults(suiteName: "verso.tests.\(UUID().uuidString)")!
    return (NotesStore(service: svc, defaults: defaults), svc)
  }

  @Test func pendingCardBodyAndTitleAreSavedBeforeQuit() async throws {
    let (store, svc) = makeNotes()
    let id = await svc.seedCard("卡", body: "旧")
    await store.showCard(id, editing: true)
    store.titleEdited("新标题")
    store.bodyEdited("最后一个字")
    #expect(store.hasPendingSaves, "有挂起的保存：退出要等")
    await store.flushBeforeQuit()
    #expect(!store.hasPendingSaves)
    #expect(await svc.cardsById[id]?.body == "最后一个字", "不等 500ms 的停顿")
    #expect(await svc.cardsById[id]?.title == "新标题", "改了还没提交的标题一起存")
  }

  @Test func pendingExcerptNoteIsSavedBeforeQuit() async throws {
    let (store, svc) = makeNotes()
    let e = await svc.seedExcerpt("原文")
    await store.reload()
    #expect(store.selectedId == e)
    store.noteEdited("刚写的想法")
    await store.flushBeforeQuit()
    #expect(await svc.excerptsById[e]?.note == "刚写的想法")
  }

  @Test func waitsForSavesAlreadyInFlight() async throws {
    let (store, svc) = makeNotes()
    let a = await svc.seedCard("A", body: "a")
    let b = await svc.seedCard("B", body: "b")
    await store.showCard(a, editing: true)
    await svc.setWriteDelay(.milliseconds(200))
    store.bodyEdited("离开 A 前写的")
    // 换卡片：A 的正文由一个不被等待的任务去存（慢写入，还没写完）
    store.select(b)
    try await Task.sleep(for: .milliseconds(20))
    #expect(await svc.cardsById[a]?.body == "a", "还在写")
    await store.flushBeforeQuit()
    #expect(await svc.cardsById[a]?.body == "离开 A 前写的")
  }

  @Test func highlightPanelNoteIsSavedBeforeQuit() async throws {
    let svc = FakeNoteService()
    let e = await svc.seedExcerpt("原文")
    let rn = ReaderNotesStore(service: svc)
    rn.highlightClicked(e, rect: ReaderBridge.Rect(x: 0, y: 0, width: 10, height: 10))
    for _ in 0..<50 where rn.highlight == nil { try await Task.sleep(for: .milliseconds(10)) }
    await svc.setWriteDelay(.milliseconds(100))
    rn.highlightNote = "面板里的想法"
    rn.highlightNoteEdited(rn.highlightNote)
    // 关面板：保存发出去了但不等它（flushSoon）
    rn.closeHighlightPanel()
    #expect(rn.hasPendingSaves)
    await rn.flushBeforeQuit()
    #expect(await svc.excerptsById[e]?.note == "面板里的想法")
  }

  @Test func nothingPendingReturnsImmediately() async {
    let (store, svc) = makeNotes()
    #expect(!store.hasPendingSaves, "没有挂起的保存：直接退出")
    let clock = ContinuousClock()
    let t = await clock.measure { await store.flushBeforeQuit() }
    #expect(t < .milliseconds(100))
    #expect(await svc.calls.isEmpty)
  }
}
