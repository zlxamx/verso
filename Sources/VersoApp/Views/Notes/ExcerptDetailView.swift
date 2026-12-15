// 右栏模式 B「处理摘录」（§4.3；N4-01 按改版稿 NotesV2.dc.html 的 inbox 场景）：
// 顶栏「关联卡片 / 写成卡片 / 标为已整理（移回待整理）/ 跳回原文 / 分享为图片 / 删除」；居中 600pt 窄栏：大号衬线引文（竖线、译文、来源在最下）+ 4 个小色点 +
// 我的想法（像正文一样直接书写，下面一条细线，自动保存）+ 已关联卡片（没有时一行浅灰字）。

import SwiftUI
import VersoModels

struct ExcerptDetailView: View {
  let app: AppStore
  let excerpt: Excerpt

  var body: some View {
    let jump = NotesStore.sourceJump(excerpt)
    VStack(spacing: 0) {
      ExcerptToolbar(app: app, excerpt: excerpt)
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 0) {
          let long = excerpt.isLongQuote
          ExcerptQuote(
            color: excerpt.color, quote: excerpt.mainQuote, translation: excerpt.secondaryTranslation,
            languageMode: app.notes.excerptLanguage, source: excerpt.sourceText(withTime: true),
            quoteSize: long ? 19 : 24, quoteLineHeight: long ? 1.6 : 1.5, translationSize: 15,
            onSource: jump == .unavailable ? nil : { app.jumpToSource(excerpt) },
            sourceHelp: jump == .unavailable ? NotesStore.unavailableHelp : (jump.isBrowser ? "在浏览器打开原文" : "跳回原文"))
          HStack(spacing: 12) {
            NoteColorDots(current: excerpt.color) { c in Task { await app.notes.setColor(excerpt, c) } }
            Spacer(minLength: 12)
            if excerpt.secondaryTranslation != nil {
              LightSegments(
                items: ExcerptLanguageMode.allCases.map { ($0, $0.title) },
                selection: app.notes.excerptLanguage, onSelect: app.notes.setExcerptLanguage)
            }
          }
          .padding(.leading, 18)
          .padding(.top, 16)
          ExcerptNoteEditor(notes: app.notes).padding(.top, 48)
          LinkedCardsSection(app: app, excerpt: excerpt).padding(.top, 40)
        }
        .frame(maxWidth: 600, alignment: .leading)
        .padding(.horizontal, 40)
        .padding(.top, 56)
        .padding(.bottom, 60)
        .frame(maxWidth: .infinity)
        .background(OverlayScrollEnforcer())
      }
    }
  }
}

/// 顶栏：主操作在左，跳回原文、分享为图片与删除在右
private struct ExcerptToolbar: View {
  let app: AppStore
  let excerpt: Excerpt
  @State private var picking = false
  @State private var writing = false
  @State private var pickerQuery = ""
  @State private var pickerNote = ""
  @State private var writeTitle = ""
  @State private var writeBody = ""
  @Environment(\.colorScheme) private var scheme

  private var notes: NotesStore { app.notes }
  private var jump: NotesStore.SourceJump { NotesStore.sourceJump(excerpt) }

  var body: some View {
    HStack(spacing: 6) {
      Button { openPicker() } label: { Label("关联卡片", systemImage: "link") }
        .buttonStyle(.verso(.soft))
        .popover(isPresented: $picking, arrowEdge: .bottom) { picker }
      Button { writeCardFromButton() } label: { Text("写成卡片").fontWeight(.medium) }
        .buttonStyle(.verso(.ghost))
        .foregroundStyle(VersoPalette.ink(scheme == .dark))
        .popover(isPresented: $writing, arrowEdge: .bottom) { writer }
      Button(excerpt.status == .inbox ? "标为已整理" : "移回待整理") { Task { await notes.toggleProcessed(excerpt) } }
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
      VersoIconButton(systemImage: "square.and.arrow.up", helpText: "分享为图片") { notes.shareExcerpt(excerpt) }
      VersoIconButton(systemImage: "trash", helpText: "删除摘录") { Task { await notes.requestDelete(excerpt) } }
    }
    .padding(.leading, 20)
    .padding(.trailing, 14)
    .frame(height: 52)
    .background(WindowDragArea())
    // 摘录行右键菜单的「写成卡片」「关联卡片…」：选中这一条后由这里接住，走和按钮相同的入口（N6-03）
    .onChange(of: notes.excerptToolbarRequest, initial: true) { _, _ in
      switch notes.takeExcerptToolbarRequest(for: excerpt.id) {
      case .writeCard: DispatchQueue.main.async { writeCardFromButton() }
      case .linkCard: DispatchQueue.main.async { openPicker() }
      case nil: break
      }
    }
  }

