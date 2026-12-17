// N4-02 连读的 store 流程（FakeNoteService）：提示条的出现与文字、打开连读页（顺序、序号、经由、第一条摘录）、
// 继续展开、退出、连读页里点双链跳到普通页面（进返回栈）、换卡片 / 换分段时连读页关掉。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct ChainStoreTests {
  private func makeStore() -> (NotesStore, FakeNoteService) {
    let svc = FakeNoteService()
    let defaults = UserDefaults(suiteName: "verso.tests.\(UUID().uuidString)")!
    return (NotesStore(service: svc, defaults: defaults), svc)
  }

  /// A → B → C，A → D；E 不链任何卡片
  private func seed(_ svc: FakeNoteService) async -> (a: Int64, b: Int64, c: Int64, d: Int64, e: Int64) {
    let a = await svc.seedCard("用自己的话复述，才算真的懂", body: "先 [[主动回忆]]，再 [[输出倒逼输入]]，还有 [[没写的卡]]")
    let b = await svc.seedCard("主动回忆", body: "见 [[间隔重复]]，以及回到 [[用自己的话复述，才算真的懂]]")
    let c = await svc.seedCard("间隔重复", body: "末端")
    let d = await svc.seedCard("输出倒逼输入", body: "`[[间隔重复]]` 代码里的不算")
    let e = await svc.seedCard("孤立的卡", body: "没有链接")
    return (a, b, c, d, e)
  }

  @Test func promptBarShowsCountAndShortNames() async throws {
    let (store, svc) = makeStore()
    let ids = await seed(svc)
    await store.showCard(ids.a)
    let p = try #require(store.chainPreview)
    #expect(p.cardId == ids.a)
    #expect(p.total == 4)
    #expect(p.names == ["主动回忆", "间隔重复", "输出倒逼输入"])
    #expect(p.route == "主动回忆 → 间隔重复 → 输出倒逼输入")
    // 只能展开出自己：没有提示条
    await store.showCard(ids.e)
    #expect(store.chainPreview == nil)
    await store.showCard(ids.c)
    #expect(store.chainPreview == nil)
  }

  @Test func openChainOrdersDepthFirstWithIndexViaAndFirstExcerpt() async throws {
    let (store, svc) = makeStore()
    let ids = await seed(svc)
    let x1 = await svc.seedExcerpt("第一条")
    let x2 = await svc.seedExcerpt("第二条")
    try await svc.link(excerptId: x1, cardId: ids.b)
    try await svc.link(excerptId: x2, cardId: ids.b)
    await store.showCard(ids.a)
    await store.openChain()
    let chain = try #require(store.chain)
    #expect(chain.startId == ids.a)
    #expect(chain.startTitle == "用自己的话复述，才算真的懂")
    #expect(chain.sections.map(\.id) == [ids.a, ids.b, ids.c, ids.d])
    #expect(chain.sections.map(\.index) == [1, 2, 3, 4])
    #expect(chain.sections.map(\.depth) == [0, 1, 2, 1])
    #expect(chain.sections.map(\.viaTitle) == [nil, "用自己的话复述，才算真的懂", "主动回忆", "用自己的话复述，才算真的懂"])
    #expect(chain.sections[1].firstExcerpt?.id == x1)
    #expect(chain.sections[1].moreExcerpts == 1)
    #expect(chain.total == 4 && chain.hidden == 0)
    #expect(!store.hasOpenCard, "连读页开着时 ⌘E 不切换下面那张卡片")
    store.exitChain()
    #expect(store.chain == nil)
    #expect(store.selectedId == ids.a)
    #expect(store.hasOpenCard)
  }

  @Test func continueChainAppendsNextBatch() async throws {
    let (store, svc) = makeStore()
    var titles: [String] = []
    for i in 1...15 { titles.append("卡 \(i)") }
    let start = await svc.seedCard("起点", body: titles.map { "[[\($0)]]" }.joined(separator: " "))
    for t in titles { await svc.seedCard(t, body: "") }
    await store.showCard(start)
    #expect(store.chainPreview?.total == 16)
    #expect(store.chainPreview?.route == "卡 1 → 卡 2 → 卡 3 …")
    await store.openChain()
    #expect(store.chain?.sections.count == 12)
    #expect(store.chain?.hidden == 4)
    let firstBatch = store.chain?.sections.map(\.id)
    await store.continueChain()
    let chain = try #require(store.chain)
    #expect(chain.sections.count == 16)
    #expect(Array(chain.sections.prefix(12).map(\.id)) == firstBatch, "已经读到的顺序不变")
    #expect(chain.sections.last?.index == 16)
    #expect(chain.sections.last?.title == "卡 15")
    #expect(chain.hidden == 0)
  }

  @Test func linkInChainOpensNormalCardPageWithBackStack() async throws {
    let (store, svc) = makeStore()
    let ids = await seed(svc)
    await store.showCard(ids.a)
    await store.openChain()
    #expect(store.openChainLink(CardLinkSyntax.url(.card(ids.c))))
    #expect(store.chain == nil)
    for _ in 0..<50 where store.selectedId != ids.c { try await Task.sleep(for: .milliseconds(10)) }
    #expect(store.selectedId == ids.c)
    #expect(store.cardDetail?.id == ids.c)
    #expect(store.backStack == [ids.a])
    #expect(!store.openChainLink(URL(string: "https://example.com")!), "普通网址交给系统")
  }

  @Test func navigatingAwayClosesChain() async throws {
    let (store, svc) = makeStore()
    let ids = await seed(svc)
    await store.showCard(ids.a)
    await store.openChain()
    #expect(store.chain != nil)
    store.select(ids.e)
    #expect(store.chain == nil)
    await store.showCard(ids.a)
    await store.openChain()
    await store.setSegment(.excerpts)
    #expect(store.chain == nil)
  }

  @Test func openChainSavesPendingEditsFirst() async throws {
    let (store, svc) = makeStore()
    let ids = await seed(svc)
    await store.showCard(ids.c, editing: true)
    store.bodyEdited("现在链到 [[孤立的卡]]")
    await store.openChain()
    #expect(await svc.cardsById[ids.c]?.body == "现在链到 [[孤立的卡]]", "打开连读前先存掉排队的正文")
    #expect(store.chain?.sections.map(\.id) == [ids.c, ids.e])
  }
}
