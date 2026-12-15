// 笔记列表行（§4.2；N4-01 按改版稿 NotesV2.dc.html 重排）：只接收预先算好的值类型（ExcerptRowModel / CardRowModel），Equatable 避免无关重绘。
// 行之间不画分隔线；选中行是白底圆角加细边（NoteRowBackground），不是灰色整块。

import SwiftUI
import VersoModels

/// 摘录行：引文（衬线，左边 2pt 高亮色竖线，限 3 行）+ 想法 + 来源（左）与时间（右）
struct ExcerptListRow: View, Equatable {
  let row: ExcerptRowModel
  let selected: Bool
  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  static func == (a: Self, b: Self) -> Bool { a.row == b.row && a.selected == b.selected }

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top, spacing: 10) {
        Rectangle().fill(NotePalette.bar(row.color, dark)).frame(width: 2)
        Text(row.quote)
          .font(NoteType.serif(14))
          .lineSpacing(4)
          .foregroundStyle(VersoPalette.ink(dark))
          .lineLimit(3)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .fixedSize(horizontal: false, vertical: true)
      Group {
        if !row.note.isEmpty {
          Text(row.note).font(.system(size: 12.5)).lineSpacing(3).foregroundStyle(VersoPalette.muted(dark)).lineLimit(2).padding(.top, 6)
        }
        meta(dark).padding(.top, 6)
      }
      .padding(.leading, 12)
    }
    .noteRowBackground(selected: selected, hovered: hovered)
    .onHover { hovered = $0 }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
  }

  private func meta(_ dark: Bool) -> some View {
    HStack(spacing: 8) {
      Text(row.source).lineLimit(1)
      if row.cardCount > 0 {
        Label("\(row.cardCount)", systemImage: "link").labelStyle(.titleAndIcon).help("已关联 \(row.cardCount) 张卡片")
      }
      if row.archived { Text("已整理") }
      Spacer(minLength: 8)
      Text(row.date).lineLimit(1).layoutPriority(1)
    }
    .font(.system(size: 11))
    .foregroundStyle(NoteColors.faint(dark))
  }
}

/// 卡片行：标题（衬线粗体）+ 正文前两行摘要 + 「N 条摘录」「链接 N」（只列不为零的）+ 时间靠右
struct CardListRow: View, Equatable {
  let row: CardRowModel
  let selected: Bool
  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  static func == (a: Self, b: Self) -> Bool { a.row == b.row && a.selected == b.selected }

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 0) {
      Text(row.title).font(NoteType.serif(15, .semibold)).lineSpacing(2).foregroundStyle(VersoPalette.ink(dark)).lineLimit(2)
      if !row.preview.isEmpty {
        Text(row.preview)
          .font(.system(size: 12.5))
          .lineSpacing(3)
          .foregroundStyle(VersoPalette.muted(dark))
          .lineLimit(2)
          .padding(.top, 4)
      }
      HStack(spacing: 8) {
        ForEach(row.counts, id: \.self) { Text($0) }
        Spacer(minLength: 8)
        Text(row.date).lineLimit(1)
      }
      .font(.system(size: 11))
      .foregroundStyle(NoteColors.faint(dark))
      .padding(.top, 6)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .noteRowBackground(selected: selected, hovered: hovered)
    .onHover { hovered = $0 }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
  }
}

/// 行的底：选中是白底圆角 + 细边 + 轻投影，悬停是很淡的灰；左右各留 8pt
private struct NoteRowBackground: ViewModifier {
  let selected: Bool
  let hovered: Bool
  @Environment(\.colorScheme) private var scheme

  func body(content: Content) -> some View {
    let dark = scheme == .dark
    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    content
      .padding(.vertical, 11)
      .padding(.horizontal, 12)
      .background {
        if selected {
          shape.fill(NoteColors.rowSelected(dark))
            .shadow(color: .black.opacity(dark ? 0.3 : 0.06), radius: 1, y: 1)
            .overlay(shape.strokeBorder(NoteColors.rowRing(dark), lineWidth: 1))
        } else if hovered {
          shape.fill(NoteColors.rowHover(dark))
        }
      }
      .contentShape(shape)
      .padding(.horizontal, 8)
      .padding(.vertical, 2)
  }
}

extension View {
  fileprivate func noteRowBackground(selected: Bool, hovered: Bool) -> some View {
    modifier(NoteRowBackground(selected: selected, hovered: hovered))
  }
}
