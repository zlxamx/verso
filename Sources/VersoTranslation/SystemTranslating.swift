// 系统翻译的接口。实现要用 SwiftUI 的 translationTask，放在 App 目标里（ios/VersoPhone/App/SystemTranslation.swift）。

public import VersoModels

public protocol SystemTranslating: Sendable {
  /// 每译出一条回调一次；译不了的可以不回调。`separateLanguages`：每条的语言可能不同（列表标题）。
  /// 用不了时抛 SYSTEM_TRANSLATION
  func translate(
    _ items: [PromptItem], separateLanguages: Bool, onItem: @escaping @Sendable (_ id: String, _ text: String) -> Void
  ) async throws(VersoError)
}

/// 这一次用什么翻。地址和模型在检查「同意」时一起定下来，之后改设置不会把内容发到没同意的地方
enum TranslationRoute: Sendable {
  case system(any SystemTranslating)
  case cloud(key: String, baseUrl: String, model: String)

  /// 记在译文里
  var model: String {
    switch self {
    case .system: "apple-translation"
    case .cloud(_, _, let model): model
    }
  }

  var usesTokens: Bool { if case .system = self { false } else { true } }
}

/// 系统翻译不认标签：给它纯文字，译文转义后再交给 restore（所以没有链接和粗体）
enum SystemText {
  /// 去掉段落原文里的行内标签。不用 SegBlock.text：它在标签边上多加了空格
  static func plain(_ source: String) -> String {
    source.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
      .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
      .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
  }

  static func escape(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
  }
}
