// 订阅源页要显示的行：由树、计数、设置、展开状态预先算好（纯函数，测试直接调），视图只拿值。
// 排序规则与 Mac 版侧栏（AppStore+Sidebar.swift）相同，只在文件夹内部排序。
import Foundation
import VersoModels

struct FeedsFeedRow: Identifiable, Equatable {
  let id: Int64
  let title: String
  let iconURL: URL?
  let unread: Int
  /// 有值 = 上次更新失败，名字下面写红字（「更新失败：……」）
  let errorMessage: String?
  let folderId: Int64?
  /// 在展开的文件夹里（缩进）
  let indented: Bool
}

struct FeedsFolderRow: Identifiable, Equatable {
  let id: Int64
  let name: String
  let unread: Int
  let expanded: Bool
  let feedCount: Int
}

/// 「订阅源」分组里的一行：文件夹或订阅源，按显示顺序排好
enum FeedsRow: Identifiable, Equatable {
  case folder(FeedsFolderRow)
  case feed(FeedsFeedRow)

  var id: String {
    switch self {
    case .folder(let f): "folder-\(f.id)"
    case .feed(let f): "feed-\(f.id)"
    }
  }
}

enum FeedsMapper {
  static func errorText(_ error: VersoError) -> String { "更新失败：\(error.message)" }

  /// 先文件夹（按 sortOrder，库里已排好），展开的文件夹下面紧跟它的源；再是不在文件夹里的源
  static func rows(
    tree: FeedTree, counts: Counts?, expanded: Set<Int64>, sort: FeedSortOrder, scores: [Int64: Int] = [:]
  ) -> [FeedsRow] {
    func unread(_ f: Feed) -> Int { counts?.byFeed[f.id] ?? f.unread }
    func row(_ f: Feed, indented: Bool) -> FeedsRow {
      .feed(FeedsFeedRow(
        id: f.id, title: f.title, iconURL: f.iconUrl.flatMap(URL.init(string:)), unread: unread(f),
        errorMessage: f.lastError.map(errorText), folderId: f.folderId, indented: indented))
    }
    var out: [FeedsRow] = []
    for folder in tree.folders {
      let children = sorted(tree.feeds.filter { $0.folderId == folder.id }, sort, scores)
      let isOpen = expanded.contains(folder.id)
      out.append(.folder(FeedsFolderRow(
        id: folder.id, name: folder.name, unread: counts?.byFolder[folder.id] ?? folder.unread,
        expanded: isOpen, feedCount: children.count)))
      if isOpen { out += children.map { row($0, indented: true) } }
    }
    out += sorted(tree.feeds.filter { $0.folderId == nil }, sort, scores).map { row($0, indented: false) }
    return out
  }

  /// 同分时按名称，再按添加顺序，保证每次结果一样
  static func sorted(_ feeds: [Feed], _ sort: FeedSortOrder, _ scores: [Int64: Int]) -> [Feed] {
    func byName(_ a: Feed, _ b: Feed) -> Bool { a.title.localizedStandardCompare(b.title) == .orderedAscending }
    let less: (Feed, Feed) -> Bool
    switch sort {
    case .added: return feeds
    case .name: less = byName
    case .mostRead:
      less = { a, b in
        let sa = scores[a.id] ?? 0, sb = scores[b.id] ?? 0
        return sa != sb ? sa > sb : byName(a, b)
      }
    }
    return feeds.enumerated().sorted { x, y in
      less(x.element, y.element) || (!less(y.element, x.element) && x.offset < y.offset)
    }.map(\.element)
  }

  /// 底部「N 分钟前更新」：取所有源里最近一次抓取时间
  static func lastUpdated(_ tree: FeedTree) -> EpochMillis? { tree.feeds.compactMap(\.lastFetchedAt).max() }

  /// 导入结果的反馈文字
  static func importSummary(_ r: OPMLImportResult) -> String {
    var parts = ["导入了 \(r.feeds) 个订阅源"]
    if r.folders > 0 { parts[0] += "、\(r.folders) 个文件夹" }
    if r.skipped > 0 { parts.append("跳过 \(r.skipped) 个（已订阅或网址无效）") }
    return parts.joined(separator: "，") + "。" + (r.feeds > 0 ? "正在更新，失败的源会用红字标出。" : "")
  }

  /// 刷新结束的反馈文字；nil = 不用提示
  static func refreshSummary(_ s: RefreshSummary, manual: Bool) -> String? {
    let found = s.added > 0 ? "新增 \(s.added) 篇文章" : "已是最新"
    if !s.failed.isEmpty { return "\(manual ? "\(found)；" : "")\(s.failed.count) 个订阅源更新失败，已用红字标出" }
    return manual ? found : nil
  }
}

/// 与 Mac 版 TimeText.relative 相同（src/renderer/src/lib/format.ts 的 relativeTime）
enum FeedsTime {
  static func nowMillis() -> EpochMillis { EpochMillis(Date().timeIntervalSince1970 * 1000) }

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
