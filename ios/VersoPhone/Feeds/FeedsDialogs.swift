// 订阅源页的弹窗：出错源的操作单、取消订阅 / 解散文件夹确认、重命名、新建文件夹、添加 / 编辑订阅源表单，
// 以及长按的上下文菜单。文案参考 Mac 版 SidebarRows.swift。
import Observation
import SwiftUI
import VersoModels

@Observable
final class FeedsDialogState {
  struct NewFolder: Identifiable {
    let id = UUID()
    /// 非空 = 建好后把这个源移进去
    let feedId: Int64?
  }

  enum Rename: Identifiable {
    case feed(Int64), folder(Int64)
    var id: String {
      switch self {
      case .feed(let id): "feed-\(id)"
      case .folder(let id): "folder-\(id)"
      }
    }
  }

  var addingFeed = false
  var importingOPML = false
  var errorFeed: Int64?
  var editingFeed: Int64?
  var pendingUnsubscribe: Int64?
  var confirmUnsubscribe: Int64?
  var confirmUngroup: Int64?
  var newFolder: NewFolder?
  var rename: Rename?
  /// 重命名 / 新建文件夹输入框里的文字
  var text = ""

  func startRename(_ r: Rename, current: String) {
    text = current
    rename = r
  }

  func startNewFolder(feedId: Int64?) {
    text = ""
    newFolder = NewFolder(feedId: feedId)
  }

  func flushPendingUnsubscribe() {
    guard let id = pendingUnsubscribe else { return }
    pendingUnsubscribe = nil
    confirmUnsubscribe = id
  }
}

struct FeedMenu: View {
  let feed: FeedsFeedRow
  let store: FeedsStore
  let dialogs: FeedsDialogState

  var body: some View {
    Button("重命名", systemImage: "pencil") { dialogs.startRename(.feed(feed.id), current: feed.title) }
    Menu("移动到文件夹", systemImage: "folder") {
      Toggle("不放入文件夹", isOn: Binding(get: { feed.folderId == nil }, set: { _ in store.moveFeed(feed.id, to: nil) }))
      ForEach(store.tree.folders) { f in
        Toggle(f.name, isOn: Binding(get: { feed.folderId == f.id }, set: { _ in store.moveFeed(feed.id, to: f.id) }))
      }
      Button("新建文件夹并移入…", systemImage: "folder.badge.plus") { dialogs.startNewFolder(feedId: feed.id) }
    }
    Button("编辑订阅源…", systemImage: "slider.horizontal.3") { dialogs.editingFeed = feed.id }
    Button("重试更新", systemImage: "arrow.clockwise") { store.retry(feed.id) }
    Divider()
    Button("取消订阅…", systemImage: "trash", role: .destructive) { dialogs.confirmUnsubscribe = feed.id }
  }
}

struct FolderMenu: View {
  let folder: FeedsFolderRow
  let store: FeedsStore
  let dialogs: FeedsDialogState

  var body: some View {
    Button("重命名", systemImage: "pencil") { dialogs.startRename(.folder(folder.id), current: folder.name) }
    Divider()
    Button("解散文件夹…", systemImage: "folder.badge.minus", role: .destructive) { dialogs.confirmUngroup = folder.id }
  }
}

struct FeedsDialogs: ViewModifier {
  let store: FeedsStore
  @Bindable var dialogs: FeedsDialogState

