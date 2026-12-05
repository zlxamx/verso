// 文章列表栏：标题、工具栏（刷新 / 速览 / 只看未读 / 全部已读）、NSTableView 列表、空状态、右键菜单。

import SwiftUI
import VersoModels

struct ArticleListColumn: View {
  let app: AppStore
  let skim: Bool

  private var list: ArticleListStore { app.list }

  var body: some View {
    content
      .navigationTitle(app.title(for: app.selection))
      .navigationSubtitle(subtitle)
      // S5-06：和正文栏工具栏一样，等列表第一次上屏之后再放出（启动时设置、侧栏树、计数接连到达，工具栏会被反复重建）
      .toolbar { if app.reader.bridgeCreated { ListToolbar(app: app, skim: skim) } }
  }

  @ViewBuilder private var content: some View {
    if app.treeLoaded && app.tree.feeds.isEmpty {
      NoFeedsView(onAdd: { app.showAddFeed = true }, onImportOPML: app.importOPML)
    } else if let error = list.error {
      PlaceholderView(systemImage: "exclamationmark.triangle", text: error, actionTitle: "重试", action: list.reload)
    } else {
      VStack(spacing: 0) {
        if skim { SkimHeaderView() }
        table.overlay { emptyOverlay }
      }
    }
  }

  private var table: some View {
    ArticleTableView(
      rows: list.rows, selectedId: list.selectedId, generation: list.generation, skim: skim,
      onSelect: { list.select($0) },
      onLoadMore: list.loadMore,
      onOpen: { id in
        list.select(id)
        if skim { app.skimMode = false }
      },
      onToggleStar: list.toggleStar,
      onRendered: list.rendered,
      onVisible: list.visibleChanged,
      menu: { ArticleMenu.items(app: app, row: $0) })
  }

  @ViewBuilder private var emptyOverlay: some View {
    if list.loadedOnce && list.rows.isEmpty && !list.loading {
      if app.effectiveUnreadOnly || app.selection == .unread {
        PlaceholderView(
          systemImage: "tray", text: "没有未读文章了",
          actionTitle: app.effectiveUnreadOnly ? "显示全部文章" : nil, action: { app.setUnreadOnly(false) })
      } else if app.selection == .starred {
        PlaceholderView(systemImage: "star", text: "还没有星标文章，按 S 即可收藏")
      } else if case .feed(let id) = app.selection, app.feedsById[id]?.lastError != nil {
        PlaceholderView(systemImage: "tray", text: "这个订阅还没有文章，上次刷新失败了")
      } else {
        PlaceholderView(systemImage: "tray", text: "暂无文章")
      }
    }
  }

  private var subtitle: String {
    if let r = app.refreshing { return "正在刷新 \(r.done)/\(r.total)" }
    return switch app.selection {
    case .all, .unread: app.counts.unread > 0 ? "\(app.counts.unread) 篇未读" : ""
    case .starred: app.counts.starred > 0 ? "\(app.counts.starred) 篇" : ""
    case .feed(let id): (app.counts.byFeed[id] ?? 0) > 0 ? "\(app.counts.byFeed[id]!) 篇未读" : ""
    case .folder(let id): (app.counts.byFolder[id] ?? 0) > 0 ? "\(app.counts.byFolder[id]!) 篇未读" : ""
    }
  }
}

private struct ListToolbar: ToolbarContent {
  let app: AppStore
  let skim: Bool

  private var refreshLabel: String {
    if let r = app.refreshing { return "正在刷新 \(r.done)/\(r.total)" }
    switch app.selection {
    case .feed: return "刷新当前订阅（R）"
    case .folder: return "刷新当前文件夹（R）"
    default: return "刷新全部订阅（R）"
    }
  }

  var body: some ToolbarContent {
    ToolbarItemGroup {
      Button { app.refresh() } label: {
        if app.refreshing != nil { ProgressView().controlSize(.small) } else { Label("刷新", systemImage: "arrow.clockwise") }
      }
      .help(refreshLabel).accessibilityLabel(refreshLabel)
      .disabled(app.refreshing != nil || app.tree.feeds.isEmpty)
      Toggle(isOn: Binding(get: { skim }, set: { _ in app.toggleSkim() })) {
        Label(skim ? "退出速览" : "速览模式", systemImage: "list.bullet.rectangle")
      }
      .help(skim ? "退出速览（L）" : "速览模式（L）")
      if !app.settings.autoTranslateTitles && !skim { titlesToggle }
      if app.selection != .unread && app.selection != .starred {
        Toggle(isOn: Binding(get: { app.unreadOnly }, set: { app.setUnreadOnly($0) })) {
          Label("只看未读", systemImage: app.unreadOnly ? "circle.inset.filled" : "circle")
        }
        .help(app.unreadOnly ? "只看未读（已打开）" : "只看未读（已关闭）")
      }
      Button { app.markAllRead(app.selection) } label: { Label("全部标为已读", systemImage: "checkmark.circle") }
        .help("全部标为已读（可撤销）")
    }
  }
}

extension ListToolbar {
  /// 「翻译列表标题」开关（ArticleList.tsx 的 Languages 按钮）；请求中显示转圈
  @ViewBuilder var titlesToggle: some View {
    let list = app.list
    let label = list.titlesOn ? "停止翻译标题" : "翻译列表标题"
    Toggle(isOn: Binding(get: { list.titlesOn }, set: { _ in list.toggleTitles() })) {
      if list.titlesPending > 0 { ProgressView().controlSize(.small) } else { Label(label, systemImage: "character.book.closed") }
    }
    .help(label).accessibilityLabel(label)
  }
}

/// 列表右键菜单（与 Electron 版 ListContextMenuContent 相同的项目）
enum ArticleMenu {
  static func items(app: AppStore, row: ArticleRowModel) -> [ContextMenuItem] {
    let list = app.list
    var items: [ContextMenuItem] = [
      .init(title: row.isRead ? "标为未读" : "标为已读", key: "M") { list.toggleRead(row.id) },
      .init(title: row.isStarred ? "取消星标" : "添加星标", key: "S") { list.toggleStar(row.id) },
      .divider,
      .init(title: "抓取全文") { app.fetchFullText(row.id) },
      .divider,
      .init(title: "在浏览器中打开", key: "V") { app.openArticleExternal(row.id) },
      .init(title: "复制链接") { app.copyArticleLink(row.id) }
    ]
    if !row.untitled { items.append(.init(title: "复制标题") { app.copy(row.originalTitle, done: "已复制标题") }) }
    if case .feed = app.selection {} else if !row.feedTitle.isEmpty {
      items += [.divider, .init(title: "定位到「\(row.feedTitle)」") { app.select(.feed(row.feedId)) }]
    }
    return items
  }
}
