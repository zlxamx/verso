// 读书时的划词浮层和高亮面板。摆放、点外面收起、输入框都用文章那边的零件（HighlightPopover、NotePanels）。

import SwiftUI
import VersoModels

struct BookNotesOverlay: View {
  let book: BookReaderStore
  @State private var selectionSize: CGSize = .zero
  @State private var panelSize: CGSize = .zero
  @State private var monitor = OutsideEventMonitor()

  private var notes: BookNotesStore { book.notes }

  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .topLeading) {
        Color.clear
        if let s = notes.selection {
          let spot = SelectionPlace(s.area, size: selectionSize, in: geo.size)
          BookSelectionPopover(notes: notes, selection: s, arrow: spot.arrow)
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { selectionSize = $0 }
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { monitor.selectionFrame = $0 }
            .offset(spot.offset)
            .opacity(selectionSize == .zero ? 0 : 1)
            .onDisappear { monitor.selectionFrame = .null }
        }
        if let m = notes.marked {
          let spot = SelectionPlace(m.area, size: selectionSize, in: geo.size)
          SelectionBar(
            text: m.excerpt.pickedText, marked: m.excerpt, arrow: spot.arrow,
            actions: .init(
              copy: { notes.copyMarked() },
              mark: { Task { await notes.deleteMarked() } },
              restyle: { p in Task { await notes.restyleMarked(p) } },
              thought: notes.thoughtOnMarked,
              lookUp: { notes.book?.bridge?.lookUp($0, at: m.area) },
              share: notes.shareMarked))
            .panelKeys { key in
              guard key == .escape else { return false }
              notes.marked = nil
              return true
            }
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { selectionSize = $0 }
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { monitor.markedFrame = $0 }
            .offset(spot.offset)
            .onDisappear { monitor.markedFrame = .null }
        }
        if let e = notes.panel.excerpt, let r = notes.panelRect {
          BookHighlightPanel(notes: notes, excerpt: e, width: notes.panelMargin.map { $0.width } ?? 292)
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { panelSize = $0 }
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { monitor.panelFrame = $0 }
            .offset(Self.place(r.cgRect, margin: notes.panelMargin?.cgRect, size: panelSize, in: geo.size))
            .onDisappear { monitor.panelFrame = .null }
        }
      }
    }
    .onChange(of: notes.hasOverlay, initial: true) { _, on in
      if on, let web = book.bridge?.webView {
        monitor.start(webView: web) { notes.dismissForOutsideAction() }
      } else {
        monitor.stop()
      }
    }
    .onDisappear { monitor.stop() }
  }

  /// 旁边放得下：盖在那条旁注上，字的位置对齐；下面不够就往上让
  static func place(_ anchor: CGRect, margin: CGRect?, size: CGSize, in box: CGSize) -> CGSize {
    guard let margin else { return ReaderNotesOverlay.place(anchor, size: size, in: box) }
    let edge: CGFloat = 6
    return CGSize(
      width: max(edge, min(margin.minX - BookHighlightPanel.padding, box.width - size.width - edge)),
      height: max(edge, min(margin.minY - BookHighlightPanel.padding - 6, box.height - size.height - 12)))
  }
}

private struct BookSelectionPopover: View {
  @Bindable var notes: BookNotesStore
  let selection: ReaderBridge.Selection
  let arrow: SelectionPlace.Arrow?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      SelectionBar(
        text: selection.pickedText, thoughtOpen: notes.thoughtOpen, arrow: notes.thoughtOpen ? nil : arrow,
        actions: .init(
          copy: { Task { await notes.copySelection() } },
          mark: { Task { await notes.markSelection() } },
          restyle: { _ in },
          thought: notes.toggleThought,
          lookUp: { notes.book?.bridge?.lookUp($0, at: selection.area) },
          share: notes.shareSelection))
        .disabled(notes.saving)
      if notes.thoughtOpen {
        ThoughtPanel(text: $notes.thought, onSave: { Task { await notes.saveSelection(withThought: true) } }, onCancel: notes.cancelSelection)
      } else {
        Color.clear.frame(width: 0, height: 0).panelKeys { key in
          guard key == .escape else { return false }
          notes.cancelSelection()
          return true
        }
      }
    }
  }
}

private struct BookHighlightPanel: View {
  @Bindable var notes: BookNotesStore
  let excerpt: Excerpt
  let width: CGFloat
  static let padding: CGFloat = 14
  @FocusState private var focused: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 0) {
      NoteTextEditor(
        text: Binding(get: { notes.panel.draft }, set: { notes.panel.edited($0) }), placeholder: "写下想法，自动保存", minLines: 3, maxHeight: 180,
        focus: $focused)
      HStack {
        ColorSwatches(current: excerpt.color, size: 20) { c in Task { await notes.setColor(excerpt, c) } }
        HighlightStylePicker(excerpt: excerpt) { st in Task { await notes.restyle(excerpt.id, ExcerptPatch(style: st)) } }
        Spacer()
        VersoIconButton(systemImage: "square.and.arrow.up", helpText: "分享为图片", iconSize: 13) { notes.sharePanel() }
      }
      .padding(.top, 8)
      Rectangle().fill(VersoPalette.line(dark)).frame(height: 1).padding(.top, 6)
      footer(dark).padding(.top, 10)
    }
    .frame(width: width)
    .notePanel(padding: Self.padding)
    .panelKeys { key in
      guard key == .escape else { return false }
      notes.closePanel()
      return true
    }
    // 右键菜单「记想法…」：面板出来后光标放进想法框
    .onChange(of: notes.wantsNoteFocus, initial: true) { _, on in
      guard on else { return }
      notes.wantsNoteFocus = false
      DispatchQueue.main.async { focused = true }
    }
  }

  private func footer(_ dark: Bool) -> some View {
    HStack {
      if excerpt.cards.isEmpty {
        Button("写成卡片") { notes.writeCard(excerpt) }.fontWeight(.medium).foregroundStyle(accent.color(dark: dark)).help("到笔记页写成一张卡片")
      }
      Spacer()
      Button("删除") { if let e = notes.panel.current { Task { await notes.requestDelete(e) } } }
        .foregroundStyle(VersoPalette.muted(dark))
        .help("删除这条摘录")
    }
    .buttonStyle(.plain)
    .font(.system(size: 13))
  }
}
