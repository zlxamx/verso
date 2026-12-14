// 笔记页中栏（N1-04，设计方案 §4.2，视觉稿 Notes.dc.html）：52pt 顶栏（待整理 / 卡片 / 摘录 + 新建卡片）、
// 只搜当前分段的搜索框（占位符带总数）、摘录行 / 卡片行、空状态。列宽太窄放不下分段时，分段移到搜索框上方单独一行。

import SwiftUI
import VersoModels

struct NotesListColumn: View {
  let app: AppStore
  @Environment(\.colorScheme) private var scheme
  @State private var composingCard = false

  private var notes: NotesStore { app.notes }
  private var isDark: Bool { scheme == .dark }

  private static let segments: [(NoteSegment, String)] = [(.inbox, "待整理"), (.cards, "卡片"), (.excerpts, "摘录")]

  var body: some View {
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
        .padding(.bottom, 8)
      Rectangle().fill(VersoPalette.skel(isDark)).frame(height: 1)
      NotesListContent(app: app, onNewCard: { composingCard = true })
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(VersoPalette.list(isDark))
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
      VersoIconButton(systemImage: "plus", helpText: "新建卡片") { composingCard = true }
        .popover(isPresented: $composingCard, arrowEdge: .bottom) {
          WriteCardPanel(
            initialTitle: "", initialBody: "", quote: nil, onCancel: { composingCard = false },
            onCreate: { title, body throws(VersoError) in
              try await notes.createCard(title: title, body: body)
              composingCard = false
            },
            onOpenExisting: { title in
              composingCard = false
              Task { await notes.openCard(titled: title) }
            })
            .padding(4)
        }
    }
    .padding(.leading, app.sidebarCollapsed ? 82 : 16)
    .padding(.trailing, 10)
    .frame(height: 52)
    .background(WindowDragArea())
  }
}

/// 搜索框：只搜当前分段，占位符「在 12 条待整理中搜索」
private struct NotesSearchField: View {
  @Bindable var notes: NotesStore
  @Environment(\.colorScheme) private var scheme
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
    .noteField(focused: focused)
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
      ScrollView(.vertical) {
        LazyVStack(spacing: 0) {
          if notes.isExcerptSegment {
            ForEach(notes.excerptRows) { row in
              ExcerptListRow(row: row, selected: row.id == notes.selectedId, first: row.id == notes.excerptRows.first?.id)
                .onTapGesture { notes.select(row.id) }
            }
          } else {
            ForEach(notes.cardRows) { row in
              CardListRow(row: row, selected: row.id == notes.selectedId, first: row.id == notes.cardRows.first?.id)
                .onTapGesture { notes.select(row.id) }
            }
          }
        }
        .background(OverlayScrollEnforcer())
      }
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
