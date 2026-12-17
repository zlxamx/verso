// N6-01 卡片 #标签（设计方案 §4.10）：解析规则（同 Obsidian）、搜索词拆分与层级匹配、预览改写、编辑时补全、
// 全库标签缓存，以及 store 里的补全候选、点标签筛选。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

struct CardTagSyntaxTests {
  private func tags(_ s: String) -> [String] { CardTagSyntax.tags(in: s) }

  @Test func basicChineseAndEnglish() {
    #expect(tags("#AI") == ["AI"])
    #expect(tags("今天读完 #读书 和 #AI") == ["读书", "AI"])
    #expect(tags("#读书\n#写作") == ["读书", "写作"])
    #expect(tags("#reading_list #to-do #v2") == ["reading_list", "to-do", "v2"])
    #expect(tags("#日本語 #한국어 #café") == ["日本語", "한국어", "café"])
  }

  @Test func headingIsNotTag() {
    #expect(tags("# 标题") == [])
    #expect(tags("## 二级标题") == [])
    #expect(tags("##双井号") == [], "第二个 # 前面不是空白")
    #expect(tags("#") == [])
    #expect(tags("# ") == [])
  }

  @Test func mustFollowLineStartOrWhitespace() {
    #expect(tags("C# 语言") == [])
    #expect(tags("见 https://a.com/page#section") == [])
    #expect(tags("读完#读书") == [], "同 Obsidian：# 前面要有空白")
    #expect(tags("（#读书）") == [])
    #expect(tags(##"\#不是标签"##) == [])
    #expect(tags("全角空格　#读书") == ["读书"])
    #expect(tags("制表\t#读书") == ["读书"])
    #expect(tags("> #引用里") == ["引用里"])
    #expect(tags("- #列表里") == ["列表里"])
  }

  @Test func endsAtWhitespaceOrPunctuation() {
    #expect(tags("#读书，然后") == ["读书"])
    #expect(tags("#读书。") == ["读书"])
    #expect(tags("#AI, #ML.") == ["AI", "ML"])
    #expect(tags("#读书、#写作") == ["读书"], "、后面的 # 前面不是空白")
    #expect(tags("#读书！") == ["读书"])
    #expect(tags("#读书🙂") == ["读书"])
    #expect(tags("#a#b") == ["a"])
    #expect(tags("#读书(认知)") == ["读书"])
  }

  @Test func hierarchy() {
    #expect(tags("#读书/认知科学") == ["读书/认知科学"])
    #expect(tags("#读书/") == ["读书"], "末尾的 / 不算")
    #expect(tags("#读书//") == ["读书"])
    #expect(tags("#/开头") == [])
    let occ = CardTagSyntax.occurrences(in: "x #读书/ y")
    #expect(occ.count == 1)
    #expect(occ.first.map { String("x #读书/ y"[$0.range]) } == "#读书")
  }

  @Test func pureNumbersAreNotTags() {
    #expect(tags("#1") == [])
    #expect(tags("第 #2024 号") == [])
    #expect(tags("#2026/12") == [])
    #expect(tags("#１２") == [], "全角数字也是数字")
    #expect(tags("#一 #三体") == ["一", "三体"], "汉字数字不算数字")
    #expect(tags("#1984年") == ["1984年"])
    #expect(tags("#v1") == ["v1"])
    #expect(tags("#2026-12") == ["2026-12"], "同 Obsidian：有一个非数字字符就算")
  }

  @Test func inlineCodeIsIgnored() {
    #expect(tags("`#include` 和 #真的") == ["真的"])
    #expect(tags("``a #b ` c`` #d") == ["d"])
    #expect(tags("`没闭合 #算") == ["算"], "配不上的反引号按普通文字")
    #expect(tags("`跨\n行 #不算` #算") == ["算"], "段落里的行内代码可以跨行")
  }

  @Test func fencedCodeIsIgnored() {
    let body = """
      #前面
      ```swift
      #if DEBUG
      #warning 不算
      ```
      #后面
      ~~~~
      #也不算
      ~~~
      #还在围栏里
      ~~~~
      #最后
      """
    #expect(tags(body) == ["前面", "后面", "最后"])
    #expect(tags("```\n#没收尾的围栏") == [])
    #expect(tags("    ```\n#缩进四格不是围栏") == ["缩进四格不是围栏"])
  }

