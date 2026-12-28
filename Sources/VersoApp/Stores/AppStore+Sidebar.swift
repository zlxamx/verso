// 侧栏要显示的行：由树、计数、设置预先算好，视图只拿值。

import Foundation
import VersoModels

extension AppStore {
  /// 「隐藏已读的源」只在「只看未读」打开时生效（与 Electron 版相同）
  private var hideRead: Bool { settings.hideReadFeeds && unreadOnly }

  func unread(feed f: Feed) -> Int { counts.byFeed[f.id] ?? f.unread }

  private func row(_ f: Feed) -> FeedRowModel {
    FeedRowModel(
      id: f.id, title: f.title, iconURL: f.iconUrl.flatMap(URL.init(string:)), unread: unread(feed: f),
      errorMessage: f.lastError.map { "刷新失败：\($0.message)" }, folderId: f.folderId)
  }

  private func visible(_ f: Feed) -> Bool {
    !hideRead || unread(feed: f) > 0 || selection == .feed(f.id)
  }

  /// 只在文件夹内部排序；同分时按名称，再按添加顺序，保证每次结果一样
  private func sorted(_ feeds: [Feed]) -> [Feed] {
    func byName(_ a: Feed, _ b: Feed) -> Bool {
      let r = a.title.localizedStandardCompare(b.title)
      return r == .orderedSame ? false : r == .orderedAscending
    }
    switch settings.feedSortOrder {
    case .added: return feeds
    case .name: return stableSorted(feeds, byName)
    case .mostRead:
      return stableSorted(feeds) { a, b in
        let sa = readingScores[a.id] ?? 0, sb = readingScores[b.id] ?? 0
        return sa != sb ? sa > sb : byName(a, b)
      }
    }
  }

  /// 比较相等的保持原来的添加顺序
  private func stableSorted(_ feeds: [Feed], _ less: (Feed, Feed) -> Bool) -> [Feed] {
    feeds.enumerated().sorted { x, y in
      less(x.element, y.element) || (!less(y.element, x.element) && x.offset < y.offset)
    }.map(\.element)
  }

  var sidebarFolders: [FolderRowModel] {
    tree.folders.compactMap { folder in
      let all = sorted(tree.feeds.filter { $0.folderId == folder.id })
      let children = all.filter(visible).map(row)
      let unread = counts.byFolder[folder.id] ?? folder.unread
      if hideRead, children.isEmpty, unread <= 0, selection != .folder(folder.id), renamingFolder != folder.id { return nil }
      return FolderRowModel(id: folder.id, name: folder.name, unread: unread, children: children, totalFeeds: all.count)
    }
  }

  var looseFeeds: [FeedRowModel] {
    sorted(tree.feeds.filter { $0.folderId == nil && !$0.isSavedPages && visible($0) }).map(row)
  }

  func folder(_ id: Int64) -> Folder? { tree.folders.first { $0.id == id } }
}
