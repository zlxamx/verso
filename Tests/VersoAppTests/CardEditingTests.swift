// N2-01 ~ N2-04：卡片模式 A 的流转——新建、编辑 / 预览与偏好、自动保存与 ⌘S、改名撞名、写成卡片后进编辑态、
// 双链跳转与返回栈、悬空链接新建、随机重温、关联已有摘录；以及 [[ ]] 的预览改写与补全规则（CardLinkSyntax）。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct CardEditingTests {
  private func makeStore() -> (NotesStore, FakeNoteService) {
    let svc = FakeNoteService()
    let defaults = UserDefaults(suiteName: "verso.tests.\(UUID().uuidString)")!
    return (NotesStore(service: svc, defaults: defaults), svc)
  }

  private func saves(_ svc: FakeNoteService) async -> Int { await svc.calls.filter { $0 == "saveCard" }.count }

  // MARK: - N2-01

  @Test func newCardGetsUniqueUntitledTitleAndOpensInEditWithBodyFocus() async throws {
    let (store, svc) = makeStore()
    await store.newCard()
    #expect(store.segment == .cards)
    #expect(store.cardMode == .edit)
    #expect(store.titleDraft == "未命名卡片")
    let first = try #require(store.selectedId)
    #expect(store.takeFocus(for: first) == .bodyEnd)
    #expect(store.takeFocus(for: first) == nil, "焦点请求只给一次")
    await store.newCard()
    #expect(store.titleDraft == "未命名卡片 2")
    #expect(store.selectedId != first)
    #expect(await svc.cardsById.count == 2)
    #expect(store.backStack.isEmpty)
  }

  @Test func existingCardOpensWithLastPreferredMode() async throws {
    let (store, svc) = makeStore()
    let a = await svc.seedCard("A", body: "a")
    let b = await svc.seedCard("B", body: "b")
    await store.setSegment(.cards)
    store.select(a)
    try await Task.sleep(for: .milliseconds(50))
    #expect(store.cardMode == .preview, "没切过：预览")
    await store.setCardMode(.edit)
    #expect(store.takeFocus(for: a) == .bodyEnd, "切到编辑：光标进正文末尾")
    store.select(b)
    try await Task.sleep(for: .milliseconds(50))
    #expect(store.cardMode == .edit, "上次手动切到编辑")
    await store.toggleCardMode()
    store.select(a)
    try await Task.sleep(for: .milliseconds(50))
    #expect(store.cardMode == .preview)
  }

  @Test func bodyAutosavesAfterPauseAndCommandSSavesImmediately() async throws {
    let (store, svc) = makeStore()
    let id = await svc.seedCard("卡", body: "旧")
    await store.showCard(id, editing: true)
    store.bodyEdited("新的正文")
    #expect(await saves(svc) == 0, "停顿前不存")
    try await Task.sleep(for: .milliseconds(700))
    #expect(await svc.cardsById[id]?.body == "新的正文")
    #expect(store.cardSaved)
    store.bodyEdited("再改一次")
    await store.saveCardNow()
    #expect(await svc.cardsById[id]?.body == "再改一次", "⌘S 不等停顿")
    let n = await saves(svc)
    try await Task.sleep(for: .milliseconds(700))
    #expect(await saves(svc) == n, "⌘S 之后排队的那次作废")
    store.bodyEdited("x")
    store.bodyEdited("再改一次")
    try await Task.sleep(for: .milliseconds(700))
    #expect(await saves(svc) == n, "删回已保存的内容：不再保存")
  }

  @Test func renameDuplicateShowsProblemAndBodyStillSaves() async throws {
    let (store, svc) = makeStore()
    _ = await svc.seedCard("已有")
    let id = await svc.seedCard("我的卡")
    await store.showCard(id, editing: true)
    store.titleEdited("已有")
    store.bodyEdited("正文")
    await store.commitTitle()
    #expect(store.titleProblem == .duplicate("已有"))
    #expect(await svc.cardsById[id]?.title == "我的卡")
    try await Task.sleep(for: .milliseconds(700))
    #expect(await svc.cardsById[id]?.body == "正文", "撞名时正文照常自动保存")
    #expect(await svc.cardsById[id]?.title == "我的卡", "自动保存不带上没成功的改名")
    store.titleEdited("  新名字 ")
    #expect(store.titleProblem == nil, "再改标题时提示消失")
    await store.commitTitle()
    #expect(await svc.cardsById[id]?.title == "新名字")
    #expect(store.titleDraft == "新名字")
    #expect(store.cards.first { $0.id == id }?.title == "新名字", "列表跟着改名")
    store.titleEdited("有[括号]")
    await store.setCardMode(.preview)
    #expect(store.cardMode == .edit, "标题不合规时留在编辑态")
    #expect(store.titleProblem == .invalid("卡片标题不能包含 [ 或 ]。"))
  }

  @Test func leavingCardDropsFailedRenameButKeepsPendingBody() async throws {
    let (store, svc) = makeStore()
    _ = await svc.seedCard("已有")
    let id = await svc.seedCard("我的卡")
    let other = await svc.seedCard("别的")
    await store.showCard(id, editing: true)
    store.titleEdited("已有")
    await store.commitTitle()
    store.bodyEdited("离开前写的")
    store.select(other)
    try await Task.sleep(for: .milliseconds(100))
    #expect(await svc.cardsById[id]?.body == "离开前写的", "换卡片时排队的正文立即存")
    #expect(await svc.cardsById[id]?.title == "我的卡")
    #expect(store.titleDraft == "别的")
    #expect(store.titleProblem == nil)
  }

  // MARK: - N2-02

  @Test func writeCardFromExcerptOpensEditWithCursorAtBodyEnd() async throws {
    let (store, svc) = makeStore()
    let e = await svc.seedExcerpt("原文")
    await store.reload()
    try await store.writeCard(from: try #require(store.selectedExcerpt), title: "新卡", body: "自己的话")
    let id = try #require(store.selectedId)
    #expect(store.segment == .cards)
    #expect(store.cardMode == .edit)
    #expect(store.takeFocus(for: id) == .bodyEnd)
    #expect(store.bodyDraft == "自己的话")
    #expect(store.cardDetail?.excerpts.map(\.id) == [e])
  }

  @Test func linkExistingExcerptFromCard() async throws {
    let (store, svc) = makeStore()
    let linked = await svc.seedExcerpt("已挂上的")
    let free = await svc.seedExcerpt("还没挂的")
    let card = await svc.seedCard("卡")
    try await svc.link(excerptId: linked, cardId: card)
    await store.showCard(card)
    #expect(await store.searchExcerptsForCard("").map(\.id) == [free], "选择器不列已挂在这张卡片下的")
    let e = try #require(await store.searchExcerptsForCard("还没").first)
    await store.linkExcerptToCurrentCard(e)
    #expect(store.cardDetail?.excerpts.map(\.id) == [linked, free], "按关联时间排列")
    #expect(store.pendingUndo?.message == "已关联到『卡』")
    #expect(await svc.excerptsById[free]?.status == .archived)
  }

  // MARK: - N2-03

  @Test func followLinksBuildBackStackAndListSelectionClearsIt() async throws {
    let (store, svc) = makeStore()
    let a = await svc.seedCard("A", body: "去 [[B]]")
    let b = await svc.seedCard("B", body: "去 [[C]]")
    let c = await svc.seedCard("C")
    await store.showCard(a)
    #expect(store.backStack.isEmpty, "从列表直接打开：没有返回")
    #expect(store.openCardLink(CardLinkSyntax.url(.card(b))))
    try await Task.sleep(for: .milliseconds(100))
    #expect(store.selectedId == b)
    await store.followLink(to: c)
    #expect(store.backStack == [a, b])
    await store.goBack()
    #expect(store.selectedId == b)
    #expect(store.backStack == [a])
    store.select(c)
    #expect(store.backStack.isEmpty)
  }

  @Test func goBackSkipsDeletedCards() async throws {
    let (store, svc) = makeStore()
    let a = await svc.seedCard("A")
    let b = await svc.seedCard("B")
    let c = await svc.seedCard("C")
    await store.showCard(a)
    await store.followLink(to: b)
    await store.followLink(to: c)
    try await svc.deleteCard(b)
    await store.reload()
    await store.goBack()
    #expect(store.selectedId == a)
    #expect(store.backStack.isEmpty)
  }

  @Test func danglingLinkCreatesCardInEditMode() async throws {
    let (store, svc) = makeStore()
    let a = await svc.seedCard("A", body: "以后写 [[还没有的卡]]")
    await store.showCard(a)
    #expect(store.openCardLink(CardLinkSyntax.url(.newCard("还没有的卡"))))
    // 等状态而不是固定睡 100ms（并行跑测试时偶尔来不及，N6-01 时出现过一次）
    for _ in 0..<10_000 where store.titleDraft != "还没有的卡" || store.backStack != [a] { await Task.yield() }
    #expect(store.titleDraft == "还没有的卡")
    #expect(store.cardMode == .edit)
    #expect(store.backStack == [a])
    #expect(await svc.cardsById.count == 2)
    #expect(store.openCardLink(URL(string: "https://example.com")!) == false, "别的链接交给系统")
  }

  @Test func completionCreatesBlankCardWithoutLeaving() async throws {
    let (store, svc) = makeStore()
    let a = await svc.seedCard("A")
    _ = await svc.seedCard("输出倒逼输入")
    await store.showCard(a, editing: true)
    #expect(store.linkSuggestions("输出").map(\.title) == ["输出倒逼输入"])
    #expect(store.linkSuggestions("").map(\.id).contains(a) == false, "不链接自己")
    #expect(await store.createCardForLink(" 新想法 ") == "新想法")
    #expect(store.selectedId == a)
    #expect(store.linkSuggestions("新").map(\.title) == ["新想法"])
  }

  // MARK: - N2-04

  @Test func randomReviewOpensAnotherCard() async throws {
    let (store, svc) = makeStore()
    await store.randomCard()
    #expect(store.selectedId == nil)
    let a = await svc.seedCard("A")
    await store.randomCard()
    #expect(store.selectedId == a)
    await store.randomCard()
    #expect(store.selectedId == a, "只有这一张：不动")
    let b = await svc.seedCard("B")
    await store.randomCard()
    #expect(store.selectedId == b)
    #expect(store.segment == .cards)
  }
}

