// 侧栏的文件夹和订阅源行、就地重命名、确认对话框（路线 A：对齐 Folo 紧凑行高 26pt、去冗余文件夹图标、柔和错误图标）。

import AppKit
import SwiftUI
import VersoModels

struct FolderSection: View {
  let app: AppStore
  let folder: FolderRowModel

  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent
  @Environment(\.versoReduceMotion) private var reduceMotion
  @State private var hovered = false
  @State private var chevronHovered = false
  @State private var targeted = false

  private var isDark: Bool { scheme == .dark }
  private var expanded: Bool { !app.collapsedFolders.contains(folder.id) }
  private var active: Bool { app.selection == .folder(folder.id) }

  private func toggleExpanded() {
    if expanded { app.collapsedFolders.insert(folder.id) } else { app.collapsedFolders.remove(folder.id) }
  }

  var body: some View {
    VStack(spacing: 1) {
      headerRow
      if expanded && !folder.children.isEmpty {
        VStack(spacing: 1) {
          ForEach(folder.children) { FeedRow(app: app, feed: $0, indented: true) }
        }
      }
    }
  }

  private var headerRow: some View {
    HStack(spacing: 2) {
      Button {
        toggleExpanded()
      } label: {
        Image(systemName: "chevron.right")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(VersoPalette.faint(isDark))
          .rotationEffect(.degrees(expanded ? 90 : 0))
          .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: expanded)
          .frame(width: 22, height: 22)
          .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
              .fill(chevronHovered ? VersoPalette.sel(isDark).opacity(0.65) : .clear)
          )
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { chevronHovered = $0 }
      .accessibilityLabel("\(expanded ? "折叠" : "展开") \(folder.name)")

      if app.renamingFolder == folder.id {
        RenameField(initial: folder.name) { app.renameFolder(folder.id, to: $0) }
      } else {
        HStack(spacing: 4) {
          Text(folder.name)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(VersoPalette.ink(isDark))
            .lineLimit(1)
            .truncationMode(.tail)
          Spacer(minLength: 4)
          if !expanded {
            UnreadBadge(count: folder.unread, showNumber: app.settings.sidebarShowUnreadCount)
          }
        }
        .padding(.leading, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { toggleExpanded() }
        .onTapGesture(count: 1) { app.select(.folder(folder.id)) }
      }
    }
    .padding(.leading, 4)
    .padding(.trailing, 10)
    .frame(height: 26)
    .background(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(active ? VersoPalette.sel(isDark) : hovered ? VersoPalette.sel(isDark).opacity(0.5) : .clear)
    )
    .overlay {
      if targeted {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .strokeBorder(accent.color(dark: isDark), lineWidth: 1.5)
      }
    }
    .onHover { hovered = $0 }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
    .dropDestination(for: String.self) { items, _ in
      FeedDrag.ids(items).forEach { app.moveFeed($0, to: folder.id) }
      return true
    } isTargeted: { targeted = $0 }
    .contextMenu { menu }
  }

  @ViewBuilder private var menu: some View {
    Button("全部标为已读") { app.markAllRead(.folder(folder.id)) }.disabled(folder.unread <= 0)
    Button("刷新此文件夹") { app.refresh(.folder(folder.id)) }.disabled(folder.totalFeeds == 0 || app.refreshing != nil)
    Divider()
    Button("重命名") { app.renamingFolder = folder.id }
    Button("解散文件夹…", role: .destructive) { app.confirmUngroup = app.folder(folder.id) }
  }
}

struct FeedRow: View {
  let app: AppStore
  let feed: FeedRowModel
  var indented: Bool = false

  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoReduceMotion) private var reduceMotion
  @State private var hovered = false

  private var isDark: Bool { scheme == .dark }
  private var active: Bool { app.selection == .feed(feed.id) }

  var body: some View {
    Button {
      app.select(.feed(feed.id))
    } label: {
      HStack(spacing: 8) {
        FeedIcon(title: feed.title, iconURL: feed.iconURL, size: 16)
        Text(feed.title)
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(VersoPalette.ink(isDark))
          .lineLimit(1)
          .truncationMode(.tail)
        if feed.errorMessage != nil {
          Image(systemName: "exclamationmark.circle.fill")
            .font(.system(size: 12))
            .foregroundStyle(VersoPalette.danger(isDark))
            .accessibilityLabel("刷新失败")
        }
        Spacer(minLength: 4)
        UnreadBadge(count: feed.unread, showNumber: app.settings.sidebarShowUnreadCount)
      }
      .padding(.leading, indented ? 28 : 10)
      .padding(.trailing, 10)
      .frame(height: 26)
      .background(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(active ? VersoPalette.sel(isDark) : hovered ? VersoPalette.sel(isDark).opacity(0.5) : .clear)
      )
      .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
    .help(feed.errorMessage ?? feed.title)
    .draggable(FeedDrag.payload(feed.id))
    .contextMenu { FeedMenu(app: app, feed: feed) }
  }
}

