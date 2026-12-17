// Phase 3 Gemini 审查修复（N3-fix）：导出 Markdown 的围栏 / 行内代码按 CommonMark、CRLF 正文、截断后的结尾点、
// YAML 控制字符转义、出处标题里的换行。

import Foundation
import Testing
@testable import VersoModels

@Suite("卡片导出 Markdown（审查修复）")
struct NoteExportReviewTests {
  private let names = [CardLinkSyntax.key("a/b"): "a／b"]

  @Test("行内三反引号开头的行不当成围栏；未配对的反引号后面的双链照常改写")
  func inlineCodeAtLineStart() {
    #expect(CardMarkdown.rewriteLinks("```[[a/b]]``` 见 [[a/b]]\n后面 [[a/b]]", names: names)
      == "```[[a/b]]``` 见 [[a／b|a/b]]\n后面 [[a／b|a/b]]")
    #expect(CardMarkdown.rewriteLinks("用 ` 表示反引号，见 [[a/b]]", names: names) == "用 ` 表示反引号，见 [[a／b|a/b]]")
    #expect(CardMarkdown.rewriteLinks("``[[a/b]]`` 与 [[a/b]]", names: names) == "``[[a/b]]`` 与 [[a／b|a/b]]")
  }

  @Test("四个反引号的围栏里有三个反引号的示例：不提前收尾；收尾行要同字符、不短于开头")
  func longFences() {
    let body = "````md\n```json\n[[a/b]]\n```\n[[a/b]]\n````\n[[a/b]]\n~~~\n[[a/b]]\n```\n[[a/b]]\n~~~~\n[[a/b]]"
    let out = CardMarkdown.rewriteLinks(body, names: names)
    #expect(out == "````md\n```json\n[[a/b]]\n```\n[[a/b]]\n````\n[[a／b|a/b]]\n~~~\n[[a/b]]\n```\n[[a/b]]\n~~~~\n[[a／b|a/b]]")
  }

  @Test("CRLF 正文：照样认围栏、改写双链，换行原样保留")
  func crlfBody() {
    let out = CardMarkdown.rewriteLinks("[[a/b]]\r\n```\r\n[[a/b]]\r\n```\r\n[[a/b]]", names: names)
    #expect(out == "[[a／b|a/b]]\r\n```\r\n[[a/b]]\r\n```\r\n[[a／b|a/b]]")
  }

  @Test("截断后结尾的点也换成全角，总长不超过上限")
  func trailingDotAfterTruncation() {
    let title = String(repeating: "长", count: 79) + "x." + "后面被截掉"  // 79×3 + 2 = 239 字节处是 .
    let name = CardMarkdown.baseName(title)
    #expect(!name.hasSuffix("."))
    #expect(name.utf8.count <= 240)
    #expect(CardMarkdown.baseName("..") == "．．")
  }

  @Test("YAML 字符串：\\r、控制字符、U+2028 都转义")
  func yamlEscapes() {
    #expect(CardMarkdown.yaml("a\rb\u{1}c\u{2028}d\r\ne\"") == "\"a\\rb\\u0001c\\u2028d\\r\\ne\\\"\"")
  }

  @Test("出处：标题里的换行折成空格，全是空白时写「未命名文章」")
  func sourceTitleNewlines() {
    func excerpt(_ title: String) -> Excerpt {
      Excerpt(
        id: 1, articleId: 1, sourceTitle: title, sourceUrl: "https://a.test/x", feedTitle: "源", anchor: ExcerptAnchor(quoteText: "q"),
        quoteTranslated: nil, note: "", color: .yellow, status: .inbox, createdAt: 0, updatedAt: 0, cards: [])
    }
    let tz = TimeZone(secondsFromGMT: 0)!
    #expect(CardMarkdown.sourceLine(excerpt(" 两行\n标题 "), tz).hasPrefix("[两行 标题](https://a.test/x)"))
    #expect(CardMarkdown.sourceLine(excerpt("  \n "), tz).hasPrefix("[未命名文章]("))
  }

  @Test("N7-04：划在译文上的摘录导出时译文（选中的那句）在前，整段原文在后；划原文的不变")
  func translationSideExportsTranslationFirst() {
    func ex(_ side: QuoteSide) -> Excerpt {
      Excerpt(
        id: 1, articleId: 1, sourceTitle: "T", sourceUrl: nil, feedTitle: "", anchor: ExcerptAnchor(quoteText: "Whole paragraph.", side: side),
        quoteTranslated: "几个字", note: "", color: .yellow, status: .inbox, createdAt: 0, updatedAt: 0, cards: [])
    }
    let zh = CardMarkdown.excerptLines(ex(.translation), TimeZone(identifier: "UTC")!)
    #expect(Array(zh.prefix(3)) == ["> 几个字", ">", "> Whole paragraph."])
    let en = CardMarkdown.excerptLines(ex(.original), TimeZone(identifier: "UTC")!)
    #expect(Array(en.prefix(3)) == ["> Whole paragraph.", ">", "> 几个字"])
  }
}

