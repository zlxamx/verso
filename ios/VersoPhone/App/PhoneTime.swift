// 相对时间，各页面共用。与 Mac 版 Sources/VersoApp/Stores/ViewModels.swift 的 TimeText.relative 相同（App 目标之间不能共享代码，照搬）。
import Foundation
import VersoModels

enum PhoneTime {
  static func nowMillis() -> EpochMillis { EpochMillis(Date().timeIntervalSince1970 * 1000) }

  /// 「刚刚 / 5 分钟前 / … / 2026 年 11 月 28 日」
  static func relative(_ ts: EpochMillis, now: EpochMillis = nowMillis()) -> String {
    let s = max(0, Int((Double(now - ts) / 1000).rounded()))
    if s < 60 { return "刚刚" }
    let m = Int((Double(s) / 60).rounded())
    if m < 60 { return "\(m) 分钟前" }
    let h = Int((Double(m) / 60).rounded())
    if h < 24 { return "\(h) 小时前" }
    let d = Int((Double(h) / 24).rounded())
    if d < 7 { return "\(d) 天前" }
    if d < 28 { return "\(Int((Double(d) / 7).rounded())) 周前" }
    let c = Calendar.current.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(ts) / 1000))
    return "\(c.year ?? 0) 年 \(c.month ?? 0) 月 \(c.day ?? 0) 日"
  }
}
