// 右栏模式 B「处理摘录」（§4.3，视觉稿 Notes.dc.html 的 inbox 场景）：
// 顶栏「关联卡片 / 写成卡片 / 标为已整理（移回待整理）/ 跳回原文 / 删除」，引用块 + 4 色切换 + 我的想法（自动保存）+ 已关联卡片。

import SwiftUI
import VersoModels

struct ExcerptDetailView: View {
  let app: AppStore
  let excerpt: Excerpt

  var body: some View {
    VStack(spacing: 0) {
      ExcerptToolbar(app: app, excerpt: excerpt)
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 0) {
          Button { app.jumpToSource(excerpt) } label: { ExcerptSourceLine(app: app, excerpt: excerpt) }
            .buttonStyle(.plain)
            .disabled(NotesStore.sourceJump(excerpt) == .unavailable)
            .help(NotesStore.sourceJump(excerpt) == .unavailable ? NotesStore.unavailableHelp : "跳回原文")
          ExcerptQuoteBlock(excerpt: excerpt).padding(.top, 14)
          HStack(spacing: 12) {
            Text("颜色").font(.system(size: 12)).foregroundStyle(.secondary)
            ColorSwatches(current: excerpt.color) { c in Task { await app.notes.setColor(excerpt, c) } }
          }
          .padding(.top, 12)
          ExcerptNoteEditor(notes: app.notes, excerpt: excerpt).padding(.top, 28)
          LinkedCardsSection(app: app, excerpt: excerpt).padding(.top, 28)
        }
        .frame(maxWidth: 620, alignment: .leading)
        .padding(.horizontal, 28)
        .padding(.top, 28)
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity)
        .background(OverlayScrollEnforcer())
      }
    }
  }
}

/// 顶栏：主操作在左，跳回原文与删除在右
private struct ExcerptToolbar: View {
  let app: AppStore
  let excerpt: Excerpt
  @State private var picking = false
  @State private var writing = false
  @State private var pickerQuery = ""
  @State private var pickerNote = ""
  @State private var writeTitle = ""
  @State private var writeBody = ""

  private var notes: NotesStore { app.notes }
  private var jump: NotesStore.SourceJump { NotesStore.sourceJump(excerpt) }

  var body: some View {
    HStack(spacing: 6) {
      Button { openPicker() } label: { Label("关联卡片", systemImage: "link") }
        .buttonStyle(.verso(.soft))
        .popover(isPresented: $picking, arrowEdge: .bottom) { picker }
      Button { openWriter(title: "", body: "") } label: { Label("写成卡片", systemImage: "plus.square") }
        .buttonStyle(.verso(.secondary))
        .popover(isPresented: $writing, arrowEdge: .bottom) { writer }
      Button { Task { await notes.toggleProcessed(excerpt) } } label: {
        Label(excerpt.status == .inbox ? "标为已整理" : "移回待整理", systemImage: excerpt.status == .inbox ? "checkmark" : "tray.and.arrow.up")
      }
      .buttonStyle(.verso(.ghost))
      Spacer(minLength: 8)
      Button { app.jumpToSource(excerpt) } label: {
        HStack(spacing: 5) {
          Text(jump.isBrowser ? "在浏览器打开" : "跳回原文")
          Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
        }
      }
      .buttonStyle(.verso(.ghost))
      .disabled(jump == .unavailable)
      .help(jump == .unavailable ? NotesStore.unavailableHelp : "")
      VersoIconButton(systemImage: "trash", helpText: "删除摘录") { Task { await notes.requestDelete(excerpt) } }
    }
    .padding(.leading, 20)
    .padding(.trailing, 14)
    .frame(height: 52)
    .background(WindowDragArea())
  }

  private var picker: some View {
    CardPickerPanel(
      search: notes.searchCards, query: $pickerQuery, note: $pickerNote,
      onLink: { card in
        picking = false
        Task { await notes.link(excerpt, to: card, note: pickerNote) }
      },
      onWriteCard: { title in
        picking = false
        openWriter(title: title, body: pickerNote == excerpt.note ? "" : pickerNote)
      },
      onCancel: { picking = false })
      .padding(4)
  }

  private var writer: some View {
    WriteCardPanel(
      title: $writeTitle, body: $writeBody, quote: excerpt.anchor.quoteText.isEmpty ? excerpt.quoteTranslated : excerpt.anchor.quoteText,
      onCancel: { writing = false },
      onCreate: { title, body throws(VersoError) in
        try await notes.writeCard(from: excerpt, title: title, body: body)
        writing = false
      },
      onOpenExisting: { title in
        writing = false
        Task { await notes.openCard(titled: title) }
      })
      .padding(4)
  }

  private func openPicker() {
    pickerQuery = ""
    pickerNote = excerpt.note
    picking = true
  }

  private func openWriter(title: String, body: String) {
    writeTitle = title
    writeBody = body
    // 关掉选择器的弹出框后再开下一个
    DispatchQueue.main.async { writing = true }
  }
}

extension NotesStore.SourceJump {
  var isBrowser: Bool { if case .browser = self { true } else { false } }
}

