// 文章列表的值类型：Store 预先算好，行视图只接收这些值（Equatable）。
// 类型名都带 Article 前缀，避免和其他页面（M1/M3/M4）各自的小类型重名。
import Foundation
import VersoModels
import VersoTranslation

/// 列表的一行（普通列表和速览共用）
struct ArticleRowModel: Identifiable, Equatable, Sendable {
  let id: Int64
  let feedTitle: String
  let feedIconURL: URL?
  /// 源图标加载不出来时显示的首字
  let feedInitial: String
  /// 首字底色（ArticleListPalette.feedTints 的下标，按源 id 固定）
  let feedTint: Int
  /// 原标题；无标题时是摘要前 80 字或「（空内容）」
  let title: String
  /// 译文标题（普通列表第二行）
  let titleZh: String?
  /// 速览只显示一行：有译文显示译文，中文源或没译文显示原标题
  let skimTitle: String
  /// 「刚刚 / 5 分钟前 / … / 2026 年 11 月 28 日」（同 Mac 的 TimeText）
  let timeText: String
  let isRead: Bool
  let isStarred: Bool
  /// 「已翻译」：正文全部译完
  let translated: Bool
  let thumbnailURL: URL?

  static func make(_ it: ArticleListItem, feed: Feed?, now: EpochMillis) -> ArticleRowModel {
    let untitled = TitleFilter.isUntitled(it.title)
    let title = untitled ? (it.snippet.isEmpty ? "（空内容）" : String(it.snippet.prefix(80))) : it.title
    let feedTitle = feed?.title ?? ""
    return ArticleRowModel(
      id: it.id, feedTitle: feedTitle, feedIconURL: feed?.iconUrl.flatMap(URL.init(string:)),
      feedInitial: feedTitle.first.map { String($0).uppercased() } ?? "·",
      feedTint: Int(it.feedId.magnitude % UInt64(ArticleListPalette.feedTintCount)),
      title: title, titleZh: untitled ? nil : it.titleZh, skimTitle: untitled ? title : (it.titleZh ?? it.title),
      timeText: ArticleTimeText.relative(it.publishedAt, now: now),
      isRead: it.isRead, isStarred: it.isStarred, translated: it.translationState == .done,
      thumbnailURL: (it.audio?.coverUrl ?? it.imageUrl).flatMap(URL.init(string:)))
  }
}

/// 「今天 / 昨天 / 更早」
enum ArticleDayGroup: String, Sendable {
  case today = "今天"
  case yesterday = "昨天"
  case earlier = "更早"

  static func of(_ ts: EpochMillis, now: Date, calendar: Calendar) -> ArticleDayGroup {
    let date = Date(timeIntervalSince1970: Double(ts) / 1000)
    let today = calendar.startOfDay(for: now)
    if date >= today { return .today }
    let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
    return date >= yesterday ? .yesterday : .earlier
  }
}

struct ArticleSection: Identifiable, Equatable, Sendable {
  let id: ArticleDayGroup
  let rows: [ArticleRowModel]

  /// items 已按发布时间倒序；组按「今天、昨天、更早」排，组内保持原顺序
  static func group(_ items: [ArticleListItem], feeds: [Int64: Feed], now: Date, calendar: Calendar) -> [ArticleSection] {
    let nowMs = EpochMillis(now.timeIntervalSince1970 * 1000)
    var buckets: [ArticleDayGroup: [ArticleRowModel]] = [:]
    for it in items {
      buckets[ArticleDayGroup.of(it.publishedAt, now: now, calendar: calendar), default: []]
        .append(ArticleRowModel.make(it, feed: feeds[it.feedId], now: nowMs))
    }
    return [ArticleDayGroup.today, .yesterday, .earlier].compactMap { g in
      buckets[g].map { ArticleSection(id: g, rows: $0) }
    }
  }
}

/// 底部提示条：全部标为已读后带「撤销」，其他提示（刷新结果、出错）只有文字
struct ArticleListToast: Identifiable, Equatable {
  struct Undo: Equatable {
    let token: String
    /// 撤销时要在列表里恢复成未读的行
    let ids: [Int64]
    /// 全部标为已读前的分页游标（未读范围撤销前若翻页把游标清成 nil，撤销后恢复）
    let nextCursor: String?
  }

  let id = UUID()
  let message: String
  let undo: Undo?
}

/// 与 Mac 版 Sources/VersoApp/Stores/ViewModels.swift 的 TimeText 相同（App 目标之间不能共享代码，照搬）
enum ArticleTimeText {
  static func relative(_ ts: EpochMillis, now: EpochMillis = EpochMillis(Date().timeIntervalSince1970 * 1000)) -> String {
    let s = max(0, Int(((Double(now - ts)) / 1000).rounded()))
    if s < 60 { return "刚刚" }
    let m = Int((Double(s) / 60).rounded())
    if m < 60 { return "\(m) 分钟前" }
    let h = Int((Double(m) / 60).rounded())
    if h < 24 { return "\(h) 小时前" }
    let d = Int((Double(h) / 24).rounded())
    if d < 7 { return "\(d) 天前" }
    if d < 28 { return "\(Int((Double(d) / 7).rounded())) 周前" }
    return fullDate(ts)
  }

  static func fullDate(_ ts: EpochMillis) -> String {
    let c = Calendar.current.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(ts) / 1000))
    return "\(c.year ?? 0) 年 \(c.month ?? 0) 月 \(c.day ?? 0) 日"
  }
}
