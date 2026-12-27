// 读书的顶栏：平时在正文上面，专注时鼠标移到顶部才浮出来（多一个「退出专注」）。书名和章名居中。

import SwiftUI
import VersoModels

struct BookTopBar: View {
  let app: AppStore
  let book: BookReaderStore
  @Environment(\.colorScheme) private var scheme
  @State private var sides: [CGFloat] = [0, 0]
  @State private var width: CGFloat = 0

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: 0) {
      leading.onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { sides[0] = $0 }
      Spacer(minLength: 0)
      trailing.onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { sides[1] = $0 }
    }
    .frame(height: 52)
    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
    // 放在背景里：窗口窄时只截标题，不会把顶栏撑宽
    .background { BookTitleLabel(book: book).padding(.leading, titleInsets.0).padding(.trailing, titleInsets.1) }
    .background(WindowDragArea())
    .background(VersoPalette.bg(dark))
    .overlay(alignment: .bottom) {
      ZStack(alignment: .bottom) {
        if book.focus.isActive { Rectangle().fill(VersoPalette.line(dark)).frame(height: 1) }
        TranslationProgressBar(reader: book.translation)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("读书工具栏")
  }

  /// 两边按宽的那边留，标题才在正文栏的正中
  private var titleInsets: (CGFloat, CGFloat) {
    let center = width / 2 + BookColumn.shift(width, drawer: book.notes.drawerOpen, paged: book.pages != nil)
    let half = max(0, min(center - sides[0], width - center - sides[1]) - 16)
    return (max(0, center - half), max(0, width - center - half))
  }

  /// 82 = 红绿灯
  private var leading: some View {
    HStack(spacing: 6) {
      if book.focus.isActive { ExitFocusButton(app: app, focus: book.focus) }
      BookBackButton(title: book.origin.title) { app.leaveBook() }
      VersoIconButton(
        systemImage: "list.bullet", helpText: "目录（\(BookReaderStore.tocKey.uppercased())）", active: book.tocOpen
      ) { book.toggleToc() }
      .disabled(book.outline == nil)
    }
    .fixedSize()
    .padding(.leading, 82)
  }

  private var trailing: some View {
    HStack(spacing: 2) {
      TranslationToolbarItems(reader: book.translation, showTokenEstimate: app.settings.showTokenEstimate)
        .padding(.trailing, 6)
      VersoIconButton(
        systemImage: "highlighter", helpText: book.notes.drawerOpen ? "收起本书笔记" : "本书笔记", active: book.notes.drawerOpen
      ) { book.notes.toggleDrawer() }
      .disabled(!book.notes.available || book.chapter == nil)
      if !book.focus.isActive {
        VersoIconButton(
          systemImage: "arrow.up.left.and.arrow.down.right", helpText: "专注阅读" + app.settings.shortcutHint(.toggleFocus)
        ) { book.focus.enter() }
        .disabled(book.chapter == nil)
      }
      BookMoreMenu(app: app, book: book)
    }
    .fixedSize()
    .padding(.trailing, 14)
  }
}

private struct ExitFocusButton: View {
  let app: AppStore
  let focus: FocusStore
  @FocusState private var focused: Bool

  var body: some View {
    Button { focus.exit() } label: {
      HStack(spacing: 6) {
        Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: 11.5))
        Text("退出专注")
      }
    }
    .buttonStyle(.verso(.secondary, size: .sm))
    .focused($focused)
    .help("退出专注" + app.settings.shortcutHint(.toggleFocus))
    .onAppear { focused = focus.barPinned }
  }
}

private struct BookBackButton: View {
  let title: String
  let action: () -> Void
  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  var body: some View {
    let dark = scheme == .dark
    Button(action: action) {
      HStack(spacing: 4) {
        Image(systemName: "chevron.left").font(.system(size: 12, weight: .medium))
        Text(title).font(.system(size: 13, weight: .medium))
      }
      .foregroundStyle(VersoPalette.ink(dark))
      .padding(.leading, 8)
      .padding(.trailing, 12)
      .frame(height: 30)
      .background(hovered ? VersoPalette.sel(dark).opacity(0.65) : .clear, in: Capsule())
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .help("回到\(title)")
    .accessibilityLabel("回到\(title)")
  }
}

private struct BookTitleLabel: View {
  let book: BookReaderStore
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    let name = Text(book.book?.title ?? "").fontWeight(.semibold).foregroundStyle(VersoPalette.ink(dark))
    let chapter = book.chapter.map(\.title) ?? ""
    (chapter.isEmpty ? name : name + Text(" · \(chapter)"))
      .font(.system(size: 13))
      .foregroundStyle(VersoPalette.muted(dark))
      .lineLimit(1)
      .truncationMode(.tail)
      .allowsHitTesting(false)
  }
}

private struct BookMoreMenu: View {
  let app: AppStore
  let book: BookReaderStore
  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  var body: some View {
    let dark = scheme == .dark
    Menu {
      TranslationMenuItems(reader: book.translation)
      Section("版式") {
        layoutItem("滚动", .scroll)
        layoutItem("双页", .spread)
      }
      Button("标为读完") {
        book.markFinished()
        app.show("已标为读完")
      }
      .disabled(book.book?.state == .finished)
      if let uid = book.book?.uid {
        Button("在笔记页看这本书的笔记") {
          app.showBookNotes(uid: uid)
        }
      }
    } label: {
      Image(systemName: "ellipsis")
        .font(.system(size: 15))
        .foregroundStyle(hovered ? VersoPalette.ink(dark) : VersoPalette.muted(dark))
        .frame(width: 30, height: 30)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovered ? VersoPalette.sel(dark).opacity(0.65) : .clear))
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .frame(width: 30, height: 30)
    .onHover { hovered = $0 }
    .help("更多操作")
    .accessibilityLabel("更多操作")
  }

  private func layoutItem(_ title: String, _ layout: BookLayout) -> some View {
    Toggle(title, isOn: Binding(get: { app.settings.bookLayout == layout }, set: { _ in app.updateSettings { $0.bookLayout = layout } }))
  }
}
