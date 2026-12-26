// 一本书的笔记右栏（设计稿 books/BookNotes.dc.html）：全书摘录按章从头排到尾。点一条展开：换颜色、关联卡片、升级为卡片、
// 回到书里、分享、删除，下面直接写想法——和摘录详情用同一套部件和 NotesStore 方法。

import SwiftUI
import VersoModels

struct BookNotesDetail: View {
  let app: AppStore
  let book: OpenedBook

  var body: some View {
    VStack(spacing: 0) {
      BookNotesToolbar(app: app, book: book)
      if let error = app.notes.error {
        PlaceholderView(systemImage: "exclamationmark.triangle", text: error, actionTitle: "重试") { Task { await app.notes.reload() } }
      } else if let text = app.notes.emptyText {
        PlaceholderView(systemImage: "note.text", text: text)
      } else {
        BookNotesFlow(app: app, book: book)
      }
    }
  }
}

private struct BookNotesToolbar: View {
  let app: AppStore
  let book: OpenedBook
  @Environment(\.colorScheme) private var scheme

  private var notes: NotesStore { app.notes }

  var body: some View {
    HStack(spacing: 8) {
      if notes.excerpts.contains(where: \.hasBothSides) {
        LightSegments(
          items: ExcerptLanguageMode.allCases.map { ($0, $0.title) }, selection: notes.excerptLanguage, onSelect: notes.setExcerptLanguage)
      }
      Spacer(minLength: 8)
      if book.isDeleted {
        Text("\(OpenedBook.deletedText)，笔记都还在").font(.system(size: 12)).foregroundStyle(VersoPalette.muted(scheme == .dark)).lineLimit(1)
      }
      Button { Task { await app.exportBookMarkdown(book.uid) } } label: { Text("导出 Markdown") }
        .buttonStyle(.verso(.secondary))
        .disabled(book.total == 0 || app.exportingMarkdown)
        .help("这本书的全部笔记导出成一个文件")
      if let id = book.bookId {
        Button { backToBook(id) } label: { Text("回到书里") }
          .buttonStyle(.verso(.primary))
          .help(notes.selectedExcerpt == nil ? "打开书，回到上次读的地方" : "打开书，回到选中的这条摘录")
      }
    }
    .padding(.leading, 20)
    .padding(.trailing, 14)
    .frame(height: 52)
    .background(WindowDragArea())
  }

  private func backToBook(_ id: Int64) {
    if let e = notes.selectedExcerpt { app.jumpToSource(e) } else { app.openBook(id) }
  }
}

/// 全书摘录：一个惰性列表，几百条也只建看得见的行
private struct BookNotesFlow: View {
  let app: AppStore
  let book: OpenedBook
  private var notes: NotesStore { app.notes }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(book.items) { item in row(item) }
        }
        .padding(.top, 20)
        .padding(.bottom, 80)
        .background(OverlayScrollEnforcer())
      }
      .coordinateSpace(.named(TopRowKey.space))
      .onPreferenceChange(TopRowKey.self) { top in
        MainActor.assumeIsolated { if let top { notes.bookScrolled(to: top.chapter) } }
      }
      .onChange(of: notes.readyBookScroll, initial: true) { _, r in
        guard let r else { return }
        // 章滚到最上面；摘录只要看得见就不动
        if case .chapter = r.id { proxy.scrollTo(r.id, anchor: .top) } else { proxy.scrollTo(r.id) }
      }
    }
  }

  @ViewBuilder private func row(_ item: BookNotesItem) -> some View {
    Group {
      switch item {
      case .chapter(_, let title): BookChapterHeading(title: title)
      case .excerpt(let e):
        BookExcerptRow(app: app, excerpt: e, selected: e.id == notes.selectedId, language: notes.excerptLanguage).equatable()
      }
    }
    .frame(maxWidth: 620, alignment: .leading)
    .padding(.horizontal, 30)
    .frame(maxWidth: .infinity)
    .background {
      GeometryReader { g in
        Color.clear.preference(
          key: TopRowKey.self, value: item.chapterIndex.map { .init(chapter: $0, y: g.frame(in: .named(TopRowKey.space)).minY) })
      }
    }
  }
}

/// 压着右栏顶端那条线的一行在哪一章：每个建出来的行各报自己的位置，留下线以上最靠下的那个
private struct TopRowKey: PreferenceKey {
  struct Row: Equatable {
    let chapter: Int
    let y: CGFloat
  }
  static let space = "verso.bookNotes"
  /// 离顶端这么近就算到了（章名上面有留白）
  private static let line: CGFloat = 60
  static let defaultValue: Row? = nil

  static func reduce(value: inout Row?, nextValue: () -> Row?) {
    guard let b = nextValue() else { return }
    guard let a = value else { return value = b }
    // 都在线以上取靠下的；有一个在线以下取靠上的
    let (up, down) = a.y <= b.y ? (a, b) : (b, a)
    value = down.y <= line ? down : up
  }
}

