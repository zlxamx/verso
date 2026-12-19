// 订阅源页的四块入口、文件夹行、订阅源行（行视图只接收值）。
import SwiftUI
import VersoModels

struct FeedsTiles: View {
  let unread: Int?
  let starred: Int?
  let excerpts: Int

  var body: some View {
    Grid(horizontalSpacing: 10, verticalSpacing: 10) {
      GridRow {
        FeedsTile(label: "全部", count: nil, symbol: "list.bullet", color: Color(white: 0.45), route: .articles(.all))
        FeedsTile(label: "未读", count: unread, symbol: "circle.fill", color: .accentColor, route: .articles(.unread))
      }
      GridRow {
        FeedsTile(label: "星标", count: starred, symbol: "star.fill", color: Color(red: 0.83, green: 0.63, blue: 0.02), route: .articles(.starred))
        FeedsTile(label: "笔记", count: excerpts, symbol: "pencil", color: Color(red: 0.24, green: 0.48, blue: 0.32), route: .notes)
      }
    }
  }
}

private struct FeedsTile: View {
  let label: String
  let count: Int?
  let symbol: String
  let color: Color
  let route: Route
  @Environment(Router.self) private var router

  var body: some View {
    Button { router.push(route) } label: {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Image(systemName: symbol)
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(color, in: Circle())
          Spacer()
          if let count { Text("\(count)").font(.title2.bold()).monospacedDigit().foregroundStyle(.primary) }
        }
        Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 12)
      .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(count.map { "\(label)，\($0)" } ?? label)
  }
}

struct FeedsRowView: View {
  let row: FeedsRow
  let store: FeedsStore
  let dialogs: FeedsDialogState

  var body: some View {
    switch row {
    case .folder(let f):
      FolderRowView(folder: f, showCount: store.settings.sidebarShowUnreadCount) { store.toggle(f.id) }
        .contextMenu { FolderMenu(folder: f, store: store, dialogs: dialogs) }
    case .feed(let f):
      FeedRowView(feed: f, showCount: store.settings.sidebarShowUnreadCount, store: store, dialogs: dialogs)
        .contextMenu { FeedMenu(feed: f, store: store, dialogs: dialogs) }
    }
  }
}

struct FolderRowView: View, Equatable {
  let folder: FeedsFolderRow
  let showCount: Bool
  let onToggle: () -> Void
  @Environment(Router.self) private var router

  static func == (a: Self, b: Self) -> Bool { a.folder == b.folder && a.showCount == b.showCount }

  var body: some View {
    HStack(spacing: 0) {
      Button(action: onToggle) {
        Image(systemName: "chevron.right")
          .font(.system(size: 13, weight: .bold))
          .foregroundStyle(.secondary)
          .rotationEffect(.degrees(folder.expanded ? 90 : 0))
          .frame(width: 34, height: 44)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(folder.expanded ? "收起\(folder.name)" : "展开\(folder.name)")
      Button { router.push(.articles(.folder(folder.id))) } label: {
        HStack(spacing: 10) {
          Image(systemName: "folder").foregroundStyle(.secondary)
          Text(folder.name).fontWeight(.semibold).foregroundStyle(.primary)
          Spacer()
          if showCount, folder.unread > 0 { Text("\(folder.unread)").monospacedDigit().foregroundStyle(.secondary) }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
    .padding(.leading, -8)
    .animation(.easeOut(duration: 0.15), value: folder.expanded)
  }
}

/// 更新失败的源右侧的红色图标；操作单挂在图标上，弹窗才会从这里弹出
private struct FeedErrorButton: View {
  let id: Int64
  let title: String
  let message: String
  let store: FeedsStore
  let dialogs: FeedsDialogState
  @State private var showing = false

  var body: some View {
    Button { showing = true } label: {
      Image(systemName: "exclamationmark.circle")
        .font(.system(size: 20))
        .foregroundStyle(.red)
        .frame(width: 40, height: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("处理更新失败")
    .confirmationDialog(title, isPresented: $showing, titleVisibility: .visible) {
      Button("重试更新") { store.retry(id) }
      Button("编辑订阅源") { dialogs.editingFeed = id }
      Button("取消订阅", role: .destructive) { dialogs.confirmUnsubscribe = id }
      Button("取消", role: .cancel) {}
    } message: {
      Text(message)
    }
  }
}

struct FeedRowView: View, Equatable {
  let feed: FeedsFeedRow
  let showCount: Bool
  let store: FeedsStore
  let dialogs: FeedsDialogState
  @Environment(Router.self) private var router

  static func == (a: Self, b: Self) -> Bool { a.feed == b.feed && a.showCount == b.showCount }

  var body: some View {
    HStack(spacing: 4) {
      Button { router.push(.articles(.feed(feed.id))) } label: { label }
        .buttonStyle(.plain)
      if let message = feed.errorMessage {
        FeedErrorButton(id: feed.id, title: feed.title, message: message, store: store, dialogs: dialogs)
      }
    }
    .padding(.leading, feed.indented ? 34 : 0)
  }

  private var label: some View {
    HStack(spacing: 10) {
      FeedIcon(title: feed.title, url: feed.iconURL)
      VStack(alignment: .leading, spacing: 1) {
        Text(feed.title).lineLimit(1).foregroundStyle(.primary)
        if let error = feed.errorMessage {
          Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
        }
      }
      Spacer(minLength: 4)
      if showCount, feed.unread > 0 { Text("\(feed.unread)").monospacedDigit().foregroundStyle(.secondary) }
    }
    .frame(minHeight: 44)
    .padding(.vertical, 2)
    .contentShape(Rectangle())
  }
}
