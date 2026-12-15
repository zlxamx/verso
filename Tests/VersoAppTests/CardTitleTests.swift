// 卡片标题可不填（CardTitle）：派生规则、isAuto；编辑器里标题跟着正文走、打过标题后不跟、清空后恢复跟随、
// 派生标题撞名加序号、写成卡片时标题为空。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

struct CardTitleRuleTests {
  @Test func firstSentenceWithoutTerminator() {
    #expect(CardTitle.derive(fromBody: "第一句。第二句") == "第一句")
    #expect(CardTitle.derive(fromBody: "Hello world! Next") == "Hello world")
    #expect(CardTitle.derive(fromBody: "问？答") == "问")
    #expect(CardTitle.derive(fromBody: "惊！叹") == "惊")
    #expect(CardTitle.derive(fromBody: "why? because") == "why")
    #expect(CardTitle.derive(fromBody: "前；后") == "前")
    #expect(CardTitle.derive(fromBody: "a; b") == "a")
    #expect(CardTitle.derive(fromBody: "第一行\n第二行") == "第一行")
    #expect(CardTitle.derive(fromBody: "第一行\r\n第二行") == "第一行")
    #expect(CardTitle.derive(fromBody: "英文句点. 不算句末") == "英文句点. 不算句末")
  }

  @Test func linksAndBrackets() {
    #expect(CardTitle.derive(fromBody: "[[输出倒逼输入]] 说的是 [这个]") == "输出倒逼输入 说的是 这个")
    #expect(CardTitle.derive(fromBody: "a]]b[[c") == "abc")
  }

  @Test func leadingMarkdownMarks() {
    #expect(CardTitle.derive(fromBody: "# 标题") == "标题")
    #expect(CardTitle.derive(fromBody: "### 三级") == "三级")
    #expect(CardTitle.derive(fromBody: "> 引用") == "引用")
    #expect(CardTitle.derive(fromBody: "- 列表") == "列表")
    #expect(CardTitle.derive(fromBody: "* 星号") == "星号")
    #expect(CardTitle.derive(fromBody: "+ 加号") == "加号")
    #expect(CardTitle.derive(fromBody: "1. 第一点") == "第一点")
    #expect(CardTitle.derive(fromBody: "12) 第十二") == "第十二")
    #expect(CardTitle.derive(fromBody: "> - 引用里的列表") == "引用里的列表")
    #expect(CardTitle.derive(fromBody: "- [ ] 待办") == "待办")
    #expect(CardTitle.derive(fromBody: "-5 度") == "-5 度", "列表标记后面要有空格")
    #expect(CardTitle.derive(fromBody: "1.5 倍") == "1.5 倍")
    #expect(CardTitle.derive(fromBody: "正文里 # 不算") == "正文里 # 不算")
  }

  @Test func whitespaceAndTruncation() {
    #expect(CardTitle.derive(fromBody: "  多   个\t空白  ") == "多 个 空白")
    let forty = String(repeating: "字", count: 40)
    #expect(CardTitle.derive(fromBody: forty) == forty)
    #expect(CardTitle.derive(fromBody: forty + "多") == forty + "…")
    #expect(CardTitle.derive(fromBody: String(repeating: "a", count: 39) + " bcd") == String(repeating: "a", count: 39) + "…", "截断处的空格去掉")
  }

  @Test func emptyGivesNilAndBlankSentencesAreSkipped() {
    #expect(CardTitle.derive(fromBody: "") == nil)
    #expect(CardTitle.derive(fromBody: "  \n\n\t") == nil)
    #expect(CardTitle.derive(fromBody: "。！？") == nil)
    #expect(CardTitle.derive(fromBody: "[[]]") == nil)
    #expect(CardTitle.derive(fromBody: "#") == nil)
    #expect(CardTitle.derive(fromBody: "\n\n真正的第一句。后面") == "真正的第一句")
    #expect(CardTitle.derive(fromBody: "# \n标题在下一行") == "标题在下一行")
    #expect(CardTitle.base(forBody: " ") == "未命名卡片")
  }

  @Test func numbering() {
    #expect(CardTitle.numbered("想法", 1) == "想法")
    #expect(CardTitle.numbered("想法", 2) == "想法 2")
  }