  /// 顶栏「写成卡片」：正文框预填这条摘录的想法（含还没存的草稿）
  private func writeCardFromButton() {
    openWriter(title: "", body: NotesStore.cardBodySeed(notes.thought(of: excerpt)))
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
        openWriter(title: title, body: NotesStore.cardBodySeed(pickerNote, notes.thought(of: excerpt)))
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
    pickerNote = notes.noteDraft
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

/// 换色：4 个 14pt 小圆点，当前色外面一圈白边加墨色描边（改版稿 inbox 场景）
private struct NoteColorDots: View {
  let current: HighlightColor
  let onPick: (HighlightColor) -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: 10) {
      ForEach(HighlightColor.allCases, id: \.self) { c in
        Button { onPick(c) } label: {
          Circle()
            .fill(NotePalette.swatch(c, dark))
            .frame(width: 14, height: 14)
            .padding(2)
            .overlay(Circle().strokeBorder(c == current ? VersoPalette.ink(dark) : .clear, lineWidth: 1.5))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(-2)
        .help(NotePalette.name(c))
        .accessibilityLabel(NotePalette.name(c) + (c == current ? "（当前）" : ""))
      }
    }
  }
}

/// 我的想法：像正文一样直接书写（衬线、无边框），下面一条细线，右上角「已保存」。
/// 草稿和自动保存在 NotesStore（停顿 500ms 保存，切到别的摘录或分段时立即保存）。
/// 编辑器与卡片正文同一个原生 NSTextView（随内容长高、外层只有一个滚动；输入法组字时不同步草稿、占位文字隐藏）
private struct ExcerptNoteEditor: View {
  let notes: NotesStore
  @State private var focused = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        NoteSectionLabel("我的想法")
        Spacer()
        Text(notes.noteSaved ? "已保存" : "自动保存").font(.system(size: 11)).foregroundStyle(NoteColors.faintest(dark))
      }
      ThoughtTextEditor(text: notes.noteDraft, ink: NoteColors.body(dark), notes: notes) { focused = $0 }
        .overlay(alignment: .topLeading) {
          if notes.showsNotePlaceholder {
            Text("写下你的回应…").font(NoteType.serif(NoteType.bodySize)).foregroundStyle(NoteColors.faint(dark)).allowsHitTesting(false)
          }
        }
        .padding(.top, 10)
      Rectangle().fill(focused ? VersoPalette.line(dark) : NoteColors.hairline(dark)).frame(height: 1).padding(.top, 14)
    }
    .onDisappear { notes.noteSaver.flushSoon() }
  }
}

/// 「我的想法」的原生编辑器（CardTextView，最少两行高）
private struct ThoughtTextEditor: NSViewRepresentable {
  let text: String
  let ink: Color
  let notes: NotesStore
  let onFocusChange: (Bool) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> CardTextView {
    let tv = CardTextView.noteEditor(identifier: "verso.excerptNote", label: "我的想法", lines: 2)
    tv.delegate = context.coordinator
    tv.onFocusChange = { context.coordinator.parent.onFocusChange($0) }
    tv.onComposingChange = { context.coordinator.setComposing($0) }
    tv.string = text
    tv.applyNoteBodyStyle(ink: NSColor(ink))
    context.coordinator.styledInk = NSColor(ink)
    return tv
  }

  func updateNSView(_ tv: CardTextView, context: Context) {
    let c = context.coordinator
    c.parent = self
    let ink = NSColor(ink)
    if tv.string != text, !tv.hasMarkedText() {
      tv.string = text
      tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
      tv.invalidateIntrinsicContentSize()
      c.styledInk = nil
    }
    if c.styledInk != ink {
      c.styledInk = ink
      tv.applyNoteBodyStyle(ink: ink)
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: CardTextView, context: Context) -> CGSize? {
    guard let w = proposal.width, w.isFinite, w > 0 else { return nil }
    return CGSize(width: w, height: nsView.height(forWidth: w))
  }

  @MainActor
  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: ThoughtTextEditor
    var styledInk: NSColor?

    init(_ parent: ThoughtTextEditor) { self.parent = parent }

    func textDidChange(_ notification: Notification) {
      guard let tv = notification.object as? NSTextView else { return }
      // 输入法组字中：编辑器里是还没上屏的拼音，不当草稿存（上屏或取消组字时还会再来一次）
      let composing = tv.hasMarkedText()
      setComposing(composing)
      if !composing { parent.notes.noteEdited(tv.string) }
      tv.invalidateIntrinsicContentSize()
    }

    func setComposing(_ now: Bool) {
      if parent.notes.noteComposing != now { parent.notes.noteComposing = now }
    }
  }
}

/// 已关联卡片：胶囊（点文字打开卡片，× 解除关联）；没有关联时只有一行浅灰字
private struct LinkedCardsSection: View {
  let app: AppStore
  let excerpt: Excerpt
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      NoteSectionLabel("已关联卡片")
      if excerpt.cards.isEmpty {
        Text("还没有。读到内核一致的言论时，用「关联卡片」把它们挂到同一张卡片下。")
          .font(.system(size: 13))
          .lineSpacing(3)
          .foregroundStyle(NoteColors.faint(scheme == .dark))
          .fixedSize(horizontal: false, vertical: true)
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
        subviews[i].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + row.y), proposal: Self.proposal(bounds.width))
      }
    }
  }

  private static func proposal(_ width: CGFloat) -> ProposedViewSize {
    ProposedViewSize(width: width.isFinite ? width : nil, height: nil)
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
      // 按可用宽度量：长标题的胶囊在这里截断，不撑破面板
      let s = v.sizeThatFits(Self.proposal(maxWidth))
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
