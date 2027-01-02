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
  let notes: NotesStore
  let readerNotes: ReaderNotesStore
  /// 阅读页「本文笔记」抽屉（N3-01）
  let articleNotes: ArticleNotesStore
  let focus = FocusStore()
  /// 书架和导入书（EB2A）
  let shelf: ShelfStore
  /// 主窗口里正在读的书（AppStore+Book）
  let bookWindow = BookWindow()
  let updater = AppUpdater()
  /// 分享为图片的面板（N5-01 / N5-02）
  let share = ShareStore()

  // MARK: - 数据（只由观察流写入）
  private(set) var tree = FeedTree(folders: [], feeds: [])
  private(set) var counts = Counts(unread: 0, starred: 0, byFeed: [:], byFolder: [:])
  private(set) var treeLoaded = false
  private(set) var settings = VersoModels.Settings()
  /// 「最常读」排序用的阅读分：只在启动、每天第一次刷新、切到「最常读」时更新，当天侧栏位置不跳
  private(set) var readingScores: [Int64: Int] = [:]
  @ObservationIgnored private var readingScoresDay: Date?

  // MARK: - 界面状态
  private(set) var selection: SidebarItem = .all
  /// 最近一个文章范围（从笔记页「跳回原文」时回到这里）
  private(set) var lastArticleScope: SidebarItem = .all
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
  /// 递增触发主窗口打开设置窗口
  var openSettingsSeq = 0
  var showAddFeed = false
  var editingFeed: Feed?
  var showSavePage = false
  var showFeedReview = false
  var confirmDeletePage: ArticleRowModel?
  @ObservationIgnored var savingPage = false
  /// 自查换成自己的，不动用户的剪贴板
  @ObservationIgnored var pasteboard = NSPasteboard.general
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
  /// OPML 导入进度（nil = 没在导入；total 为 0 时还在读文件）
  var opmlProgress: (done: Int, total: Int)?
  @ObservationIgnored var opmlTask: Task<Void, Never>?
  var importingOPML: Bool { opmlProgress != nil }
  var exportingPDF = false
  /// 正在导出 Markdown（N3-03）
  var exportingMarkdown = false
  @ObservationIgnored let scheduler: RefreshScheduler?
  @ObservationIgnored var systemStarted = false
  /// 提示说过几次；测试换成别的
  @ObservationIgnored var hintDefaults = UserDefaults.standard
  @ObservationIgnored var scheduleStarted = false
  /// 只在翻译状态变化时写日志（进度事件每段都发）
  @ObservationIgnored var loggedStatus: [ContentID: TranslationStatus] = [:]
  /// 进程启动到第一次列表上屏的毫秒数（S5-06）
  @ObservationIgnored var firstListRenderedMs: Double?
  /// 完成过几次刷新（make smoke-system 用）
  @ObservationIgnored private(set) var refreshDoneCount = 0

  init(env: AppEnvironment) {
    self.env = env
    list = ArticleListStore(articles: env.kit?.articles, translation: env.translation, positions: env.positions)
    let coordinator = env.translation
    reader = ReaderStore(
      articles: env.kit?.articles, translation: coordinator,
      blockHashes: coordinator.map { t in { id in try? await t.blockHashes(id) } }, positions: env.positions)
    scheduler = env.kit.map { kit in RefreshScheduler { _ = await kit.feeds.refresh(.all) } }
    notes = NotesStore(service: env.notes)
    readerNotes = ReaderNotesStore(service: env.notes)
    articleNotes = ArticleNotesStore(service: env.notes)
    shelf = ShelfStore(service: env.books, defaults: env.sideDefaults)
    list.app = self
    reader.app = self
    notes.app = self
    readerNotes.app = self
    articleNotes.app = self
    focus.host = self
    share.toast = { [weak self] in self?.show($0) }
    shelf.importer.onFinish = { [weak self] in self?.booksImported($0) }
    if shelf.startsOnShelf { selection = .shelf }
    wireNotes()
    // S5-06：不等窗口第一帧画完（.task 要到那之后才开始），设置、侧栏树、第一页列表在建窗口的同时就去取
    Task { await self.observeAll() }
  }

  var isReady: Bool { env.kit != nil }
  var feedsById: [Int64: Feed] { Dictionary(uniqueKeysWithValues: tree.feeds.map { ($0.id, $0) }) }
  var effectiveUnreadOnly: Bool { unreadOnly && selection != .unread && selection != .starred }

  // MARK: - 订阅（在根视图的 .task 里启动，视图消失时自动取消）

  func observeAll() async {
    guard let kit = env.kit, let settingsService = env.settings else { return }
    if let (s, _) = try? await settingsService.get() { apply(settings: s) }
    startSystemIntegration()
    // 兜底：列表一直没有上屏（空库、出错）时，也要放出工具栏和阅读页
    Task {
      try? await Task.sleep(for: .milliseconds(400))
      reader.prepareBridge()
    }
    list.reload()
    await withTaskGroup(of: Void.self) { group in
      group.addTask { for await t in kit.feeds.observeTree() { await self.apply(tree: t) } }
      group.addTask { for await c in kit.counts.observe() { await self.apply(counts: c) } }
      group.addTask { for await s in settingsService.observe() { await self.apply(settings: s) } }
      group.addTask { for await e in self.env.events.stream() { await self.handle(e) } }
      group.addTask { await self.observeNotes() }
      group.addTask { await self.observeBooks() }
      group.addTask { await self.backupLoop() }
    }
  }

  /// 每天自动备份：启动 10 秒后（避开启动时的读写）查一次，之后每小时看一眼今天备份了没有。失败只提示一次
  private func backupLoop() async {
    try? await Task.sleep(for: .seconds(10))
    var warned = false
    while !Task.isCancelled {
      do throws(VersoError) {
        try await env.backupDaily()
      } catch {
        Log.error("每日备份失败：\(error.detail ?? error.message)")
        // 专注、读书时先不打断，下一次再说
        if !warned, !isFocused, bookReader == nil {
          show("自动备份失败，请检查磁盘空间", duration: .seconds(8))
          warned = true
        }
      }
      try? await Task.sleep(for: .seconds(3600))
    }
  }

  private func apply(tree t: FeedTree) {
    tree = t
    treeLoaded = true
    list.feedsChanged(feedsById)
    if case .feed(let id) = selection, !t.feeds.contains(where: { $0.id == id }) { select(.all) }
    if case .folder(let id) = selection, !t.folders.contains(where: { $0.id == id }) { select(.all) }
    if let s = lastArticleScope.feedOrFolder, !t.feeds.contains(where: { .feed($0.id) == s }), !t.folders.contains(where: { .folder($0.id) == s }) {
      lastArticleScope = .all
    }
    settleSelection()
  }

  private func apply(counts c: Counts) {
    counts = c
    DockBadge.update(unread: c.unread, enabled: settings.showDockBadge)
  }

  private func apply(settings s: VersoModels.Settings) {
    let old = settings
    settings = s
    Appearance.apply(theme: s.theme)
    if old.listTitleMode != s.listTitleMode || old.showThumbnails != s.showThumbnails { list.feedsChanged(feedsById) }
    if !old.autoTranslateTitles, s.autoTranslateTitles { list.requestTitles() }
    reader.applyAppearance(s)
    bookReader?.applyAppearance(s)
    DockBadge.update(unread: counts.unread, enabled: s.showDockBadge)
    if old.refreshIntervalMin != s.refreshIntervalMin || !scheduleStarted { applySchedule(s) }
    if s.feedSortOrder == .mostRead { updateReadingScores(force: old.feedSortOrder != .mostRead) }
  }

  /// 只在「最常读」时取；同一天不重算，除非刚切到「最常读」（force）
  func updateReadingScores(force: Bool = false) {
    guard settings.feedSortOrder == .mostRead, let articles = env.kit?.articles else { return }
    let day = Calendar.current.startOfDay(for: Date())
    guard force || readingScoresDay != day else { return }
    readingScoresDay = day
    Task {
      do throws(VersoError) { readingScores = try await articles.readingScores(days: 60) } catch { Log.error("读取阅读记录失败：\(error.message)") }
    }
  }

  /// 文章被真正读到：停留几秒，或翻译 / 加星标 / 浏览器打开。失败不打扰用户
  func noteRead(_ id: Int64) {
    guard let articles = env.kit?.articles else { return }
    Task {
      do throws(VersoError) { try await articles.recordOpen(id) } catch { Log.error("记录打开失败：\(error.message)") }
    }
  }

  func updateSettings(_ edit: @escaping @Sendable (inout VersoModels.Settings) -> Void) {
    guard let svc = env.settings else { return }
    Task {
      do throws(VersoError) { _ = try await svc.update(edit) } catch { show(error.message) }
    }
  }

  // MARK: - 范围

  func select(_ item: SidebarItem) {
    closeBook()
    guard item != selection else { return }
    focus.exit()
    // 离开笔记页：卡片里还没存的正文、改了的标题先存掉
    if selection == .notes {
      notes.leavePageDiscardingBlankUpgrade()
      Task { await notes.flushCardEdits() }
    }
    // 正文栏马上拆掉，网页不一定还能按时报位置：现在就取来存
    if item.scope == nil { Task { await reader.flushPosition() } }
    list.endSearch(reloading: false)
    // 从书架回到同一个范围：列表原样留着，只补上新文章
    let back = selection == .shelf && list.isShowing(item)
    selection = item
    shelf.rememberSide(item)
    reader.navChanged()
    if item == .notes {
      notes.activate()
    } else if item != .shelf {
      lastArticleScope = item
      if back {
        list.keepScroll()
        list.mergeNewArticles(afterAway: true)
      } else {
        list.reload()
      }
    }
  }

  /// ⇧⌘F：在书、笔记、书架里时先回到文章列表
  func searchArticles() {
    guard hasSubscriptions else { return }
    if bookReader != nil || selection.scope == nil { showSubscriptions() }
    focus.exit()
    list.startSearch()
  }

  /// ⌘F 找的是哪里：正开着的书或文章；都没有时为 nil
  var currentFind: FindStore? {
    if let book = bookReader { return book.chapter == nil ? nil : book.find }
    return selection.scope != nil && !skimMode && reader.article != nil ? reader.find : nil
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
    case .notes: "笔记"
    case .shelf: "书架"
    }
  }

  var sidebarCollapsed: Bool {
    columnVisibility == .doubleColumn
  }

  /// 专注时侧栏本来就收着，不改它原来的样子
  func toggleSidebar() {
    guard !focus.isActive else { return }
    columnVisibility = columnVisibility == .doubleColumn ? .all : .doubleColumn
  }

  func toggleSkim() {
    focus.exit()
    if skimMode { list.select(nil) } else { Task { await reader.flushPosition() } }
    skimMode.toggle()
    list.syncTitlesForSkim(skimMode)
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
    let feeds = tree.feeds.filter { !$0.isSavedPages }
    guard let kit = env.kit, !feeds.isEmpty, refreshing == nil else { return }
    var target = RefreshTarget.all
    var total = feeds.count
    switch item ?? selection {
    case .feed(let id) where id != savedPages?.id:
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
    if case .translationStatus(let id, let st, _) = e {
      if loggedStatus[id] != st { logEvent(e) }
      loggedStatus[id] = st
    } else {
      logEvent(e)
    }
    switch e {
    case .refreshProgress(let done, let total):
      refreshing = done < total ? (done, total) : nil
    case .refreshDone(let summary):
      refreshDoneCount += 1
      refreshing = nil
      updateReadingScores()
      list.mergeNewArticles()
      reader.refreshIfBodyChanged()
      let manual = manualRefresh
      manualRefresh = false
      let found = summary.added > 0 ? "新增 \(summary.added) 篇文章" : "已是最新"
      // 专注、读书时不拿订阅的事打扰；侧栏里照样标着
      if !manual, isFocused || bookReader != nil { break }
      if !summary.failed.isEmpty {
        show("\(manual ? "\(found)；" : "")\(summary.failed.count) 个订阅源刷新失败，已在侧栏标出")
      } else if manual {
        show(summary.added > 0 ? "刷新完成，\(found)" : found)
      }
    // 书里各章的翻译事件由图书阅读视图自己订阅 env.events
    case .translationBlock(.article(let id), let blockId, let block):
      reader.translationBlock(id, blockId, block)
    case .translationStatus(.article(let id), let status, let counts):
      reader.translationStatus(id, status, counts)
      if status != .running { list.patchTranslation(id, titleZh: nil, counts: counts) }
    case .titleTranslated(let id, let titleZh):
      list.titleTranslated(id, titleZh)
      reader.titleTranslated(id, titleZh)
    case .translationFatal(.article(let id), let error):
      reader.translationFatal(id, error)
    case .translationBlock, .translationStatus, .translationFatal: break
    case .opmlProgress(let done, let total):
      if opmlTask != nil { opmlProgress = (done, total) }
    }
  }

  // MARK: - 全部标为已读 + 撤销

  func markAllRead(_ item: SidebarItem) {
    guard let articles = env.kit?.articles, let scope = item.scope else { return }
    Task {
      do throws(VersoError) {
        let r = try await articles.markAllRead(scope)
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
        show("已取消订阅「\(feed.title)」")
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
    show("已添加「\(feed.title)」")
    select(.feed(feed.id))
  }

  func editCurrentFeed() {
    if case .feed(let id) = selection, let feed = feedsById[id], !feed.isSavedPages { editingFeed = feed }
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
  /// 书内图片：数据已经取好，不再去下载
  var data: Data? = nil
}
