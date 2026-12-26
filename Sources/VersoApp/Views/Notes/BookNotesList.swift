// 笔记页中栏里书的部分（设计稿 books/Notes、BookNotes.dc.html）：「全部 / 文章 / 书」筛选、一本书一行、
// 打开一本书后的左栏（封面、作者、读到多少、摘录数、按章跳转）。

import NukeUI
import SwiftUI
import VersoModels

/// 「全部 / 文章 / 书」。有书的摘录时才出现
struct NoteSourceFilterBar: View {
  let selection: NoteSourceFilter
  let onSelect: (NoteSourceFilter) -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: 6) {
      ForEach(NoteSourceFilter.allCases, id: \.self) { f in
        let on = f == selection
        Button { onSelect(f) } label: {
          Text(f.title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(on ? VersoPalette.bg(dark) : VersoPalette.ink(dark))
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background(on ? VersoPalette.ink(dark) : .clear, in: Capsule())
            .overlay(Capsule(style: .circular).strokeBorder(on ? .clear : VersoPalette.line(dark), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("筛选：\(f.title)")
        .accessibilityAddTraits(on ? .isSelected : [])
      }
      Spacer(minLength: 0)
    }
  }
}

/// 封面；没有时用书名生成一张（同名的书颜色总是一样）
struct NoteBookCover: View, Equatable {
  let title: String
  let url: URL?
  let width: CGFloat

  private static let colors: [UInt32] = [0x1F3A5F, 0x9D174D, 0x0F766E, 0x7C2D12, 0x374151, 0x5B3FD1, 0xA16207]
  private var height: CGFloat { (width * 1.4).rounded() }

  var body: some View {
    Group {
      if let url {
        LazyImage(url: url) { state in
          if let image = state.image { image.resizable().aspectRatio(contentMode: .fill) } else { generated }
        }
      } else {
        generated
      }
    }
    .frame(width: width, height: height)
    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    .accessibilityHidden(true)
  }

  private var generated: some View {
    let seed = title.unicodeScalars.reduce(UInt32(0)) { $0 &* 31 &+ $1.value }
    return Color(hex: Self.colors[Int(seed % UInt32(Self.colors.count))])
      .overlay(alignment: .topLeading) {
        Text(title)
          .font(NoteType.serif(width * 0.22, .semibold))
          .foregroundStyle(.white)
          .padding(.leading, width * 0.18)
          .padding([.top, .trailing], width * 0.1)
      }
      .overlay(alignment: .leading) { Color.black.opacity(0.28).frame(width: 4) }
  }
}

/// 列表里的一本书：封面、书名、「23 条摘录 · 昨天」、最近一条
struct BookListRow: View, Equatable {
  let row: BookRowModel
  let selected: Bool
  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  static func == (a: Self, b: Self) -> Bool { a.row == b.row && a.selected == b.selected }

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: 13) {
      NoteBookCover(title: row.title, url: row.coverURL, width: 44)
      VStack(alignment: .leading, spacing: 4) {
        Text(row.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(VersoPalette.ink(dark))
        Text("\(row.count) · \(row.date)").font(.system(size: 11.5)).foregroundStyle(VersoPalette.muted(dark))
        Text(row.latest).font(.system(size: 12.5)).foregroundStyle(VersoPalette.muted(dark))
      }
      .lineLimit(1)
      .frame(maxWidth: .infinity, alignment: .leading)
      Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(NoteColors.faint(dark))
    }
    .noteRowBackground(selected: selected, hovered: hovered)
    .onHover { hovered = $0 }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(row.accessibilityText)
    .accessibilityHint("打开这本书的笔记")
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
  }
}

/// 书那一行的右键菜单
struct BookRowMenu: View {
  let app: AppStore
  let row: BookRowModel

  var body: some View {
    Button("打开这本书的笔记") { Task { await app.notes.openListedBook(row.uid) } }
    if let id = row.bookId { Button("回到书里") { app.openBook(id) } }
    Divider()
    Button("导出 Markdown…") { Task { await app.exportBookMarkdown(row.uid) } }.disabled(app.exportingMarkdown)
  }
}

/// 打开一本书后的左栏：「‹ 全部摘录」、书的信息、搜索、按章跳转
struct BookNotesSidebar: View {
  let app: AppStore
  let book: OpenedBook

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        if app.sidebarCollapsed {
          VersoIconButton(systemImage: "sidebar.left", helpText: "展开侧栏" + app.settings.shortcutHint(.toggleSidebar)) { app.toggleSidebar() }
        }
        Button { Task { await app.notes.closeBook() } } label: { Label("全部摘录", systemImage: "chevron.left") }
          .buttonStyle(.verso(.ghost))
          .help("回到摘录列表（Esc）")
        Spacer(minLength: 0)
      }
      .padding(.leading, app.sidebarCollapsed ? 82 : 6)
      .padding(.trailing, 10)
      .frame(height: 52)
      .background(WindowDragArea())
      BookNotesHeader(book: book).padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 16)
      NotesSearchField(notes: app.notes).padding(.horizontal, 12).padding(.bottom, 6)
      BookChapterList(notes: app.notes, book: book)
    }
  }
}

private struct BookNotesHeader: View {
  let book: OpenedBook
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: 14) {
      NoteBookCover(title: book.title, url: book.coverURL, width: 56)
      VStack(alignment: .leading, spacing: 4) {
        Text(book.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(VersoPalette.ink(dark)).lineLimit(2)
          .accessibilityAddTraits(.isHeader)
        if !book.byline.isEmpty { Text(book.byline).lineLimit(2) }
        if book.loaded { Text(book.countText) }
      }
      .font(.system(size: 12))
      .foregroundStyle(VersoPalette.muted(dark))
      Spacer(minLength: 0)
    }
  }
}

private struct BookChapterList: View {
  let notes: NotesStore
  let book: OpenedBook
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(Array(book.chapters.enumerated()), id: \.element.id) { i, c in
            VStack(alignment: .leading, spacing: 0) {
              if let part = book.partHeading(before: i) {
                Text(part).font(.system(size: 12, weight: .medium)).foregroundStyle(VersoPalette.muted(scheme == .dark))
                  .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 4)
                  .accessibilityAddTraits(.isHeader)
              }
              BookChapterRow(title: c.title, count: c.excerpts.count, active: c.index == notes.activeChapter) { notes.jumpToChapter(c.index) }
            }
          }
        }
        .padding(.top, 4)
        .padding(.bottom, 12)
        .background(OverlayScrollEnforcer())
      }
      .onChange(of: notes.activeChapter) { _, i in if let i { proxy.scrollTo(i) } }
    }
  }
}

private struct BookChapterRow: View {
  let title: String
  let count: Int
  let active: Bool
  let onTap: () -> Void
  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  var body: some View {
    let dark = scheme == .dark
    Button(action: onTap) {
      HStack(spacing: 10) {
        Text(title).font(.system(size: 13.5, weight: active ? .semibold : .regular)).foregroundStyle(VersoPalette.ink(dark)).lineLimit(1)
        Spacer(minLength: 8)
        Text("\(count)").font(.system(size: 12)).monospacedDigit().foregroundStyle(VersoPalette.muted(dark))
      }
      .padding(.horizontal, 12)
      .frame(height: 34)
      .background(active ? VersoPalette.sel(dark) : hovered ? NoteColors.rowHover(dark) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(.horizontal, 8)
    .help(title)
    .onHover { hovered = $0 }
    .accessibilityLabel("\(title)，\(count) 条摘录")
    .accessibilityAddTraits(active ? .isSelected : [])
  }
}
