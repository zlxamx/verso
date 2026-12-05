// 侧栏：全部 / 未读 / 星标，文件夹树（可折叠、就地重命名、拖入拖出），出错的源标红，右键菜单。
// 数据来自 AppStore（observeTree + CountsService.observe），写操作后不手动刷新。

import SwiftUI
import VersoModels

struct SidebarView: View {
  @Bindable var app: AppStore

  private var selection: Binding<SidebarItem?> {
    Binding(get: { app.selection }, set: { if let s = $0 { app.select(s) } })
  }

  var body: some View {
    List(selection: selection) {
      Section {
        SmartRow(app: app, item: .all, title: "全部", icon: "tray", count: nil)
        SmartRow(app: app, item: .unread, title: "未读", icon: "circle.inset.filled", count: app.counts.unread)
        SmartRow(app: app, item: .starred, title: "星标", icon: "star.fill", count: app.counts.starred)
      }
      Section {
        if app.creatingFolder { NewFolderField(app: app) }
        if app.treeLoaded && app.tree.feeds.isEmpty && app.tree.folders.isEmpty {
          Text("还没有订阅").font(.callout).foregroundStyle(.secondary)
        }
        ForEach(app.sidebarFolders) { FolderSection(app: app, folder: $0) }
        ForEach(app.looseFeeds) { FeedRow(app: app, feed: $0) }
      } header: {
        SubscriptionsHeader(app: app)
      }
    }
    .listStyle(.sidebar)
    // S5-06：与列表栏、正文栏一样，等列表第一次上屏后再放出工具栏按钮
    .toolbar {
      if app.reader.bridgeCreated {
        ToolbarItem {
          Button { app.showAddFeed = true } label: { Label("添加订阅", systemImage: "plus") }
            .help("添加订阅（⌘N）")
        }
        ToolbarItem {
          SettingsLink { Label("设置", systemImage: "gearshape") }
            .help("设置（⌘,）")
        }
      }
    }
    .modifier(SidebarDialogs(app: app))
    .accessibilityLabel("订阅")
  }
}

/// 未读数：数字或小圆点（「侧栏显示未读数」关闭时）
struct UnreadBadge: View {
  let count: Int
  let showNumber: Bool
  var body: some View {
    if count > 0 {
      if showNumber {
        Text(String(count)).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
          .accessibilityLabel("\(count) 篇未读")
      } else {
        Circle().fill(.secondary.opacity(0.7)).frame(width: 6, height: 6).accessibilityLabel("\(count) 篇未读")
      }
    }
  }
}

private struct SmartRow: View {
  let app: AppStore
  let item: SidebarItem
  let title: String
  let icon: String
  let count: Int?

  var body: some View {
    HStack {
      Label {
        Text(title)
      } icon: {
        Image(systemName: icon).foregroundStyle(item == .starred ? AnyShapeStyle(Color.yellow) : AnyShapeStyle(.secondary))
      }
      Spacer()
      if let count { UnreadBadge(count: count, showNumber: app.settings.sidebarShowUnreadCount) }
    }
    .tag(item)
    .contextMenu {
      if item != .starred {
        Button("全部标为已读") { app.markAllRead(item) }.disabled(app.counts.unread <= 0)
      }
    }
  }
}

private struct SubscriptionsHeader: View {
  let app: AppStore
  @State private var targeted = false

  var body: some View {
    HStack {
      Text("订阅")
      Spacer()
      Button { app.creatingFolder = true } label: { Image(systemName: "folder.badge.plus") }
        .buttonStyle(.borderless)
        .help("新建文件夹")
        .accessibilityLabel("新建文件夹")
    }
    .padding(.vertical, 2)
    .background(targeted ? Color.accentColor.opacity(0.2) : .clear, in: .rect(cornerRadius: 5))
    .dropDestination(for: String.self) { items, _ in
      FeedDrag.ids(items).forEach { app.moveFeed($0, to: nil) }
      return true
    } isTargeted: { targeted = $0 }
    .help("把订阅拖到这里可以移出文件夹")
  }
}

/// 拖动的订阅源用字符串「verso-feed:<id>」表示
enum FeedDrag {
  static func payload(_ id: Int64) -> String { "verso-feed:\(id)" }
  static func ids(_ items: [String]) -> [Int64] {
    items.compactMap { $0.hasPrefix("verso-feed:") ? Int64($0.dropFirst("verso-feed:".count)) : nil }
  }
}
