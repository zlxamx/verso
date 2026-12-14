// 笔记列表行（§4.2）：只接收预先算好的值类型（ExcerptRowModel / CardRowModel），Equatable 避免无关重绘。

import SwiftUI
import VersoModels

/// 摘录行：高亮色竖条 + 原文（限 3 行）+ 想法 + 来源与时间 + 已关联卡片数
struct ExcerptListRow: View, Equatable {
  let row: ExcerptRowModel
  let selected: Bool
  let first: Bool
  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  static func == (a: Self, b: Self) -> Bool { a.row == b.row && a.selected == b.selected && a.first == b.first }

  var body: some View {
    let dark = scheme == .dark
    HStack(alignment: .top, spacing: 10) {
      RoundedRectangle(cornerRadius: 2).fill(NotePalette.bar(row.color, dark)).frame(width: 3)
      VStack(alignment: .leading, spacing: 0) {
        Text(row.quote)
          .font(.system(size: 13, design: NotePalette.prefersSerif(row.quote) ? .serif : .default))
          .lineSpacing(3)
          .foregroundStyle(row.translatedOnly ? VersoPalette.zh(dark) : VersoPalette.ink(dark))
          .lineLimit(3)
        if !row.note.isEmpty {
          Text(row.note).font(.system(size: 12)).foregroundStyle(VersoPalette.muted(dark)).lineLimit(2).padding(.top, 4)
        }
        meta(dark).padding(.top, 6)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(.vertical, 12)
    .padding(.horizontal, 16)
    .background(selected ? VersoPalette.sel(dark) : hovered ? VersoPalette.sel(dark).opacity(0.45) : .clear)
    .overlay(alignment: .top) { if !first { Rectangle().fill(VersoPalette.skel(dark)).frame(height: 1) } }
    .contentShape(Rectangle())
    .onHover { hovered = $0 }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
  }

  private func meta(_ dark: Bool) -> some View {
    HStack(spacing: 6) {
      Text(row.meta).lineLimit(1)
      if row.cardCount > 0 {
        Label("\(row.cardCount)", systemImage: "link")
          .labelStyle(.titleAndIcon)
          .help("已关联 \(row.cardCount) 张卡片")
      }
      if row.archived {
        Text("已整理")
      }
    }
    .font(.system(size: 11))
    .foregroundStyle(VersoPalette.faint(dark))
  }
}

/// 卡片行：标题 + 正文前两行摘要 + 「X 条摘录 · Y 条链接 · 更新时间」
struct CardListRow: View, Equatable {
  let row: CardRowModel
  let selected: Bool
  let first: Bool
  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  static func == (a: Self, b: Self) -> Bool { a.row == b.row && a.selected == b.selected && a.first == b.first }

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 0) {
      Text(row.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(VersoPalette.ink(dark)).lineLimit(2)
      if !row.preview.isEmpty {
        Text(row.preview)
          .font(.system(size: 12))
          .lineSpacing(2)
          .foregroundStyle(VersoPalette.muted(dark))
          .lineLimit(2)
          .padding(.top, 3)
      }
      Text(row.meta).font(.system(size: 11)).foregroundStyle(VersoPalette.faint(dark)).lineLimit(1).padding(.top, 6)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 12)
    .padding(.horizontal, 16)
    .background(selected ? VersoPalette.sel(dark) : hovered ? VersoPalette.sel(dark).opacity(0.45) : .clear)
    .overlay(alignment: .top) { if !first { Rectangle().fill(VersoPalette.skel(dark)).frame(height: 1) } }
    .contentShape(Rectangle())
    .onHover { hovered = $0 }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
  }
}