  @Test func wikiLinksAreIgnored() {
    #expect(tags("[[卡片 #小节]] #外面") == ["外面"])
    #expect(tags("[[#开头]]") == [])
  }

  @Test func caseInsensitiveDedupeKeepsFirstSpelling() {
    #expect(tags("#AI #ai #Ai") == ["AI"])
    #expect(tags("#ai\n#AI") == ["ai"])
    #expect(tags("#Élan #élan") == ["Élan", "élan"], "只折叠 ASCII")
  }

  @Test func crlfBodies() {
    #expect(tags("#一\r\n#二\r\n```\r\n#三\r\n```\r\n#四") == ["一", "二", "四"])
  }

  @Test func queryParsing() {
    #expect(CardTagSyntax.parseQuery("#AI").tags == ["AI"])
    #expect(CardTagSyntax.parseQuery("#AI").text == "")
    let q = CardTagSyntax.parseQuery("  学习 #读书  方法 #AI ")
    #expect(q.tags == ["读书", "AI"])
    #expect(q.text == "学习 方法")
    #expect(CardTagSyntax.parseQuery("#1").tags == [], "纯数字按普通文字搜")
    #expect(CardTagSyntax.parseQuery("#1").text == "#1")
    #expect(CardTagSyntax.parseQuery("#").text == "#")
    #expect(CardTagSyntax.parseQuery("#AI,").tags == [], "整个词是标签才算")
    #expect(CardTagSyntax.parseQuery("#读书/认知").tags == ["读书/认知"])
  }

  @Test func hierarchicalMatching() {
    #expect(CardTagSyntax.matches(["读书/认知科学"], filter: "读书"))
    #expect(CardTagSyntax.matches(["读书"], filter: "读书"))
    #expect(CardTagSyntax.matches(["AI"], filter: "ai"))
    #expect(!CardTagSyntax.matches(["读书会"], filter: "读书"), "不是下级")
    #expect(!CardTagSyntax.matches(["读书"], filter: "读书/认知科学"))
    #expect(CardTagSyntax.matches(["读书/认知科学/记忆"], filter: "读书/认知科学"))
    #expect(CardTagSyntax.matchesAll("#读书/认知 #AI", filters: ["读书", "ai"]))
    #expect(!CardTagSyntax.matchesAll("#读书/认知", filters: ["读书", "AI"]))
    #expect(CardTagSyntax.matchesAll("没有标签", filters: []))
    #expect(!CardTagSyntax.matchesAll("`#AI`", filters: ["AI"]), "代码里的不算")
  }

  @Test func previewRewritesTagsOnly() throws {
    let out = CardTagSyntax.previewInline("读 #读书/认知 和 `#code` 还有 [[卡 #x]]")
    #expect(out.hasPrefix("读 [#读书/认知](verso-tag:"))
    #expect(out.hasSuffix(" 和 `#code` 还有 [[卡 #x]]"))
    let url = try #require(URL(string: String(out.split(separator: "(")[1].split(separator: ")")[0])))
    #expect(CardTagSyntax.name(of: url) == "读书/认知")
    #expect(CardTagSyntax.previewInline("没有标签") == "没有标签")
    #expect(CardTagSyntax.previewInline("#a_b_c").contains(#"[#a\_b\_c]"#), "链接文字里的 Markdown 标点按字面")
    #expect(CardTagSyntax.name(of: CardTagSyntax.url("AI/机器 学习")) == nil, "不合规的标签不认")
    #expect(CardTagSyntax.name(of: CardTagSyntax.url("AI/机器学习")) == "AI/机器学习")
    #expect(CardTagSyntax.name(of: URL(string: "verso-card://3")!) == nil)
  }

