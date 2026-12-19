// 文章列表 / 速览（M2）。入口 ArticleListView(scope:)；点文章 → Route.reader(articleId:)。
// 设计稿：List.dc.html（普通列表）、Skim.dc.html 方案二（速览，只看译文、一行一条）。
import SwiftUI
import VersoModels

struct ArticleListView: View {
  let scope: Scope
  @Environment(PhoneEnvironment.self) private var env
  /// Store 跟着页面走：push 阅读页再回来时还在（「未读」里刚读过的行留到离开页面）
  @State private var store: ArticleListStore?

  var body: some View {
    Group {
      if let store {
        ArticleListContent(store: store)
      } else {
        // 先放一个空 List：导航栏按第一个滚动视图决定大标题，换成 Color.clear 会一直是小标题
        List {}.listStyle(.plain)
      }
    }
    .navigationTitle(store?.title ?? "")
    .navigationBarTitleDisplayMode(store?.skim == true ? .inline : .large)
    .task {
      if store == nil { store = ArticleListStore(scope: scope, env: env) }
      guard let store else { return }
      if store.loadedOnce {
        await store.syncReturned()
      } else {
        await store.start()
      }
    }
  }
}

private struct ArticleListContent: View {
  let store: ArticleListStore
  @Environment(Router.self) private var router

  var body: some View {
    List {
      if !store.skim { ArticleListHeader(subtitle: store.subtitle) }
      ForEach(store.sections) { section in
        Section {
          ForEach(section.rows) { row in rowView(row) }
        } header: {
          ArticleSectionHeader(label: section.id.rawValue, compact: store.skim)
        }
      }
      if let cursor = store.nextCursor {
        ArticleListPager(cursor: cursor, error: store.loadMoreError) { await store.loadMore() }
      }
    }
    .listStyle(.plain)
    .environment(\.defaultMinListRowHeight, 0)
    .refreshable { await store.refresh() }
    .overlay { ArticleListEmpty(store: store) }
    .overlay(alignment: .bottom) { ArticleToastBar(store: store) }
    .animation(.easeOut(duration: 0.2), value: store.toast)
    .toolbar { ArticleListToolbar(store: store) }
  }

  private func rowView(_ row: ArticleRowModel) -> some View {
    Button {
      store.opened(row.id)
      router.push(.reader(articleId: row.id))
    } label: {
      if store.skim { ArticleSkimRowView(row: row) } else { ArticleRowView(row: row) }
    }
    .buttonStyle(.plain)
    .listRowInsets(EdgeInsets(top: 10, leading: 24, bottom: store.skim ? 10 : 11, trailing: 16))
    .onAppear { store.rowAppeared(row.id) }
    .onDisappear { store.rowDisappeared(row.id) }
    .swipeActions(edge: .leading) {
      Button { Task { await store.toggleRead(row.id) } } label: {
        Label(row.isRead ? "标为未读" : "标为已读", systemImage: row.isRead ? "envelope.badge" : "envelope.open")
      }
      .tint(ArticleListPalette.accent)
    }
    .swipeActions(edge: .trailing) {
      Button { Task { await store.toggleStar(row.id) } } label: {
        Label(row.isStarred ? "取消星标" : "加星标", systemImage: row.isStarred ? "star.slash" : "star")
      }
      .tint(ArticleListPalette.star)
    }
  }
}

/// 大标题下的小字「N 篇 · X 分钟前更新」
private struct ArticleListHeader: View {
  let subtitle: String

  var body: some View {
    Text(subtitle.isEmpty ? " " : subtitle)
      .font(.system(size: 13))
      .foregroundStyle(ArticleListPalette.muted)
      .listRowSeparator(.hidden)
      .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 4, trailing: 20))
  }
}

private struct ArticleSectionHeader: View {
  let label: String
  let compact: Bool

  var body: some View {
    Text(label)
      .font(.system(size: compact ? 12 : 13, weight: .semibold))
      .foregroundStyle(ArticleListPalette.muted)
      .padding(.horizontal, 20)
      .padding(.top, compact ? 8 : 12)
      .padding(.bottom, compact ? 4 : 6)
      .frame(maxWidth: .infinity, alignment: .leading)
      // 吸顶时盖住下面滚过去的行
      .background(Color(uiColor: .systemBackground))
      .listRowInsets(EdgeInsets())
  }
}

