// 书架页：「上次读到」、筛选、封面网格。数据和文案由 ShelfStore 算好。

import SwiftUI
import VersoModels

struct ShelfPage: View {
  let app: AppStore
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(spacing: 0) {
      topBar
      if app.shelf.loaded { ShelfBoard(app: app, shelf: app.shelf) }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(VersoPalette.bg(scheme == .dark))
  }

  private var topBar: some View {
    HStack(spacing: 8) {
      if app.sidebarCollapsed {
        VersoIconButton(systemImage: "sidebar.left", helpText: "展开侧栏" + app.settings.shortcutHint(.toggleSidebar)) {
          app.toggleSidebar()
        }
      }
      Text("书架")
        .font(.system(size: 17, weight: .bold))
        .foregroundStyle(VersoPalette.ink(scheme == .dark))
        .accessibilityAddTraits(.isHeader)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button { app.importBooks() } label: { Label("导入书", systemImage: "plus") }
        .buttonStyle(.verso(.secondary))
        .help("导入 EPUB 或 TXT（⌘O）")
    }
    .padding(.leading, app.sidebarCollapsed ? 82 : 40)
    .padding(.trailing, 16)
    .frame(height: 52)
    .background(WindowDragArea())
  }
}

/// 滚动区：按宽度排列，处理方向键和回车
private struct ShelfBoard: View {
  let app: AppStore
  @Bindable var shelf: ShelfStore
  @FocusState private var focused: Bool

  private static let side: CGFloat = 40

  var body: some View {
    GeometryReader { geo in
      let width = max(0, geo.size.width - Self.side * 2)
      let grid = ShelfGrid(width: width, resume: shelf.resume?.id, books: shelf.visible.map(\.id))
      ScrollViewReader { proxy in
        ScrollView(.vertical) {
          content(grid)
            .frame(width: width, alignment: .leading)
            .padding(.horizontal, Self.side)
            .padding(.top, 14)
            .padding(.bottom, 40)
            .background(OverlayScrollEnforcer())
            .background(ShelfScrollMemory(store: shelf))
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return]) { handle($0.key, grid, proxy) }
      }
    }
    .onAppear { focused = true }
  }

  private func content(_ grid: ShelfGrid) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if let r = shelf.resume {
        ShelfResume(model: r, focused: focused && shelf.cursor == .resume(r.id)) { app.openBook(r.id) }
          .id(ShelfTarget.resume(r.id))
          .padding(.bottom, 32)
      }
      ShelfFilterBar(shelf: shelf).padding(.bottom, 20)
      if shelf.visible.isEmpty {
        Text(shelf.filter.emptyText)
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, minHeight: 160)
      } else {
        books(grid)
      }
    }
  }

  private func books(_ grid: ShelfGrid) -> some View {
    LazyVGrid(
      columns: Array(repeating: GridItem(.fixed(ShelfGrid.coverSize.width), spacing: grid.gap, alignment: .topLeading), count: grid.columns),
      alignment: .leading, spacing: 28
    ) {
      ForEach(shelf.visible) { b in
        ShelfBookCell(app: app, model: b, focused: focused && shelf.cursor == .book(b.id))
          .id(ShelfTarget.book(b.id))
      }
    }
  }

  private func handle(_ key: KeyEquivalent, _ grid: ShelfGrid, _ proxy: ScrollViewProxy) -> KeyPress.Result {
    let direction: MoveCommandDirection
    switch key {
    case .upArrow: direction = .up
    case .downArrow: direction = .down
    case .leftArrow: direction = .left
    case .rightArrow: direction = .right
    default:
      guard let cursor = shelf.cursor, grid.contains(cursor) else { return .ignored }
      app.openBook(cursor.bookId)
      return .handled
    }
    shelf.cursor = grid.move(from: shelf.cursor, direction)
    if let cursor = shelf.cursor { proxy.scrollTo(cursor) }
    return .handled
  }
}
