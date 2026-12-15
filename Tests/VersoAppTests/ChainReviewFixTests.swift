// N4 Gemini 审查修复：连读的请求序号（#2）、连读时 ⌘S 不可用（#6）、连读期间删卡片（#7）、链回起点（#12）、
// 提示条不必读全部卡片与出链缓存（#3）、截断片段的方括号（#11）、连读页「当前读到的那张」（#5）、「我的想法」组字时的占位（#1）。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct ChainReviewFixTests {
  private func makeStore() -> (NotesStore, FakeNoteService) {
    let svc = FakeNoteService()
    let defaults = UserDefaults(suiteName: "verso.tests.\(UUID().uuidString)")!
    return (NotesStore(service: svc, defaults: defaults), svc)
  }

  /// A → B → C，A → D
  private func seed(_ svc: FakeNoteService) async -> (a: Int64, b: Int64, c: Int64, d: Int64) {
    let a = await svc.seedCard("起点", body: "先 [[乙]]，再 [[丁]]")
    let b = await svc.seedCard("乙", body: "见 [[丙]]")
    let c = await svc.seedCard("丙", body: "末端")
    let d = await svc.seedCard("丁", body: "末端")
    return (a, b, c, d)
  }

  // MARK: - #2 请求序号

  @Test("打开连读还没回来就退出了：回来后不再把连读页打开")
  func exitWhileOpeningWins() async throws {
    let (store, svc) = makeStore()
    let ids = await seed(svc)
    await store.showCard(ids.a)
    await svc.setReadDelay(.milliseconds(80))
    let opening = Task { await store.openChain() }
    try await Task.sleep(for: .milliseconds(20))
    store.exitChain()
    await opening.value
    #expect(store.chain == nil)
  }

  @Test("连点两次「连读 →」：只按最后一次打开，先回来的那次作废")
  func doubleOpenKeepsLast() async throws {
    let (store, svc) = makeStore()
    let ids = await seed(svc)
    await store.showCard(ids.a)
    await svc.setReadDelay(.milliseconds(300))
    let before = store.chainOpenSeq
    let first = Task { await store.openChain() }
    // 等第一次、第二次都真的发出请求再等结果（不靠固定睡眠，满载跑整套测试时也稳定）
    while store.chainOpenSeq == before { await Task.yield() }
    let second = Task { await store.openChain() }
    while store.chainOpenSeq == before + 1 { await Task.yield() }
    // 两次谁先回来取决于计时器调度：不检查中间状态，只检查最后只按第二次的序号上屏、结果正确
    await first.value
    await second.value
    #expect(store.chainOpenSeq == before + 2)
    #expect(store.chain?.sections.map(\.id) == [ids.a, ids.b, ids.c, ids.d])
  }

  @Test("换到别的卡片再换回来：之前发出的打开作废")
  func reselectCancelsOpen() async throws {
    let (store, svc) = makeStore()
    let ids = await seed(svc)
    await store.showCard(ids.a)
    await svc.setReadDelay(.milliseconds(80))
    let before = store.chainOpenSeq
    let opening = Task { await store.openChain() }
    while store.chainOpenSeq == before { await Task.yield() }
    store.select(ids.c)
    store.select(ids.a)
    await opening.value
    #expect(store.chain == nil)
  }

  // MARK: - #6

  @Test("从编辑态打开连读：编辑器看不见，⌘S 不可用；退出后恢复")
  func editingHiddenWhileChainOpen() async throws {
    let (store, svc) = makeStore()
    let ids = await seed(svc)
    await store.showCard(ids.a, editing: true)
    #expect(store.isEditingCard)
    await store.openChain()
    #expect(store.chain != nil)
    #expect(!store.isEditingCard)
    store.exitChain()
    #expect(store.isEditingCard)
  }

  // MARK: - #7 连读期间删卡片

  @Test("还没展开的卡片被删了再继续展开：序号接着排，张数不算删掉的")
  func deletedHiddenCardKeepsNumbering() async throws {
    let (store, svc) = makeStore()
    let titles = (1...15).map { "卡 \($0)" }
    let start = await svc.seedCard("起点", body: titles.map { "[[\($0)]]" }.joined(separator: " "))
    var ids: [Int64] = []
    for t in titles { ids.append(await svc.seedCard(t, body: "")) }
    await store.showCard(start)
    await store.openChain()
    #expect(store.chain?.sections.count == 12)
    #expect(store.chain?.total == 16)
    try await svc.deleteCard(ids[13])
    await store.continueChain()
    let chain = try #require(store.chain)
    #expect(chain.sections.count == 15)
    #expect(chain.sections.map(\.index) == Array(1...15))
    #expect(chain.total == 15)
    #expect(chain.hidden == 0)
  }

  @Test("起点卡片已经删了：不打开连读页")
  func deletedStartDoesNotOpen() async throws {
    let (store, svc) = makeStore()
    let ids = await seed(svc)
    await store.showCard(ids.a)
    try await svc.deleteCard(ids.a)
    await store.openChain()
    #expect(store.chain == nil)
  }

  // MARK: - #12

  @Test("连读页里点链回起点的双链：退出连读，回到起点，不进返回栈")
  func linkBackToStartDoesNotPushItself() async throws {
    let (store, svc) = makeStore()
    let a = await svc.seedCard("甲", body: "[[乙]]")
    _ = await svc.seedCard("乙", body: "回到 [[甲]]")
    await store.showCard(a)
    await store.openChain()
    #expect(store.openChainLink(CardLinkSyntax.url(.card(a))))
    #expect(store.chain == nil)
    for _ in 0..<20 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(store.selectedId == a)
    #expect(store.backStack.isEmpty)
  }

  // MARK: - #3

  @Test("正文里没有 [[ 的卡片：不读全部卡片，也没有提示条")
  func noLinksSkipsAllCards() async throws {
    let (store, svc) = makeStore()
    let ids = await seed(svc)
    await store.showCard(ids.c)
    #expect(store.chainPreview == nil)
    #expect(!(await svc.calls).contains("allCards"))
    await store.showCard(ids.a)
    #expect(store.chainPreview?.total == 4)
    #expect((await svc.calls).contains("allCards"))
  }

  @Test("出链缓存：正文没变不再解析；改了正文只解析那一张；改标题不用重新解析也能解析到")
  func linkIndexCachesByBody() async {
    let index = CardChainIndex()
    var cards = [
      Card(id: 1, title: "甲", body: "[[乙]] 和 `[[丙]]`", createdAt: 0, updatedAt: 0),
      Card(id: 2, title: "乙", body: "[[新名字]]", createdAt: 0, updatedAt: 0),
      Card(id: 3, title: "丙", body: "", createdAt: 0, updatedAt: 0),
    ]
    #expect(await index.links(of: cards) == [1: [2], 2: [], 3: []])
    #expect(await index.parsed == 3)
    #expect(await index.links(of: cards) == CardChain.links(of: cards))
    #expect(await index.parsed == 3)
    cards[0].body = "[[丙]]"
    #expect(await index.links(of: cards) == [1: [3], 2: [], 3: []])
    #expect(await index.parsed == 4)
    cards[2].title = "新名字"
    #expect(await index.links(of: cards) == [1: [], 2: [3], 3: []])
    #expect(await index.parsed == 4)
  }

  // MARK: - #11

  @Test("截断片段：去掉截断留下的半个链接，代码里成对的 [[ ]] 不动")
  func plainSnippetTrimsOnlyBrokenLinks() {
    #expect(CardLinkSyntax.plainSnippet("见 [[主动回忆]] 和 [[输出倒") == "见 主动回忆 和 输出倒")
    #expect(CardLinkSyntax.plainSnippet("见 [[主动回忆]") == "见 主动回忆")
    #expect(CardLinkSyntax.plainSnippet("…题]] 和 [[本卡]] 一起…") == "…题 和 本卡 一起…")
    #expect(CardLinkSyntax.plainSnippet("…[题]] 和 [[本卡]]") == "…题 和 本卡")
    #expect(CardLinkSyntax.plainSnippet("…讲过 [[乙]…") == "…讲过 乙…")
    #expect(CardLinkSyntax.plainSnippet("代码 `a[[0]]` 照旧") == "代码 `a[[0]]` 照旧")
    #expect(CardLinkSyntax.plainSnippet("没有链接") == "没有链接")
  }

  @Test("卡片列表摘要用同一套清理")
  func cardRowPreviewKeepsCode() {
    let s = CardSummary(id: 1, title: "t", bodyPreview: "`x[[0]]` 见 [[乙]] 与 [[丙", excerptCount: 0, linkCount: 0, createdAt: 0, updatedAt: 0)
    #expect(CardRowModel(s, now: 0).preview == "`x[[0]]` 见 乙 与 丙")
  }

  // MARK: - #5 连读页「当前读到的那张」

  @Test("当前读到的那张：顶部 120pt 以内最后一张；滚到底时矮的末尾卡片也能当前；点过的还在视口里就是它")
  func scrollSpy() {
    let ids: [Int64] = [1, 2, 3]
    let spy = ChainScrollSpy()
    spy.viewport = 700
    // 还在顶部
    spy.content = CGRect(x: 0, y: 0, width: 640, height: 2000)
    spy.offsets = [1: 40, 2: 900, 3: 1700]
    #expect(spy.current(ids) == 1)
    // 往下滚了一些
    spy.content = CGRect(x: 0, y: -850, width: 640, height: 2000)
    spy.offsets = [1: -810, 2: 50, 3: 850]
    #expect(spy.current(ids) == 2)
    // 滚到底：第 3 张顶不到 120pt，也算当前
    spy.content = CGRect(x: 0, y: -1300, width: 640, height: 2000)
    spy.offsets = [1: -1260, 2: -400, 3: 400]
    #expect(spy.current(ids) == 3)
    // 在底部点了第 2 张（滚不动了，它还在视口里）：就是它
    spy.offsets = [1: -1260, 2: -400 + 450, 3: 400]
    spy.picked = 2
    #expect(spy.current(ids) == 2)
    // 从底部往上滚开：忘掉点过的那张，回到按位置算
    spy.content = CGRect(x: 0, y: -1000, width: 640, height: 2000)
    spy.offsets = [1: -960, 2: 100, 3: 700]
    #expect(spy.current(ids) == 2)
    #expect(spy.picked == nil)
  }

  @Test("整篇不用滚：点哪张就是哪张，没点过是第一张")
  func scrollSpyShortChain() {
    let spy = ChainScrollSpy()
    spy.viewport = 700
    spy.content = CGRect(x: 0, y: 0, width: 640, height: 600)
    spy.offsets = [1: 40, 2: 300]
    #expect(spy.current([1, 2]) == 1)
    spy.picked = 2
    #expect(spy.current([1, 2]) == 2)
  }

  // MARK: - #1

  @Test("「我的想法」：输入法组字时不显示占位；换摘录时组字状态复位")
  func notePlaceholderHiddenWhileComposing() async throws {
    let (store, svc) = makeStore()
    let x1 = await svc.seedExcerpt("一")
    let x2 = await svc.seedExcerpt("二")
    await store.reload()
    store.select(x1)
    #expect(store.showsNotePlaceholder)
    store.noteComposing = true
    #expect(!store.showsNotePlaceholder)
    store.select(x2)
    #expect(!store.noteComposing)
    #expect(store.showsNotePlaceholder)
  }
}