  @Test func isAuto() {
    #expect(CardTitle.isAuto("未命名卡片", body: "随便什么。"))
    #expect(CardTitle.isAuto("未命名卡片 3", body: ""))
    #expect(CardTitle.isAuto("第一句", body: "第一句。后面"))
    #expect(CardTitle.isAuto("第一句 2", body: "第一句。"))
    #expect(CardTitle.isAuto("第 2", body: "第 2"), "派生出来本身就以数字结尾")
    #expect(!CardTitle.isAuto("别的", body: "第一句。"))
    #expect(!CardTitle.isAuto("任何", body: ""))
    #expect(!CardTitle.isAuto("第一句2", body: "第一句"), "编号前要有空格")
    #expect(!CardTitle.isAuto("未命名卡片甲", body: ""))
  }
}

@MainActor
struct CardTitleFlowTests {
  private func makeStore() -> (NotesStore, FakeNoteService) {
    let svc = FakeNoteService()
    let defaults = UserDefaults(suiteName: "verso.tests.\(UUID().uuidString)")!
    return (NotesStore(service: svc, defaults: defaults), svc)
  }

  private func title(_ svc: FakeNoteService, _ id: Int64) async -> String? { await svc.cardsById[id]?.title }

  @Test func newCardFocusesBodyAndTitleFollowsBody() async throws {
    let (store, svc) = makeStore()
    await store.newCard()
    let id = try #require(store.selectedId)
    #expect(store.titleDraft == "未命名卡片")
    #expect(store.takeFocus(for: id) == .bodyEnd, "光标在正文，不再选中标题")
    store.bodyEdited("今天读到一句话。后面接着写")
    try await Task.sleep(for: .milliseconds(700))
    #expect(await title(svc, id) == "今天读到一句话", "停顿后自动保存，标题跟着第一句")
    #expect(store.titleDraft == "今天读到一句话")
    #expect(store.savedTitle == "今天读到一句话")
    #expect(!store.titleIsDirty)
    store.bodyEdited("换了想法！今天读到一句话。")
    await store.saveCardNow()
    #expect(await title(svc, id) == "换了想法", "⌘S 也跟着改")
    #expect(store.titleDraft == "换了想法")
    store.bodyEdited("")
    await store.saveCardNow()
    #expect(await title(svc, id) == "未命名卡片", "正文删空：回到「未命名卡片」")
  }

  @Test func typedTitleStopsFollowing() async throws {
    let (store, svc) = makeStore()
    await store.newCard()
    let id = try #require(store.selectedId)
    store.titleEdited("我自己起的")
    store.bodyEdited("正文第一句。")
    try await Task.sleep(for: .milliseconds(700))
    #expect(await title(svc, id) == "未命名卡片", "还没提交的标题：正文用已确认的标题存，不派生")
    #expect(store.titleDraft == "我自己起的", "不冲掉正在打的标题")
    await store.commitTitle()
    #expect(await title(svc, id) == "我自己起的")
    store.bodyEdited("又换了第一句。")
    await store.saveCardNow()
    #expect(await title(svc, id) == "我自己起的")
    #expect(await svc.cardsById[id]?.body == "又换了第一句。")
  }

  @Test func clearingTitleDerivesAndRestoresFollowing() async throws {
    let (store, svc) = makeStore()
    let id = await svc.seedCard("手填的", body: "原来的正文。后面")
    await store.showCard(id, editing: true)
    store.bodyEdited("原来的正文。后面还有")
    await store.saveCardNow()
    #expect(await title(svc, id) == "手填的", "不是自动标题：不跟正文")
    store.titleEdited("")
    await store.commitTitle()
    #expect(store.titleProblem == nil, "不报「标题不能为空」")
    #expect(await title(svc, id) == "原来的正文")
    #expect(store.titleDraft == "原来的正文")
    store.bodyEdited("新的第一句。")
    await store.saveCardNow()
    #expect(await title(svc, id) == "新的第一句", "清空提交后又跟着正文走")
    store.bodyEdited("")
    store.titleEdited(" ")
    await store.setCardMode(.preview)
    #expect(store.cardMode == .preview, "清空标题切预览：不留在编辑态")
    #expect(await title(svc, id) == "未命名卡片", "正文也空：未命名卡片")
  }

