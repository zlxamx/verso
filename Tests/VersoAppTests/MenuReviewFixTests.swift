// N6-02 / N6-03 Gemini 审查修复（.local/gemini/N6b-review.md）：异步任务回来时，状态可能已经被别处换掉。
// 等并发结果用 yield 循环等状态（yieldUntil 在 ThoughtMoveTests.swift），不靠固定睡眠。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct MenuReviewFixTests {
  private func makeNotes() -> (NotesStore, FakeNoteService) {
    let svc = FakeNoteService()
    let defaults = UserDefaults(suiteName: "verso.tests.\(UUID().uuidString)")!
    return (NotesStore(service: svc, defaults: defaults), svc)
  }

  private let rect = ReaderBridge.Rect(x: 0, y: 0, width: 10, height: 10)

  /// #6：右键卡片「删除…」，读卡片期间换到了摘录分段：回来后不在摘录分段弹删卡片的确认框
  @Test func cardRowDeleteIgnoredAfterLeavingCards() async throws {
    let (store, svc) = makeNotes()
    let a = await svc.seedCard("甲")
    await store.showCard(a)
    await svc.holdCardReads()
    let req = Task { await store.requestDeleteCard(a) }
    await yieldUntil { await svc.heldCardReadCount == 1 }
    await store.setSegment(.excerpts)
    await svc.releaseCardReads()
    await req.value
    #expect(store.confirmingDelete == nil, "换了分段：不弹")
    #expect(await svc.cardsById[a] != nil)
  }

  /// #6：先点 A 的「删除…」、再点 B 的，A 的读取晚回来：确认框是 B 的
  @Test func laterCardRowDeleteWins() async throws {
    let (store, svc) = makeNotes()
    let a = await svc.seedCard("甲")
    let b = await svc.seedCard("乙")
    await store.showCard(a)
    await svc.holdCardReads()
    let first = Task { await store.requestDeleteCard(a) }
    await yieldUntil { await svc.heldCardReadCount == 1 }
    let second = Task { await store.requestDeleteCard(b) }
    await yieldUntil { await svc.heldCardReadCount == 2 }
    // B 的读取先回来（等它弹出确认框），A 的再回来
    await svc.releaseLatestCardRead()
    await second.value
    #expect(store.confirmingDelete == .confirmCard(title: "乙", excerptCount: 0))
    await svc.releaseCardReads()
    await first.value
    #expect(store.confirmingDelete == .confirmCard(title: "乙", excerptCount: 0))
    await store.confirmDelete()
    #expect(await svc.cardsById[b] == nil)
    #expect(await svc.cardsById[a] != nil, "没有删到先点的 A")
  }
}
