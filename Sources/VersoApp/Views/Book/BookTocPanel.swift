// 目录：按 T 或点顶栏的按钮呼出。上下键选、回车去、Esc 或点外面收起（按键在 KeyboardShortcuts.bookKey）。

import SwiftUI
import VersoModels

struct BookTocPanel: View {
  let app: AppStore
  let book: BookReaderStore
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    let current = book.currentTocRow
    VStack(spacing: 0) {
      BookTocHeader(book: book)
      Rectangle().fill(VersoPalette.line(dark)).frame(height: 1)
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(book.tocRows) { row in
              BookTocRowView(
                row: row, isCurrent: row.id == current?.id, isCursor: row.id == book.tocCursor && row.id != current?.id,
                read: row.chapterIndex < (current?.chapterIndex ?? 0),
                percent: row.id == current?.id && row.chapterId == book.chapter?.id ? book.chapterPercent : nil
              ) { book.openToc(row) }
              .equatable()
            }
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 8)
          .background(OverlayScrollEnforcer())
        }
        .onAppear { if let id = book.tocCursor { proxy.scrollTo(id, anchor: .center) } }
        .onChange(of: book.tocCursor) { _, id in if let id { proxy.scrollTo(id) } }
      }
    }
    .frame(width: 360)
    .frame(maxHeight: .infinity)
    .background(dark ? Color(hex: 0x212126) : VersoPalette.field(dark))
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(dark ? Color(hex: 0x42424D) : Color(hex: 0xD6D6DA)) }
    .shadow(color: .black.opacity(dark ? 0.5 : 0.18), radius: 22, y: 16)
    .padding(.top, 52)
    .padding(.leading, 16)
    .padding(.bottom, 16)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("目录")
  }
}

private struct BookTocHeader: View {
  let book: BookReaderStore
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    if let b = book.book {
      HStack(spacing: 14) {
        BookTocCover(book: b)
        VStack(alignment: .leading, spacing: 3) {
          Text(b.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(VersoPalette.ink(dark)).lineLimit(2)
          Text([b.author, "共 \(b.chapterCount) 章", "读到 \(book.bookPercent)%"].filter { !$0.isEmpty }.joined(separator: " · "))
            .font(.system(size: 12))
            .foregroundStyle(VersoPalette.muted(dark))
            .lineLimit(1)
          GeometryReader { geo in
            Capsule().fill(VersoPalette.sel(dark))
            Capsule().fill(accent.color(dark: dark)).frame(width: geo.size.width * CGFloat(book.bookPercent) / 100)
          }
          .frame(height: 3)
          .padding(.top, 7)
          .accessibilityHidden(true)
        }
      }
      .padding(EdgeInsets(top: 18, leading: 20, bottom: 16, trailing: 20))
    }
  }
}

/// 封面；没有的用书名
private struct BookTocCover: View {
  let book: Book

  var body: some View {
    Group {
      if let url = book.coverURL, let image = NSImage(contentsOf: url) {
        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
      } else {
        Text(book.title)
          .font(.system(size: 10, weight: .semibold, design: .serif))
          .foregroundStyle(.white)
          .lineLimit(4)
          .padding(.vertical, 7)
          .padding(.leading, 7)
          .padding(.trailing, 3)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .background(Color(hex: 0x1F3A5F))
          .overlay(alignment: .leading) { Rectangle().fill(.black.opacity(0.28)).frame(width: 4) }
      }
    }
    .frame(width: 50, height: 70)
    .clipShape(RoundedRectangle(cornerRadius: 4))
    .accessibilityHidden(true)
  }
}

private struct BookTocRowView: View, Equatable {
  let row: BookTocRow
  let isCurrent: Bool
  let isCursor: Bool
  /// 在正读的一章前面
  let read: Bool
  /// 正读的一章读到百分之几
  let percent: Int?
  let action: () -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent
  @State private var hovered = false

  static func == (a: Self, b: Self) -> Bool {
    a.row == b.row && a.isCurrent == b.isCurrent && a.isCursor == b.isCursor && a.read == b.read && a.percent == b.percent
  }

  var body: some View {
    let dark = scheme == .dark
    Button(action: action) {
      HStack(spacing: 10) {
        Text(row.title)
          .font(.system(size: row.isPart ? 12 : 14, weight: isCurrent ? .semibold : row.isPart ? .medium : .regular))
          .foregroundStyle(row.isPart || (read && !isCurrent) ? VersoPalette.muted(dark) : VersoPalette.ink(dark))
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
        trailing(dark)
      }
      .padding(.leading, 12 + CGFloat(min(row.level, 4)) * 16)
      .padding(.trailing, 12)
      .frame(height: row.isPart ? 30 : 34)
      .background(background(dark), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .overlay {
        if isCursor { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(accent.color(dark: dark), lineWidth: 1.5) }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .help(row.title)
    .accessibilityAddTraits(isCurrent ? .isSelected : [])
  }

  private func background(_ dark: Bool) -> Color {
    let on = dark ? Color(hex: 0x35353D) : VersoPalette.sel(dark)
    return isCurrent ? on : hovered || isCursor ? on.opacity(0.5) : .clear
  }

  @ViewBuilder private func trailing(_ dark: Bool) -> some View {
    HStack(spacing: 8) {
      if row.notes > 0 { Text("\(row.notes) 条笔记").foregroundStyle(VersoPalette.muted(dark)) }
      if let percent, percent > 0 { Text("读到 \(percent)%").foregroundStyle(accent.color(dark: dark)) }
    }
    .font(.system(size: 12).monospacedDigit())
    .fixedSize()
  }
}