  @Test func openTagWhileTyping() {
    func open(_ s: String) -> (start: Int, query: String)? { CardTagSyntax.openTag(in: s, caret: (s as NSString).length) }
    #expect(open("#")?.start == 0)
    #expect(open("#")?.query == "")
    #expect(open("写点 #读")?.query == "读")
    #expect(open("写点 #读")?.start == 3)
    #expect(open("#读书/认")?.query == "读书/认")
    #expect(open("# ") == nil, "`# ` 是标题")
    #expect(open("##") == nil)
    #expect(open("C#") == nil)
    #expect(open("读完#读") == nil)
    #expect(open("` #inc") != nil, "没闭合的反引号不是代码")
    #expect(open("`#inc` ") == nil)
    #expect(open("```\n#if") == nil, "围栏代码块里不弹")
    #expect(CardTagSyntax.openTag(in: "[[卡 #x]]", caret: 6) == nil, "在 [[ ]] 里不弹")
    #expect(open("#/") == nil)
    // 光标在中间：只看光标前
    #expect(CardTagSyntax.openTag(in: "#读书 后面", caret: 2)?.query == "读")
    #expect(CardTagSyntax.openTag(in: "abc", caret: 0) == nil)
    #expect(CardTagSyntax.openTag(in: "abc", caret: 9) == nil)
  }

  @Test func completionEditReplacesWordAndAddsSpace() {
    let a = CardTagSyntax.completionEdit("读书/认知科学", in: "看 #读", start: 2, caret: 4)
    #expect(a?.range == NSRange(location: 2, length: 2))
    #expect(a?.text == "#读书/认知科学 ")
    // 光标后面紧跟着标签字符：一起换掉；后面本来就是空白就不再补空格
    let b = CardTagSyntax.completionEdit("AI", in: "#Aix 后", start: 0, caret: 2)
    #expect(b?.range == NSRange(location: 0, length: 4))
    #expect(b?.text == "#AI")
    #expect(CardTagSyntax.completionEdit("AI", in: "#A\n", start: 0, caret: 2)?.text == "#AI")
    #expect(CardTagSyntax.completionEdit("AI", in: "x A", start: 2, caret: 3) == nil, "start 处不是 #")
    #expect(CardTagSyntax.completionEdit("AI", in: "#A", start: 0, caret: 5) == nil)
  }

  @Test func usageAndSuggestions() {
    let usage = CardTagSyntax.usage([["读书/认知科学", "AI"], ["ai", "写作"], ["读书"], ["AI"]])
    #expect(usage == [.init(name: "AI", count: 3), .init(name: "读书/认知科学", count: 1), .init(name: "写作", count: 1), .init(name: "读书", count: 1)])
    let pool = usage
    #expect(CardTagSyntax.suggestions("", in: pool, limit: 2).map(\.name) == ["AI", "读书/认知科学"])
    #expect(CardTagSyntax.suggestions("读书", in: pool).map(\.name) == ["读书", "读书/认知科学"], "同名在前，其次以词开头")
    #expect(CardTagSyntax.suggestions("认知", in: pool).map(\.name) == ["读书/认知科学"], "某一级以词开头")
    #expect(CardTagSyntax.suggestions("a", in: pool).map(\.name) == ["AI"])
    #expect(CardTagSyntax.suggestions("作", in: pool).map(\.name) == ["写作"], "包含")
    #expect(CardTagSyntax.suggestions("无", in: pool).isEmpty)
  }

  @Test func indexCachesPerBody() async {
    let index = CardTagIndex()
    let cards = [
      Card(id: 1, title: "a", body: "#AI", createdAt: 1, updatedAt: 1),
      Card(id: 2, title: "b", body: "#ai #读书", createdAt: 2, updatedAt: 2),
    ]
    #expect(await index.usage(of: cards).map(\.name) == ["AI", "读书"])
    #expect(await index.usage(of: cards, excluding: 1) == [.init(name: "ai", count: 1), .init(name: "读书", count: 1)])
    #expect(await index.parsed == 2, "正文没变不再解析")
    var changed = cards
    changed[1].body = "#写作"
    #expect(await index.usage(of: changed).map(\.name) == ["AI", "写作"])
    #expect(await index.parsed == 3)
  }

  // MARK: - 审查修复回归用例

