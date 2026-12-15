// N5-01 / N5-02 分享图里放哪些元素（VersoModels.ShareContent / ShareLayout，纯函数）：想法为空时隐藏、卡片没有摘录色和想法开关、
// 连读的日期范围（含跨年）、「承接自」何时出现、节选截断、双链只留文字、尺寸说明和文件名。

import Foundation
import Testing
import VersoModels

struct ShareContentTests {
  private func excerpt(_ quote: String, tr: String? = nil, note: String = "", title: String = "为什么重读没有用", feed: String = "慢读周刊") -> Excerpt {
    Excerpt(
      id: 1, articleId: 7, sourceTitle: title, sourceUrl: nil, feedTitle: feed, anchor: ExcerptAnchor(quoteText: quote), quoteTranslated: tr,
      note: note, color: .green, status: .inbox, createdAt: 0, updatedAt: 0, cards: [])
  }

  // MARK: 摘录

  @Test func emptyThoughtIsHidden() {
    let on = ShareOptions()
    #expect(ShareContent.excerpt(excerpt("原文"), thought: "", options: on).thought == nil)
    #expect(ShareContent.excerpt(excerpt("原文"), thought: "  \n ", options: on).thought == nil)
    #expect(ShareContent.excerpt(excerpt("原文"), thought: " 想法 ", options: on).thought == "想法")
    var off = on
    off.showThought = false
    #expect(ShareContent.excerpt(excerpt("原文"), thought: "想法", options: off).thought == nil)
    // 「我的想法」开关只在想法不空时可用
    #expect(!ShareContent.available(.thought, excerpt: excerpt("原文"), thought: " "))
    #expect(ShareContent.available(.thought, excerpt: excerpt("原文"), thought: "有"))
  }

