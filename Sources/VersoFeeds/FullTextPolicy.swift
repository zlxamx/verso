// 全文抓取策略：自动识别疑似摘要的文章，决定打开文章时是否需要自动抓取全文。
// 原则：优先尊重 RSS 自带全文，跳过播客；仅对明显短摘要、空正文或带截断尾巴的文章自动补全，
// 或者当用户在该订阅源的「编辑订阅」里手动开启了「总是抓取全文」时生效。

import Foundation
public import VersoModels

public enum FullTextPolicy {
  /// 低于该词数视为疑似摘要（与发现页的 80 词略放宽一点，覆盖 2-3 句的英文/中文导语）
  public static let summaryWordThreshold = 100
  /// 检查末尾截断标记时的词数上限（避免把 1000+ 词的长文误判成摘要）
  public static let truncationCheckMaxWords = 400

  /// 常见 RSS 截断尾巴（WordPress `[...]`、`[…]`、Read more、Continue reading、阅读全文 等）
  private static let truncationPatterns: [String] = [
    #"(?:\[\s*(?:\.\.\.|…|&#8230;)\s*\])\s*$"#,
    #"(?:read\s+more|continue\s+reading|read\s+the\s+full\s+(?:article|story|post)|view\s+full\s+(?:article|post)|full\s+article)\s*(?:\.\.\.|…|[→»›>])?\s*$"#,
    #"(?:阅读全文|阅读原文|查看全文|查看原文|继续阅读|展开全文|点击阅读原文)\s*(?:\.\.\.|…|[→»›>])?\s*$"#,
  ]

  /// 是否是可抓取的 http/https 链接
  public static func hasFetchableURL(_ url: String?) -> Bool {
    guard let url else { return false }
    return url.range(of: #"^https?://"#, options: [.regularExpression, .caseInsensitive]) != nil
  }

  /// 判断单篇文章是否疑似摘要（未抓全文、非播客、词数偏短或末尾带明显截断提示）
  public static func looksLikeSummary(article: Article) -> Bool {
    guard !article.isFullText, article.item.audio == nil else { return false }
    return looksLikeSummary(wordCount: article.wordCount, contentHtml: article.contentHtml, snippet: article.item.snippet)
  }

  public static func looksLikeSummary(wordCount: Int, contentHtml: String, snippet: String = "") -> Bool {
    if wordCount < summaryWordThreshold { return true }
    guard wordCount < truncationCheckMaxWords else { return false }
    let tail = extractTailText(contentHtml: contentHtml, snippet: snippet)
    guard !tail.isEmpty else { return true }
    return matchesTruncationMarker(tail)
  }

  /// 打开文章时是否应自动尝试抓取全文
  public static func shouldAutoFetchOnOpen(article: Article, feedAlwaysFullText: Bool) -> Bool {
    guard !article.isFullText, article.item.audio == nil, hasFetchableURL(article.url) else { return false }
    if feedAlwaysFullText { return true }
    return looksLikeSummary(article: article)
  }

  static func matchesTruncationMarker(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    for pattern in truncationPatterns {
      if trimmed.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
        return true
      }
    }
    return false
  }

  /// 取正文末尾的纯文本（轻量去标签与常见实体，不启动 JSContext）
  private static func extractTailText(contentHtml: String, snippet: String) -> String {
    let source = contentHtml.isEmpty ? snippet : contentHtml
    guard !source.isEmpty else { return "" }
    let slice = source.count > 1000 ? String(source.suffix(1000)) : source
    let stripped = slice
      .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
      .replacingOccurrences(of: "&#8230;", with: "…")
      .replacingOccurrences(of: "&hellip;", with: "…")
      .replacingOccurrences(of: "&nbsp;", with: " ")
      .replacingOccurrences(of: "&rarr;", with: "→")
      .replacingOccurrences(of: "&raquo;", with: "»")
      .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return stripped.count > 200 ? String(stripped.suffix(200)) : stripped
  }
}
