// DeepSeek 峰谷计价测试（移植自 tests/translation/pricing.test.ts）。

import Foundation
import Testing
import VersoModels
import VersoStorage
@testable import VersoTranslation

@Suite("DeepSeek 峰谷定价")
struct PricingTests {
  // 北京时间 → 毫秒
  private static func bj(_ iso: String) -> EpochMillis {
    let f = ISO8601DateFormatter()
    let date = f.date(from: "\(iso)+08:00")!
    return EpochMillis(date.timeIntervalSince1970 * 1000)
  }

  private static let price = Price(inputPerM: 2, outputPerM: 8, offPeakInputPerM: 1, offPeakOutputPerM: 4)

  @Test("工作日 9–12、14–18 点（北京时间）是高峰，其余是非高峰")
  func peakHours() {
    // 2026-11-30 是周一
    #expect(Pricing.isPeak(Self.bj("2026-11-30T09:00:00")) == true)
    #expect(Pricing.isPeak(Self.bj("2026-11-30T11:59:59")) == true)
    #expect(Pricing.isPeak(Self.bj("2026-11-30T12:00:00")) == false)
    #expect(Pricing.isPeak(Self.bj("2026-11-30T13:30:00")) == false)
    #expect(Pricing.isPeak(Self.bj("2026-11-30T14:00:00")) == true)
    #expect(Pricing.isPeak(Self.bj("2026-11-30T18:00:00")) == false)
    #expect(Pricing.isPeak(Self.bj("2026-11-30T08:59:59")) == false)
    // 周六、周日全天非高峰
    #expect(Pricing.isPeak(Self.bj("2026-11-28T10:00:00")) == false)
    #expect(Pricing.isPeak(Self.bj("2026-11-29T15:00:00")) == false)
  }

  @Test("按每条记录所在时段分别计价")
  func estimateByPeriod() {
    let rows = [
      UsageRow(articleId: nil, input: 1_000_000, output: 1_000_000, at: Self.bj("2026-11-30T10:00:00")), // 高峰 2 + 8
      UsageRow(articleId: nil, input: 1_000_000, output: 1_000_000, at: Self.bj("2026-11-30T20:00:00")) // 非高峰 1 + 4
    ]
    #expect(Pricing.estimateCost(rows, Self.price) == 15)
  }

  @Test("有单价没填时不估算")
  func nilWhenPriceMissing() {
    var partial = Self.price
    partial.offPeakInputPerM = nil
    #expect(Pricing.estimateCost([], partial) == nil)
  }
}
