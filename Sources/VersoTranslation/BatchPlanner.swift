// 分批（translator.ts 的 makeBatches）：每批 ≤ batchChars 字符且 ≤ batchMaxItems 条；
// 有视口优先段时（这些段已排在最前），第一批最多 3 条、800 字符（首屏快速出字）。字符数按 JS 的 length（UTF-16）算。

public import VersoDOM

/// 一次请求里的一条：正文段落，或文章标题（id 固定为 "t"）
public enum TranslationItem: Equatable, Sendable {
  case block(SegBlock)
  case title(String)

  public static let titleId = "t"

  public var id: String {
    switch self {
    case .block(let b): b.id
    case .title: Self.titleId
    }
  }

  /// 发给模型的文本
  public var text: String {
    switch self {
    case .block(let b): b.source
    case .title(let t): t
    }
  }
}

extension TranslationItem {
  /// 不带标签的原文（系统翻译用）
  var plainText: String {
    switch self {
    case .block(let b): SystemText.plain(b.source)
    case .title(let t): t
    }
  }
}

public enum BatchPlanner {
  public static let fastFirstBatchMax = 3
  public static let fastFirstBatchChars = 800

  public static func batches(_ items: [TranslationItem], fastFirst: Bool, maxChars: Int = 2000, maxItems: Int = 8) -> [[TranslationItem]] {
    var out: [[TranslationItem]] = []
    var cur: [TranslationItem] = []
    var chars = 0
    for it in items {
      let len = it.text.utf16.count
      let first = fastFirst && out.isEmpty
      let itemLimit = first ? min(fastFirstBatchMax, maxItems) : maxItems
      let charLimit = first ? min(fastFirstBatchChars, maxChars) : maxChars
      if !cur.isEmpty, chars + len > charLimit || cur.count >= itemLimit {
        out.append(cur)
        cur = []
        chars = 0
      }
      cur.append(it)
      chars += len
    }
    if !cur.isEmpty { out.append(cur) }
    return out
  }

  /// JS 的 slice(0, n)：按 UTF-16 单元截断
  public static func jsSlice(_ s: String, _ n: Int) -> String {
    String(decoding: Array(s.utf16.prefix(n)), as: UTF16.self)
  }
}
