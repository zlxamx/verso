// 侧栏里书架的部分：顶栏「+」菜单、「书架」标题、在读的书。

import SwiftUI
import VersoModels

/// 「+」：添加订阅、导入书、新建文件夹
struct SidebarAddMenu: View {
  let app: AppStore
  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    Menu {
      Button("添加订阅…") { app.showAddFeed = true }
      Button("存下网页…") { app.showSavePage = true }
      if app.hasSubscriptions { Button("整理订阅…") { app.showFeedReview = true } }
      Button("导入书…") { app.importBooks() }
      Divider()
      Button("新建文件夹") { app.creatingFolder = true }
    } label: {
      Image(systemName: "plus")
        .font(.system(size: 15, weight: .regular))
        .foregroundStyle(hovered ? VersoPalette.ink(isDark) : VersoPalette.muted(isDark))
        .frame(width: 30, height: 30)
        .background(
          RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(hovered ? VersoPalette.sel(isDark).opacity(0.65) : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .frame(width: 30, height: 30)
    .onHover { hovered = $0 }
    .help("添加订阅（⌘N）、存下网页（⇧⌘L）、导入书（⌘O）")
    .accessibilityLabel("添加")
  }
}

struct ShelfSection: View {
  let app: AppStore

  var body: some View {
    VStack(spacing: 2) {
      ShelfHeader(app: app)
      ForEach(app.shelf.sidebar) { ShelfSidebarBook(app: app, row: $0) }
    }
    .padding(.bottom, 8)
  }
}

private struct ShelfHeader: View {
  let app: AppStore
  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  private var isDark: Bool { scheme == .dark }
  private var active: Bool { app.selection == .shelf }

  var body: some View {
    HStack(spacing: 0) {
      Button {
        app.showShelf()
      } label: {
        HStack(spacing: 4) {
          Text("书架").font(.system(size: 12, weight: .semibold))
          Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
        }
        .foregroundStyle(active ? VersoPalette.ink(isDark) : VersoPalette.faint(isDark))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("书架")
      .accessibilityLabel("书架")
      .accessibilityAddTraits(active ? .isSelected : [])
    }
    .padding(.leading, 10)
    .padding(.trailing, 4)
    .frame(height: 28)
    .background(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(active ? VersoPalette.sel(isDark) : hovered ? VersoPalette.sel(isDark).opacity(0.5) : .clear)
    )
    .onHover { hovered = $0 }
  }
}

private struct ShelfSidebarBook: View {
  let app: AppStore
  let row: ShelfSidebarRow
  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    Button {
      app.openBook(row.id)
    } label: {
      HStack(spacing: 8) {
        BookCover(model: row.cover, size: CGSize(width: 12, height: 16)).frame(width: 16)
        Text(row.title)
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(VersoPalette.ink(isDark))
          .lineLimit(1)
          .truncationMode(.tail)
        Spacer(minLength: 4)
        if let p = row.percent {
          Text(p).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(VersoPalette.faint(isDark))
        }
      }
      .padding(.horizontal, 10)
      .frame(height: 26)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovered ? VersoPalette.sel(isDark).opacity(0.5) : .clear))
      .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .help(row.title)
    .accessibilityLabel("《\(row.title)》" + (row.percent.map { "，读到 \($0)" } ?? "，还没开始"))
    .contextMenu { BookMenu(app: app, id: row.id, state: app.shelf.book(row.id)?.state ?? .reading) }
  }
}
