public import VersoModels
// 翻译提示词，逐字照搬 src/main/services/translation/prompt.ts（保住 DeepSeek 的前缀缓存）。

// TranslationStyle 定义在 VersoModels（设置模型的一部分）

public struct PromptItem: Sendable, Equatable {
  public var id: String
  public var text: String
  public init(id: String, text: String) {
    self.id = id
    self.text = text
  }
}

public enum Prompt {
  static let rulesCommon = """
    规则：
    1. 原样保留输入里的 <a data-i>、<strong>、<em>、<code>、<sup>、<sub> 标签，不增不删；<code> 里的内容不翻。
    2. 按输入的 id 逐条返回，不合并、不遗漏、不拆分。
    3. 只输出 json：{"translations":[{"id":"b0","text":"译文"}]}
    """

  public static func system(_ style: TranslationStyle) -> String {
    switch style {
    case .fluent:
      "你是专业的英译中译者。把用户给出的英文段落翻成自然、准确、流畅的简体中文，读起来像中文作者写的，避免翻译腔。产品名、人名、代码、数字保持原样或用通用译法。\n" + rulesCommon
    case .literal:
      "你是严谨的英译中技术译者。把用户给出的英文段落忠实地翻成简体中文，句意和信息不增不减；专业术语首次出现时保留英文（如\"旋转位置编码（RoPE）\"），代码、产品名、数字保持原样。\n" + rulesCommon
    }
  }

  public static func messages(style: TranslationStyle, title: String, prevContext: String?, items: [PromptItem]) -> [ChatMessage] {
    var lines = ["文章标题：\(title)"]
    if let prev = prevContext, !prev.isEmpty { lines.append("上文（仅供参考，不要翻译）：\(prev)") }
    lines.append("需要翻译的段落：\(JSString.stringify(items))")
    return [ChatMessage(role: .system, content: system(style)), ChatMessage(role: .user, content: lines.joined(separator: "\n"))]
  }

  public static func titleMessages(style: TranslationStyle, items: [PromptItem]) -> [ChatMessage] {
    [
      ChatMessage(role: .system, content: system(style)),
      ChatMessage(role: .user, content: "下面每一条都是一篇独立文章的标题，逐条翻成简洁的中文标题。\n需要翻译的段落：\(JSString.stringify(items))")
    ]
  }

  /// 粗略估算 token：英文约 4 个字符 1 个 token（JS 的 length 是 UTF-16 长度）
  public static func estimateTokens(_ text: String) -> Int { (text.utf16.count + 3) / 4 }
  /// 与 prompt.ts 相同的估算常数
  public static let systemTokens = 220
  public static let perBatchOverhead = 60
  /// 中文译文 token 数 ≈ 英文原文 token 数 × 1.2
  public static let outputRatio = 1.2
}

/// 与 JS 的 JSON.stringify 输出逐字相同（不转义 / 和非 ASCII，孤立代理项输出 \uXXXX）
enum JSString {
  static func stringify(_ items: [PromptItem]) -> String {
    "[" + items.map { #"{"id":\#(quote($0.id)),"text":\#(quote($0.text))}"# }.joined(separator: ",") + "]"
  }

  static func quote(_ s: String) -> String {
    var out = "\""
    for u in s.unicodeScalars {
      switch u {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\u{08}": out += "\\b"
      case "\u{0C}": out += "\\f"
      case "\n": out += "\\n"
      case "\r": out += "\\r"
      case "\t": out += "\\t"
      default:
        if u.value < 0x20 {
          out += String(format: "\\u%04x", u.value)
        } else {
          out.unicodeScalars.append(u)
        }
      }
    }
    return out + "\""
  }
}