/// 列表底部：出现即取下一页；失败时显示重试，避免一直转圈
private struct ArticleListPager: View {
  let cursor: String
  let error: String?
  let load: () async -> Void

  var body: some View {
    Group {
      if let error {
        VStack(spacing: 6) {
          Text(error)
            .font(.system(size: 13))
            .foregroundStyle(ArticleListPalette.muted)
            .multilineTextAlignment(.center)
          Button("重试") { Task { await load() } }
            .font(.system(size: 14, weight: .medium))
            .buttonStyle(.borderless)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
      } else {
        ProgressView()
          .frame(maxWidth: .infinity)
          .padding(.vertical, 12)
          .task(id: cursor) { await load() }
      }
    }
    .listRowSeparator(.hidden)
  }
}

private struct ArticleListToolbar: ToolbarContent {
  let store: ArticleListStore

  var body: some ToolbarContent {
    if store.skim {
      ToolbarItem(placement: .principal) {
        VStack(spacing: 0) {
          Text(store.title).font(.system(size: 16, weight: .semibold))
          Text(store.titlesRunning ? "速览 · 正在翻译标题…" : "速览 · \(store.items.count) 篇")
            .font(.system(size: 11))
            .foregroundStyle(ArticleListPalette.muted)
        }
      }
    }
    ToolbarItemGroup(placement: .topBarTrailing) {
      Button { store.setSkim(!store.skim) } label: {
        Image(systemName: "text.justify")
          .foregroundStyle(store.skim ? ArticleListPalette.accent : Color.primary)
          .padding(5)
          .background(store.skim ? ArticleListPalette.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
      }
      .accessibilityLabel(store.skim ? "退出速览" : "速览")
      Button { Task { await store.markAllRead() } } label: { Image(systemName: "checkmark.circle") }
        .accessibilityLabel("全部标为已读")
    }
  }
}

/// 空列表 / 首次加载 / 出错
private struct ArticleListEmpty: View {
  let store: ArticleListStore

  var body: some View {
    if !store.sections.isEmpty {
      EmptyView()
    } else if !store.loadedOnce {
      ProgressView()
    } else if let error = store.error {
      ContentUnavailableView("没能读取文章", systemImage: "exclamationmark.triangle", description: Text(error))
    } else {
      ContentUnavailableView(Self.emptyTitle(store.scope), systemImage: Self.emptyIcon(store.scope), description: Text("下拉可以刷新"))
    }
  }

  static func emptyTitle(_ scope: Scope) -> String {
    switch scope {
    case .unread: "没有未读文章"
    case .starred: "还没有星标文章"
    default: "这里还没有文章"
    }
  }

  private static func emptyIcon(_ scope: Scope) -> String {
    switch scope {
    case .unread: "checkmark.circle"
    case .starred: "star"
    default: "tray"
    }
  }
}

/// 底部提示条：「已将 N 篇标为已读 · 撤销」（同 Mac 的 Toast，10 秒后消失）
private struct ArticleToastBar: View {
  let store: ArticleListStore

  var body: some View {
    if let toast = store.toast {
      HStack {
        Text(toast.message).lineLimit(2)
        Spacer(minLength: 8)
        if toast.undo != nil {
          Button("撤销") { Task { await store.undo() } }
            .fontWeight(.semibold)
            .foregroundStyle(ArticleListPalette.toastAccent)
            .frame(minHeight: 44)
        }
      }
      .font(.system(size: 15))
      .foregroundStyle(ArticleListPalette.toastInk)
      .padding(.leading, 16)
      .padding(.trailing, 12)
      .frame(minHeight: 48)
      .background(ArticleListPalette.toast, in: RoundedRectangle(cornerRadius: 12))
      .shadow(color: .black.opacity(0.18), radius: 12, y: 8)
      .padding(.horizontal, 16)
      .padding(.bottom, 12)
      .transition(.move(edge: .bottom).combined(with: .opacity))
    }
  }
}