  func body(content: Content) -> some View {
    content
      .confirmationDialog(errorTitle, isPresented: present(\.errorFeed), titleVisibility: .visible, presenting: dialogs.errorFeed) { id in
        Button("重试更新") { store.retry(id) }
        Button("编辑订阅源") { dialogs.editingFeed = id }
        Button("取消订阅", role: .destructive) { dialogs.confirmUnsubscribe = id }
        Button("取消", role: .cancel) {}
      } message: { id in
        Text(store.feedsById[id]?.lastError.map(FeedsMapper.errorText) ?? "")
      }
      .modifier(FeedsConfirmations(store: store, dialogs: dialogs))
      .modifier(FeedsNameAlerts(store: store, dialogs: dialogs))
      .sheet(isPresented: $dialogs.addingFeed) {
        AddFeedSheet(folders: store.tree.folders) { store.show("已添加「\($0.title)」") }
      }
      .sheet(
        item: Binding(get: { dialogs.editingFeed.flatMap { store.feedsById[$0] } }, set: { if $0 == nil { dialogs.editingFeed = nil } }),
        onDismiss: { dialogs.flushPendingUnsubscribe() }
      ) { feed in
        EditFeedSheet(feed: feed, folders: store.tree.folders) { dialogs.pendingUnsubscribe = feed.id }
      }
  }

  private var errorTitle: String { dialogs.errorFeed.flatMap { store.feedsById[$0]?.title } ?? "" }

  private func present(_ key: ReferenceWritableKeyPath<FeedsDialogState, Int64?>) -> Binding<Bool> {
    Binding(get: { dialogs[keyPath: key] != nil }, set: { if !$0 { dialogs[keyPath: key] = nil } })
  }
}

/// 取消订阅、解散文件夹的确认
private struct FeedsConfirmations: ViewModifier {
  let store: FeedsStore
  @Bindable var dialogs: FeedsDialogState

  func body(content: Content) -> some View {
    content
      .alert("取消订阅", isPresented: present(\.confirmUnsubscribe), presenting: dialogs.confirmUnsubscribe) { id in
        Button("保留", role: .cancel) {}
        Button("取消订阅", role: .destructive) { store.unsubscribe(id) }
      } message: { id in
        Text("确定要取消订阅「\(store.feedsById[id]?.title ?? "")」吗？该源下的本地文章与译文缓存也会一并删除。")
      }
      .alert("解散文件夹", isPresented: present(\.confirmUngroup), presenting: dialogs.confirmUngroup) { id in
        Button("取消", role: .cancel) {}
        Button("解散文件夹", role: .destructive) { store.ungroup(id) }
      } message: { id in
        let name = store.tree.folders.first { $0.id == id }?.name ?? ""
        Text("确定要解散文件夹「\(name)」吗？里面的订阅源不会被删除，会自动移回顶层列表。")
      }
  }

  private func present(_ key: ReferenceWritableKeyPath<FeedsDialogState, Int64?>) -> Binding<Bool> {
    Binding(get: { dialogs[keyPath: key] != nil }, set: { if !$0 { dialogs[keyPath: key] = nil } })
  }
}

/// 重命名、新建文件夹（带输入框的提示框）
private struct FeedsNameAlerts: ViewModifier {
  let store: FeedsStore
  @Bindable var dialogs: FeedsDialogState

  private var trimmed: String { dialogs.text.trimmingCharacters(in: .whitespacesAndNewlines) }

  func body(content: Content) -> some View {
    content
      .alert("重命名", isPresented: Binding(get: { dialogs.rename != nil }, set: { if !$0 { dialogs.rename = nil } }), presenting: dialogs.rename) { r in
        TextField("名称", text: $dialogs.text)
        Button("取消", role: .cancel) {}
        Button("好") {
          switch r {
          case .feed(let id): store.renameFeed(id, to: trimmed)
          case .folder(let id): store.renameFolder(id, to: trimmed)
          }
        }
        .disabled(trimmed.isEmpty)
      }
      .alert("新建文件夹", isPresented: Binding(get: { dialogs.newFolder != nil }, set: { if !$0 { dialogs.newFolder = nil } }), presenting: dialogs.newFolder) { req in
        TextField("输入文件夹名称", text: $dialogs.text)
        Button("取消", role: .cancel) {}
        Button(req.feedId == nil ? "创建" : "创建并移入") { store.createFolder(trimmed, moving: req.feedId) }
          .disabled(trimmed.isEmpty)
      } message: { req in
        if let id = req.feedId { Text("将「\(store.feedsById[id]?.title ?? "")」移入新建文件夹：") }
      }
  }
}
