// 侧栏（路线 A）：52pt 无边框顶栏 + 全部/未读/星标 + 紧凑可折叠订阅树 + 底部常驻设置入口。
// 数据来自 AppStore（observeTree + CountsService.observe），写操作后不手动刷新。

import SwiftUI
import VersoModels

struct SidebarView: View {
  @Bindable var app: AppStore
  @Environment(\.colorScheme) private var scheme

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    VStack(spacing: 0) {
      topBar
      smartSection
      subscriptionsTree
    }
    .frame(maxHeight: .infinity)
    .background(VersoPalette.side(isDark))
    .modifier(SidebarDialogs(app: app))
    .accessibilityElement(children: .contain)
    .accessibilityLabel("订阅")
  }

  /// 52pt 顶栏：左侧留给窗口交通灯，右侧放「添加订阅」「设置」「收起侧栏」
  private var topBar: some View {
    HStack(spacing: 2) {
      Spacer()
      VersoIconButton(systemImage: "plus", helpText: "添加订阅（⌘N）") {
        app.showAddFeed = true
      }
      TopBarSettingsButton()
      VersoIconButton(systemImage: "sidebar.left", helpText: "收起侧栏" + app.settings.shortcutHint(.toggleSidebar)) {
        app.toggleSidebar()
      }
    }
    .padding(.leading, 80)
    .padding(.trailing, 10)
    .frame(height: 52)
    .background(WindowDragArea())
  }

  private var smartSection: some View {
    VStack(spacing: 1) {
      SmartRow(app: app, item: .all, title: "全部", icon: "tray", count: nil)
      SmartRow(app: app, item: .unread, title: "未读", icon: "record.circle", count: app.counts.unread)
      SmartRow(app: app, item: .starred, title: "星标", icon: "star.fill", count: app.counts.starred)
      SmartRow(app: app, item: .notes, title: "笔记", icon: "note.text", count: nil)
    }
    .padding(.horizontal, 8)
    .padding(.bottom, 8)
  }

  private var subscriptionsTree: some View {
    ScrollView(.vertical) {
      LazyVStack(alignment: .leading, spacing: 2) {
        SubscriptionsHeader(app: app)
        if app.creatingFolder {
          NewFolderField(app: app)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
        }
        if app.treeLoaded && app.tree.feeds.isEmpty && app.tree.folders.isEmpty {
          sidebarEmptyState
        } else {
          ForEach(app.sidebarFolders) { FolderSection(app: app, folder: $0) }
          ForEach(app.looseFeeds) { FeedRow(app: app, feed: $0, indented: false) }
        }
      }
      .padding(.horizontal, 8)
      .padding(.bottom, 12)
      .background(OverlayScrollEnforcer())
    }
    .frame(maxHeight: .infinity)
  }

  private var sidebarEmptyState: some View {
    VStack(spacing: 10) {
      Text("还没有订阅。添加一个网站，或者导入其他阅读器的 OPML。")
        .font(.system(size: 12.5))
        .foregroundStyle(VersoPalette.faint(isDark))
        .multilineTextAlignment(.center)
      Button {
        app.showAddFeed = true
      } label: {
        Label("添加订阅", systemImage: "plus")
      }
      .buttonStyle(.verso(.primary, size: .sm))
      Button("导入 OPML") {
        app.importOPML()
      }
      .buttonStyle(.verso(.secondary, size: .sm))
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, 12)
    .padding(.top, 24)
  }
}

/// 顶栏「设置」图标按钮（复用与 VersoIconButton 一致的悬停质感）
private struct TopBarSettingsButton: View {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoReduceMotion) private var reduceMotion
  @State private var hovered = false

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    SettingsLink {
      Image(systemName: "gearshape")
        .font(.system(size: 15, weight: .regular))
        .foregroundStyle(hovered ? VersoPalette.ink(isDark) : VersoPalette.muted(isDark))
        .frame(width: 30, height: 30)
        .background(
          RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(hovered ? VersoPalette.sel(isDark).opacity(0.65) : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: hovered)
    .help("设置（⌘,）")
    .accessibilityLabel("设置")
  }
}