private struct BookChapterHeading: View {
  let title: String
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Text(title)
      .font(NoteType.serif(20, .semibold))
      .foregroundStyle(VersoPalette.ink(scheme == .dark))
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, 10)
      .padding(.top, 26)
      .padding(.bottom, 8)
      .accessibilityAddTraits(.isHeader)
  }
}

/// 一条摘录：竖线 + 引文 + 译文 + 想法；选中后展开操作和想法输入框
private struct BookExcerptRow: View, Equatable {
  let app: AppStore
  let excerpt: Excerpt
  let selected: Bool
  let language: ExcerptLanguageMode
  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  nonisolated static func == (a: Self, b: Self) -> Bool {
    a.excerpt == b.excerpt && a.selected == b.selected && a.language == b.language
  }

  var body: some View {
    let dark = scheme == .dark
    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    VStack(alignment: .leading, spacing: 0) {
      if selected {
        quote(dark)
        BookExcerptActions(app: app, excerpt: excerpt).padding(.leading, 18).padding(.top, 12)
      } else {
        quote(dark)
          .accessibilityElement(children: .combine)
          .accessibilityHint("展开想法和操作")
          .accessibilityAddTraits(.isButton)
          .accessibilityAction { app.notes.select(excerpt.id) }
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 12)
    .background(selected ? NoteColors.tint(dark) : hovered ? NoteColors.rowHover(dark) : .clear, in: shape)
    .contentShape(shape)
    .onTapGesture { app.notes.select(excerpt.id) }
    .onHover { hovered = $0 }
    .contextMenu { ExcerptRowMenu(app: app, id: excerpt.id) }
  }

  private func quote(_ dark: Bool) -> some View {
    HStack(alignment: .top, spacing: 16) {
      Rectangle().fill(NotePalette.bar(excerpt.color, dark)).frame(width: 2)
      VStack(alignment: .leading, spacing: 8) {
        ExcerptQuoteBlocks(
          blocks: BilingualText.blocks(
            quote: excerpt.anchor.quoteText, translation: excerpt.quoteTranslated, mode: language, leadTranslation: excerpt.leadsWithTranslation),
          quoteSize: 17, quoteLineHeight: 1.6, translationSize: 14, dark: dark, selectable: selected)
        if !selected {
          if !excerpt.note.isEmpty {
            Text(excerpt.note).font(.system(size: 14)).lineSpacing(4).foregroundStyle(VersoPalette.muted(dark))
              .fixedSize(horizontal: false, vertical: true)
          }
          if !excerpt.cards.isEmpty {
            Label(excerpt.cards.map(\.title).joined(separator: "、"), systemImage: "link")
              .font(.system(size: 11.5)).foregroundStyle(NoteColors.faint(dark)).lineLimit(1)
              .accessibilityLabel("已关联卡片：" + excerpt.cards.map(\.title).joined(separator: "、"))
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .fixedSize(horizontal: false, vertical: true)
  }
}

/// 展开的部分：颜色和日期、操作、我的想法、已关联卡片
private struct BookExcerptActions: View {
  let app: AppStore
  let excerpt: Excerpt
  @Environment(\.colorScheme) private var scheme

  private var notes: NotesStore { app.notes }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 12) {
        NoteColorDots(current: excerpt.color) { c in Task { await notes.setColor(excerpt, c) } }
        Spacer(minLength: 8)
        Text(NoteDate.short(excerpt.createdAt, withTime: true)).font(.system(size: 11.5)).foregroundStyle(NoteColors.faint(scheme == .dark))
      }
      buttons.padding(.top, 12)
      ExcerptNoteEditor(notes: notes).padding(.top, 20)
      if !excerpt.cards.isEmpty {
        VStack(alignment: .leading, spacing: 10) {
          NoteSectionLabel("已关联卡片")
          CardChips(cards: excerpt.cards) { app.openCardInNotes($0.id) } onUnlink: { card in
            Task { await notes.unlink(excerpt: excerpt, card: card) }
          }
        }
        .padding(.top, 16)
      }
    }
  }

  private var buttons: some View {
    FlowLayout(spacing: 4) {
      LinkCardButton(notes: notes, excerpt: excerpt)
      Button { Task { await notes.upgradeToCard(excerpt) } } label: { Text("升级为卡片") }
        .buttonStyle(.verso(.ghost))
        .help("建成卡片并打开编辑，这条摘录的想法会搬进卡片正文")
        .disabled(notes.upgrading)
      if NotesStore.sourceJump(excerpt).available {
        Button { app.jumpToSource(excerpt) } label: { Text("回到书里") }
          .buttonStyle(.verso(.ghost))
          .help("打开这一章，回到这条摘录")
      }
      VersoIconButton(systemImage: "square.and.arrow.up", helpText: "分享为图片") { notes.shareExcerpt(excerpt) }
      VersoIconButton(systemImage: "trash", helpText: "删除摘录") { Task { await notes.requestDelete(excerpt) } }
    }
    .padding(.leading, -4)
  }
}
