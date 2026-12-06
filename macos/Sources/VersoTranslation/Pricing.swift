// DeepSeek 峰谷计价（移植自 src/main/services/translation/pricing.ts）。
// 官网另说明中国法定节假日全天按非高峰计，这里不维护节假日表，节假日按工作日估算。

import Foundation
public import VersoModels
public import VersoStorage

public enum Pricing {
  private static let beijingCalendar: Calendar = {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
    return cal
  }()

  /// 北京时间周一至周五 9:00–12:00、14:00–18:00 是高峰
  public static func isPeak(_ at: EpochMillis) -> Bool {
    let date = Date(timeIntervalSince1970: Double(at) / 1000)
    let comps = beijingCalendar.dateComponents([.weekday, .hour], from: date)
    guard let weekday = comps.weekday, let hour = comps.hour else { return false }
    // Gregorian: 1 = 周日，7 = 周六
    if weekday == 1 || weekday == 7 { return false }
    return (hour >= 9 && hour < 12) || (hour >= 14 && hour < 18)
  }

  /// 按每条记录所在时段分别计价，四舍五入到分；任一单价没填返回 nil
  public static func estimateCost(_ rows: [UsageRow], _ price: Price) -> Double? {
    guard
      let inputPerM = price.inputPerM,
      let outputPerM = price.outputPerM,
      let offPeakInputPerM = price.offPeakInputPerM,
      let offPeakOutputPerM = price.offPeakOutputPerM
    else { return nil }
    var total = 0.0
    for r in rows {
      let peak = isPeak(r.at)
      total += Double(r.input) * (peak ? inputPerM : offPeakInputPerM)
        + Double(r.output) * (peak ? outputPerM : offPeakOutputPerM)
    }
    return ((total / 1_000_000) * 100).rounded() / 100
  }
}