  @Test func wikiLinksDoNotCrossInlineCodeSpans() {
    let text = "用 `[[` 开始、加 #读书 标签、用 `]]` 结束"
    #expect(tags(text) == ["读书"])
    #expect(CardTagSyntax.previewInline(text).contains("[#读书](verso-tag:"))
    // 光标停在「#读」处（UTF-16 偏移 14）照常弹出补全
    let typing = "用 `[[` 开始、加 #读、用 `]]` 结束"
    let caret = ("用 `[[` 开始、加 #读" as NSString).length
    #expect(CardTagSyntax.openTag(in: typing, caret: caret)?.query == "读")
    // 代码之外的真双链依然排除里面的标签
    #expect(tags("用 `[[` 开始、[[真双链 #不算]]、用 `]]` 结束") == [])
  }

  @Test func unclosedBacktickDoesNotCrossBlockBoundaries() {
    #expect(tags("- 项一含 `单个反引号\n- 项二 #读书 与 `code`") == ["读书"])
    #expect(tags("1. 项一 `foo\n2. 项二 #读书 `bar`") == ["读书"])
    #expect(tags("# 标题 `foo\n#读书 `bar`") == ["读书"])
    #expect(tags("# 标题 `#不算` #真\n#下一段") == ["真", "下一段"])
    #expect(tags("> 引用 `foo\n#读书 `bar`") == ["读书"])
    #expect(tags("> ```\n> #不算\n> ```\n#外面") == ["外面"])
    #expect(tags("前段 `foo\n---\n#读书 `bar`") == ["读书"])
    #expect(tags("- 项一 `foo\n#读书 `bar`") == ["读书"])
    // 列表项内部的缩进续行仍属于同一块，行内代码可跨行
    #expect(tags("- 项一 `跨\n  行 #不算` #算") == ["算"])
  }

  @Test func previewInlineSkipsMarkdownLinksAndImages() {
    let link = "[关于 #AI 的文章](https://example.com)"
    #expect(CardTagSyntax.previewInline(link) == link)
    let titled = #"[文章](https://example.com "主题 #AI")"#
    #expect(CardTagSyntax.previewInline(titled) == titled)
    let image = "![说明 #AI](img.png)"
    #expect(CardTagSyntax.previewInline(image) == image)
    let mixed = "[关于 #AI](https://example.com) 外面 #读书"
    let mixedOut = CardTagSyntax.previewInline(mixed)
    #expect(mixedOut.hasPrefix("[关于 #AI](https://example.com) 外面 [#读书](verso-tag:"))
    // 网址含撇号不误判引号标题
    let apostrophe = "[Murphy #AI](https://en.wikipedia.org/wiki/Murphy's_law) #读书"
    let apostropheOut = CardTagSyntax.previewInline(apostrophe)
    #expect(apostropheOut.hasPrefix("[Murphy #AI](https://en.wikipedia.org/wiki/Murphy's_law) [#读书](verso-tag:"))
    // 非链接方括号或代码里的括号不误跳过
    #expect(CardTagSyntax.previewInline("[未闭合 #读书").contains("[#读书](verso-tag:"))
    #expect(CardTagSyntax.previewInline("[引用] #读书").contains("[#读书](verso-tag:"))
    #expect(CardTagSyntax.previewInline("`[` #读书 `](url)`").contains("[#读书](verso-tag:"))
  }

  @Test func keycapEmojiAndInvalidSlashes() {
    #expect(tags("#1️⃣ 第一点") == [])
    #expect(tags("#2\u{FE0E} 第二点") == [])
    #expect(tags("#1\u{20E3}") == [])
    #expect(tags("#读书1️⃣") == ["读书"])
    #expect(!CardTagSyntax.isValidName("读书/"))
    #expect(!CardTagSyntax.isValidName("读书//认知"))
    #expect(CardTagSyntax.name(of: CardTagSyntax.url("读书/")) == nil)
    #expect(CardTagSyntax.name(of: CardTagSyntax.url("读书//认知")) == nil)
    #expect(tags("#读书//认知") == ["读书"])
    #expect(CardTagSyntax.parseQuery("#读书/").tags == [])
    #expect(CardTagSyntax.parseQuery("#读书//认知").tags == [])
    #expect(CardTagSyntax.openTag(in: "#读书//", caret: ("#读书//" as NSString).length) == nil)
  }
}

