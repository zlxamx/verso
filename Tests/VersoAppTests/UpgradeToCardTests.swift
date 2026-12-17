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

  // MARK: - review 修复（2026-12-17）

  @Test func blankCardThatGainedExcerptOrLinkIsKept() async throws {
    let (store, svc) = await makeNotes()
    let other = await svc.seedExcerpt("另一条")
    let e = await svc.seedExcerpt("只划没写")
    let target = await svc.seedCard("别的卡片")
    await store.reload()
    await store.upgradeToCard(try #require(store.listedExcerpt(e)))
    let cardId = try #require(store.upgradeOrigin?.cardId)
    try await svc.link(excerptId: other, cardId: cardId)
    await store.setSegment(.excerpts)
    try await Task.sleep(for: .milliseconds(100))
    #expect(await svc.cardsById[cardId] != nil, "挂上了别的摘录：不算空卡")

    await store.upgradeToCard(try #require(store.listedExcerpt(other)))
    let second = try #require(store.upgradeOrigin?.cardId)
    #expect(store.bodyDraft == "")
    try await svc.linkCards(from: second, to: target)
    await store.setSegment(.excerpts)
    try await Task.sleep(for: .milliseconds(100))
    #expect(await svc.cardsById[second] != nil, "手动关联了卡片：不算空卡")
  }

  @Test func quittingOnBlankUpgradedCardDiscardsIt() async throws {
    let (store, svc) = await makeNotes()
    let e = await svc.seedExcerpt("只划没写")
    await store.reload()
    await store.upgradeToCard(try #require(store.listedExcerpt(e)))
    let cardId = try #require(store.upgradeOrigin?.cardId)
    await store.flushBeforeQuit()
    #expect(await svc.cardsById[cardId] == nil, "退出前撤掉空卡片")
  }

  @Test func undoWaitsForInFlightSaveBeforeDeleting() async throws {
    let (store, svc) = await makeNotes()
    let e = await svc.seedExcerpt("原文", note: "想法")
    await store.reload()
    await store.upgradeToCard(try #require(store.listedExcerpt(e)))
    let cardId = try #require(store.upgradeOrigin?.cardId)
    await svc.setWriteDelay(.milliseconds(150))
    store.bodyEdited("想法，又写了几句")
    let flush = Task { await store.flushCardEdits() }
    await yieldUntil { await svc.calls.contains("saveCard") }
    await store.undo()
    await flush.value
    let calls = await svc.calls
    let save = try #require(calls.lastIndex(of: "saveCard"))
    let delete = try #require(calls.lastIndex(of: "deleteCard"))
    #expect(save < delete, "正在写的保存写完才删卡片")
    #expect(await svc.cardsById[cardId] == nil)
  }

  @Test func longQuoteFollowsDisplayedText() {
    let paragraph = String(repeating: "Long English sentence. ", count: 12)
    let e = Excerpt(
      id: 1, articleId: 1, sourceTitle: "", sourceUrl: nil, feedTitle: "",
      anchor: ExcerptAnchor(quoteText: paragraph, side: .translation), quoteTranslated: "几个字", note: "",
      color: .yellow, status: .inbox, createdAt: 0, updatedAt: 0, cards: [])
    #expect(!e.isLongQuote(.bilingual) && !e.isLongQuote(.translation))
    #expect(e.isLongQuote(.original), "原文模式大字显示的是整段英文")
  }

  // MARK: - Gemini 审查修复（2026-12-17）

  @Test func explicitTitleWithEmptyBodyIsKeptOnLeave() async throws {
    let (store, svc) = await makeNotes()
    let e = await svc.seedExcerpt("只划没写")
    await store.reload()
    await store.upgradeToCard(try #require(store.listedExcerpt(e)), title: "第一性原理", body: "")
    let cardId = try #require(store.upgradeOrigin?.cardId)
    await store.setSegment(.excerpts)
    try await Task.sleep(for: .milliseconds(100))
    #expect(await svc.cardsById[cardId]?.title == "第一性原理", "自己给了标题：不是空卡")
  }

  @Test func clearingBodyOfUpgradeWithThoughtDoesNotDiscard() async throws {
    let (store, svc) = await makeNotes()
    let e = await svc.seedExcerpt("原文", note: "初稿")
    await store.reload()
    await store.upgradeToCard(try #require(store.listedExcerpt(e)))
    let cardId = try #require(store.upgradeOrigin?.cardId)
    store.bodyEdited("")
    await store.setSegment(.excerpts)
    try await Task.sleep(for: .milliseconds(100))
    #expect(await svc.cardsById[cardId] != nil, "带着想法升级来的卡片清空正文是要重写，不撤")
  }

  @Test func upgradeUsesThoughtSavedAfterListLoaded() async throws {
    let (store, svc) = await makeNotes()
    let e = await svc.seedExcerpt("原文", note: "旧想法")
    await store.reload()
    let stale = try #require(store.listedExcerpt(e))
    _ = try await svc.updateExcerpt(e, ExcerptPatch(note: "阅读页刚改的想法"))
    await store.upgradeToCard(stale)
    let cardId = try #require(store.upgradeOrigin?.cardId)
    #expect(await svc.cardsById[cardId]?.body == "阅读页刚改的想法", "按库里最新的想法建卡，不用列表里的旧值")
    #expect(store.upgradeOrigin?.thought == "阅读页刚改的想法")
  }

  @Test func doubleUpgradeCreatesOneCard() async throws {
    let (store, svc) = await makeNotes()
    let e = await svc.seedExcerpt("原文", note: "想法")
    await store.reload()
    let x = try #require(store.listedExcerpt(e))
    await svc.setWriteDelay(.milliseconds(100))
    async let one: Void = store.upgradeToCard(x)
    async let two: Void = store.upgradeToCard(x)
    _ = await (one, two)
    #expect(await svc.cardsById.count == 1)
  }

  @Test func undoAfterTypingNewThoughtRestoresOriginalThought() async throws {
    let (store, svc) = await makeNotes()
    let e = await svc.seedExcerpt("原文", note: "旧想法")
    await store.reload()
    await store.upgradeToCard(try #require(store.listedExcerpt(e)))
    await store.returnToExcerpt()
    #expect(store.selectedId == e)
    store.noteEdited("回来后打的字")
    await store.undo()
    try await Task.sleep(for: .milliseconds(700))
    #expect(await svc.excerptsById[e]?.note == "旧想法", "排队的想法保存不能覆盖放回去的想法")
    #expect(store.noteDraft == "旧想法")
  }

  @Test func blankDiscardKeepsLaterUpgradesUndo() async throws {
    let (store, svc) = await makeNotes()
    let a = await svc.seedExcerpt("甲")
    let b = await svc.seedExcerpt("乙", note: "乙的想法")
    await store.reload()
    await store.upgradeToCard(try #require(store.listedExcerpt(a)))
    let cardA = try #require(store.upgradeOrigin?.cardId)
    await store.setSegment(.excerpts)
    await store.upgradeToCard(try #require(store.listedExcerpt(b)))
    let cardB = try #require(store.upgradeOrigin?.cardId)
    await yieldUntil { await svc.cardsById[cardA] == nil }
    #expect(await svc.cardsById[cardA] == nil, "空卡甲撤掉")
    #expect(store.pendingUndo?.message == NotesStore.upgradedText, "乙的撤销还在")
    await store.undo()
    #expect(await svc.cardsById[cardB] == nil)
    #expect(await svc.excerptsById[b]?.note == "乙的想法")
  }
}

