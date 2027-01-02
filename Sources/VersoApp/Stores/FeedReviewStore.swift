// 整理订阅：每个源最近发了多少、读了多少，把从来不读的挑出来，一次退订几个。
// 只看这台 Mac 上打开过的文章（article_opens）。这份记录是后来才有的，不满 60 天时从有记录那天算起。

import Foundation
import VersoModels

struct FeedReviewRow: Identifiable, Equatable {
  enum Group: Int, CaseIterable {
    /// 来了文章，没有打开过的记录
    case neverOpened
    case read
    /// 订阅（或有阅读记录）不到两周，或这段时间没有新文章：说明不了什么
    case tooEarly

    var title: String {
      switch self {
      case .neverOpened: "这段时间没打开过"
      case .read: "读过的"
      case .tooEarly: "刚订阅，或没有新文章"
      }
    }
  }

  let id: Int64
  let title: String
  let iconURL: URL?
  let group: Group
  let detail: String
  let error: String?
  /// 排序用
  let arrived: Int
  let opened: Int
}

@MainActor
@Observable
final class FeedReviewStore {
  static let days = 60
  static let settling: EpochMillis = 14 * 86_400_000

  private(set) var rows: [FeedReviewRow] = []
  /// 从哪天算起；有阅读记录不满 60 天时，recordsShort 为真
  private(set) var since: EpochMillis = 0
  private(set) var recordsShort = false
  private(set) var loaded = false
  private(set) var working = false
  private(set) var error: String?
  var selected: Set<Int64> = []
  @ObservationIgnored private let firstOpen: () throws(VersoError) -> EpochMillis?
  @ObservationIgnored private let load: (EpochMillis) throws(VersoError) -> [Int64: FeedReview]
  @ObservationIgnored private let remove: (Int64) async throws(VersoError) -> Void

  init(
    firstOpen: @escaping () throws(VersoError) -> EpochMillis?, load: @escaping (EpochMillis) throws(VersoError) -> [Int64: FeedReview],
    remove: @escaping (Int64) async throws(VersoError) -> Void
  ) {
    self.firstOpen = firstOpen
    self.load = load
    self.remove = remove
  }

  convenience init(app: AppStore) {
    let (repo, feeds) = (app.env.articleRepository, app.env.kit?.feeds)
    self.init(
      firstOpen: { () throws(VersoError) in try repo?.firstRecordedOpen() },
      load: { since throws(VersoError) in try repo?.feedReview(since: since) ?? [:] },
      remove: { id throws(VersoError) in try await feeds?.remove(id) })
  }

  func refresh(_ feeds: [Feed], now: EpochMillis = EpochMillis(Date().timeIntervalSince1970 * 1000)) {
    do throws(VersoError) {
      let window = now - EpochMillis(Self.days) * 86_400_000
      // 一条记录都没有：从现在算起，谁都不算「没打开过」
      let start = try firstOpen() ?? now
      since = max(window, start)
      recordsShort = start > window
      rows = Self.rows(feeds, try load(since), since: since, now: now)
      error = nil
    } catch { self.error = error.message }
    selected.formIntersection(rows.map(\.id))
    loaded = true
  }

  func rows(in group: FeedReviewRow.Group) -> [FeedReviewRow] { rows.filter { $0.group == group } }

  func toggleAll(in group: FeedReviewRow.Group) {
    let ids = rows(in: group).map(\.id)
    if selected.isSuperset(of: ids) { selected.subtract(ids) } else { selected.formUnion(ids) }
  }

  /// 逐个退订；中途出错就停下，已经退掉的算数。返回退了几个
  func unsubscribeSelected() async -> Int {
    working = true
    error = nil
    defer { working = false }
    var done: Set<Int64> = []
    for id in rows.map(\.id) where selected.contains(id) {
      do throws(VersoError) {
        try await remove(id)
        done.insert(id)
      } catch {
        self.error = error.message
        break
      }
    }
    selected.subtract(done)
    rows.removeAll { done.contains($0.id) }
    return done.count
  }

  static func rows(_ feeds: [Feed], _ stats: [Int64: FeedReview], since: EpochMillis, now: EpochMillis) -> [FeedReviewRow] {
    feeds.filter { !$0.isSavedPages }.map { f in
      let s = stats[f.id] ?? FeedReview(total: 0, arrived: 0, opened: 0, lastOpenedAt: nil, starred: 0, excerpts: 0, addedAt: now)
      let group: FeedReviewRow.Group =
        s.lastOpenedAt != nil || s.starred > 0 || s.excerpts > 0 ? .read : s.arrived == 0 || now - max(s.addedAt, since) < settling ? .tooEarly : .neverOpened
      return FeedReviewRow(
        id: f.id, title: f.title, iconURL: f.iconUrl.flatMap(URL.init(string:)), group: group, detail: detail(s, now: now),
        error: f.lastError.map { "更新失败：\($0.message)" }, arrived: s.arrived, opened: s.opened)
    }
    .sorted { a, b in
      if a.group != b.group { return a.group.rawValue < b.group.rawValue }
      // 读过的：读得少的在前；没读过的：发得多的在前
      if a.group == .read, a.opened != b.opened { return a.opened < b.opened }
      if a.arrived != b.arrived { return a.arrived > b.arrived }
      return a.title.localizedStandardCompare(b.title) == .orderedAscending
    }
  }

  static func detail(_ s: FeedReview, now: EpochMillis) -> String {
    var parts = [s.arrived == 0 ? "没有新文章" : "新文章 \(s.arrived) 篇"]
    if s.opened > 0 { parts.append("打开 \(s.opened) 篇") }
    if let t = s.lastOpenedAt { parts.append("上次打开 \(TimeText.relative(t, now: now))") }
    if s.starred > 0 { parts.append("星标 \(s.starred)") }
    if s.excerpts > 0 { parts.append("划线 \(s.excerpts)") }
    return parts.joined(separator: " · ")
  }
}
