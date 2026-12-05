// 根 Store：当前范围、侧栏树与计数（订阅 observeTree / CountsService.observe，写操作后不手动刷新）、
// 设置（订阅 SettingsService.observe）、面板、提示条、刷新进度。列表和阅读页各有自己的 Store。

import AppKit
import SwiftUI
import VersoFeeds
import VersoModels
import VersoStorage

@MainActor
@Observable
final class AppStore {
  let env: AppEnvironment
  let list: ArticleListStore
  let reader: ReaderStore

  // MARK: - 数据（只由观察流写入）
  private(set) var tree = FeedTree(folders: [], feeds: [])
  private(set) var counts = Counts(unread: 0, starred: 0, byFeed: [:], byFolder: [:])
  private(set) var treeLoaded = false
  private(set) var settings = VersoModels.Settings()

  // MARK: - 界面状态
  private(set) var selection: SidebarItem = .all
  /// 「只看未读」开关；在「未读」「星标」范围里不生效
  private(set) var unreadOnly = true
  var skimMode = false
  var columnVisibility: NavigationSplitViewVisibility = UserDefaults.standard.bool(forKey: "verso.sidebarCollapsed") ? .doubleColumn : .all {
    didSet { UserDefaults.standard.set(columnVisibility == .doubleColumn, forKey: "verso.sidebarCollapsed") }
  }
  var collapsedFolders: Set<Int64> = Set(UserDefaults.standard.array(forKey: "verso.collapsed") as? [Int64] ?? []) {
    didSet { UserDefaults.standard.set(Array(collapsedFolders), forKey: "verso.collapsed") }
  }
  /// 设置窗口当前页（横幅「去设置」直接打开「翻译」页）
  var settingsTab = "general"
  var showAddFeed = false
  var editingFeed: Feed?
  var renamingFolder: Int64?
  var creatingFolder = false
  var confirmUnsubscribe: Feed?
  var confirmUngroup: Folder?
  var newFolderForFeed: Feed?
  var image: ImageViewerItem?
  private(set) var toast: ToastModel?
  private var toastAction: (() -> Void)?
  private var toastTask: Task<Void, Never>?
  private(set) var refreshing: (done: Int, total: Int)?
  private var manualRefresh = false
  private(set) var importingOPML = false

  init(env: AppEnvironment) {
    self.env = env
    list = ArticleListStore(articles: env.kit?.articles, translation: env.translation)
    reader = ReaderStore(articles: env.kit?.articles, translation: env.translation)
    list.app = self
    reader.app = self
  }

  var isReady: Bool { env.kit != nil }
  var feedsById: [Int64: Feed] { Dictionary(uniqueKeysWithValues: tree.feeds.map { ($0.id, $0) }) }
  var effectiveUnreadOnly: Bool { unreadOnly && selection != .unread && selection != .starred }

  // MARK: - 订阅（在根视图的 .task 里启动，视图消失时自动取消）

  func observeAll() async {
    guard let kit = env.kit, let settingsService = env.settings else { return }
    if let (s, _) = try? await settingsService.get() { apply(settings: s) }
    list.reload()
    await withTaskGroup(of: Void.self) { group in
      group.addTask { for await t in kit.feeds.observeTree() { await self.apply(tree: t) } }
      group.addTask { for await c in kit.counts.observe() { await self.apply(counts: c) } }
      group.addTask { for await s in settingsService.observe() { await self.apply(settings: s) } }
      group.addTask { for await e in self.env.events.stream() { await self.handle(e) } }
    }
  }

  private func apply(tree t: FeedTree) {
    tree = t
    treeLoaded = true
    list.feedsChanged(feedsById)
    if case .feed(let id) = selection, !t.feeds.contains(where: { $0.id == id }) { select(.all) }
    if case .folder(let id) = selection, !t.folders.contains(where: { $0.id == id }) { select(.all) }
  }

  private func apply(counts c: Counts) {
    counts = c
    DockBadge.update(unread: c.unread, enabled: settings.showDockBadge)
  }

