// Phase 2 Gemini 审查修复（N2-fix）：离开卡片时的保存不被下一张顶掉、卡片写入排队、改名不重复提交、删除失败后照常编辑、
// 点已删卡片的双链、切预览失败不记偏好、「已自动保存」重置；以及 [[ ]] 规则的行内代码、跨行、补全边界。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct CardReviewFixTests {
  private func makeStore() -> (NotesStore, FakeNoteService, UserDefaults) {
    let svc = FakeNoteService()
    let defaults = UserDefaults(suiteName: "verso.tests.\(UUID().uuidString)")!
    return (NotesStore(service: svc, defaults: defaults), svc, defaults)
  }

  private func saves(_ svc: FakeNoteService) async -> Int { await svc.calls.filter { $0 == "saveCard" }.count }

  /// #3：离开 A 后马上编辑 B——A 排队的正文不会被 B 的自动保存顶掉
  @Test func leavingCardKeepsItsPendingBodyWhenNextCardIsEditedAtOnce() async throws {
    let (store, svc, _) = makeStore()
    let a = await svc.seedCard("A", body: "a")
    let b = await svc.seedCard("B", body: "b")
    await store.showCard(a, editing: true)
    store.bodyEdited("A 离开前写的")
    await store.showCard(b, editing: true)
    store.bodyEdited("B 新写的")
    try await Task.sleep(for: .milliseconds(700))
    #expect(await svc.cardsById[a]?.body == "A 离开前写的")
    #expect(await svc.cardsById[b]?.body == "B 新写的")
    #expect(await svc.cardsById[a]?.title == "A")
  }

  /// #3：离开时标题和正文都改了：合成一次保存
  @Test func leavingWithRenameAndBodySavesOnce() async throws {
    let (store, svc, _) = makeStore()
    let a = await svc.seedCard("A", body: "a")
    let b = await svc.seedCard("B")
    await store.showCard(a, editing: true)
    store.titleEdited("A2")
    store.bodyEdited("新正文")
    await store.showCard(b)
    try await Task.sleep(for: .milliseconds(50))
    #expect(await svc.cardsById[a]?.title == "A2")
    #expect(await svc.cardsById[a]?.body == "新正文")
    #expect(await saves(svc) == 1)
  }

  /// #3：读下一张卡片前先等离开的那张写完（改名会改写别的卡片里的 [[旧标题]]）
  @Test func nextCardIsReadAfterLeavingSaveFinishes() async throws {
    let (store, svc, _) = makeStore()
    let a = await svc.seedCard("A")
    let b = await svc.seedCard("B")
    await store.showCard(a, editing: true)
    await svc.setWriteDelay(.milliseconds(150))
    store.titleEdited("A 改名")
    await store.showCard(b)
    #expect(await svc.cardsById[a]?.title == "A 改名", "showCard 返回时离开的保存已写完")
    #expect(store.cardDetail?.id == b)
  }

  /// #4：回车提交后失焦又提交一次：同一个标题只存一次
  @Test func committingSameTitleTwiceSavesOnce() async throws {
    let (store, svc, _) = makeStore()
    let a = await svc.seedCard("A")
    await store.showCard(a, editing: true)
    await svc.setWriteDelay(.milliseconds(100))
    store.titleEdited("A2")
    async let first: Void = store.commitTitle()
    async let second: Void = store.commitTitle()
    _ = await (first, second)
    #expect(await saves(svc) == 1)
    #expect(store.savedTitle == "A2")
  }

  /// #4：改名还在写的时候正文自动保存了：排在改名之后、用新标题，不会把标题改回去
  @Test func autosaveDuringSlowRenameKeepsNewTitle() async throws {
    let (store, svc, _) = makeStore()
    let a = await svc.seedCard("A", body: "a")
    await store.showCard(a, editing: true)
    await svc.setWriteDelay(.milliseconds(300))
    store.titleEdited("新标题")
    let commit = Task { await store.commitTitle() }
    try await Task.sleep(for: .milliseconds(20))
    store.bodyEdited("改名期间写的")
    await store.cardSaver.flush()
    await commit.value
    #expect(await svc.cardsById[a]?.title == "新标题")
    #expect(await svc.cardsById[a]?.body == "改名期间写的")
    #expect(store.savedTitle == "新标题")
    #expect(!store.titleIsDirty)
  }

  /// #12：删卡片失败：还在编辑这张，后面的改动照常保存
  @Test func failedDeleteKeepsEditing() async throws {
    let (store, svc, _) = makeStore()
    let a = await svc.seedCard("A", body: "a")
    await store.showCard(a, editing: true)
    store.bodyEdited("删之前写的")
    await svc.setFailDeletes(true)
    store.requestDelete(try #require(store.cardDetail))
    await store.confirmDelete()
    #expect(store.editingCardId == a)
    try await Task.sleep(for: .milliseconds(700))
    #expect(await svc.cardsById[a]?.body == "删之前写的", "作废的保存重新排上")
    store.bodyEdited("删除失败后写的")
    await store.saveCardNow()
    #expect(await svc.cardsById[a]?.body == "删除失败后写的")
  }

  @Test func successfulDeleteDropsPendingSave() async throws {
    let (store, svc, _) = makeStore()
    let a = await svc.seedCard("A", body: "a")
    _ = await svc.seedCard("B")
    await store.showCard(a, editing: true)
    store.bodyEdited("不用存了")
    store.requestDelete(try #require(store.cardDetail))
    await store.confirmDelete()
    try await Task.sleep(for: .milliseconds(700))
    #expect(await svc.cardsById[a] == nil)
    #expect(await saves(svc) == 0)
  }

  /// #10：点指向已删卡片的双链：留在当前卡片；返回时跳过和当前相同的那张
  @Test func followingDeletedCardStaysAndBackSkipsCurrent() async throws {
    let (store, svc, _) = makeStore()
    let a = await svc.seedCard("A")
    let b = await svc.seedCard("B")
    await store.showCard(a)
    try await svc.deleteCard(b)
    await store.followLink(to: b)
    #expect(store.selectedId == a)
    #expect(store.cardDetail?.id == a)
    #expect(store.backStack.isEmpty)
    let c = await svc.seedCard("C")
    await store.followLink(to: c)
    await store.followLink(to: a)
    #expect(store.backStack == [a, c])
    try await svc.deleteCard(c)
    await store.reload()
    await store.goBack()
    #expect(store.selectedId == a)
    #expect(store.backStack.isEmpty, "c 已删，a 就是当前这张：都跳过")
  }

  /// #11：切预览因撞名失败：不记成偏好
  @Test func failedSwitchToPreviewDoesNotChangePreference() async throws {
    let (store, svc, defaults) = makeStore()
    _ = await svc.seedCard("已有")
    let a = await svc.seedCard("A")
    await store.showCard(a)
    await store.setCardMode(.edit)
    store.titleEdited("已有")
    await store.setCardMode(.preview)
    #expect(store.cardMode == .edit)
    #expect(defaults.string(forKey: NotesStore.cardModeKey) == "edit")
  }

  /// #14：保存过以后再改：「已自动保存」变回「正在编辑」
  @Test func savedFlagResetsOnNewEdits() async throws {
    let (store, svc, _) = makeStore()
    let a = await svc.seedCard("A")
    await store.showCard(a, editing: true)
    store.bodyEdited("x")
    await store.saveCardNow()
    #expect(store.cardSaved)
    store.bodyEdited("xy")
    #expect(!store.cardSaved)
    await store.saveCardNow()
    store.titleEdited("A2")
    #expect(!store.cardSaved)
  }

  /// #9：补全的「新建」按全部卡片判断（含自己）
  @Test func exactTitleChecksAllCards() async throws {
    let (store, svc, _) = makeStore()
    let a = await svc.seedCard("自己")
    for i in 1...7 { _ = await svc.seedCard("同前缀 \(i)") }
    _ = await svc.seedCard("同前缀")
    await store.showCard(a, editing: true)
    await store.loadCardRefs()
    #expect(store.linkTitleExists("自己"))
    #expect(store.linkTitleExists("同前缀"))
    #expect(store.linkSuggestions("同前缀").first?.title == "同前缀", "同名的排第一")
    #expect(!store.linkTitleExists("没有的"))
    #expect(LinkCompletion.showsCreate("自己", exists: true) == false)
  }
}

struct CardLinkSyntaxReviewTests {
  /// #6：行内代码里的 [[ ]] 不改写；跨行的不算双链
  @Test func previewSkipsCodeSpansAndCrossLineLinks() {
    let links = [CardRef(id: 1, title: "卡片")]
    #expect(CardLinkSyntax.previewInline("输入 `[[卡片]]` 触发补全", links: links) == "输入 `[[卡片]]` 触发补全")
    #expect(CardLinkSyntax.previewInline("arr``[[0]]``，见 [[卡片]]", links: links) == "arr``[[0]]``，见 [卡片](verso-card://1)")
    #expect(CardLinkSyntax.previewInline("单个 ` 反引号，见 [[卡片]]", links: links) == "单个 ` 反引号，见 [卡片](verso-card://1)")
    #expect(CardLinkSyntax.previewInline("[[第一行\n第二行]]", links: links) == "[[第一行\n第二行]]")
    #expect(CardLinkSyntax.titles(in: "[[a\r\nb]] [[c]]") == ["c"])
  }

  @Test func codeSpansFollowCommonMark() {
    func spans(_ s: String) -> [String] { CardLinkSyntax.codeSpans(in: s).map { String(s[$0]) } }
    #expect(spans("a `b` c ``d`e`` f") == ["`b`", "``d`e``"])
    #expect(spans("```x``` y") == ["```x```"])
    #expect(spans("只有 ` 一个") == [])
    #expect(spans("\\`不是 `代码`") == ["`代码`"])
  }

  /// #2：光标被移到 [[ 之前、超出正文：不给替换范围
  @Test func completionEditRejectsMovedCaret() {
    #expect(CardLinkSyntax.completionEdit("T", in: "ab [[t", start: 3, caret: 1) == nil)
    #expect(CardLinkSyntax.completionEdit("T", in: "ab [[t", start: 3, caret: 4) == nil)
    #expect(CardLinkSyntax.completionEdit("T", in: "ab", start: 0, caret: 9) == nil)
  }
}