/// 未读数：数字或小圆点（「侧栏显示未读数」关闭时）
struct UnreadBadge: View {
  let count: Int
  let showNumber: Bool
  @Environment(\.colorScheme) private var scheme

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    if count > 0 {
      if showNumber {
        Text(String(count))
          .font(.system(size: 10.5, weight: .regular).monospacedDigit())
          .foregroundStyle(VersoPalette.faint(isDark))
          .accessibilityLabel("\(count) 篇未读")
      } else {
        Circle()
          .fill(VersoPalette.faint(isDark).opacity(0.7))
          .frame(width: 6, height: 6)
          .accessibilityLabel("\(count) 篇未读")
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

  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoReduceMotion) private var reduceMotion
  @State private var hovered = false

  private var isDark: Bool { scheme == .dark }
  private var active: Bool { app.selection == item }

  var body: some View {
    Button {
      app.select(item)
    } label: {
      HStack(spacing: 9) {
        Image(systemName: icon)
          .font(.system(size: 14, weight: .regular))
          .foregroundStyle(item == .starred ? VersoPalette.amberStar(isDark) : VersoPalette.muted(isDark))
          .frame(width: 16)
        Text(title)
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(VersoPalette.ink(isDark))
        Spacer(minLength: 4)
        if let count { UnreadBadge(count: count, showNumber: app.settings.sidebarShowUnreadCount) }
      }
      .padding(.horizontal, 10)
      .frame(height: 32)
      .background(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(active ? VersoPalette.sel(isDark) : hovered ? VersoPalette.sel(isDark).opacity(0.5) : .clear)
      )
      .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
    .contextMenu {
      if item != .starred && item != .notes {
        Button("全部标为已读") { app.markAllRead(item) }.disabled(app.counts.unread <= 0)
      }
    }
  }
}

private struct SubscriptionsHeader: View {
  let app: AppStore
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent
  @State private var targeted = false

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    HStack {
      Text("订阅")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(VersoPalette.faint(isDark))
      Spacer()
      FeedSortMenu(app: app)
      VersoIconButton(systemImage: "folder.badge.plus", helpText: "新建文件夹", size: 24, iconSize: 13) {
        app.creatingFolder = true
      }
    }
    .padding(.leading, 10)
    .padding(.trailing, 4)
    .frame(height: 28)
    .overlay {
      if targeted {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .strokeBorder(accent.color(dark: isDark), lineWidth: 1.5)
      }
    }
    .dropDestination(for: String.self) { items, _ in
      FeedDrag.ids(items).forEach { app.moveFeed($0, to: nil) }
      return true
    } isTargeted: { targeted = $0 }
    .help("把订阅拖到这里可以移出文件夹")
  }
}

/// 订阅源在文件夹内的排序方式（文件夹本身的顺序不变）
private struct FeedSortMenu: View {
  let app: AppStore
  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  private var isDark: Bool { scheme == .dark }
  private var order: Binding<FeedSortOrder> {
    Binding(get: { app.settings.feedSortOrder }, set: { v in app.updateSettings { $0.feedSortOrder = v } })
  }

  var body: some View {
    Menu {
      Picker("订阅排序", selection: order) {
        ForEach(FeedSortOrder.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      .pickerStyle(.inline)
      .labelsHidden()
      if app.settings.feedSortOrder == .mostRead {
        Divider()
        Text("按最近 60 天读过的篇数，每天更新一次")
      }
    } label: {
      Image(systemName: "arrow.up.arrow.down")
        .font(.system(size: 12, weight: .regular))
        .foregroundStyle(hovered ? VersoPalette.ink(isDark) : VersoPalette.muted(isDark))
        .frame(width: 24, height: 24)
        .background(
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(hovered ? VersoPalette.sel(isDark).opacity(0.65) : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .frame(width: 24, height: 24)
    .onHover { hovered = $0 }
    .help("订阅排序：\(app.settings.feedSortOrder.title)")
    .accessibilityLabel("订阅排序")
  }
}

/// 拖动的订阅源用字符串「verso-feed:<id>」表示
enum FeedDrag {
  static func payload(_ id: Int64) -> String { "verso-feed:\(id)" }
  static func ids(_ items: [String]) -> [Int64] {
    items.compactMap { $0.hasPrefix("verso-feed:") ? Int64($0.dropFirst("verso-feed:".count)) : nil }
  }
}