  private func apply(settings s: VersoModels.Settings) {
    let old = settings
    settings = s
    Appearance.apply(theme: s.theme)
    if old.listTitleMode != s.listTitleMode { list.feedsChanged(feedsById) }
    if !old.autoTranslateTitles, s.autoTranslateTitles { list.requestTitles() }
    reader.applyAppearance(s)
    DockBadge.update(unread: counts.unread, enabled: s.showDockBadge)
  }

  func updateSettings(_ edit: @escaping @Sendable (inout VersoModels.Settings) -> Void) {
    guard let svc = env.settings else { return }
    Task {
      do throws(VersoError) { _ = try await svc.update(edit) } catch { show(error.message) }
    }
  }

  // MARK: - 范围

  func select(_ item: SidebarItem) {
    guard item != selection else { return }
    selection = item
    list.reload()
  }

  func setUnreadOnly(_ on: Bool) {
    unreadOnly = on
    list.reload()
  }

  func title(for item: SidebarItem) -> String {
    switch item {
    case .all: "全部"
    case .unread: "未读"
    case .starred: "星标"
    case .folder(let id): tree.folders.first { $0.id == id }?.name ?? "文件夹"
    case .feed(let id): tree.feeds.first { $0.id == id }?.title ?? "订阅"
    }
  }

  func toggleSidebar() {
    columnVisibility = columnVisibility == .doubleColumn ? .all : .doubleColumn
  }

  func toggleSkim() {
    if skimMode { list.select(nil) }
    skimMode.toggle()
    list.requestTitles()
  }

  // MARK: - 提示条

  func show(_ message: String, action: String? = nil, duration: Duration = .seconds(4), run: (() -> Void)? = nil) {
    toastTask?.cancel()
    toast = ToastModel(message: message, actionLabel: action, duration: duration)
    toastAction = run
    let id = toast?.id
    toastTask = Task {
      try? await Task.sleep(for: duration)
      if !Task.isCancelled, toast?.id == id { dismissToast() }
    }
  }

  func runToastAction() {
    let run = toastAction
    dismissToast()
    run?()
  }

  func dismissToast() {
    toastTask?.cancel()
    toast = nil
    toastAction = nil
  }

  // MARK: - 刷新

  func refresh(_ item: SidebarItem? = nil) {
    guard let kit = env.kit, !tree.feeds.isEmpty, refreshing == nil else { return }
    var target = RefreshTarget.all
    var total = tree.feeds.count
    switch item ?? selection {
    case .feed(let id):
      target = .feeds([id])
      total = 1
    case .folder(let id):
      let ids = tree.feeds.filter { $0.folderId == id }.map(\.id)
      guard !ids.isEmpty else { return show("这个文件夹里还没有订阅") }
      target = .feeds(ids)
      total = ids.count
    default: break
    }
    manualRefresh = true
    refreshing = (0, total)
    Task { _ = await kit.feeds.refresh(target) }
  }

  private func handle(_ e: VersoEvent) {
    switch e {
    case .refreshProgress(let done, let total):
      refreshing = done < total ? (done, total) : nil
    case .refreshDone(let summary):
      refreshing = nil
      list.mergeNewArticles()
      let manual = manualRefresh
      manualRefresh = false
      let found = summary.added > 0 ? "新增 \(summary.added) 篇文章" : "已是最新"
      if !summary.failed.isEmpty {
        show("\(manual ? "\(found)；" : "")\(summary.failed.count) 个订阅源刷新失败，已在侧栏标出")
      } else if manual {
        show(summary.added > 0 ? "刷新完成，\(found)" : found)
      }
    case .translationBlock(let id, let blockId, let block):
      reader.translationBlock(id, blockId, block)
    case .translationStatus(let id, let status, let counts):
      reader.translationStatus(id, status, counts)
      if status != .running { list.patchTranslation(id, titleZh: nil, counts: counts) }
    case .translationFatal(let id, let error):
      reader.translationFatal(id, error)
    case .opmlProgress: break
    }
  }

  // MARK: - 全部标为已读 + 撤销

