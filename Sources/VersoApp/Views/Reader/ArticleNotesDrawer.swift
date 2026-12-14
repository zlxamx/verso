// 阅读页「本文笔记」右侧抽屉（N3-01）：52pt 顶栏（标题 · 条数 + 关闭）+ 本文摘录列表。
// 每行：高亮色竖条、原文（只有译文时显示译文）、对应的译文、想法、已关联卡片，找不到原句的标「找不到原句」。
// 点一行：正文滚到对应高亮，这一行展开编辑（换色、想法自动保存、卡片胶囊、删除）。

import SwiftUI
import VersoModels

struct ArticleNotesDrawer: View {
  let app: AppStore
  @Environment(\.colorScheme) private var scheme

  private var store: ArticleNotesStore { app.articleNotes }

  var body: some View {
    let dark = scheme == .dark
    VStack(spacing: 0) {
      header(dark)
      Rectangle().fill(VersoPalette.line(dark)).frame(height: 1)
      if store.loaded && store.rows.isEmpty {
        Text(ArticleNotesStore.emptyText)
          .font(.system(size: 13))
          .foregroundStyle(VersoPalette.faint(dark))
          .multilineTextAlignment(.center)
          .padding(24)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(store.rows) { row in
              ArticleNoteItem(store: store, row: row, selected: row.id == store.selectedId)
            }
          }
        }
      }
    }
    .frame(width: 300)
    .background(VersoPalette.list(dark))
    .alert(NotesStore.confirmText(.confirmExcerpt).title, isPresented: deleteBinding) {
      Button("删除", role: .destructive) { Task { await store.confirmDelete() } }
      Button("取消", role: .cancel) {}
    } message: {
      Text(NotesStore.confirmText(.confirmExcerpt).message)
    }
    .accessibilityLabel("本文笔记")
  }

  private var deleteBinding: Binding<Bool> {
    Binding(get: { store.confirmingDelete != nil }, set: { if !$0 { store.confirmingDelete = nil } })
  }

  private func header(_ dark: Bool) -> some View {
    HStack(spacing: 6) {
      Text("本文笔记").font(.system(size: 13, weight: .semibold)).foregroundStyle(VersoPalette.ink(dark))
      if !store.rows.isEmpty {
        Text("\(store.rows.count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(VersoPalette.faint(dark))
      }
      Spacer()
      VersoIconButton(systemImage: "xmark", helpText: "关闭本文笔记", size: 26, iconSize: 12) { store.close() }
    }
    .padding(.leading, 16)
    .padding(.trailing, 10)
    .frame(height: 52)
    .background(WindowDragArea())
  }
}

/// 一行：收起时只读；选中时下面展开编辑区
private struct ArticleNoteItem: View {
  let store: ArticleNotesStore
  let row: ArticleNoteRowModel
  let selected: Bool
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 0) {
      Button { Task { await store.select(row.id) } } label: {
        ArticleNoteRowView(row: row, selected: selected).equatable()
      }
      .buttonStyle(.plain)
      .help(row.missing ? ArticleNotesStore.missingText : "在正文中定位")
      if selected, let e = store.selectedExcerpt {
        ArticleNoteEditor(store: store, excerpt: e)
          .padding(.horizontal, 16)
          .padding(.bottom, 14)
      }
    }
    .background(selected ? VersoPalette.sel(dark).opacity(0.55) : .clear)
    .overlay(alignment: .bottom) { Rectangle().fill(VersoPalette.skel(dark)).frame(height: 1) }
  }
}

private struct ArticleNoteRowView: View, Equatable {
  let row: ArticleNoteRowModel
  let selected: Bool
  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  static func == (a: Self, b: Self) -> Bool { a.row == b.row && a.selected == b.selected }

  var body: some View {
    let dark = scheme == .dark
    HStack(alignment: .top, spacing: 10) {
      RoundedRectangle(cornerRadius: 2).fill(NotePalette.bar(row.color, dark)).frame(width: 3)
      VStack(alignment: .leading, spacing: 4) {
        Text(row.quote)
          .font(.system(size: 13, design: NotePalette.prefersSerif(row.quote) ? .serif : .default))
          .lineSpacing(3)
          .foregroundStyle(row.translatedOnly ? VersoPalette.zh(dark) : VersoPalette.ink(dark))
          .lineLimit(selected ? nil : 4)
        if let t = row.translation {
          Text(t).font(.system(size: 12)).lineSpacing(2).foregroundStyle(VersoPalette.zh(dark)).lineLimit(selected ? nil : 2)
        }
        if !selected && !row.note.isEmpty {
          Text(row.note).font(.system(size: 12)).foregroundStyle(VersoPalette.muted(dark)).lineLimit(2).padding(.top, 2)
        }
        ArticleNoteMeta(row: row, showCards: !selected)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(.vertical, 12)
    .padding(.horizontal, 16)
    .background(!selected && hovered ? VersoPalette.sel(dark).opacity(0.45) : .clear)
    .contentShape(Rectangle())
    .onHover { hovered = $0 }
    .accessibilityElement(children: .combine)
  }
}

/// 行底部小字：找不到原句 / 只划在译文上 / 已关联的卡片
private struct ArticleNoteMeta: View {
  let row: ArticleNoteRowModel
  let showCards: Bool
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    let cards = showCards ? row.cards : []
    if row.missing || row.translatedOnly || !cards.isEmpty {
      HStack(spacing: 8) {
        if row.missing {
          Label("找不到原句", systemImage: "exclamationmark.circle").foregroundStyle(VersoPalette.danger(dark))
        }
        if row.translatedOnly { Text("译文").foregroundStyle(VersoPalette.faint(dark)) }
        if !cards.isEmpty {
          Label(cards.map(\.title).joined(separator: "、"), systemImage: "link").lineLimit(1).foregroundStyle(VersoPalette.faint(dark))
        }
      }
      .labelStyle(.titleAndIcon)
      .font(.system(size: 11))
      .padding(.top, 2)
    }
  }
}

/// 展开后的编辑区：换色、删除、我的想法（自动保存）、已关联卡片
private struct ArticleNoteEditor: View {
  let store: ArticleNotesStore
  let excerpt: Excerpt
  @FocusState private var noteFocused: Bool
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        ColorSwatches(current: excerpt.color, size: 18) { c in Task { await store.setColor(excerpt, c) } }
        Spacer()
        Button { Task { await store.requestDelete(excerpt) } } label: {
          Image(systemName: "trash").font(.system(size: 12)).frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(VersoPalette.danger(dark))
        .help("删除这条摘录")
      }
      PanelLabel(text: "我的想法", trailing: "自动保存").padding(.top, 10)
      NoteTextEditor(
        text: Binding(get: { store.noteDraft }, set: { store.noteEdited($0) }), placeholder: "写下你的回应…", minLines: 2,
        maxHeight: 180, focus: $noteFocused
      )
      .padding(.top, 4)
      if !excerpt.cards.isEmpty {
        PanelLabel(text: "已关联卡片").padding(.top, 10)
        CardChips(cards: excerpt.cards, onOpen: store.openCard) { card in Task { await store.unlink(excerpt, from: card) } }
          .padding(.top, 6)
      }
    }
  }
}
