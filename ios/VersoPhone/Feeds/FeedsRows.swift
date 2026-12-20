// 订阅源页的四块入口、文件夹行、订阅源行（行视图只接收值）。
import SwiftUI
import VersoModels

struct FeedsTiles: View {
  let unread: Int?
  let starred: Int?
  let excerpts: Int

  var body: some View {
    Grid(horizontalSpacing: 8, verticalSpacing: 8) {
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
      HStack(spacing: 9) {
        Image(systemName: symbol)
          .font(.system(size: 12, weight: .bold))
          .foregroundStyle(.white)
          .frame(width: 26, height: 26)
          .background(color, in: Circle())
        Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(Color(.label)).lineLimit(1)
        Spacer(minLength: 4)
        if let count { Text("\(count)").font(.body.weight(.semibold)).monospacedDigit().foregroundStyle(Color(.secondaryLabel)).lineLimit(1) }
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 46)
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

/// 文件夹行和订阅源行共用的列：图标 | 名字 …… 数字，各成一条线。文件夹的箭头跟在名字后面，不单独占一列
private enum FeedsColumns {
  static let icon: CGFloat = 22
  static let gap: CGFloat = 10
}

/// 右侧的未读数
private struct UnreadCount: View {
  let count: Int

  var body: some View {
    Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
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
      Button(action: open) { label }
        .buttonStyle(.plain)
        .layoutPriority(1)
        .accessibilityValue(showCount && folder.unread > 0 ? "\(folder.unread) 篇未读" : "")
      Button(action: onToggle) {
        Image(systemName: "chevron.right")
          .font(.system(size: 12, weight: .bold))
          .foregroundStyle(.secondary)
          .rotationEffect(.degrees(folder.expanded ? 90 : 0))
          .padding(.leading, 8)
          .frame(width: 44, height: 44, alignment: .leading)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(folder.expanded ? "收起\(folder.name)" : "展开\(folder.name)")
      // 箭头右边的空白和数字也是进文件夹
      Button(action: open) {
        HStack(spacing: 0) {
          Spacer(minLength: 0)
          if showCount, folder.unread > 0 { UnreadCount(count: folder.unread).fixedSize() }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityHidden(true)
    }
    .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
    .animation(.easeOut(duration: 0.15), value: folder.expanded)
  }

  private func open() { router.push(.articles(.folder(folder.id))) }

  private var label: some View {
    HStack(spacing: FeedsColumns.gap) {
      Image(systemName: "folder").foregroundStyle(.secondary).frame(width: FeedsColumns.icon)
      Text(folder.name).fontWeight(.semibold).lineLimit(1).foregroundStyle(.primary)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }
    .frame(minHeight: 44)
    .contentShape(Rectangle())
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
        .frame(width: 36, height: 44)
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
    HStack(spacing: 0) {
      Button(action: open) { label }
        .buttonStyle(.plain)
      if let message = feed.errorMessage {
        FeedErrorButton(id: feed.id, title: feed.title, message: message, store: store, dialogs: dialogs)
      }
      // 数字放在出错图标右边，出错的源也和其他行右对齐
      if showCount, feed.unread > 0 {
        Button(action: open) { UnreadCount(count: feed.unread).frame(minHeight: 44).contentShape(Rectangle()) }
          .buttonStyle(.plain)
          .accessibilityHidden(true)
      }
    }
    .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
  }

  private func open() { router.push(.articles(.feed(feed.id))) }

  private var label: some View {
    HStack(spacing: FeedsColumns.gap) {
      FeedIcon(title: feed.title, url: feed.iconURL, size: FeedsColumns.icon)
      VStack(alignment: .leading, spacing: 1) {
        Text(feed.title).lineLimit(1).foregroundStyle(.primary)
        if let error = feed.errorMessage {
          Text(error).font(.caption).foregroundStyle(.red).lineLimit(1)
        }
      }
      .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
      Spacer(minLength: 4)
    }
    .accessibilityElement(children: .combine)
    .accessibilityValue(showCount && feed.unread > 0 ? "\(feed.unread) 篇未读" : "")
    .frame(minHeight: 44)
    .contentShape(Rectangle())
  }
}
