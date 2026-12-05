// DeepSeek 峰谷计价（移植自 src/main/services/translation/pricing.ts）。
// TODO(Gemini, S3-21)：按 macos/gemini-prompts/S3-1-pricing.md 实现；现在是占位，费用一律返回 nil（界面显示「—」）。

public import VersoModels
public import VersoStorage

public enum Pricing {
  /// 北京时间周一至周五 9:00–12:00、14:00–18:00 是高峰
  public static func isPeak(_ at: EpochMillis) -> Bool { false }

  /// 按每条记录所在时段分别计价，四舍五入到分；任一单价没填返回 nil
  public static func estimateCost(_ rows: [UsageRow], _ price: Price) -> Double? { nil }
}
