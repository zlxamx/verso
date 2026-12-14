// NotesStore 的流转（设计方案 §4.2–§4.6）：处理后选下一条、撤销、删除分级、搜索占位符与空状态。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct NotesStoreTests {
  /// 三条待整理（新的在前：c、b、a）+ 一张卡片
  private func makeStore() async -> (NotesStore, FakeNoteService, [Int64]) {
    let svc = FakeNoteService()
    let a = await svc.seedExcerpt("alpha")
    let b = await svc.seedExcerpt("bravo")
    let c = await svc.seedExcerpt("charlie")
    let store = NotesStore(service: svc)
    await store.reload()
    return (store, svc, [c, b, a])
  }

  @Test func firstLoadSelectsFirstRow() async {
    let (store, _, ids) = await makeStore()
    #expect(store.excerpts.map(\.id) == ids)
    #expect(store.selectedId == ids[0])
  }

  @Test func markProcessedRemovesAndSelectsNext() async throws {
    let (store, _, ids) = await makeStore()
    store.select(ids[1])
    await store.toggleProcessed(try #require(store.selectedExcerpt))
    #expect(store.excerpts.map(\.id) == [ids[0], ids[2]])
    #expect(store.selectedId == ids[2], "下一条")
    #expect(store.pendingUndo?.message == "已标为已整理")
  }

  @Test func lastRowFallsBackToPreviousThenEmpty() async throws {
    let (store, _, ids) = await makeStore()
    store.select(ids[2])
    await store.toggleProcessed(try #require(store.selectedExcerpt))
    #expect(store.selectedId == ids[1], "没有下一条就选上一条")
    await store.toggleProcessed(try #require(store.selectedExcerpt))
    await store.toggleProcessed(try #require(store.selectedExcerpt))
    #expect(store.selectedId == nil)
    #expect(store.emptyText == "没有待整理的摘录。")
  }

  @Test func undoMarkProcessedRestoresAndReselects() async throws {
    let (store, svc, ids) = await makeStore()
    store.select(ids[1])
    await store.toggleProcessed(try #require(store.selectedExcerpt))
    await store.undo()
    #expect(store.excerpts.map(\.id).contains(ids[1]))
    #expect(store.selectedId == ids[1])
    #expect(store.pendingUndo == nil)
    #expect(await svc.excerptsById[ids[1]]?.status == .inbox)
  }

  @Test func linkArchivesSelectsNextAndUndoUnlinks() async throws {
    let (store, svc, ids) = await makeStore()
    let cardId = await svc.seedCard("复述")
    await store.reload()
    store.select(ids[0])
    let e = try #require(store.selectedExcerpt)
    await store.link(e, to: CardRef(id: cardId, title: "复述"), note: "为什么")
    #expect(!store.excerpts.map(\.id).contains(ids[0]))
    #expect(store.selectedId == ids[1])
    #expect(store.pendingUndo?.message == "已关联到『复述』")
    let linked = await svc.excerptsById[ids[0]]
    #expect(linked?.status == .archived)
    #expect(linked?.note == "为什么")
    await store.undo()
    let restored = await svc.excerptsById[ids[0]]
    #expect(restored?.status == .inbox)
    #expect(restored?.note == "")
    #expect(try await svc.card(cardId).excerpts.isEmpty)
    #expect(store.selectedId == ids[0])
  }

  @Test func archivedStaysInAllExcerptsSegment() async throws {
    let (store, _, ids) = await makeStore()
    await store.setSegment(.excerpts)
    store.select(ids[1])
    await store.toggleProcessed(try #require(store.selectedExcerpt))
    #expect(store.excerpts.count == 3)
    #expect(store.selectedId == ids[1])
    #expect(store.selectedExcerpt?.status == .archived)
    // 已整理的再点一次是「移回待整理」，不给撤销
    await store.toggleProcessed(try #require(store.selectedExcerpt))
    #expect(store.selectedExcerpt?.status == .inbox)
  }

  @Test func deleteLevels() {
    func ex(note: String, cards: [CardRef]) -> Excerpt {
      Excerpt(
        id: 1, articleId: 1, sourceTitle: "", sourceUrl: nil, feedTitle: "", anchor: ExcerptAnchor(quoteText: "q"), quoteTranslated: nil,
        note: note, color: .yellow, status: .inbox, createdAt: 0, updatedAt: 0, cards: cards)
    }
    #expect(NotesStore.deleteLevel(ex(note: "", cards: [])) == .immediate)
    #expect(NotesStore.deleteLevel(ex(note: "  \n", cards: [])) == .immediate, "只有空白不算想法")
    #expect(NotesStore.deleteLevel(ex(note: "想法", cards: [])) == .confirmExcerpt)
    #expect(NotesStore.deleteLevel(ex(note: "", cards: [CardRef(id: 2, title: "t")])) == .confirmExcerpt)
    let card = CardDetail(card: Card(id: 2, title: "T", body: "", createdAt: 0, updatedAt: 0), excerpts: [ex(note: "", cards: [])], links: [], backlinks: [])
    #expect(NotesStore.deleteLevel(card) == .confirmCard(title: "T", excerptCount: 1))
    #expect(NotesStore.confirmCardText(title: "T", excerptCount: 1)
      == "删除卡片『T』？挂在它下面的 1 条摘录会保留；其他卡片里指向它的 [[链接]] 会变成未链接的文字。")
  }

  @Test func pureHighlightDeletesImmediatelyWithUndo() async throws {
    let (store, svc, ids) = await makeStore()
    store.select(ids[1])
    await store.requestDelete(try #require(store.selectedExcerpt))
    #expect(store.confirmingDelete == nil)
    #expect(await svc.excerptsById[ids[1]] == nil)
    #expect(store.selectedId == ids[2])
    #expect(store.pendingUndo?.message == "已删除高亮")
    await store.undo()
    #expect(store.excerpts.count == 3)
    let restored = try #require(store.excerpts.first { $0.anchor.quoteText == "bravo" })
    #expect(store.selectedId == restored.id, "撤销后选中重建的那条")
  }

  @Test func excerptWithNoteNeedsConfirmation() async throws {
    let svc = FakeNoteService()
    let id = await svc.seedExcerpt("q", note: "我的想法")
    let store = NotesStore(service: svc)
    await store.reload()
    await store.requestDelete(try #require(store.selectedExcerpt))
    #expect(store.confirmingDelete == .confirmExcerpt)
    #expect(await svc.excerptsById[id] != nil, "确认前不删")
    store.cancelDelete()
    #expect(await svc.excerptsById[id] != nil)
    await store.requestDelete(try #require(store.selectedExcerpt))
    await store.confirmDelete()
    #expect(await svc.excerptsById[id] == nil)
    #expect(store.pendingUndo == nil, "带想法的删除确认过，不再给撤销")
    #expect(store.emptyText == NotesStore.neverExcerptedText)
  }

  @Test func deletingCardAsksFirst() async throws {
    let svc = FakeNoteService()
    let cardId = await svc.seedCard("卡")
    let store = NotesStore(service: svc)
    await store.setSegment(.cards)
    #expect(store.selectedId == cardId)
    store.requestDelete(try #require(store.cardDetail))
    #expect(store.confirmingDelete == .confirmCard(title: "卡", excerptCount: 0))
    await store.confirmDelete()
    #expect(store.cards.isEmpty)
    #expect(store.emptyText == NotesStore.noCardsText)
  }

  @Test func placeholderCountsCurrentSegment() async {
    let (store, svc, _) = await makeStore()
    await svc.seedCard("一")
    await svc.seedExcerpt("done", status: .archived)
    await store.reload()
    #expect(store.placeholder == "在 3 条待整理中搜索")
    await store.setSegment(.cards)
    #expect(store.placeholder == "在 1 张卡片中搜索")
    await store.setSegment(.excerpts)
    #expect(store.placeholder == "在 4 条摘录中搜索")
  }

  @Test func searchFiltersCurrentSegmentOnly() async {
    let (store, svc, ids) = await makeStore()
    await svc.seedExcerpt("archived bravo", status: .archived)
    store.query = "brav"
    await store.reload()
    #expect(store.excerpts.map(\.id) == [ids[1]], "待整理只搜待整理")
    store.query = "zzz"
    await store.reload()
    #expect(store.emptyText == "没有找到「zzz」。")
  }

  @Test func emptyTextsMatchSpec() {
    let none = NoteTotals(inbox: 0, cards: 0, excerpts: 0)
    let some = NoteTotals(inbox: 0, cards: 0, excerpts: 5)
    #expect(NotesStore.emptyText(.inbox, totals: none, query: "") == "读文章时选中打动你的句子，高亮或写下一句回应。")
    #expect(NotesStore.emptyText(.inbox, totals: some, query: "") == "没有待整理的摘录。")
    #expect(NotesStore.emptyText(.excerpts, totals: none, query: "") == "读文章时选中打动你的句子，高亮或写下一句回应。")
    #expect(NotesStore.emptyText(.cards, totals: none, query: "") == "还没有卡片。用自己的话写下一个想法，或者从摘录开始。")
    #expect(NotesStore.emptyText(.cards, totals: none, query: " 词 ") == "没有找到「词」。")
  }

  @Test func sourceJumpThreeCases() {
    func ex(article: Int64?, url: String?) -> Excerpt {
      Excerpt(
        id: 1, articleId: article, sourceTitle: "", sourceUrl: url, feedTitle: "", anchor: ExcerptAnchor(quoteText: "q"), quoteTranslated: nil,
        note: "", color: .yellow, status: .inbox, createdAt: 0, updatedAt: 0, cards: [])
    }
    #expect(NotesStore.sourceJump(ex(article: 3, url: "https://a.com")) == .article(3))
    #expect(NotesStore.sourceJump(ex(article: nil, url: "https://a.com/x")) == .browser(URL(string: "https://a.com/x")!))
    #expect(NotesStore.sourceJump(ex(article: nil, url: nil)) == .unavailable)
    #expect(NotesStore.sourceJump(ex(article: nil, url: "javascript:alert(1)")) == .unavailable)
  }

  @Test func writeCardSwitchesToCardsAndSelectsIt() async throws {
    let (store, svc, ids) = await makeStore()
    await svc.seedCard("旧卡")
    await store.reload()
    let e = try #require(store.excerpts.first { $0.id == ids[0] })
    try await store.writeCard(from: e, title: "新卡", body: "自己的话")
    #expect(store.segment == .cards)
    #expect(store.cardDetail?.card.title == "新卡")
    #expect(store.selectedId == store.cardDetail?.id)
    #expect(store.cardDetail?.excerpts.map(\.id) == [ids[0]])
    await #expect(throws: VersoError.self) { try await store.writeCard(from: e, title: "新卡", body: "") }
  }
}
