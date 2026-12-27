// 书架上的几块：「上次读到」、筛选、一本书和它的右键菜单（侧栏里的书共用）。

import SwiftUI
import VersoModels

struct ShelfResume: View {
  let model: ShelfResumeModel
  let focused: Bool
  let open: () -> Void

  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    HStack(spacing: 26) {
      BookCover(model: model.cover, size: CGSize(width: 90, height: 126))
        .modifier(ShelfFocusRing(on: focused))
      info.frame(maxWidth: 420)
      Button("接着读", action: open)
        .buttonStyle(.verso(.primary))
        .padding(.leading, 14)
        .accessibilityLabel("接着读《\(model.title)》")
    }
  }

  private var info: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("上次读到").font(.system(size: 13)).foregroundStyle(VersoPalette.muted(isDark))
      Text(model.title)
        .font(NoteType.serif(24, .semibold))
        .foregroundStyle(VersoPalette.ink(isDark))
        .lineLimit(1)
        .padding(.top, 4)
      Text(model.detail)
        .font(.system(size: 14))
        .foregroundStyle(VersoPalette.muted(isDark))
        .lineLimit(1)
        .padding(.top, 6)
      progress.padding(.top, 14)
    }
    .accessibilityElement(children: .combine)
  }

  private var progress: some View {
    GeometryReader { geo in
      ZStack(alignment: .leading) {
        Capsule().fill(VersoPalette.sel(isDark))
        Capsule().fill(accent.color(dark: isDark)).frame(width: geo.size.width * model.fraction)
      }
    }
    .frame(height: 3)
    .accessibilityElement()
    .accessibilityLabel("全书读到 \(ShelfText.percent(model.fraction * 100))%")
  }
}

struct ShelfFilterBar: View {
  @Bindable var shelf: ShelfStore

  var body: some View {
    HStack(spacing: 6) {
      ForEach(ShelfFilter.allCases, id: \.self) { f in
        ShelfFilterChip(title: f.title, count: shelf.counts[f] ?? 0, selected: shelf.filter == f) { shelf.filter = f }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("筛选")
  }
}

private struct ShelfFilterChip: View {
  let title: String
  let count: Int
  let selected: Bool
  let action: () -> Void

  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    Button(action: action) {
      Text("\(title) \(count)")
        .font(.system(size: 12, weight: .medium).monospacedDigit())
        .foregroundStyle(selected ? VersoPalette.bg(isDark) : VersoPalette.ink(isDark))
        .padding(.horizontal, 13)
        .frame(height: 28)
        .background(selected ? VersoPalette.ink(isDark) : hovered ? VersoPalette.sel(isDark).opacity(0.5) : .clear, in: Capsule())
        .overlay { if !selected { Capsule().strokeBorder(ShelfColors.edge(isDark), lineWidth: 1) } }
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .accessibilityLabel("\(title)，\(count) 本")
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

struct ShelfBookCell: View {
  let app: AppStore
  let model: ShelfBookModel
  let focused: Bool

  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    Button {
      app.openBook(model.id)
    } label: {
      VStack(alignment: .leading, spacing: 0) {
        BookCover(model: model.cover, size: ShelfGrid.coverSize)
          .modifier(ShelfFocusRing(on: focused))
        Text(model.title)
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(VersoPalette.ink(isDark))
          .padding(.top, 10)
        Text(model.status)
          .font(.system(size: 12))
          .foregroundStyle(model.state == .reading ? accent.color(dark: isDark) : VersoPalette.muted(isDark))
          .padding(.top, 4)
      }
      .lineLimit(1)
      .frame(width: ShelfGrid.coverSize.width, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(model.title)
    .accessibilityLabel(model.accessibilityLabel)
    .contextMenu { BookMenu(app: app, id: model.id, state: model.state) }
  }
}

struct BookMenu: View {
  let app: AppStore
  let id: Int64
  let state: BookState

  var body: some View {
    Button("打开") { app.openBook(id) }
    Button("从头开始读") { app.restartBook(id) }
    Button("看这本书的笔记") { if let b = app.shelf.book(id) { app.showBookNotes(uid: b.uid) } }
    Divider()
    if state == .reading { Button("暂时不读（保留进度）") { app.setBookState(id, .unread) } }
    if state == .finished {
      Button("改回在读") { app.setBookState(id, .reading) }
    } else {
      Button("标为读完") { app.setBookState(id, .finished) }
    }
    Divider()
    Button("删除这本书…", role: .destructive) { app.shelf.confirmDelete = app.shelf.book(id) }
  }
}

/// 键盘光标停在这一格时的外框
struct ShelfFocusRing: ViewModifier {
  let on: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  func body(content: Content) -> some View {
    content.overlay {
      if on {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .strokeBorder(accent.color(dark: scheme == .dark), lineWidth: 2)
          .padding(-5)
          .allowsHitTesting(false)
      }
    }
  }
}

/// 书架和首次打开页专用的颜色（设计稿），其余用 VersoPalette
enum ShelfColors {
  static func edge(_ dark: Bool) -> Color { Color(hex: dark ? 0x3A3A42 : 0xD6D6DA) }
  static func card(_ dark: Bool) -> Color { Color(hex: dark ? 0x222226 : 0xFFFFFF) }
}