struct CardLinkSyntaxTests {
  @Test func previewRewritesResolvedAndDanglingLinks() throws {
    let md = CardLinkSyntax.previewInline("见 [[ Old Name ]] 和 [[还没有]]，[[ ]] 不算", links: [CardRef(id: 7, title: "old name")])
    #expect(md == "见 [Old Name](verso-card://7) 和 [还没有](verso-card-new:%E8%BF%98%E6%B2%A1%E6%9C%89)，[[ ]] 不算")
    let url = try #require(URL(string: "verso-card-new:%E8%BF%98%E6%B2%A1%E6%9C%89"))
    #expect(CardLinkSyntax.target(of: url) == .newCard("还没有"))
    #expect(CardLinkSyntax.target(of: URL(string: "verso-card://7")!) == .card(7))
    #expect(CardLinkSyntax.target(of: URL(string: "https://a.com")!) == nil)
    // 标题里的 Markdown 标点按字面显示，括号不会打断链接
    let tricky = CardLinkSyntax.previewInline("[[a_b (c)*]]", links: [])
    let parsed = try AttributedString(markdown: tricky)
    #expect(String(parsed.characters) == "a_b (c)*")
    #expect(parsed.runs.first?.link.flatMap(CardLinkSyntax.target) == .newCard("a_b (c)*"))
  }

