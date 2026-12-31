// NotesStore 的流转（设计方案 §4.2–§4.6）：删除后选下一条、撤销、删除分级、搜索占位符与空状态。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct NotesStoreTests {
  /// 三条摘录（新的在前：c、b、a）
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

  @Test func deleteRemovesAndSelectsNext() async throws {
    let (store, _, ids) = await makeStore()
    store.select(ids[1])
    await store.deleteExcerpt(try #require(store.selectedExcerpt))
    #expect(store.excerpts.map(\.id) == [ids[0], ids[2]])
    #expect(store.selectedId == ids[2], "下一条")
    #expect(store.pendingUndo?.message == "已删除高亮")
  }

  @Test func lastRowFallsBackToPreviousThenEmpty() async throws {
    let (store, _, ids) = await makeStore()
    store.select(ids[2])
    await store.deleteExcerpt(try #require(store.selectedExcerpt))
    #expect(store.selectedId == ids[1], "没有下一条就选上一条")
    await store.deleteExcerpt(try #require(store.selectedExcerpt))
    await store.deleteExcerpt(try #require(store.selectedExcerpt))
    #expect(store.selectedId == nil)
    #expect(store.emptyText == NotesStore.neverExcerptedText)
  }

  @Test func undoDeleteRestoresAndReselects() async throws {
    let (store, svc, ids) = await makeStore()
    _ = try await svc.updateExcerpt(ids[1], ExcerptPatch(style: .wave))
    await store.reload()
    store.select(ids[1])
    await store.deleteExcerpt(try #require(store.selectedExcerpt))
    await store.undo()
    #expect(store.excerpts.count == 3 && store.selectedExcerpt?.style == .wave)
    #expect(store.selectedExcerpt?.anchor.quoteText == "bravo")
    #expect(store.pendingUndo == nil)
  }

  /// 去掉「待整理」后（2026-12-17）：关联卡片后摘录留在列表里、仍然选中
  @Test func linkKeepsExcerptListedAndUndoUnlinks() async throws {
    let (store, svc, ids) = await makeStore()
    let cardId = await svc.seedCard("复述")
    await store.reload()
    store.select(ids[0])
    let e = try #require(store.selectedExcerpt)
    await store.link(e, to: CardRef(id: cardId, title: "复述"), note: "为什么")
    #expect(store.excerpts.map(\.id).contains(ids[0]))
    #expect(store.selectedId == ids[0])
    #expect(store.selectedExcerpt?.cards.map(\.id) == [cardId])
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
    let t = NotesStore.confirmText(.confirmCard(title: "为什么要复述？", excerptCount: 1))
    #expect(t.title == "删除卡片『为什么要复述？』？", "标题里的「？」不截断")
    #expect(t.message == "挂在它下面的 1 条摘录会保留；其他卡片里指向它的 [[链接]] 会变成未链接的文字。")
    #expect(NotesStore.confirmText(.confirmExcerpt) == ("删除这条摘录？", "你写的想法会一起删除，所在卡片里也会去掉它。"))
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
    #expect(store.placeholder == "在 4 条摘录中搜索", "默认是摘录分段，挂进过卡片的也算")
    await store.setSegment(.cards)
    #expect(store.placeholder == "在 1 张卡片中搜索")
  }

  @Test func searchFiltersCurrentSegmentOnly() async {
    let (store, svc, ids) = await makeStore()
    await svc.seedExcerpt("archived bravo", status: .archived)
    store.query = "brav"
    await store.reload()
    #expect(store.excerpts.count == 2 && store.excerpts.map(\.id).contains(ids[1]), "摘录分段搜全部摘录")
    store.query = "zzz"
    await store.reload()
    #expect(store.emptyText == "没有找到「zzz」。")
  }

  @Test func emptyTextsMatchSpec() {
    let none = NoteTotals(cards: 0, excerpts: 0)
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

  // MARK: - Gemini 审查后补的用例

  @Test func typingBackToSavedNoteCancelsPendingSave() async throws {
    let (store, svc, _) = await makeStore()
    store.noteEdited("abc")
    store.noteEdited("")
    try await Task.sleep(for: .milliseconds(700))
    #expect(await svc.calls.contains("updateExcerpt") == false, "删回原值后不该再保存")
    store.noteEdited("留下")
    try await Task.sleep(for: .milliseconds(700))
    #expect(await svc.excerptsById[store.selectedId!]?.note == "留下")
    #expect(store.noteSaved)
  }

  @Test func unsavedDraftMakesDeleteAskFirstAndIsNotSavedAfterDelete() async throws {
    let (store, svc, ids) = await makeStore()
    store.noteEdited("还没存的想法")
    await store.requestDelete(try #require(store.selectedExcerpt))
    #expect(store.confirmingDelete == .confirmExcerpt, "按还没存的想法判分级")
    await store.confirmDelete()
    #expect(await svc.excerptsById[ids[0]] == nil)
    try await Task.sleep(for: .milliseconds(700))
    #expect(await svc.calls.contains("updateExcerpt") == false, "删掉后排队的保存作废")
  }

  @Test func linkUsesPickerNoteAndDropsPendingSave() async throws {
    let (store, svc, ids) = await makeStore()
    let cardId = await svc.seedCard("卡")
    await store.reload()
    store.noteEdited("草稿")
    await store.link(try #require(store.selectedExcerpt), to: CardRef(id: cardId, title: "卡"), note: "选择器里的想法")
    try await Task.sleep(for: .milliseconds(700))
    #expect(await svc.excerptsById[ids[0]]?.note == "选择器里的想法", "晚到的草稿保存不能覆盖")
    await store.undo()
    #expect(store.noteDraft == "", "撤销后输入框跟着回到原来的想法")
  }

  @Test func undoAfterSwitchingToCardsKeepsCardSelection() async throws {
    let (store, svc, ids) = await makeStore()
    let cardId = await svc.seedCard("卡")
    await store.deleteExcerpt(try #require(store.selectedExcerpt))
    await store.setSegment(.cards)
    #expect(store.selectedId == cardId)
    await store.undo()
    #expect(store.selectedId == cardId, "摘录 id 不拿去选卡片")
    #expect(await svc.excerptsById.values.count == ids.count, "撤销删除重建了那条摘录")
  }

  @Test func popoverPlacement() {
    let box = CGSize(width: 800, height: 600)
    let size = CGSize(width: 380, height: 300)
    // 下方放得下
    #expect(ReaderNotesOverlay.place(CGRect(x: 100, y: 100, width: 50, height: 20), size: size, in: box) == CGSize(width: 100, height: 128))
    // 下方放不下，上方放得下：翻上去
    #expect(ReaderNotesOverlay.place(CGRect(x: 100, y: 500, width: 50, height: 20), size: size, in: box) == CGSize(width: 100, height: 192))
    // 上下都放不下：贴底，不掉出窗口
    let both = ReaderNotesOverlay.place(CGRect(x: 600, y: 250, width: 50, height: 20), size: CGSize(width: 380, height: 400), in: box)
    #expect(both == CGSize(width: 408, height: 188))
  }

  @Test func selectionBarPlacement() {
    let box = CGSize(width: 800, height: 600), size = CGSize(width: 316, height: 100)
    let below = SelectionPlace(CGRect(x: 300, y: 100, width: 100, height: 60), size: size, in: box)
    #expect(below.offset == CGSize(width: 192, height: 172) && below.arrow == .init(x: 158, up: true), "上面放不下，到整段选区的下方，居中")
    let above = SelectionPlace(CGRect(x: 760, y: 520, width: 20, height: 20), size: size, in: box)
    #expect(above.offset == CGSize(width: 472, height: 408) && above.arrow == .init(x: 296, up: false), "先放上方，不出窗口")
    let full = SelectionPlace(CGRect(x: 100, y: 40, width: 600, height: 540), size: size, in: box)
    #expect(full.offset.height == 488 && full.arrow == nil, "选了大半屏：停在底部")
  }
}

@MainActor
struct ReaderNotesStoreTests {
  private func makeStore() async -> (ReaderNotesStore, FakeNoteService, Int64, Int64) {
    let svc = FakeNoteService()
    let a = await svc.seedExcerpt("alpha")
    let b = await svc.seedExcerpt("bravo")
    return (ReaderNotesStore(service: svc), svc, a, b)
  }

  private let rect = ReaderBridge.Rect(x: 0, y: 0, width: 10, height: 10)

  private func waitFor(_ cond: () -> Bool) async {
    for _ in 0..<50 where !cond() { try? await Task.sleep(for: .milliseconds(10)) }
  }

  @Test func laterClickWins() async {
    let (rn, _, a, b) = await makeStore()
    rn.highlightClicked(a, rect: rect)
    rn.highlightClicked(b, rect: rect)
    await waitFor { rn.highlight != nil }
    try? await Task.sleep(for: .milliseconds(50))
    #expect(rn.highlight?.id == b)
  }

  @Test func closingBeforeFetchReturnsKeepsPanelClosed() async {
    let (rn, _, a, _) = await makeStore()
    rn.highlightClicked(a, rect: rect)
    rn.closeHighlightPanel()
    try? await Task.sleep(for: .milliseconds(100))
    #expect(rn.highlight == nil)
  }

  @Test func reclickingSameHighlightKeepsTypedNote() async {
    let (rn, _, a, _) = await makeStore()
    rn.highlightClicked(a, rect: rect)
    await waitFor { rn.highlight != nil }
    rn.highlightNote = "正在写"
    rn.highlightClicked(a, rect: rect)
    try? await Task.sleep(for: .milliseconds(50))
    #expect(rn.highlightNote == "正在写")
  }

  @Test func noteTypedBackIsNotSavedAndDraftCountsForDelete() async throws {
    let (rn, svc, a, _) = await makeStore()
    rn.highlightClicked(a, rect: rect)
    await waitFor { rn.highlight != nil }
    rn.highlightNoteEdited("abc")
    rn.highlightNoteEdited("")
    try await Task.sleep(for: .milliseconds(700))
    #expect(await svc.calls.contains("updateExcerpt") == false)
    rn.highlightNote = "还没存"
    rn.highlightNoteEdited("还没存")
    await rn.deleteHighlight()
    #expect(rn.confirmDelete, "带（未存的）想法要先确认")
    await rn.deleteHighlight(confirmed: true)
    try await Task.sleep(for: .milliseconds(700))
    #expect(await svc.excerptsById[a] == nil)
    #expect(await svc.calls.filter { $0 == "updateExcerpt" }.isEmpty, "删除后不再保存想法")
  }
}

@MainActor
struct BlockHashMapTests {
  private func anchor(_ quote: String, hash: String) -> HighlightAnchor {
    HighlightAnchor(
      excerptId: 1, color: "yellow", hasNote: false, quoteText: quote, prefixText: "", suffixText: "", startBlockHash: hash, startOffset: nil,
      endBlockHash: hash, endOffset: nil)
  }

  @Test func equalityIsDeterministicWithDuplicateParagraphs() {
    let ids = Dictionary(uniqueKeysWithValues: (0..<40).map { ("b\($0)", $0 % 3 == 0 ? "dup" : "h\($0)") })
    for _ in 0..<20 { #expect(BlockHashMap(ids) == BlockHashMap(ids)) }
    #expect(BlockHashMap(ids).firstBlockId(ofHash: "dup") == "b0")
  }

  @Test func duplicateHashOnlyFallsBackForTranslationOnlyExcerpts() {
    let map = BlockHashMap(["b10": "dup", "b2": "dup", "b3": "u"])
    #expect(map.highlight(anchor("quote", hash: "dup")).startBlockId == nil, "有原文：交给 JS 按原文和前后缀找")
    #expect(map.highlight(anchor("", hash: "dup")).startBlockId == "b2", "只有译文：取文中第一处")
    #expect(map.highlight(anchor("quote", hash: "u")).startBlockId == "b3")
  }
}

/// N3-02：双语摘录的两侧都存库，画高亮时把译文一起交给阅读页
@MainActor
struct BilingualExcerptTests {
  @Test func selectionWithBothSidesKeepsBothAndMapsHashes() {
    let sel = ReaderBridge.Selection(
      rect: ReaderBridge.Rect(x: 0, y: 0, width: 1, height: 1), quoteText: "Hello world", quoteTranslated: "你好世界",
      startBlockId: "b0", startOffset: 0, endBlockId: "b1", endOffset: 5, prefixText: "", suffixText: " next")
    let input = ReaderNotesStore.newExcerpt(sel, articleId: 3, hashes: BlockHashMap(["b0": "h0", "b1": "h1"]), note: "")
    #expect(input.anchor.quoteText == "Hello world")
    #expect(input.quoteTranslated == "你好世界")
    #expect(input.anchor.startBlockHash == "h0" && input.anchor.endBlockHash == "h1")
    #expect(input.anchor.startOffset == 0 && input.anchor.endOffset == 5)
  }

  /// N7-04：划在译文上时记下 side，列表显示划的那句译文，对照时译文在上，高亮带上 side
  @Test func translationSideSelectionLeadsWithTranslation() {
    let sel = ReaderBridge.Selection(
      rect: ReaderBridge.Rect(x: 0, y: 0, width: 1, height: 1), quoteText: "Alpha beta.", quoteTranslated: "乙",
      startBlockId: "b0", startOffset: 0, endBlockId: "b0", endOffset: 11, prefixText: "", suffixText: "", side: "translation")
    let input = ReaderNotesStore.newExcerpt(sel, articleId: 3, hashes: BlockHashMap(["b0": "h0"]), note: "")
    #expect(input.anchor.side == .translation)
    let e = Excerpt(
      id: 1, articleId: 3, sourceTitle: "", sourceUrl: nil, feedTitle: "", anchor: input.anchor, quoteTranslated: "乙", note: "",
      color: .yellow, status: .inbox, createdAt: 1, updatedAt: 1, cards: [])
    #expect(e.mainQuote == "乙")
    #expect(ExcerptRowModel(e, now: 1).quote == "乙", "列表显示划的那一侧")
    #expect(ArticleNoteRowModel(e, missing: false).quote == "乙")
    #expect(e.hasBothSides && e.leadsWithTranslation)
    #expect(BlockHashMap(["b2": "h0"]).highlight(HighlightAnchor(e)).side == "translation")
    let both = BilingualText.blocks(quote: "Alpha beta.", translation: "乙", mode: .bilingual, leadTranslation: true)
    #expect(both == [BilingualBlock(original: "乙", translation: "Alpha beta.")], "对照时译文在上")
    #expect(BilingualText.blocks(quote: "Alpha beta.", translation: "乙", mode: .original, leadTranslation: true) == [BilingualBlock(original: "Alpha beta.")])
    #expect(BilingualText.blocks(quote: "Alpha beta.", translation: "乙", mode: .translation, leadTranslation: true) == [BilingualBlock(original: "乙")])
    // 划原文的不变：原文在上
    var en = e
    en.anchor.side = .original
    #expect(en.mainQuote == "Alpha beta." && ExcerptRowModel(en, now: 1).quote == "Alpha beta.")
  }

  @Test func highlightCarriesTranslationToReader() {
    let e = Excerpt(
      id: 9, articleId: 3, sourceTitle: "", sourceUrl: nil, feedTitle: "",
      anchor: ExcerptAnchor(quoteText: "Hello", startBlockHash: "h0", startOffset: 0, endBlockHash: "h0", endOffset: 5),
      quoteTranslated: "你好", note: "", color: .blue, status: .inbox, createdAt: 1, updatedAt: 1, cards: [])
    let h = BlockHashMap(["b4": "h0"]).highlight(HighlightAnchor(e))
    #expect(h.quoteTranslated == "你好")
    #expect(h.startBlockId == "b4" && h.color == "blue")
  }
}