@MainActor
struct CardTagStoreTests {
  private func makeStore() -> (NotesStore, FakeNoteService) {
    let svc = FakeNoteService()
    let defaults = UserDefaults(suiteName: "verso.tests.\(UUID().uuidString)")!
    return (NotesStore(service: svc, defaults: defaults), svc)
  }

  @Test func suggestionsMergeLibraryAndDraftButNotTheWordBeingTyped() async {
    let (store, svc) = makeStore()
    _ = await svc.seedCard("甲", body: "#读书/认知科学 #AI")
    _ = await svc.seedCard("乙", body: "#AI")
    let mine = await svc.seedCard("正在写", body: "#半截")
    await store.showCard(mine, editing: true)
    #expect(store.tagPool.map(\.name) == ["AI", "读书/认知科学"], "库里的标签不含正在编辑的这张（自动保存下的半截标签）")
    store.bodyEdited("#写作 再写 #读")
    // # 在第 7 个 UTF-16 位置（"#写作 再写 " 共 7 个）
    let s = store.tagSuggestions("读", at: 7)
    #expect(s.map(\.name) == ["读书/认知科学"], "正在写的「#读」本身不当候选")
    #expect(store.tagSuggestions("", at: 7).map(\.name) == ["AI", "读书/认知科学", "写作"], "草稿里别处的标签也算")
    #expect(store.tagSuggestions("ai", at: 7).first?.count == 2)
  }

  @Test func clickingTagFiltersCardsSegment() async throws {
    let (store, svc) = makeStore()
    let a = await svc.seedCard("甲", body: "#读书/认知科学 记忆")
    let b = await svc.seedCard("乙", body: "#读书")
    _ = await svc.seedCard("丙", body: "#读书会")
    _ = await svc.seedCard("丁", body: "`#读书` 代码")
    await store.showCard(a)
    #expect(store.openCardLink(CardTagSyntax.url("读书")))
    for _ in 0..<10_000 where store.query != "#读书" || Set(store.cards.map(\.id)) != [a, b] { await Task.yield() }
    #expect(store.segment == .cards)
    #expect(store.query == "#读书")
    #expect(Set(store.cards.map(\.id)) == [a, b], "含下级，不含「读书会」和代码里的")
    #expect(store.selectedId == a, "当前卡片还在结果里就留着")
    // 和普通词一起用
    store.query = "#读书 记忆"
    store.searchTask?.cancel()
    await store.reload()
    #expect(store.cards.map(\.id) == [a])
  }

  @Test func clickingTagFromOtherSegmentOrChain() async throws {
    let (store, svc) = makeStore()
    let a = await svc.seedCard("甲", body: "#AI 见 [[乙]]")
    let b = await svc.seedCard("乙", body: "#ai")
    await store.setSegment(.excerpts)
    await store.filterByTag("AI")
    #expect(store.segment == .cards)
    #expect(Set(store.cards.map(\.id)) == [a, b], "不区分大小写")
    await store.showCard(a)
    await store.openChain()
    #expect(store.chain != nil)
    #expect(store.openChainLink(CardTagSyntax.url("AI")))
    #expect(store.chain == nil, "连读页里点标签：退出连读再筛选")
    for _ in 0..<10_000 where store.query != "#AI" { await Task.yield() }
    #expect(store.query == "#AI")
  }

  @Test func hashInOtherSegmentsIsPlainText() async throws {
    let (store, svc) = makeStore()
    await svc.seedExcerpt("原文", note: "想法里写 #读书")
    await svc.seedExcerpt("另一条", note: "没有")
    await store.setSegment(.excerpts)
    store.query = "#读书"
    store.searchTask?.cancel()
    await store.reload()
    #expect(store.excerpts.map(\.note) == ["想法里写 #读书"], "摘录分段里 #词 按普通文字搜")
  }

