// 读书时右侧的笔记抽屉：本章 / 全书两个分段，按章分组。点一条就去那里，并展开编辑（换色、想法、写成卡片、删除）。

import SwiftUI
import VersoModels

struct BookNotesDrawer: View {
  let app: AppStore
  let book: BookReaderStore
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  private var notes: BookNotesStore { book.notes }

  var body: some View {
    let dark = scheme == .dark
    let groups = notes.groups
    VStack(spacing: 0) {
      header
      if notes.loaded && groups.isEmpty {
        Text(ArticleNotesStore.emptyText)
          .font(.system(size: 13))
          .foregroundStyle(VersoPalette.muted(dark))
          .multilineTextAlignment(.center)
          .padding(24)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(groups) { BookNoteGroup(notes: notes, group: $0, showsTitle: notes.scope == .book) }
          }
          .padding(EdgeInsets(top: 4, leading: 16, bottom: 16, trailing: 16))
          .background(OverlayScrollEnforcer())
        }
      }
      Rectangle().fill(VersoPalette.line(dark)).frame(height: 1)
      footer(dark)
    }
    .frame(width: 360)
    .background(VersoPalette.list(dark))
    .accessibilityElement(children: .contain)
    .accessibilityLabel("本书笔记")
  }

  private var header: some View {
    HStack {
      ScopeSwitch(notes: notes)
      Spacer()
      VersoIconButton(systemImage: "xmark", helpText: "关闭笔记", iconSize: 12) { notes.closeDrawer() }
    }
    .padding(.leading, 16)
    .padding(.trailing, 12)
    .frame(height: 52)
    .background(WindowDragArea())
  }

  private func footer(_ dark: Bool) -> some View {
    Button("在笔记页打开") {
      guard let uid = book.book?.uid else { return }
      app.closeBook()
      app.showBookNotes(uid: uid)
    }
    .buttonStyle(.plain)
    .font(.system(size: 13, weight: .medium))
    .foregroundStyle(accent.color(dark: dark))
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct ScopeSwitch: View {
  let notes: BookNotesStore
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: 0) {
      ForEach(BookNotesStore.Scope.allCases, id: \.self) { s in
        let on = notes.scope == s
        Button { notes.scope = s } label: {
          Text(s == .chapter ? "本章 \(notes.chapterExcerpts.count)" : "全书 \(notes.excerpts.count)")
            .font(.system(size: 13, weight: on ? .semibold : .regular).monospacedDigit())
            .foregroundStyle(VersoPalette.ink(dark))
            .padding(.horizontal, 13)
            .frame(height: 26)
            .background(on ? (dark ? Color(hex: 0x42424D) : .white) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
      }
    }
    .padding(2)
    .background(VersoPalette.sel(dark), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    .fixedSize()
  }
}

private struct BookNoteGroup: View {
  let notes: BookNotesStore
  let group: BookNotesStore.Group
  let showsTitle: Bool
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    if showsTitle, !group.title.isEmpty {
      Text(group.title)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(VersoPalette.muted(scheme == .dark))
        .padding(.horizontal, 2)
        .padding(.top, 8)
        .accessibilityAddTraits(.isHeader)
    }
    ForEach(group.rows) { BookNoteCard(notes: notes, row: $0) }
  }
}

private struct BookNoteCard: View {
  let notes: BookNotesStore
  let row: ArticleNoteRowModel
  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  var body: some View {
    let dark = scheme == .dark
    let selected = notes.drawer.excerpt?.id == row.id
    VStack(alignment: .leading, spacing: 0) {
      Button { notes.select(row.id) } label: { content(dark, selected).padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)).contentShape(Rectangle()) }
        .buttonStyle(.plain)
        .help(row.missing ? ArticleNotesStore.missingText : "到这段原文")
      if selected { BookNoteEditor(notes: notes).padding(EdgeInsets(top: 0, leading: 14, bottom: 12, trailing: 14)) }
    }
    .background(dark ? Color(hex: 0x212126) : .white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(hovered || selected ? (dark ? Color(hex: 0x42424D) : Color(hex: 0xD0D0CA)) : VersoPalette.line(dark))
    }
    .onHover { hovered = $0 }
  }

  private func content(_ dark: Bool, _ selected: Bool) -> some View {
    HStack(alignment: .top, spacing: 10) {
      RoundedRectangle(cornerRadius: 2).fill(NotePalette.bar(row.color, dark)).frame(width: 3)
      VStack(alignment: .leading, spacing: 5) {
        Text(row.quote)
          .font(.system(size: 14))
          .lineSpacing(4)
          .foregroundStyle(row.translatedOnly ? VersoPalette.zh(dark) : VersoPalette.ink(dark))
          .lineLimit(selected ? nil : 5)
        if let t = row.translation { Text(t).font(.system(size: 13)).lineSpacing(3).foregroundStyle(VersoPalette.zh(dark)).lineLimit(selected ? nil : 3) }
        if !selected, !row.note.isEmpty {
          Text(row.note).font(.system(size: 13)).lineSpacing(3).foregroundStyle(VersoPalette.muted(dark)).lineLimit(3)
        }
        if row.missing {
          Label("找不到原句", systemImage: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(VersoPalette.danger(dark))
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .fixedSize(horizontal: false, vertical: true)
    .accessibilityElement(children: .combine)
  }
}

private struct BookNoteEditor: View {
  let notes: BookNotesStore
  @FocusState private var focused: Bool

  var body: some View {
    if let e = notes.drawer.excerpt {
      VStack(alignment: .leading, spacing: 8) {
        ExcerptActions(notes: notes, editor: notes.drawer, excerpt: e, swatch: 18)
        PanelLabel(text: "我的想法", trailing: "自动保存")
        NoteTextEditor(
          text: Binding(get: { notes.drawer.draft }, set: { notes.drawer.edited($0) }), placeholder: "写下你的回应…", minLines: 2, maxHeight: 180,
          focus: $focused)
      }
    }
  }
}

/// 换色 · 写成卡片 · 删除
struct ExcerptActions: View {
  let notes: BookNotesStore
  let editor: ExcerptEditor
  let excerpt: Excerpt
  let swatch: CGFloat
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: 8) {
      ColorSwatches(current: excerpt.color, size: swatch) { c in Task { await notes.setColor(excerpt, c) } }
      Spacer()
      if excerpt.cards.isEmpty {
        Button("写成卡片") { notes.writeCard(excerpt) }
          .buttonStyle(.plain)
          .font(.system(size: 12))
          .foregroundStyle(VersoPalette.muted(dark))
          .help("到笔记页写成一张卡片")
      }
      Button { if let e = editor.current { Task { await notes.requestDelete(e) } } } label: {
        Image(systemName: "trash").font(.system(size: 13)).frame(width: 26, height: 26).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(VersoPalette.danger(dark))
      .help("删除这条摘录")
      .accessibilityLabel("删除这条摘录")
    }
  }
}
