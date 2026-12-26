// 笔记页中栏（N1-04，设计方案 §4.2，视觉稿 Notes.dc.html；N4-01 按改版稿 NotesV2.dc.html：浅灰底、行间无分隔线）：52pt 顶栏（摘录 / 卡片 + 随机重温 + 新建卡片）、
// 只搜当前分段的搜索框（占位符带总数）、摘录行 / 卡片行、空状态。列宽太窄放不下分段时，分段移到搜索框上方单独一行。

import SwiftUI
import VersoModels

struct NotesListColumn: View {
  let app: AppStore
  @Environment(\.colorScheme) private var scheme

  private var notes: NotesStore { app.notes }
  private var isDark: Bool { scheme == .dark }

  private static let segments: [(NoteSegment, String)] = [(.excerpts, "摘录"), (.cards, "卡片")]

  var body: some View {
    Group {
      if let book = notes.openedBook { BookNotesSidebar(app: app, book: book) } else { list }
    }
    .background(NoteColors.list(isDark))
  }

  private var list: some View {
    VStack(spacing: 0) {
      ViewThatFits(in: .horizontal) {
        header(withSegments: true)
        VStack(spacing: 0) {
          header(withSegments: false)
          segmentControl.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.bottom, 8)
        }
      }
      NotesSearchField(notes: notes)
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
      if notes.isExcerptSegment, notes.hasBookExcerpts {
        NoteSourceFilterBar(selection: notes.sourceFilter) { f in Task { await notes.setSourceFilter(f) } }
          .padding(.horizontal, 12)
          .padding(.bottom, 8)
      }
      NotesListContent(app: app, onNewCard: { Task { await notes.newCard() } })
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private var segmentControl: some View {
    LightSegments(items: Self.segments, selection: notes.segment) { s in
      Task { await notes.setSegment(s) }
    }
  }

  private func header(withSegments: Bool) -> some View {
    HStack(spacing: 8) {
      if app.sidebarCollapsed {
        VersoIconButton(systemImage: "sidebar.left", helpText: "展开侧栏" + app.settings.shortcutHint(.toggleSidebar)) {
          app.toggleSidebar()
        }
      }
      if withSegments { segmentControl }
      Spacer(minLength: 8)
      VersoIconButton(systemImage: "shuffle", helpText: "随机重温") { Task { await notes.randomCard() } }
      VersoIconButton(systemImage: "plus", helpText: "新建卡片（⇧⌘N）") { Task { await notes.newCard() } }
    }
    .padding(.leading, app.sidebarCollapsed ? 82 : 16)
    .padding(.trailing, 10)
    .frame(height: 52)
    .background(WindowDragArea())
  }
}

/// 搜索框：只搜当前分段，占位符「在 64 条摘录中搜索」；打开一本书时只搜这本书
struct NotesSearchField: View {
  @Bindable var notes: NotesStore
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent
  @FocusState private var focused: Bool

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(VersoPalette.faint(dark))
      TextField("搜索笔记", text: $notes.query, prompt: Text(notes.placeholder))
        .labelsHidden()
        .textFieldStyle(.plain)
        .font(.system(size: 13))
        .focused($focused)
        .onExitCommand { notes.query = "" }
      if !notes.query.isEmpty {
        Button { notes.query = "" } label: {
          Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(VersoPalette.faint(dark))
        }
        .buttonStyle(.plain)
        .help("清除搜索")
      }
    }
    .padding(.horizontal, 10)
    .frame(height: 32)
    .background(NoteColors.search(dark), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(focused ? accent.color(dark: dark) : .clear, lineWidth: 1))
  }
}

/// 列表本体：行、空状态、出错
private struct NotesListContent: View {
  let app: AppStore
  let onNewCard: () -> Void
  @Environment(\.colorScheme) private var scheme

  private var notes: NotesStore { app.notes }

  var body: some View {
    if let error = notes.error {
      PlaceholderView(systemImage: "exclamationmark.triangle", text: error, actionTitle: "重试") { Task { await notes.reload() } }
    } else if let empty = notes.emptyText {
      NotesEmptyView(text: empty, showNewCard: notes.segment == .cards && notes.searchedQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, onNewCard: onNewCard)
    } else {
      ScrollViewReader { proxy in
        rows.onChange(of: notes.readyListScroll, initial: true) { _, id in
          if let id { proxy.scrollTo(id) }
        }
      }
    }
  }

  private var rows: some View {
    ScrollView(.vertical) {
      LazyVStack(spacing: 0) {
        if notes.isExcerptSegment {
          ForEach(notes.listItems) { item in excerptRow(item) }
        } else {
          ForEach(notes.cardRows) { row in
            CardListRow(row: row, selected: row.id == notes.selectedId)
              .onTapGesture { notes.select(row.id) }
              .contextMenu { CardRowMenu(app: app, id: row.id, chainable: notes.chainableIds.contains(row.id)) }
          }
        }
      }
      .padding(.bottom, 12)
      .background(OverlayScrollEnforcer())
    }
    // 切分段（尤其从阅读页「升级为卡片」直跳卡片）时重建列表容器，避免 LazyVStack 残留上一分段的旧行
    .id(notes.segment)
  }

  @ViewBuilder private func excerptRow(_ item: NoteListItem) -> some View {
    switch item {
    case .excerpt(let row):
      ExcerptListRow(row: row, selected: row.id == notes.selectedId)
        .onTapGesture { notes.select(row.id) }
        .contextMenu { ExcerptRowMenu(app: app, id: row.id) }
    case .book(let row):
      BookListRow(row: row, selected: row.uid == notes.focusedBook)
        .onTapGesture { Task { await notes.openListedBook(row.uid) } }
        .accessibilityAction { Task { await notes.openListedBook(row.uid) } }
        .contextMenu { BookRowMenu(app: app, row: row) }
    }
  }
}

private struct NotesEmptyView: View {
  let text: String
  let showNewCard: Bool
  let onNewCard: () -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(spacing: 12) {
      Text(text)
        .font(.system(size: 13))
        .foregroundStyle(VersoPalette.faint(scheme == .dark))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
      if showNewCard {
        Button(action: onNewCard) { Label("新建卡片", systemImage: "plus") }
          .buttonStyle(.verso(.secondary, size: .sm))
      }
    }
    .padding(.horizontal, 28)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