  func markAllRead(_ item: SidebarItem) {
    guard let articles = env.kit?.articles else { return }
    Task {
      do throws(VersoError) {
        let r = try await articles.markAllRead(item.scope)
        let restore = list.markReadLocally(in: item)
        guard r.count > 0 else { return show("没有未读的文章") }
        show("已标为已读（\(r.count) 篇）", action: "撤销", duration: .seconds(10)) {
          Task {
            try? await articles.undo(r.undoToken)
            self.list.restoreRead(restore)
          }
        }
      } catch {
        show(error.message)
      }
    }
  }

  // MARK: - 订阅与文件夹

  func moveFeed(_ feedId: Int64, to folderId: Int64?) {
    guard let feed = feedsById[feedId], feed.folderId != folderId, let kit = env.kit else { return }
    Task {
      do throws(VersoError) { _ = try await kit.feeds.update(feedId, FeedPatch(folderId: .some(folderId))) } catch { show(error.message) }
    }
  }

  func renameFolder(_ id: Int64?, to name: String?) {
    renamingFolder = nil
    creatingFolder = false
    guard let kit = env.kit, let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return }
    Task {
      do throws(VersoError) {
        if let id { _ = try await kit.folders.rename(id, name) } else { _ = try await kit.folders.create(name) }
      } catch {
        show(error.message)
      }
    }
  }

  func createFolder(_ name: String, moving feedId: Int64) {
    guard let kit = env.kit else { return }
    Task {
      do throws(VersoError) {
        let folder = try await kit.folders.create(name.trimmingCharacters(in: .whitespacesAndNewlines))
        _ = try await kit.feeds.update(feedId, FeedPatch(folderId: .some(folder.id)))
        show("已移入「\(folder.name)」")
      } catch {
        show(error.message)
      }
    }
  }

  func unsubscribe(_ feed: Feed) {
    confirmUnsubscribe = nil
    guard let kit = env.kit else { return }
    Task {
      do throws(VersoError) {
        try await kit.feeds.remove(feed.id)
        show("已取消订阅 \(feed.title)")
      } catch {
        show(error.message)
      }
    }
  }

  func ungroup(_ folder: Folder) {
    confirmUngroup = nil
    guard let kit = env.kit else { return }
    if selection == .folder(folder.id) { select(.all) }
    Task {
      do throws(VersoError) {
        try await kit.folders.remove(folder.id)
        show("已解散文件夹「\(folder.name)」，里面的订阅已移至顶层")
      } catch {
        show(error.message)
      }
    }
  }

  func feedAdded(_ feed: Feed) {
    showAddFeed = false
    show("已添加 \(feed.title)")
    select(.feed(feed.id))
  }

  func editCurrentFeed() {
    if case .feed(let id) = selection, let feed = feedsById[id] { editingFeed = feed }
  }

  // MARK: - OPML

  func importOPML() {
    guard let kit = env.kit, !importingOPML else { return }
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.xml, .init(filenameExtension: "opml") ?? .xml]
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let url = panel.url else { return }
    importingOPML = true
    Task {
      defer { importingOPML = false }
      do throws(VersoError) {
        let r = try await kit.opml.importFile(url)
        show("已导入 \(r.feeds) 个订阅、\(r.folders) 个文件夹\(r.skipped > 0 ? "，跳过 \(r.skipped) 个已订阅的" : "")")
      } catch where error.code != .cancelled {
        show(error.message)
      } catch {}
    }
  }

  func exportOPML() {
    guard let kit = env.kit else { return }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "Verso.opml"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    Task {
      do throws(VersoError) {
        try await kit.opml.exportFile(to: url)
        show("已导出 OPML")
      } catch {
        show(error.message)
      }
    }
  }

  // MARK: - 系统

  func openExternal(_ s: String?) {
    guard let s, let url = URL(string: s), ["http", "https"].contains(url.scheme?.lowercased()) else {
      return show("这篇文章没有原文链接")
    }
    NSWorkspace.shared.open(url)
  }

  func copy(_ s: String, done: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
    show(done)
  }
}

/// 原生图片查看层要显示的图
struct ImageViewerItem: Identifiable, Equatable {
  let id = UUID()
  let src: URL
  let fallback: URL?
}
