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
          BookSelectionPopover(notes: notes)
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { selectionSize = $0 }
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { monitor.selectionFrame = $0 }
            .offset(ReaderNotesOverlay.place(s.rect.cgRect, size: selectionSize, in: geo.size))
            .onDisappear { monitor.selectionFrame = .null }
        }
        if let e = notes.panel.excerpt, let r = notes.panelRect {
          BookHighlightPanel(notes: notes, excerpt: e)
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { panelSize = $0 }
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { monitor.panelFrame = $0 }
            .offset(ReaderNotesOverlay.place(r.cgRect, size: panelSize, in: geo.size))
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
}

private struct BookSelectionPopover: View {
  @Bindable var notes: BookNotesStore
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 2) {
        ToolButton(title: "高亮", active: false) {
          Circle().fill(NotePalette.swatch(.default, scheme == .dark)).frame(width: 10, height: 10)
            .overlay(Circle().strokeBorder(.black.opacity(0.08), lineWidth: 1))
        } action: {
          Task { await notes.saveSelection(withThought: false) }
        }
        ToolButton(title: "记想法", active: notes.thoughtOpen) { Image(systemName: "pencil") } action: { notes.toggleThought() }
      }
      .disabled(notes.saving)
      .notePanel(padding: 4, radius: 10)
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

private struct ToolButton<Icon: View>: View {
  let title: String
  let active: Bool
  @ViewBuilder let icon: () -> Icon
  let action: () -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent
  @State private var hovered = false

  var body: some View {
    let dark = scheme == .dark
    Button(action: action) {
      HStack(spacing: 6) {
        icon()
        Text(title).lineLimit(1)
      }
      .font(.system(size: 13, weight: .medium))
      .fixedSize()
      .foregroundStyle(active ? accent.color(dark: dark) : VersoPalette.ink(dark))
      .padding(.horizontal, 11)
      .frame(height: 32)
      .background(
        active ? accent.softColor(dark: dark) : hovered ? VersoPalette.sel(dark).opacity(0.6) : .clear,
        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
  }
}

private struct BookHighlightPanel: View {
  @Bindable var notes: BookNotesStore
  let excerpt: Excerpt
  @FocusState private var focused: Bool
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 0) {
      ExcerptActions(notes: notes, editor: notes.panel, excerpt: excerpt, swatch: 22)
      PanelLabel(text: "我的想法", trailing: "自动保存").padding(.top, 12)
      NoteTextEditor(
        text: Binding(get: { notes.panel.draft }, set: { notes.panel.edited($0) }), minLines: 2, maxHeight: 140, focus: $focused
      )
      .padding(.top, 4)
      Rectangle().fill(VersoPalette.line(dark)).frame(height: 1).padding(.top, 10)
      Button { notes.sharePanel() } label: { Label("分享为图片", systemImage: "square.and.arrow.up") }
        .buttonStyle(.plain)
        .font(.system(size: 12))
        .foregroundStyle(VersoPalette.muted(dark))
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.top, 10)
    }
    .frame(width: 292)
    .notePanel(padding: 14)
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
}