private struct FeedMenu: View {
  let app: AppStore
  let feed: FeedRowModel

  var body: some View {
    let full = app.feedsById[feed.id]
    Button("全部标为已读") { app.markAllRead(.feed(feed.id)) }.disabled(feed.unread <= 0)
    Divider()
    Button("刷新") { app.refresh(.feed(feed.id)) }.disabled(app.refreshing != nil)
    Button("编辑订阅…") { app.editingFeed = full }
    Menu("移动到文件夹") {
      Toggle("不放入文件夹", isOn: Binding(get: { feed.folderId == nil }, set: { _ in app.moveFeed(feed.id, to: nil) }))
      if !app.tree.folders.isEmpty { Divider() }
      ForEach(app.tree.folders) { f in
        Toggle(f.name, isOn: Binding(get: { feed.folderId == f.id }, set: { _ in app.moveFeed(feed.id, to: f.id) }))
      }
      Divider()
      Button("新建文件夹并移入…") { app.newFolderForFeed = full }
    }
    Divider()
    if let site = full?.siteUrl { Button("打开网站") { app.openExternal(site) } }
    if let url = full?.feedUrl { Button("复制订阅地址") { app.copy(url, done: "已复制订阅地址") } }
    Divider()
    Button("取消订阅…", role: .destructive) { app.confirmUnsubscribe = full }
  }
}

/// 就地重命名：回车或失去焦点提交，Esc 取消
struct RenameField: View {
  let initial: String
  let onDone: (String?) -> Void
  @State private var text = ""
  @State private var done = false
  @FocusState private var focused: Bool

  var body: some View {
    TextField("文件夹名称", text: $text)
      .textFieldStyle(.roundedBorder)
      .controlSize(.small)
      .focused($focused)
      .onAppear {
        text = initial
        focused = true
      }
      .onSubmit { finish(text) }
      .onExitCommand { finish(nil) }
      .onChange(of: focused) { _, f in if !f { finish(text) } }
      .accessibilityLabel("文件夹名称")
  }

  private func finish(_ value: String?) {
    guard !done else { return }
    done = true
    onDone(value)
  }
}

struct NewFolderField: View {
  let app: AppStore
  var body: some View {
    RenameField(initial: "新建文件夹") { app.renameFolder(nil, to: $0) }
  }
}

/// 取消订阅、解散文件夹、新建文件夹并移入的确认对话框
struct SidebarDialogs: ViewModifier {
  @Bindable var app: AppStore
  @State private var newFolderName = ""

  func body(content: Content) -> some View {
    content
      .alert("取消订阅", isPresented: present(\.confirmUnsubscribe), presenting: app.confirmUnsubscribe) { feed in
        Button("保留", role: .cancel) {}
        Button("取消订阅", role: .destructive) { app.unsubscribe(feed) }
      } message: { feed in
        Text("确定要取消订阅「\(feed.title)」吗？该源下的本地文章与译文缓存也会一并删除。")
      }
      .alert("解散文件夹", isPresented: present(\.confirmUngroup), presenting: app.confirmUngroup) { folder in
        Button("取消", role: .cancel) {}
        Button("解散文件夹", role: .destructive) { app.ungroup(folder) }
      } message: { folder in
        Text("确定要解散文件夹「\(folder.name)」吗？里面的订阅源不会被删除，会自动移回顶层列表。")
      }
      .alert("新建文件夹", isPresented: present(\.newFolderForFeed), presenting: app.newFolderForFeed) { feed in
        TextField("输入文件夹名称", text: $newFolderName)
        Button("取消", role: .cancel) { newFolderName = "" }
        Button("创建并移入") {
          app.createFolder(newFolderName, moving: feed.id)
          newFolderName = ""
        }
        .disabled(newFolderName.trimmingCharacters(in: .whitespaces).isEmpty)
      } message: { feed in
        Text("将「\(feed.title)」移入新建文件夹：")
      }
  }

  private func present<T>(_ key: ReferenceWritableKeyPath<AppStore, T?>) -> Binding<Bool> {
    Binding(get: { app[keyPath: key] != nil }, set: { if !$0 { app[keyPath: key] = nil } })
  }
}
