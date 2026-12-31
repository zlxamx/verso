// 错误类型：与 TS 版 src/shared/errors.ts 的 15 个错误码一一对应（契约 §0.4）。

public enum ErrorCode: String, Codable, Sendable {
  case validation = "VALIDATION", network = "NETWORK", timeout = "TIMEOUT"
  case feedNotFound = "FEED_NOT_FOUND", feedParse = "FEED_PARSE", duplicate = "DUPLICATE"
  case noKey = "NO_KEY", auth = "AUTH", balance = "BALANCE", rateLimit = "RATE_LIMIT", upstream = "UPSTREAM"
  /// 只有手机端：还没同意把内容发给 AI 服务；系统翻译用不了（没下载语言包、不支持这种语言）
  case needsConsent = "NEEDS_CONSENT", systemTranslation = "SYSTEM_TRANSLATION"
  case fulltextFailed = "FULLTEXT_FAILED", cancelled = "CANCELLED", `internal` = "INTERNAL"
}

public struct VersoError: Error, Codable, Equatable, Sendable {
  public var code: ErrorCode
  /// 可以直接显示给用户的中文
  public var message: String
  /// 排错用，不显示；写进日志
  public var detail: String?

  public init(_ code: ErrorCode, _ message: String, detail: String? = nil) {
    self.code = code
    self.message = message
    self.detail = detail
  }

  /// 其他异常一律包成 INTERNAL
  public static func `internal`(_ detail: String) -> VersoError {
    VersoError(.internal, "出了点问题，请重试。", detail: detail)
  }
}