/// 引用块：高亮色底，原文大字；同时有译文时译文在下
struct ExcerptQuoteBlock: View {
  let excerpt: Excerpt
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    let original = excerpt.anchor.quoteText
    let main = original.isEmpty ? (excerpt.quoteTranslated ?? "") : original
    VStack(alignment: .leading, spacing: 8) {
      Text(main)
        .font(.system(size: 21, design: NotePalette.prefersSerif(main) ? .serif : .default))
        .lineSpacing(5)
        .foregroundStyle(VersoPalette.ink(dark))
        .textSelection(.enabled)
      if !original.isEmpty, let zh = excerpt.quoteTranslated, !zh.isEmpty {
        Text(zh).font(.system(size: 14)).lineSpacing(4).foregroundStyle(VersoPalette.zh(dark)).textSelection(.enabled)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 18)
    .padding(.horizontal, 20)
    .background(NotePalette.soft(excerpt.color, dark), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
  }
}

/// 我的想法：停顿 500ms 自动保存，切到别的摘录或离开时立即保存
private struct ExcerptNoteEditor: View {
  let notes: NotesStore
  let excerpt: Excerpt
  @State private var text = ""
  @State private var loadedId: Int64?
  @State private var saved = false
  @State private var saver = Debouncer()
  @FocusState private var focused: Bool
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("我的想法").fontWeight(.semibold).foregroundStyle(VersoPalette.muted(dark))
        Spacer()
        Text(saved ? "已自动保存" : "自动保存").foregroundStyle(VersoPalette.faint(dark))
      }
      .font(.system(size: 12))
      NoteTextEditor(text: $text, placeholder: "写下你的回应…", minLines: 3, maxHeight: 400, fontSize: 14, focus: $focused)
    }
    .onAppear(perform: load)
    .onChange(of: excerpt.id) { _, _ in
      saver.flush()
      load()
    }
    .onChange(of: text) { _, new in
      guard loadedId == excerpt.id, new != excerpt.note else { return }
      let id = excerpt.id
      saver.schedule { Task { saved = await notes.saveNote(id, new) || saved } }
    }
    .onDisappear { saver.flush() }
  }

  private func load() {
    loadedId = excerpt.id
    text = excerpt.note
    saved = false
  }
}

/// 已关联卡片：胶囊（点文字打开卡片，× 解除关联）；没有关联时一行引导文字
private struct LinkedCardsSection: View {
  let app: AppStore
  let excerpt: Excerpt
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 8) {
      Text("已关联卡片").font(.system(size: 12, weight: .semibold)).foregroundStyle(VersoPalette.muted(dark))
      if excerpt.cards.isEmpty {
        Text("还没有关联到卡片。读到内核一致的言论时，用上方「关联卡片」把它们挂到同一张卡片下。")
          .font(.system(size: 13))
          .lineSpacing(3)
          .foregroundStyle(VersoPalette.muted(dark))
          .padding(.vertical, 16)
          .padding(.horizontal, 18)
          .frame(maxWidth: .infinity, alignment: .leading)
          .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
              .strokeBorder(VersoPalette.line(dark), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
      } else {
        CardChips(cards: excerpt.cards) { app.openCardInNotes($0.id) } onUnlink: { card in
          Task { await app.notes.unlink(excerpt: excerpt, card: card) }
        }
      }
    }
  }
}

/// 卡片胶囊：点文字跳到卡片，右侧 × 解除关联（高亮面板也用）
struct CardChips: View {
  let cards: [CardRef]
  let onOpen: (CardRef) -> Void
  let onUnlink: (CardRef) -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    FlowLayout(spacing: 6) {
      ForEach(cards) { card in
        HStack(spacing: 2) {
          Button(card.title) { onOpen(card) }
            .buttonStyle(.plain)
            .foregroundStyle(accent.color(dark: dark))
            .lineLimit(1)
          Button { onUnlink(card) } label: {
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 18, height: 18).contentShape(Circle())
          }
          .buttonStyle(.plain)
          .foregroundStyle(VersoPalette.muted(dark))
          .help("解除与这张卡片的关联")
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 26)
        .background(accent.softColor(dark: dark), in: Capsule())
      }
    }
  }
}

/// 自动换行的横排（胶囊用）
struct FlowLayout: Layout {
  var spacing: CGFloat = 6

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = arrange(proposal.width ?? .infinity, subviews)
    return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for row in arrange(bounds.width, subviews) {
      for (i, x) in row.items {
        subviews[i].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + row.y), proposal: .unspecified)
      }
    }
  }

  private struct Row {
    var items: [(Int, CGFloat)] = []
    var width: CGFloat = 0
    var height: CGFloat = 0
    var y: CGFloat = 0
  }

  private func arrange(_ maxWidth: CGFloat, _ subviews: Subviews) -> [Row] {
    var rows = [Row()]
    for (i, v) in subviews.enumerated() {
      let s = v.sizeThatFits(.unspecified)
      if !rows[rows.count - 1].items.isEmpty, rows[rows.count - 1].width + spacing + s.width > maxWidth {
        let last = rows[rows.count - 1]
        rows.append(Row(y: last.y + last.height + spacing))
      }
      var r = rows[rows.count - 1]
      let x = r.items.isEmpty ? 0 : r.width + spacing
      r.items.append((i, x))
      r.width = x + s.width
      r.height = max(r.height, s.height)
      rows[rows.count - 1] = r
    }
    return rows
  }
}
