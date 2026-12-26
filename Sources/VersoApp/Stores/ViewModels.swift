// 界面层的值类型：Store 预先算好，行视图只接收这些值（Equatable，避免无关变化触发重绘）。

import Foundation
import VersoModels

/// 侧栏选中项：文章范围与契约 §1 的 Scope 一一对应；「笔记」（N1-04）、「书架」不是文章范围，scope 为 nil
enum SidebarItem: Hashable, Sendable {
  case all, unread, starred, folder(Int64), feed(Int64), notes, shelf

  /// nil = 笔记页、书架：文章列表不查询，「全部标为已读」不可用
  var scope: Scope? {
    switch self {
    case .notes, .shelf: nil
    case .all: .all
    case .unread: .unread
    case .starred: .starred
    case .folder(let id): .folder(id)
    case .feed(let id): .feed(id)
    }
  }

  /// 会被删掉的范围；其余为 nil
  var feedOrFolder: SidebarItem? {
    switch self {
    case .feed, .folder: self
    case .all, .unread, .starred, .notes, .shelf: nil
    }
  }

  init(_ scope: Scope) {
    switch scope {
    case .all: self = .all
    case .unread: self = .unread
    case .starred: self = .starred
    case .folder(let id): self = .folder(id)
    case .feed(let id): self = .feed(id)
    }
  }
}

/// 侧栏里的一个订阅源
struct FeedRowModel: Identifiable, Equatable {
  let id: Int64
  let title: String
  let iconURL: URL?
  let unread: Int
  /// 有值 = 上次刷新失败，侧栏标红，悬停显示这段文字
  let errorMessage: String?
  let folderId: Int64?
}

/// 侧栏里的一个文件夹（children 已按「隐藏已读的源」过滤）
struct FolderRowModel: Identifiable, Equatable {
  let id: Int64
  let name: String
  let unread: Int
  let children: [FeedRowModel]
  /// 文件夹里的源总数（未过滤），用来判断「刷新此文件夹」是否可用
  let totalFeeds: Int
}

/// 文章列表的一行
struct ArticleRowModel: Identifiable, Equatable {
  let id: Int64
  let feedId: Int64
  let feedTitle: String
  let feedIconURL: URL?
  /// 主标题：已按「无标题」「只显示译文」处理好（无标题时是摘要前 80 字或「（空内容）」）
  let primaryTitle: String
  /// 第二行中文标题：双语模式且有译文标题时才有
  let secondaryTitle: String?
  /// 原标题（速览模式左列、复制标题用）
  let originalTitle: String
  /// 译文标题（速览模式右列）
  let titleZh: String?
  /// 摘要；无标题的文章摘要已作为主标题，这里为空
  let snippet: String
  let untitled: Bool
  /// 「刚刚 / 5 分钟前 / … / 2026 年 11 月 28 日」
  let timeText: String
  /// 「2026 年 11 月 28 日」，悬停提示用
  let fullDateText: String
  let isRead: Bool
  let isStarred: Bool
  /// 「已翻译」/「部分已译」/ nil
  let badge: String?
  /// 缩略图（播客用封面）；关掉「显示文章缩略图」时为 nil
  let thumbnailURL: URL?
  /// 「读到 40%」；没停在 10%–85% 时为 nil
  let progressText: String?
}

/// 底部提示条（全部已读 + 撤销等）
struct ToastModel: Identifiable, Equatable {
  let id = UUID()
  var message: String
  /// 有值时显示一个按钮（如「撤销」）
  var actionLabel: String?
  /// 显示多久后自动消失
  var duration: Duration = .seconds(4)
}

enum TimeText {
  /// 与 src/renderer/src/lib/format.ts 的 relativeTime 相同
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
