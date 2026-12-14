// N3-01：阅读页「本文笔记」抽屉的流转——换文章时内容跟着换、按文中先后排列、找不到原句的也列出并标明、
// 想法自动保存（换一条 / 换文章时立即存，外面重读不冲掉正在写的）、删除分级。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct ArticleNotesStoreTests {
  private func makeStore() -> (ArticleNotesStore, FakeNoteService) {
    let svc = FakeNoteService()
    let store = ArticleNotesStore(service: svc)
    // 段落 hash 「h3」→ 第 3 段
    store.blockOrder = { hash in hash.flatMap { Int($0.dropFirst()) } }
    return (store, svc)
  }

  private func add(
    _ svc: FakeNoteService, article: Int64, quote: String, block: String? = nil, offset: Int? = nil, translated: String? = nil,
    note: String = ""
  ) async throws -> Int64 {
    let anchor = ExcerptAnchor(quoteText: quote, startBlockHash: block, startOffset: offset, endBlockHash: block, endOffset: offset)
    return try await svc.createExcerpt(NewExcerpt(articleId: article, anchor: anchor, quoteTranslated: translated, note: note)).id
  }

  @Test func listsCurrentArticleInDocumentOrderAndMarksMissing() async throws {
    let (store, svc) = makeStore()
    let late = try await add(svc, article: 1, quote: "第五段", block: "h5", offset: 0)
    let lost = try await add(svc, article: 1, quote: "找不到的", block: nil)
    let early = try await add(svc, article: 1, quote: "第二段后半", block: "h2", offset: 9)
    let earliest = try await add(svc, article: 1, quote: "第二段开头", block: "h2", offset: 0)
    _ = try await add(svc, article: 2, quote: "别的文章", block: "h1", offset: 0)
    store.articleChanged(1)
    await store.open()
    await store.highlightsDrawn(articleId: 1, missing: [lost])
    #expect(store.rows.map(\.id) == [earliest, early, late, lost], "段落先后 + 段内偏移；定位不到段落的排最后")
    #expect(store.rows.first { $0.id == lost }?.missing == true)
    #expect(store.rows.filter(\.missing).count == 1)
  }

  @Test func switchingArticleSwapsContent() async throws {
    let (store, svc) = makeStore()
    let a = try await add(svc, article: 1, quote: "甲")
    let b = try await add(svc, article: 2, quote: "乙")
    store.articleChanged(1)
    await store.open()
    await store.highlightsDrawn(articleId: 1, missing: [])
    #expect(store.rows.map(\.id) == [a])
    store.articleChanged(2)
    #expect(store.rows.isEmpty, "换文章立即清空，不显示上一篇的")
    #expect(!store.loaded, "新文章没读到之前不显示空状态")
    await store.highlightsDrawn(articleId: 2, missing: [])
    #expect(store.rows.map(\.id) == [b])
    store.articleChanged(3)
    await store.highlightsDrawn(articleId: 3, missing: [])
    #expect(store.loaded && store.rows.isEmpty, "没有摘录：显示引导文字")
    #expect(ArticleNotesStore.emptyText == "选中打动你的句子，高亮或写下一句回应。")
  }

  @Test func closedDrawerDoesNotQueryUntilOpened() async throws {
    let (store, svc) = makeStore()
    let a = try await add(svc, article: 1, quote: "甲")
    store.articleChanged(1)
    await store.highlightsDrawn(articleId: 1, missing: [a])
    #expect(store.rows.isEmpty)
    #expect(store.missingIds == [a], "关着时也记下找不到的")
    store.toggle()
    for _ in 0..<50 where store.rows.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(store.rows.map(\.id) == [a])
    #expect(store.rows[0].missing)
    store.toggle()
    #expect(!store.isOpen)
  }

  @Test func rowsShowTranslationAndTranslatedOnly() async throws {
    let (store, svc) = makeStore()
    let both = try await add(svc, article: 1, quote: "Hello", block: "h1", offset: 0, translated: "你好")
    let zhOnly = try await add(svc, article: 1, quote: "", block: "h2", translated: "只有译文")
    store.articleChanged(1)
    await store.open()
    await store.highlightsDrawn(articleId: 1, missing: [])
    let r1 = try #require(store.rows.first { $0.id == both })
    #expect(r1.quote == "Hello" && r1.translation == "你好" && !r1.translatedOnly)
    let r2 = try #require(store.rows.first { $0.id == zhOnly })
    #expect(r2.quote == "只有译文" && r2.translation == nil && r2.translatedOnly)
  }

  @Test func noteAutosavesAndSurvivesReloadWhilePending() async throws {
    let (store, svc) = makeStore()
    let a = try await add(svc, article: 1, quote: "甲", note: "旧想法")
    let b = try await add(svc, article: 1, quote: "乙")
    store.articleChanged(1)
    await store.open()
    await store.highlightsDrawn(articleId: 1, missing: [])
    await store.select(a)
    #expect(store.noteDraft == "旧想法")
    store.noteEdited("新想法")
    await store.reload()
    #expect(store.noteDraft == "新想法", "重读不冲掉还没存的草稿")
    #expect(await svc.excerptsById[a]?.note == "旧想法", "停顿前不存")
    try await Task.sleep(for: .milliseconds(700))
    #expect(await svc.excerptsById[a]?.note == "新想法")
    store.noteEdited("换一条前写的")
    await store.select(b)
    try await Task.sleep(for: .milliseconds(50))
    #expect(await svc.excerptsById[a]?.note == "换一条前写的", "换一条时立即存")
    #expect(store.noteDraft == "")
    store.noteEdited("换文章前写的")
    store.articleChanged(2)
    try await Task.sleep(for: .milliseconds(50))
    #expect(await svc.excerptsById[b]?.note == "换文章前写的", "换文章时立即存")
  }

  @Test func colorAndUnlinkAndDeleteLevels() async throws {
    let (store, svc) = makeStore()
    let plain = try await add(svc, article: 1, quote: "纯高亮")
    let noted = try await add(svc, article: 1, quote: "带想法", note: "想法")
    let card = await svc.seedCard("卡")
    try await svc.link(excerptId: noted, cardId: card)
    store.articleChanged(1)
    await store.open()
    await store.highlightsDrawn(articleId: 1, missing: [])
    let p = try #require(store.excerpts.first { $0.id == plain })
    await store.setColor(p, .green)
    #expect(await svc.excerptsById[plain]?.color == .green)
    #expect(store.rows.first { $0.id == plain }?.color == .green)
    await store.requestDelete(try #require(store.excerpts.first { $0.id == plain }))
    #expect(await svc.excerptsById[plain] == nil, "纯高亮直接删")
    #expect(store.rows.map(\.id) == [noted])
    let n = try #require(store.excerpts.first { $0.id == noted })
    #expect(n.cards.map(\.id) == [card])
    await store.unlink(n, from: CardRef(id: card, title: "卡"))
    #expect(store.excerpts.first?.cards.isEmpty == true)
    await store.requestDelete(try #require(store.excerpts.first))
    #expect(store.confirmingDelete?.id == noted, "带想法的先确认")
    #expect(await svc.excerptsById[noted] != nil)
    await store.confirmDelete()
    #expect(await svc.excerptsById[noted] == nil)
    #expect(store.loaded && store.rows.isEmpty)
  }

  // MARK: - Phase 3 审查修复

  /// #3：找不到原句的排最后，即使段落 hash 还对得上
  @Test func missingExcerptsSortLastEvenWithBlockHash() async throws {
    let (store, svc) = makeStore()
    let lostEarly = try await add(svc, article: 1, quote: "段落还在、原句没了", block: "h1", offset: 0)
    let found = try await add(svc, article: 1, quote: "第五段", block: "h5", offset: 0)
    store.articleChanged(1)
    await store.open()
    await store.highlightsDrawn(articleId: 1, missing: [lostEarly])
    #expect(store.rows.map(\.id) == [found, lostEarly])
  }

  /// #4：想法正在写库时改回原值：仍要再存一次，库里最后是用户最后写的
  @Test func revertingNoteWhileSaveInFlightStillSaves() async throws {
    let (store, svc) = makeStore()
    let a = try await add(svc, article: 1, quote: "甲", note: "旧")
    store.articleChanged(1)
    await store.open()
    await store.highlightsDrawn(articleId: 1, missing: [])
    await store.select(a)
    await svc.setWriteDelay(.milliseconds(300))
    store.noteEdited("新")
    try await Task.sleep(for: .milliseconds(600))   // 500ms 到期，「新」正在写
    store.noteEdited("旧")
    await store.flushBeforeQuit()
    #expect(await svc.excerptsById[a]?.note == "旧")
  }
}
