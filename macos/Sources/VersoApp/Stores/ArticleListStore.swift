// 文章列表：游标分页，切换范围时测量耗时（S0-07）。
// 行数据在这里预先算好（时间文案、源名），行视图只接收值类型。

import Foundation
import VersoModels
import VersoStorage

struct ArticleRowModel: Identifiable, Equatable {
  let id: Int64
  let title: String
  let titleZh: String?
  let snippet: String
  let feedTitle: String
  let timeText: String
  let isRead: Bool
  let isStarred: Bool
  let translation: TranslationState
  let imageUrl: URL?
}

enum ScopeOption: Hashable, Identifiable {
  case all, unread, starred, feed(Int64, String)
  var id: String { label }
  var scope: Scope {
    switch self {
    case .all: .all
    case .unread: .unread
    case .starred: .starred
    case .feed(let id, _): .feed(id)
    }
  }
  var label: String {
    switch self {
    case .all: "全部"
    case .unread: "未读"
    case .starred: "星标"
    case .feed(_, let t): t
    }
  }
}

@Observable
final class ArticleListStore {
  private(set) var rows: [ArticleRowModel] = []
  private(set) var scopeOptions: [ScopeOption] = [.all, .unread, .starred]
  private(set) var scope: ScopeOption = .all
  private(set) var lastSwitch: String = ""
  private(set) var totalLoaded = 0
  var selection: Int64?

  private let repo: ArticleRepository?
  private var feedTitles: [Int64: String] = [:]
  private var nextCursor: String?
  private var loadingMore = false
  private let relative = RelativeDateTimeFormatter()

  init(repo: ArticleRepository?) {
    self.repo = repo
    relative.locale = Locale(identifier: "zh_CN")
    relative.unitsStyle = .short
    feedTitles = (try? repo?.feedTitles()) ?? [:]
    scopeOptions += feedTitles.sorted { $0.value < $1.value }.map { .feed($0.key, $0.value) }
  }

  func select(scope option: ScopeOption) {
    let t0 = ContinuousClock.now
    scope = option
    let page = load(cursor: nil)
    rows = page.map
    nextCursor = page.next
    let queryMs = millis(since: t0)
    // 下一轮主循环时 SwiftUI 已经把新列表提交到 NSTableView，粗略算作「切换完成」
    DispatchQueue.main.async { [self] in
      lastSwitch = String(format: "切换「%@」：查询 %.1f ms，到下一帧 %.1f ms", option.label, queryMs, millis(since: t0))
      Log.info(lastSwitch)
    }
  }

  func loadMoreIfNeeded(current id: Int64) {
    guard !loadingMore, let cursor = nextCursor, rows.suffix(10).contains(where: { $0.id == id }) else { return }
    loadingMore = true
    let page = load(cursor: cursor)
    rows += page.map
    nextCursor = page.next
    loadingMore = false
  }

  private func load(cursor: String?) -> (map: [ArticleRowModel], next: String?) {
    guard let repo else { return ([], nil) }
    do {
      let page = try repo.list(ListQuery(scope: scope.scope, unreadOnly: false, cursor: cursor, limit: 100))
      return (page.items.map(row), page.nextCursor)
    } catch {
      Log.error("读取列表失败：\(error.detail ?? error.message)")
      return ([], nil)
    }
  }

  private func row(_ it: ArticleListItem) -> ArticleRowModel {
    ArticleRowModel(
      id: it.id, title: it.title, titleZh: it.titleZh, snippet: it.snippet,
      feedTitle: feedTitles[it.feedId] ?? "", timeText: relative.localizedString(for: Date(timeIntervalSince1970: Double(it.publishedAt) / 1000), relativeTo: .now),
      isRead: it.isRead, isStarred: it.isStarred, translation: it.translationState,
      imageUrl: (it.imageUrl ?? it.audio?.coverUrl).flatMap(URL.init(string:)))
  }
}
