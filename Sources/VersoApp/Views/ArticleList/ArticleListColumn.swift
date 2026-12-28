// 文章列表栏（路线 A）：52pt 无边框顶栏（无副标题去噪、滚动后显现底部分隔线、透明图标按钮）、
// 通栏 NSTableView（沉浸悬浮滚动条 + 悬停态 + 极淡分隔线）、骨架屏、空状态、右键菜单。

import SwiftUI
import VersoModels

struct ArticleListColumn: View {
  let app: AppStore
  let skim: Bool

  @Environment(\.colorScheme) private var scheme
  @State private var scrolled = false

  private var list: ArticleListStore { app.list }
  private var isDark: Bool { scheme == .dark }

  private var activeFeed: Feed? {
    if case .feed(let id) = app.selection { return app.feedsById[id] }
    return nil
  }

  private var refreshLabel: String {
    if let r = app.refreshing { return "正在刷新 \(r.done)/\(r.total)" }
    let hint = app.settings.shortcutHint(.refresh)
    switch app.selection {
    case .feed where !app.isSavedPages(app.selection): return "刷新当前订阅" + hint
    case .folder: return "刷新当前文件夹" + hint
    default: return "刷新全部订阅" + hint
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      headerBar
      if list.searchOpen {
        ArticleSearchField(list: list, place: list.searchesAll ? "搜索全部文章" : "在「\(app.title(for: app.selection))」中搜索")
          .padding(.horizontal, 12)
          .padding(.bottom, 10)
      }
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(VersoPalette.list(isDark))
    .onChange(of: app.selection) { _, _ in scrolled = false }
    .onChange(of: app.effectiveUnreadOnly) { _, _ in scrolled = false }
  }

  private var headerBar: some View {
    HStack(spacing: 8) {
      HStack(spacing: 8) {
        if app.sidebarCollapsed {
          VersoIconButton(systemImage: "sidebar.left", helpText: "展开侧栏" + app.settings.shortcutHint(.toggleSidebar)) {
            app.toggleSidebar()
          }
        }
        if let feed = activeFeed {
          FeedIcon(title: feed.title, iconURL: feed.iconUrl.flatMap(URL.init(string:)), size: 20)
        }
        Text(app.title(for: app.selection))
          .font(.system(size: 17, weight: .bold))
          .foregroundStyle(VersoPalette.ink(isDark))
          .lineLimit(1)
          .truncationMode(.tail)
      }
      .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

      HStack(spacing: 2) {
        VersoIconButton(
          systemImage: "arrow.clockwise",
          helpText: refreshLabel,
          spinning: app.refreshing != nil
        ) {
          app.refresh()
        }
        .disabled(app.refreshing != nil || app.tree.feeds.isEmpty)

        VersoIconButton(systemImage: "magnifyingglass", helpText: "搜索文章（⇧⌘F）", active: list.searchOpen) {
          if list.searchOpen { list.endSearch() } else { app.searchArticles() }
        }
        .disabled(app.tree.feeds.isEmpty)

        VersoIconButton(
          systemImage: "list.bullet.rectangle",
          helpText: (skim ? "退出速览" : "速览模式") + app.settings.shortcutHint(.toggleSkim),
          active: skim
        ) {
          app.toggleSkim()
        }

        if list.search.isEmpty { listActions }
      }
      .fixedSize()
    }
    .padding(.leading, app.sidebarCollapsed ? 82 : 18)
    .padding(.trailing, 10)
    .frame(height: 52)
    .background(WindowDragArea())
    .overlay(alignment: .bottom) {
      Rectangle()
        .fill(scrolled ? VersoPalette.line(isDark) : .clear)
        .frame(height: 1)
    }
  }

  /// 搜索时不显示：这些管的是整个范围，不是搜到的这几篇
  @ViewBuilder private var listActions: some View {
    if !app.settings.autoTranslateTitles || skim {
      VersoIconButton(
        systemImage: VersoSymbols.translate,
        helpText: list.titlesActive ? "停止翻译标题" : "翻译列表标题",
        active: list.titlesActive,
        loading: list.titlesPending > 0
      ) {
        list.toggleTitles()
      }
    }

    if app.selection != .unread && app.selection != .starred {
      VersoIconButton(
        systemImage: app.unreadOnly ? "record.circle" : "circle",
        helpText: app.unreadOnly ? "显示全部文章" : "只看未读",
        active: app.unreadOnly
      ) {
        app.setUnreadOnly(!app.unreadOnly)
      }
    }

    VersoIconButton(
      systemImage: "checklist",
      helpText: "全部标为已读（可撤销）"
    ) {
      app.markAllRead(app.selection)
    }
    .disabled(app.selection.scope == nil)
  }

  @ViewBuilder private var content: some View {
    if app.treeLoaded && app.tree.feeds.isEmpty {
      NoFeedsView(onAdd: { app.showAddFeed = true }, onImportOPML: app.importOPML)
    } else if let error = list.error {
      PlaceholderView(systemImage: "exclamationmark.triangle", text: error, actionTitle: "重试", action: list.reload)
    } else {
      VStack(spacing: 0) {
        if skim { SkimHeaderView(translating: list.titlesPending > 0) }
        table.overlay { stateOverlay }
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
      onScrolled: { isScrolled in
        if scrolled != isScrolled { scrolled = isScrolled }
      },
      onTopRow: { list.topRow = ($0, $1) },
      returnTop: list.takeReturnTop,
      menu: { ArticleMenu.items(app: app, row: $0) })
  }

  @ViewBuilder private var stateOverlay: some View {
    if list.rows.isEmpty && (!list.loadedOnce || list.loading) {
      ArticleListSkeleton(thumbnails: app.settings.showThumbnails)
    } else if list.loadedOnce && list.rows.isEmpty && !list.loading {
      if !list.search.isEmpty {
        PlaceholderView(
          systemImage: "magnifyingglass", text: "没有找到「\(list.search)」",
          actionTitle: list.searchesAll ? nil : "搜索全部文章", action: list.searchAll)
      } else if app.effectiveUnreadOnly || app.selection == .unread {
        PlaceholderView(
          systemImage: "tray", text: "没有未读文章了",
          actionTitle: app.effectiveUnreadOnly ? "显示全部文章" : nil, action: { app.setUnreadOnly(false) })
      } else if app.selection == .starred {
        PlaceholderView(systemImage: "star", text: "还没有星标文章，按 S 即可收藏")
      } else if case .feed(let id) = app.selection, app.feedsById[id]?.lastError != nil {
        PlaceholderView(
          systemImage: "exclamationmark.circle",
          text: "暂无文章，上次刷新失败",
          actionTitle: "立即刷新",
          action: { app.refresh(.feed(id)) })
      } else {
        PlaceholderView(systemImage: "tray", text: "暂无文章")
      }
    }
  }
}

/// 首次加载时的骨架占位行（与常规列表行同构）
private struct ArticleListSkeleton: View {
  let thumbnails: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoReduceMotion) private var reduceMotion
  @State private var pulse = false

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    VStack(spacing: 0) {
      ForEach(0..<6, id: \.self) { _ in
        HStack(alignment: .top, spacing: 8) {
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(VersoPalette.skel(isDark))
            .frame(width: 24, height: 24)
          VStack(alignment: .leading, spacing: 7) {
            Capsule().fill(VersoPalette.skel(isDark)).frame(width: 90, height: 9)
            Capsule().fill(VersoPalette.skel(isDark)).frame(maxWidth: .infinity, maxHeight: 12).frame(height: 12)
            Capsule().fill(VersoPalette.skel(isDark)).frame(width: 150, height: 12)
            Capsule().fill(VersoPalette.skel(isDark)).frame(width: 190, height: 9)
          }
          if thumbnails {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
              .fill(VersoPalette.skel(isDark))
              .frame(width: 56, height: 56)
              .padding(.leading, 4)
          }
        }
        .padding(.vertical, 14)
        .padding(.leading, 20)
        .padding(.trailing, 14)
        .overlay(alignment: .bottom) {
          Rectangle().fill(VersoPalette.line(isDark).opacity(0.5)).frame(height: 0.5)
        }
      }
      Spacer(minLength: 0)
    }
    .opacity(pulse ? 0.5 : 1.0)
    .onAppear {
      guard !reduceMotion else { return }
      withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { pulse = true }
    }
    .allowsHitTesting(false)
    .accessibilityLabel("正在加载文章")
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
    if row.feedId == app.savedPages?.id {
      items += [.divider, .init(title: "删除这个网页…") { app.confirmDeletePage = row }]
    }
    if case .feed = app.selection {} else if !row.feedTitle.isEmpty {
      items += [.divider, .init(title: "定位到「\(row.feedTitle)」") { app.select(.feed(row.feedId)) }]
    }
    return items
  }
}
