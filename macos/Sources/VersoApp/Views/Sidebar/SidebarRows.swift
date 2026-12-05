// 侧栏的文件夹和订阅源行、就地重命名、确认对话框。

import AppKit
import SwiftUI
import VersoModels

struct FolderSection: View {
  let app: AppStore
  let folder: FolderRowModel
  @State private var targeted = false

  private var expanded: Binding<Bool> {
    Binding(
      get: { !app.collapsedFolders.contains(folder.id) },
      set: { open in
        if open { app.collapsedFolders.remove(folder.id) } else { app.collapsedFolders.insert(folder.id) }
      })
  }

  var body: some View {
    DisclosureGroup(isExpanded: expanded) {
      ForEach(folder.children) { FeedRow(app: app, feed: $0) }
    } label: {
      label
        .tag(SidebarItem.folder(folder.id))
        .background(targeted ? Color.accentColor.opacity(0.2) : .clear, in: .rect(cornerRadius: 5))
        .dropDestination(for: String.self) { items, _ in
          FeedDrag.ids(items).forEach { app.moveFeed($0, to: folder.id) }
          return true
        } isTargeted: { targeted = $0 }
        .contextMenu { menu }
    }
  }

  @ViewBuilder private var label: some View {
    if app.renamingFolder == folder.id {
      RenameField(initial: folder.name) { app.renameFolder(folder.id, to: $0) }
    } else {
      HStack {
        Label(folder.name, systemImage: "folder").fontWeight(.semibold)
        Spacer()
        if !expanded.wrappedValue { UnreadBadge(count: folder.unread, showNumber: app.settings.sidebarShowUnreadCount) }
      }
    }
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

  var body: some View {
    HStack(spacing: 8) {
      FeedIcon(title: feed.title, iconURL: feed.iconURL, size: 16)
      Text(feed.title).lineLimit(1).foregroundStyle(feed.errorMessage == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.red))
      if feed.errorMessage != nil {
        Image(systemName: "xmark.circle.fill").foregroundStyle(.red).imageScale(.small).accessibilityLabel("刷新失败")
      }
      Spacer(minLength: 4)
      UnreadBadge(count: feed.unread, showNumber: app.settings.sidebarShowUnreadCount)
    }
    .contentShape(.rect)
    // 直接把 toolTip 挂到所属 NSTableCellView：SwiftUI List + draggable 下 .help() 不触发
    .background(RowToolTip(text: feed.errorMessage ?? feed.title))
    .tag(SidebarItem.feed(feed.id))
    .draggable(FeedDrag.payload(feed.id))
    .contextMenu { FeedMenu(app: app, feed: feed) }
  }
}

/// 把原生 toolTip 直接设在所属 NSTableCellView 上，绕开 SwiftUI List + draggable 吞掉 .help() 的问题。
private struct RowToolTip: NSViewRepresentable {
  let text: String?

  func makeNSView(context: Context) -> ToolTipHostView {
    let view = ToolTipHostView()
    view.text = text
    return view
  }

  func updateNSView(_ nsView: ToolTipHostView, context: Context) {
    nsView.text = text
    nsView.apply()
  }

  static func dismantleNSView(_ nsView: ToolTipHostView, coordinator: ()) {
    nsView.clear()
  }
}

private final class ToolTipHostView: NSView {
  var text: String?
  private weak var targetView: NSView?

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewWillMove(toSuperview newSuperview: NSView?) {
    if newSuperview == nil { clear() }
    super.viewWillMove(toSuperview: newSuperview)
  }

  override func viewDidMoveToSuperview() {
    super.viewDidMoveToSuperview()
    apply()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    apply()
  }

  func apply() {
    let target = enclosingCellView()
    if targetView !== target {
      targetView?.toolTip = nil
      targetView = target
    }
    if target?.toolTip != text { target?.toolTip = text }
  }

  func clear() {
    targetView?.toolTip = nil
    targetView = nil
  }

  private func enclosingCellView() -> NSView? {
    var current = superview
    while let view = current {
      if view is NSTableCellView || view is NSTableRowView { return view }
      current = view.superview
    }
    return nil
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