  @Test func openLinkFindsUnclosedBracketsBeforeCaret() {
    #expect(CardLinkSyntax.openLink(in: "另一面是 [[输出", caret: 9)! == (5, "输出"))
    #expect(CardLinkSyntax.openLink(in: "[[", caret: 2)! == (0, ""))
    #expect(CardLinkSyntax.openLink(in: "[[A]] 后面", caret: 8) == nil, "已闭合")
    #expect(CardLinkSyntax.openLink(in: "[[A\nB", caret: 5) == nil, "跨行不算")
    #expect(CardLinkSyntax.openLink(in: "abc", caret: 3) == nil)
  }

  @Test func completionEditSwallowsClosingBrackets() throws {
    let e = try #require(CardLinkSyntax.completionEdit("输出倒逼输入", in: "x [[输]] y", start: 2, caret: 5))
    #expect(e.range == NSRange(location: 2, length: 5))
    #expect(e.text == "[[输出倒逼输入]]")
    let plain = try #require(CardLinkSyntax.completionEdit("T", in: "[[t", start: 0, caret: 3))
    #expect(plain.range == NSRange(location: 0, length: 3))
  }

  @Test func suggestionsPreferPrefixMatches() {
    let cards = [CardRef(id: 1, title: "主动回忆"), CardRef(id: 2, title: "回忆的方法"), CardRef(id: 3, title: "Recall"), CardRef(id: 4, title: "无关")]
    #expect(CardLinkSyntax.suggestions("回忆", in: cards, excluding: nil).map(\.id) == [2, 1])
    #expect(CardLinkSyntax.suggestions("rec", in: cards, excluding: nil).map(\.id) == [3])
    #expect(CardLinkSyntax.suggestions("", in: cards, excluding: 4, limit: 2).map(\.id) == [1, 2])
  }
}