  @Test func clearedTitleIsDerivedWhenLeavingCard() async throws {
    let (store, svc) = makeStore()
    let id = await svc.seedCard("手填的", body: "正文第一句。")
    let other = await svc.seedCard("别的")
    await store.showCard(id, editing: true)
    store.titleEdited("")
    await store.showCard(other)
    try await Task.sleep(for: .milliseconds(50))
    #expect(await title(svc, id) == "正文第一句")
  }

  @Test func pendingBodyOfAutoTitledCardRenamesWhenLeaving() async throws {
    let (store, svc) = makeStore()
    let other = await svc.seedCard("别的")
    await store.newCard()
    let id = try #require(store.selectedId)
    store.bodyEdited("离开前写的第一句。")
    store.select(other)
    try await Task.sleep(for: .milliseconds(100))
    #expect(await title(svc, id) == "离开前写的第一句")
    #expect(await svc.cardsById[id]?.body == "离开前写的第一句。")
  }

  @Test func derivedTitleCollisionGetsNumber() async throws {
    let (store, svc) = makeStore()
    _ = await svc.seedCard("撞名")
    _ = await svc.seedCard("abc")
    await store.newCard()
    let id = try #require(store.selectedId)
    store.bodyEdited("撞名。后文")
    await store.saveCardNow()
    #expect(await title(svc, id) == "撞名 2")
    #expect(store.titleDraft == "撞名 2")
    store.bodyEdited("撞名。改了后文")
    await store.saveCardNow()
    #expect(await title(svc, id) == "撞名 2", "排除这张自己：编号不往上涨")
    store.bodyEdited("ABC")
    await store.saveCardNow()
    #expect(await title(svc, id) == "ABC 2", "不区分大小写")
  }

  @Test func autosavesQueuedDuringSlowWriteUseLatestBody() async throws {
    let (store, svc) = makeStore()
    await store.newCard()
    let id = try #require(store.selectedId)
    await svc.setWriteDelay(.milliseconds(100))
    store.bodyEdited("一。")
    store.bodyBlurred()
    try await Task.sleep(for: .milliseconds(20))
    store.bodyEdited("二。")
    await store.saveCardNow()
    try await Task.sleep(for: .milliseconds(300))
    #expect(await title(svc, id) == "二")
    #expect(store.savedTitle == "二")
    #expect(store.titleDraft == "二")
  }

  @Test func writeCardWithEmptyTitleDerivesFromBody() async throws {
    let (store, svc) = makeStore()
    _ = await svc.seedCard("想法升级")
    let e1 = await svc.seedExcerpt("原文一")
    let e2 = await svc.seedExcerpt("原文二")
    let e3 = await svc.seedExcerpt("原文三")
    await store.reload()
    let x1 = try #require(store.excerpts.first { $0.id == e1 })
    try await store.writeCard(from: x1, title: "  ", body: "想法升级。展开写")
    #expect(store.titleDraft == "想法升级 2", "派生标题撞名加序号")
    #expect(store.cardDetail?.excerpts.map(\.id) == [e1])
    let x2 = try #require(try? await svc.excerpt(e2))
    try await store.writeCard(from: x2, title: "", body: "")
    #expect(store.titleDraft == "未命名卡片", "正文也空：未命名卡片")
    let x3 = try #require(try? await svc.excerpt(e3))
    await #expect(throws: VersoError.self, "自己填的标题撞名照常报错") {
      try await store.writeCard(from: x3, title: "想法升级", body: "")
    }
  }

  @Test func highlightWriteCardWithEmptyTitle() async throws {
    let svc = FakeNoteService()
    let e = await svc.seedExcerpt("原文")
    let rn = ReaderNotesStore(service: svc)
    rn.highlightClicked(e, rect: ReaderBridge.Rect(x: 0, y: 0, width: 10, height: 10))
    for _ in 0..<50 where rn.highlight == nil { try await Task.sleep(for: .milliseconds(10)) }
    try await rn.writeCardFromHighlight(title: "", body: "> 引用开头的想法；后半句")
    #expect(await svc.cardsById.values.map(\.title) == ["引用开头的想法"])
  }
}
