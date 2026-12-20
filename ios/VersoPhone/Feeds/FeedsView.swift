// 订阅源页（M1）：根页面。入口 FeedsView()。
// 跳转：全部 / 未读 / 星标 / 文件夹 / 单个源 → Route.articles(Scope)；笔记 → Route.notes；设置 → Route.settings。
// 没有订阅时显示空状态（FeedsEmptyView）。弹窗、确认框在 FeedsDialogs.swift。
import SwiftUI
import VersoModels

struct FeedsView: View {
  @Environment(PhoneEnvironment.self) private var env
  @Environment(\.scenePhase) private var scenePhase
  @State private var store = FeedsStore()
  @State private var dialogs = FeedsDialogState()

  var body: some View {
    content
      .navigationTitle("订阅")
      .navigationBarTitleDisplayMode(.large)
      .toolbar { toolbar }
      .safeAreaInset(edge: .bottom) { FeedsToast(message: store.toast) }
      .modifier(FeedsDialogs(store: store, dialogs: dialogs))
      .opmlImporter(isPresented: $dialogs.importingOPML) { store.show($0) }
      .task { await store.observe(env) }
      .onAppear { Task { await store.checkApiKey(env) } }
      .onChange(of: scenePhase) { _, phase in
        if phase == .active { store.scheduleAutoRefresh() } else if phase == .background { store.stopAutoRefresh() }
      }
  }

  @ViewBuilder
  private var content: some View {
    if store.isEmpty {
      FeedsEmptyView(apiKeyConfigured: store.apiKeyConfigured, dialogs: dialogs)
    } else {
      FeedsList(store: store, dialogs: dialogs)
    }
  }

  @ToolbarContentBuilder
  private var toolbar: some ToolbarContent {
    // 放底部，单手够得着
    ToolbarItemGroup(placement: .bottomBar) {
      NavigationLink(value: Route.settings) { Image(systemName: "gearshape") }
        .accessibilityLabel("设置")
      Spacer()
      Menu {
        Button("添加订阅源", systemImage: "plus") { dialogs.addingFeed = true }
        Button("新建文件夹", systemImage: "folder.badge.plus") { dialogs.startNewFolder(feedId: nil) }
        Button("导入 OPML", systemImage: "square.and.arrow.down") { dialogs.importingOPML = true }
      } label: {
        Image(systemName: "plus")
      }
      .accessibilityLabel("添加订阅")
    }
  }
}

/// 有订阅时的列表：四块入口 + 订阅源分组 + 底部更新时间；下拉刷新全部源
private struct FeedsList: View {
  let store: FeedsStore
  let dialogs: FeedsDialogState

  var body: some View {
    List {
      // 放在分组标题里：放进行里会被系统按分组的大圆角再裁一次，最外面四个角和其他角不一样
      Section {
      } header: {
        FeedsTiles(unread: store.counts?.unread, starred: store.counts?.starred, excerpts: store.excerptCount)
          .textCase(nil)
          .listRowInsets(EdgeInsets())
      }
      Section {
        ForEach(store.rows) { row in
          FeedsRowView(row: row, store: store, dialogs: dialogs)
            // 行自己已有 44pt 高，系统默认的上下边距会把一行撑到 70 多
            .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
        }
      } header: {
        Text("订阅源")
      } footer: {
        FeedsFooter(refreshing: store.refreshing, lastUpdated: store.lastUpdated)
      }
    }
    .listStyle(.insetGrouped)
    .listSectionSpacing(.compact)
    .environment(\.defaultMinListRowHeight, 44)
    .refreshable { await store.refreshAll() }
  }
}

private struct FeedsFooter: View {
  let refreshing: (done: Int, total: Int)?
  let lastUpdated: EpochMillis?

  var body: some View {
    // 每分钟重算一次「N 分钟前」
    TimelineView(.periodic(from: .now, by: 60)) { _ in
      Text(text)
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
    }
  }

  private var text: String {
    if let r = refreshing { return r.total > 1 ? "正在更新 \(r.done)/\(r.total)" : "正在更新…" }
    guard let lastUpdated else { return "还没有更新过" }
    let rel = PhoneTime.relative(lastUpdated)
    return rel == "刚刚" ? "刚刚更新" : "\(rel)更新"
  }
}

private struct FeedsToast: View {
  let message: String?

  var body: some View {
    if let message {
      Text(message)
        .font(.subheadline)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .padding(.bottom, 8)
        .transition(.opacity)
        .accessibilityAddTraits(.updatesFrequently)
    }
  }
}
