// N7-03：升级为卡片不弹输入框，直接建卡片进卡片编辑页（2026-12-17 方案 A）。
// 可撤销（卡片删掉、想法回到摘录、回到摘录分段）；什么都没写就离开自动撤掉；顶栏「← 回到摘录」选回那一条。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct UpgradeToCardTests {
  private func makeNotes() async -> (NotesStore, FakeNoteService) {
    let svc = FakeNoteService()
    let defaults = UserDefaults(suiteName: "verso.tests.\(UUID().uuidString)")!
    let store = NotesStore(service: svc, defaults: defaults)
    return (store, svc)
  }

  @Test func upgradeOpensCardEditorWithThoughtAsBody() async throws {
    let (store, svc) = await makeNotes()
    let e = await svc.seedExcerpt("原文", note: "我的想法")
    await store.reload()
    await store.upgradeToCard(try #require(store.listedExcerpt(e)))
    let o = try #require(store.upgradeOrigin)
    #expect(o.excerptId == e && o.thought == "我的想法")
    #expect(store.segment == .cards && store.selectedId == o.cardId && store.cardMode == .edit)
    #expect(store.bodyDraft == "我的想法")
    #expect(await svc.cardsById[o.cardId]?.title == "我的想法", "标题不填，取正文第一句")
    #expect(await svc.excerptsById[e]?.note == "", "想法搬进卡片")
    #expect(store.pendingUndo?.message == NotesStore.upgradedText)
  }

  @Test func undoDeletesCardRestoresThoughtAndReturnsToExcerpt() async throws {
    let (store, svc) = await makeNotes()
    let e = await svc.seedExcerpt("原文", note: "我的想法")
    await store.reload()
    await store.upgradeToCard(try #require(store.listedExcerpt(e)))
    let cardId = try #require(store.upgradeOrigin?.cardId)
    store.bodyEdited("我的想法，又写了几句")
    await store.undo()
    #expect(await svc.cardsById[cardId] == nil)
    #expect(await svc.excerptsById[e]?.note == "我的想法")
    #expect(await svc.excerptsById[e]?.status == .inbox)
    #expect(store.segment == .excerpts && store.selectedId == e)
    #expect(store.upgradeOrigin == nil && store.editingCardId == nil)
    try await Task.sleep(for: .milliseconds(700))
    #expect(await svc.cardsById.isEmpty, "撤销后排队的正文保存不会把卡片写回来")
  }

  @Test func leavingBlankUpgradedCardDiscardsIt() async throws {
    let (store, svc) = await makeNotes()
    let e = await svc.seedExcerpt("只划没写")
    await store.reload()
    await store.upgradeToCard(try #require(store.listedExcerpt(e)))
    let cardId = try #require(store.upgradeOrigin?.cardId)
    #expect(store.bodyDraft == "")
    await store.setSegment(.excerpts)
    await yieldUntil { await svc.cardsById[cardId] == nil }
    #expect(await svc.cardsById[cardId] == nil, "空卡片离开时撤掉")
    #expect(store.pendingUndo == nil, "撤掉以后不再给撤销")
    #expect(await svc.excerptsById[e] != nil)
  }

  @Test func leavingUpgradedCardWithContentKeepsIt() async throws {
    let (store, svc) = await makeNotes()
    let e = await svc.seedExcerpt("只划没写")
    await store.reload()
    await store.upgradeToCard(try #require(store.listedExcerpt(e)))
    let cardId = try #require(store.upgradeOrigin?.cardId)
    store.bodyEdited("后来写的观点")
    await store.setSegment(.excerpts)
    await yieldUntil { await svc.cardsById[cardId]?.body == "后来写的观点" }
    #expect(await svc.cardsById[cardId]?.body == "后来写的观点")
    #expect(store.upgradeOrigin == nil)
  }

  @Test func returnToExcerptSelectsItAndKeepsCard() async throws {
    let (store, svc) = await makeNotes()
    _ = await svc.seedExcerpt("别的")
    let e = await svc.seedExcerpt("原文", note: "想法")
    await store.reload()
    await store.upgradeToCard(try #require(store.listedExcerpt(e)))
    let cardId = try #require(store.upgradeOrigin?.cardId)
    await store.returnToExcerpt()
    #expect(store.segment == .excerpts && store.selectedId == e)
    #expect(store.upgradeOrigin == nil)
    #expect(await svc.cardsById[cardId] != nil)
  }

  @Test func duplicateTitleFromPickerShowsMessageAndCreatesNothing() async throws {
    let (store, svc) = await makeNotes()
    _ = await svc.seedCard("复利")
    let e = await svc.seedExcerpt("原文", note: "想法")
    await store.reload()
    await store.upgradeToCard(try #require(store.listedExcerpt(e)), title: "复利", body: "想法")
    #expect(store.upgradeOrigin == nil)
    #expect(await svc.cardsById.count == 1)
    #expect(await svc.excerptsById[e]?.note == "想法", "没建成：想法留在摘录上")
  }
}
