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

  var sidebarFolders: [FolderRowModel] {
    tree.folders.compactMap { folder in
      let all = tree.feeds.filter { $0.folderId == folder.id }
      let children = all.filter(visible).map(row)
      let unread = counts.byFolder[folder.id] ?? folder.unread
      if hideRead, children.isEmpty, unread <= 0, selection != .folder(folder.id), renamingFolder != folder.id { return nil }
      return FolderRowModel(id: folder.id, name: folder.name, unread: unread, children: children, totalFeeds: all.count)
    }
  }

  var looseFeeds: [FeedRowModel] {
    tree.feeds.filter { $0.folderId == nil && visible($0) }.map(row)
  }

  func folder(_ id: Int64) -> Folder? { tree.folders.first { $0.id == id } }
}