  @Test func languageModesAndParagraphPairing() {
    let both = excerpt("Para 1\nPara 2", tr: "第一段\n第二段")
    #expect(ShareContent.hasBilingual(both))
    // 对照：段落数一致时逐段配对
    let bi = ShareContent.excerpt(both, thought: "", options: ShareOptions(language: .bilingual))
    #expect(bi.blocks == [BilingualBlock(original: "Para 1", translation: "第一段"), BilingualBlock(original: "Para 2", translation: "第二段")])
    #expect(bi.isLong)
    // 仅译文：译文作为主引文按段排
    let zhOnly = ShareContent.excerpt(both, thought: "", options: ShareOptions(language: .translation))
    #expect(zhOnly.quote == "第一段\n第二段")
    #expect(zhOnly.translation == nil)
    #expect(zhOnly.blocks == [BilingualBlock(original: "第一段"), BilingualBlock(original: "第二段")])
    // 仅原文
    let enOnly = ShareContent.excerpt(both, thought: "", options: ShareOptions(language: .original))
    #expect(enOnly.quote == "Para 1\nPara 2")
    #expect(enOnly.translation == nil)
    #expect(enOnly.blocks == [BilingualBlock(original: "Para 1"), BilingualBlock(original: "Para 2")])
    // 段落数不对齐时退回原文在前、译文在后
    let uneven = excerpt("A\nB\nC", tr: "甲\n乙")
    #expect(
      ShareContent.excerpt(uneven, thought: "", options: ShareOptions(language: .bilingual)).blocks == [
        BilingualBlock(original: "A"), BilingualBlock(original: "B"), BilingualBlock(original: "C"),
        BilingualBlock(translation: "甲"), BilingualBlock(translation: "乙"),
      ])
    // 只划在译文上：译文就是主引文，没有双语切换
    let onlyTr = excerpt("", tr: "只有译文")
    #expect(!ShareContent.hasBilingual(onlyTr))
    #expect(ShareContent.excerpt(onlyTr, thought: "", options: ShareOptions(language: .original)).quote == "只有译文")
    #expect(!ShareContent.hasBilingual(excerpt("原文")))
  }

  @Test func excerptSourceLine() {
    var o = ShareOptions()
    #expect(ShareContent.excerpt(excerpt("q"), thought: "", options: o).source == ShareSource(title: "为什么重读没有用", feed: "慢读周刊"))
    #expect(ShareContent.excerpt(excerpt("q", feed: ""), thought: "", options: o).source == ShareSource(title: "为什么重读没有用", feed: nil))
    #expect(ShareContent.excerpt(excerpt("q", title: ""), thought: "", options: o).source == ShareSource(title: "未命名文章", feed: "慢读周刊"))
    o.showSource = false
    #expect(ShareContent.excerpt(excerpt("q"), thought: "", options: o).source == nil)
  }

  // MARK: 卡片

  @Test func cardHasNoTintAndNoThoughtToggle() {
    #expect(ShareLayout.looks(for: .excerpt) == [.paper, .night, .tint])
    #expect(ShareLayout.looks(for: .card) == [.paper, .night])
    #expect(ShareLayout.toggles(for: .excerpt) == [.thought, .source])
    #expect(ShareLayout.toggles(for: .card) == [.source])
    #expect(ShareLayout.look(.tint, for: .card) == .paper)
    #expect(ShareLayout.look(.night, for: .card) == .night)
    #expect(ShareLayout.look(.tint, for: .excerpt) == .tint)
    #expect(ShareLayout.look(nil, for: .excerpt) == .paper)
    #expect(ShareLayout.defaultSize(for: .card) == .long)
    #expect(ShareLayout.defaultSize(for: .excerpt) == .portrait)
  }

  @Test func cardContentKeepsLinkTextWithUnderlineMarkAndCodeAsIs() {
    let c = ShareContent.card(
      title: " 标题 ", body: "回答只有一种：[[用自己的话复述]]。\n\n代码 `[[不是链接]]` 保留", excerpts: [excerpt("第一条"), excerpt("第二条")],
      options: ShareOptions())
    #expect(c.title == "标题")
    #expect(c.body.map(\.text) == ["回答只有一种：[用自己的话复述](verso-share:link)。", "代码 `[[不是链接]]` 保留"])
    #expect(c.body.map(ShareContent.plain) == ["回答只有一种：用自己的话复述。", "代码 [[不是链接]] 保留"])
    // 有摘录时只附第一条，出处只写文章名
    #expect(c.excerpt?.text == "第一条")
    #expect(c.excerpt?.source == "为什么重读没有用")
    var o = ShareOptions()
    o.showSource = false
    #expect(ShareContent.card(title: "t", body: "", excerpts: [excerpt("x")], options: o).excerpt?.source == nil)
    #expect(ShareContent.card(title: "t", body: "", excerpts: [], options: o).excerpt == nil)
    // 卡片附带双语摘录时支持 对照 / 译文 / 原文
    let bi = excerpt("Original", tr: "译文")
    #expect(ShareContent.card(title: "t", body: "", excerpts: [bi], options: ShareOptions(language: .bilingual)).excerpt?.blocks == [BilingualBlock(original: "Original", translation: "译文")])
    #expect(ShareContent.card(title: "t", body: "", excerpts: [bi], options: ShareOptions(language: .translation)).excerpt?.blocks == [BilingualBlock(original: "译文")])
    #expect(ShareContent.card(title: "t", body: "", excerpts: [bi], options: ShareOptions(language: .original)).excerpt?.blocks == [BilingualBlock(original: "Original")])
  }

  @Test func linkTitleWithMarkdownPunctuationRoundTrips() {
    let p = ShareContent.paragraphs("见 [[A (b) - c.]]")
    #expect(ShareContent.plain(p[0]) == "见 A (b) - c.")
  }

  @Test("N6-01：卡片正文里的 #标签 在分享图里只留文字，不变成链接；行首的 #标签 不当标题")
  func tagsStayPlainText() {
    let p = ShareContent.paragraphs("#读书/认知科学\n\n读完了 #AI 的书")
    #expect(p.map(\.style) == [.body, .body])
    #expect(p.map(ShareContent.plain) == ["#读书/认知科学", "读完了 #AI 的书"])
    #expect(!p.contains { $0.text.contains("](") })
  }

  @Test("量行数用的纯文字：普通链接只留文字、去掉 URL 和行内格式符（N5-fix #3）")
  func plainDropsLinkURLsAndInlineMarks() {
    let p = ShareContent.paragraphs("看 [这篇](https://example.com/a/very/long/path?with=query&and=more) 的 **重点** 和 `code`，还有 [[双链]]")
    #expect(ShareContent.plain(p[0]) == "看 这篇 的 重点 和 code，还有 双链")
    #expect(ShareContent.estimatedLines(p) == 1)
  }

  @Test("固定尺寸最后一档：可压缩的几块按同一上限削平，矮的不动，总高正好装下（N5-fix #1 #2）")
  func shrinkLevelsTallestFirst() {
    #expect(ShareLayout.shrink([100, 200], toFit: 400) == [100, 200])
    #expect(ShareLayout.shrink([100, 500, 300], toFit: 500) == [100, 200, 200])
    #expect(ShareLayout.shrink([300, 300], toFit: 400) == [200, 200])
    #expect(ShareLayout.shrink([50, 600], toFit: 300) == [50, 250])
    #expect(ShareLayout.shrink([100, 100], toFit: -20) == [0, 0])
    let fitted = ShareLayout.shrink([37, 412, 96, 280], toFit: 333)
    #expect(abs(fitted.reduce(0, +) - 333) < 0.001)
    #expect(fitted[0] == 37)
  }

  /// 装不下时按份额分：原文 3、想法 2、译文 1，份额大的保住得多；放得下的项保持原高
  @Test func shrinkByWeight() {
    let fitted = ShareLayout.shrink([400, 400, 400], weights: [3, 2, 1], toFit: 600)
    #expect(fitted.map { $0.rounded() } == [300, 200, 100])
    let small = ShareLayout.shrink([60, 400, 400], weights: [3, 2, 1], toFit: 360)
    #expect(small[0] == 60)
    #expect(abs(small.reduce(0, +) - 360) < 0.001)
    #expect(small[1] > small[2])
    #expect(ShareLayout.shrink([100, 200], weights: [1], toFit: 200) == ShareLayout.shrink([100, 200], toFit: 200))
  }

  @Test func cardBodyBlocks() {
    let p = ShareContent.paragraphs("# 小标题\n\n- 一\n- [[二]]\n\n1. 甲\n\n> 引用\n\n```\ncode [[x]]\n```\n\n---")
    #expect(p.map(\.style) == [.heading, .item("•"), .item("•"), .item("1."), .body, .code])
    #expect(p[4].quoted)
    #expect(p[5].text == "code [[x]]")
  }

  // MARK: 尺寸、文件名

  @Test func sizeCaptions() {
    #expect(ShareSize.portrait.caption == "1080 × 1440 像素")
    #expect(ShareSize.square.caption == "1080 × 1080 像素")
    #expect(ShareSize.long.caption == "宽 1080 像素，高度随内容")
  }

  @Test func fileNameUsesFirstCharacters() {
    #expect(ShareLayout.fileName("笔记是思考的工具，不是仓库") == "笔记是思考的工具，不是仓库.png")
    #expect(ShareLayout.fileName("一二三四五六七八九十一二三四五六七八九十多出来的") == "一二三四五六七八九十一二三四五六七八九十.png")
    #expect(ShareLayout.fileName("a/b:c\n第二行") == "a／b：c 第二行.png")
    #expect(ShareLayout.fileName("  ") == "Verso.png")
  }

  // MARK: 连读

  private var cal: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return c
  }

  private func ms(_ y: Int, _ m: Int, _ d: Int) -> EpochMillis {
    EpochMillis(cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!.timeIntervalSince1970 * 1000)
  }

  @Test func dateRangeSameYearCrossYearAndSameDay() {
    #expect(ShareContent.dateRange([ms(2026, 12, 11), ms(2026, 11, 20), ms(2026, 12, 1)], calendar: cal) == "11 月 20 日至 12 月 11 日")
    #expect(ShareContent.dateRange([ms(2026, 1, 3), ms(2025, 12, 30)], calendar: cal) == "2025 年 12 月 30 日至 2026 年 1 月 3 日")
    #expect(ShareContent.dateRange([ms(2026, 12, 15), ms(2026, 12, 15)], calendar: cal) == "12 月 15 日")
    #expect(ShareContent.dateRange([], calendar: cal) == "")
  }

  private func card(_ id: Int64, via: Int64?, viaTitle: String? = nil, body: String = "正文", at: EpochMillis = 0, excerpt e: Excerpt? = nil) -> ChainShareCard {
    ChainShareCard(id: id, title: "卡\(id)", body: body, createdAt: at, viaId: via, viaTitle: viaTitle, firstExcerpt: e)
  }

  @Test func resumeOnlyWhenNotLinkedFromPreviousCard() {
    // A → B → C，回到 A 的下一个链接 D
    let cards = [card(1, via: nil), card(2, via: 1, viaTitle: "卡1"), card(3, via: 2, viaTitle: "卡2"), card(4, via: 1, viaTitle: "卡1")]
    let c = ShareContent.chain(cards, options: ChainShareOptions(), calendar: cal) { _ in 1 }
    #expect(c.tiles.map(\.join) == [nil, .arrow, .arrow, .resume("卡1")])
    #expect(c.tiles.last?.join?.label == "承接自「卡1」")
    #expect(c.tiles.map(\.label) == ["1 / 4", "2 / 4", "3 / 4", "4 / 4"])
    #expect(c.title == "卡1")
  }

  @Test func chainSubtitleCountsCardsAndDates() {
    let cards = [card(1, via: nil, at: ms(2026, 12, 11)), card(2, via: 1, at: ms(2026, 11, 20))]
    let c = ShareContent.chain(cards, options: ChainShareOptions(), calendar: cal) { _ in 1 }
    #expect(c.subtitle == "2 张卡片 · 写于 11 月 20 日至 12 月 11 日")
  }

  @Test func briefFadesOnlyLongCards() {
    let cards = [card(1, via: nil, body: "短"), card(2, via: 1, body: "三行"), card(3, via: 2, body: "四行")]
    let lines: ([ShareParagraph]) -> Int = { p in p.first?.text == "四行" ? 4 : p.first?.text == "三行" ? 3 : 1 }
    let brief = ShareContent.chain(cards, options: ChainShareOptions(body: .brief), calendar: cal, lines: lines)
    #expect(brief.tiles.map(\.faded) == [false, false, true])
    let full = ShareContent.chain(cards, options: ChainShareOptions(body: .full), calendar: cal, lines: lines)
    #expect(full.tiles.map(\.faded) == [false, false, false])
  }

  @Test func chainExcerptsToggle() {
    let cards = [card(1, via: nil, excerpt: excerpt("摘一条")), card(2, via: 1)]
    var o = ChainShareOptions()
    let on = ShareContent.chain(cards, options: o, calendar: cal) { _ in 1 }
    #expect(on.tiles.map(\.excerpt?.text) == ["摘一条", nil])
    #expect(on.tiles[0].excerpt?.source == "为什么重读没有用")
    o.showExcerpts = false
    #expect(ShareContent.chain(cards, options: o, calendar: cal) { _ in 1 }.tiles[0].excerpt == nil)
    // 连读没有摘录色
    #expect(ChainShareOptions(look: .tint).look == .paper)
  }

  @Test func estimatedLines() {
    let p = ShareContent.paragraphs(String(repeating: "字", count: 27) + "\n\n" + String(repeating: "字", count: 28) + "\n\n" + String(repeating: "a", count: 54))
    #expect(ShareContent.estimatedLines(p) == 1 + 2 + 1)
  }
}