  @Test func loadTagPoolIgnoresStaleOutOfOrderSnapshot() async throws {
    let (store, svc) = makeStore()
    let other = await svc.seedCard("乙", body: "#旧标签")
    let mine = await svc.seedCard("甲", body: "")
    await store.showCard(mine, editing: true)
    #expect(store.tagPool.map(\.name) == ["旧标签"])

    await svc.holdAllCards()
    let stale = Task { await store.loadTagPool() }
    await yieldUntil { await svc.heldAllCardsCount == 1 }
    _ = try await svc.saveCard(other, title: "乙", body: "#新标签")
    let fresh = Task { await store.loadTagPool() }
    await yieldUntil { await svc.heldAllCardsCount == 2 }
    await svc.releaseLatestAllCards()
    await fresh.value
    #expect(store.tagPool.map(\.name) == ["新标签"])

    let parsedBeforeStale = await store.tagIndex.parsed
    await svc.releaseAllCards()
    await stale.value
    #expect(store.tagPool.map(\.name) == ["新标签"], "晚到的旧快照不覆盖新标签池")
    #expect(await store.tagIndex.parsed == parsedBeforeStale, "晚到的旧快照不进入 tagIndex")
    await store.loadTagPool()
    #expect(await store.tagIndex.parsed == parsedBeforeStale, "tagIndex 缓存未被回滚")
  }

  @Test func loadTagPoolIgnoresSnapshotAfterLeavingAndRefreshesOnEditSwitch() async throws {
    let (store, svc) = makeStore()
    let a = await svc.seedCard("甲", body: "#标签A")
    let b = await svc.seedCard("乙", body: "#标签B")
    await store.showCard(a, editing: true)
    #expect(store.tagPool.map(\.name) == ["标签B"])

    await svc.holdAllCards()
    let stale = Task { await store.loadTagPool() }
    await yieldUntil { await svc.heldAllCardsCount == 1 }
    store.leaveCard()
    await svc.releaseAllCards()
    await stale.value
    #expect(store.tagPool.map(\.name) == ["标签B"], "离开卡片后旧请求不再以 excluding: nil 回写")

    // 从预览切到编辑，以及编辑态偏好下从列表切卡，都会刷新 tagPool
    await store.showCard(b)
    await store.setCardMode(.edit)
    #expect(store.tagPool.map(\.name) == ["标签A"], "从预览切到编辑会刷新 tagPool 以排除当前卡片")
    store.select(a)
    await yieldUntil { store.editingCardId == a && store.tagPool.map(\.name) == ["标签B"] }
    #expect(store.tagPool.map(\.name) == ["标签B"], "编辑态偏好下从列表切卡会刷新 tagPool")
  }

  @Test func concurrentFilterByTagKeepsLatestQuery() async throws {
    let (store, svc) = makeStore()
    _ = await svc.seedCard("甲", body: "#甲")
    let b = await svc.seedCard("乙", body: "#乙")
    await store.setSegment(.excerpts)

    await svc.holdSearches()
    let first = Task { await store.filterByTag("甲") }
    await yieldUntil { await svc.heldSearchCount == 1 }
    let second = Task { await store.filterByTag("乙") }
    await yieldUntil { await svc.heldSearchCount == 2 }
    await svc.releaseLatestSearch()
    await second.value
    #expect(store.query == "#乙")
    #expect(store.cards.map(\.id) == [b])

    await svc.releaseSearches()
    await first.value
    #expect(store.segment == .cards)
    #expect(store.query == "#乙")
    #expect(store.searchedQuery == "#乙")
    #expect(store.cards.map(\.id) == [b], "晚返回的旧筛选结果不覆盖新筛选")
  }

  @Test func openCardLinkCancelsPreviousLinkBeforeFilteringByTag() async throws {
    let (store, svc) = makeStore()
    let a = await svc.seedCard("甲", body: "#读书")
    let b = await svc.seedCard("乙", body: "无标签")
    await store.showCard(a)

    await svc.holdCardReads()
    #expect(store.openCardLink(CardLinkSyntax.url(.card(b))))
    await yieldUntil { await svc.heldCardReadCount == 1 }
    #expect(store.openCardLink(CardTagSyntax.url("读书")))
    await yieldUntil { await svc.heldCardReadCount == 2 }
    await svc.releaseCardReads()
    await store.cardLinkTask?.value
    for _ in 0..<50 { await Task.yield() }
    #expect(store.query == "#读书")
    #expect(store.cards.map(\.id) == [a])
    #expect(store.selectedId == a, "被取消的双链跳转不再切到乙或清空标签筛选")
  }
}
