// 本月用量（translator.ts 的 usageMonth）：本地时间自然月起点之后的 usage_log；费用按每条记录所在的北京时间峰谷分别计价。

public import Foundation
public import VersoModels
public import VersoStorage

public struct LiveUsageService: UsageService {
  let repo: TranslationRepository
  let settings: @Sendable () throws(VersoError) -> Settings
  let clock: any VersoClock
  let calendar: Calendar

  public init(
    db: LibraryDatabase, settings: @escaping @Sendable () throws(VersoError) -> Settings, clock: any VersoClock = SystemClock(),
    timeZone: TimeZone = .current
  ) {
    self.repo = TranslationRepository(db)
    self.settings = settings
    self.clock = clock
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = timeZone
    self.calendar = cal
  }

  public func month() async throws(VersoError) -> MonthUsage {
    let now = Date(timeIntervalSince1970: Double(clock.now()) / 1000)
    let start = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
    let rows = try repo.usage(since: EpochMillis(start.timeIntervalSince1970 * 1000))
    return MonthUsage(
      articles: Set(rows.compactMap(\.articleId)).count,
      inputTokens: rows.reduce(0) { $0 + $1.input },
      outputTokens: rows.reduce(0) { $0 + $1.output },
      estimatedCost: Pricing.estimateCost(rows, try settings().price))
  }
}
