// 阅读页划词浮层与高亮面板（N1-03，设计方案 §3.2，视觉稿 Main.dc.html）：原生 SwiftUI 叠在正文栏上，
// 位置来自 JS 上报的矩形（视口 CSS 像素 = WKWebView 坐标，正文栏里 WebView 铺满），默认在选区下方，贴底时翻到上方。
// 收起：Esc、在窗口里点浮层以外的任何地方（正文、侧栏、列表、顶栏）、在正文上滚动、换文章。

import AppKit
import SwiftUI
import VersoModels
import WebKit

struct ReaderNotesOverlay: View {
  let app: AppStore
  @State private var selectionSize: CGSize = .zero
  @State private var panelSize: CGSize = .zero
  @State private var monitor = OutsideEventMonitor()

  private var rn: ReaderNotesStore { app.readerNotes }

  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .topLeading) {
        Color.clear
        if let sel = rn.selection {
          SelectionPopover(app: app)
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { selectionSize = $0 }
            // 在 offset 里面量：offset 不改外层量到的布局位置
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { monitor.selectionFrame = $0 }
            .offset(Self.place(sel.rect.cgRect, size: selectionSize, in: geo.size))
            .onDisappear { monitor.selectionFrame = .null }
        }
        if rn.highlight != nil, let r = rn.highlightRect {
          HighlightPanel(app: app)
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { panelSize = $0 }
            // 在 offset 里面量：offset 不改外层量到的布局位置
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { monitor.panelFrame = $0 }
            .offset(Self.place(r.cgRect, size: panelSize, in: geo.size))
            .onDisappear { monitor.panelFrame = .null }
        }
      }
      .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { monitor.containerFrame = $0 }
    }
    .onChange(of: rn.hasOverlay, initial: true) { _, on in
      if on {
        monitor.start(webView: app.reader.bridge.webView) { rn.dismissForOutsideAction() }
      } else {
        monitor.stop()
      }
    }
    .onAppear { rn.overlayMonitor = monitor }
    .onDisappear { monitor.stop() }
    .alert(NotesStore.confirmText(.confirmExcerpt).title, isPresented: Bindable(rn).confirmDelete) {
      Button("删除", role: .destructive) { Task { await rn.confirmPendingDelete() } }
      Button("取消", role: .cancel) {}
    } message: {
      Text(NotesStore.confirmText(.confirmExcerpt).message)
    }
  }

  /// 选区下方 8pt；放不下就翻到选区上方；上下都放不下时贴着底边（面板比正文栏还高时贴顶）；左右不出界
  static func place(_ anchor: CGRect, size: CGSize, in box: CGSize) -> CGSize {
    let margin: CGFloat = 12
    let x = min(max(margin, anchor.minX), max(margin, box.width - size.width - margin))
    var y = anchor.maxY + 8
    if y + size.height > box.height - margin {
      let above = anchor.minY - 8 - size.height
      y = above >= margin ? above : box.height - margin - size.height
    }
    return CGSize(width: x, height: max(margin, y))
  }
}

/// 划词工具条 + 展开的面板（记想法 / 关联卡片 / 升级为卡片）
private struct SelectionPopover: View {
  let app: AppStore
  private var rn: ReaderNotesStore { app.readerNotes }

  var body: some View {
    @Bindable var rn = rn
    VStack(alignment: .leading, spacing: 8) {
      SelectionToolbar(rn: rn)
      switch rn.panel {
      case .none:
        // 只有工具条时：Esc 收起
        Color.clear.frame(width: 0, height: 0).panelKeys { key in
          guard key == .escape else { return false }
          rn.cancelSelection()
          return true
        }
      case .thought:
        ThoughtPanel(text: $rn.thought, onSave: { Task { await rn.saveThought() } }, onCancel: rn.cancelSelection)
      case .picker:
        CardPickerPanel(
          search: rn.searchCards, query: $rn.pickerQuery, note: $rn.pickerNote,
          onLink: { card in Task { await rn.link(to: card) } },
          onWriteCard: rn.switchToWriteCard, onCancel: rn.cancelSelection)
      case .writeCard:
        WriteCardPanel(
          title: $rn.cardTitle, body: $rn.cardBody, quote: rn.quoteForCard, onCancel: rn.cancelSelection,
          onCreate: { t, b throws(VersoError) in try await rn.writeCard(title: t, body: b) },
          onOpenExisting: rn.openCard(titled:))
      }
    }
  }
}

/// 4 个按钮：高亮 / 记想法 / 关联卡片 / 升级为卡片
private struct SelectionToolbar: View {
  let rn: ReaderNotesStore
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    HStack(spacing: 2) {
      ToolbarButton(title: "高亮", active: false) {
        Circle().fill(NotePalette.swatch(.default, scheme == .dark)).frame(width: 10, height: 10)
          .overlay(Circle().strokeBorder(.black.opacity(0.08), lineWidth: 1))
      } action: {
        Task { await rn.highlightSelection() }
      }
      ToolbarButton(title: "记想法", active: rn.panel == .thought) { Image(systemName: "pencil") } action: { rn.open(.thought) }
      ToolbarButton(title: "关联卡片", active: rn.panel == .picker) { Image(systemName: "link") } action: { rn.open(.picker) }
      ToolbarButton(title: "升级为卡片", active: rn.panel == .writeCard) { Image(systemName: "plus.square") } action: {
        rn.open(.writeCard)
      }
    }
    // 按钮文字永远单行：窗口窄、浮层贴右边时也不把「关联卡片」挤成两行
    .fixedSize()
    .disabled(rn.saving)
    .notePanel(padding: 4, radius: 10)
  }
}

private struct ToolbarButton<Icon: View>: View {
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
        icon().font(.system(size: 13, weight: .medium))
        Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
      }
      .fixedSize()
      .foregroundStyle(active ? accent.color(dark: dark) : VersoPalette.ink(dark))
      .padding(.horizontal, 11)
      .frame(height: 32)
      .background(
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .fill(active ? accent.softColor(dark: dark) : hovered ? VersoPalette.sel(dark).opacity(0.6) : .clear))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
  }
}

/// 点已有高亮：换 4 色、删除、我的想法（自动保存）、已关联卡片胶囊、底部「+ 关联卡片」「+ 升级为卡片」，右下「分享为图片」
private struct HighlightPanel: View {
  let app: AppStore
  private var rn: ReaderNotesStore { app.readerNotes }

  var body: some View {
    @Bindable var rn = rn
    switch rn.highlightMode {
    case .main:
      if let e = rn.highlight { HighlightMain(rn: rn, excerpt: e) }
    case .picker:
      CardPickerPanel(
        search: rn.searchCards, query: $rn.highlightPickerQuery, note: $rn.highlightNote,
        onLink: { card in
          rn.highlightNoteEdited(rn.highlightNote)
          Task { await rn.linkHighlight(to: card) }
        },
        onWriteCard: { title in
          rn.highlightCardTitle = title
          rn.highlightModeChange(.writeCard)
        },
        onCancel: { rn.highlightModeChange(.main) })
    case .writeCard:
      WriteCardPanel(
        title: $rn.highlightCardTitle, body: $rn.highlightCardBody, quote: rn.highlight?.anchor.quoteText,
        onCancel: { rn.highlightModeChange(.main) },
        onCreate: { t, b throws(VersoError) in try await rn.writeCardFromHighlight(title: t, body: b) },
        onOpenExisting: rn.openCard(titled:))
    }
  }
}

private struct HighlightMain: View {
  @Bindable var rn: ReaderNotesStore
  let excerpt: Excerpt
  @FocusState private var noteFocused: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        ColorSwatches(current: excerpt.color, size: 22) { c in Task { await rn.setHighlightColor(c) } }
        Spacer()
        Button { Task { await rn.deleteHighlight() } } label: {
          Image(systemName: "trash").font(.system(size: 13)).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(VersoPalette.danger(dark))
        .help("删除高亮")
      }
      PanelLabel(text: "我的想法", trailing: "自动保存").padding(.top, 12)
      NoteTextEditor(text: $rn.highlightNote, minLines: 2, maxHeight: 140, focus: $noteFocused)
        .padding(.top, 4)
        .onChange(of: rn.highlightNote) { _, t in rn.highlightNoteEdited(t) }
      if !excerpt.cards.isEmpty {
        PanelLabel(text: "已关联卡片").padding(.top, 12)
        CardChips(cards: excerpt.cards, onOpen: rn.openHighlightCard) { card in Task { await rn.unlinkHighlight(from: card) } }
          .padding(.top, 6)
      }
      Rectangle().fill(VersoPalette.line(dark)).frame(height: 1).padding(.top, 10)
      HStack(spacing: 16) {
        Button("+ 关联卡片") { rn.highlightModeChange(.picker) }
        Button("+ 升级为卡片") { rn.highlightModeChange(.writeCard) }
        Spacer(minLength: 0)
        Button { rn.shareHighlight() } label: { Label("分享为图片", systemImage: "square.and.arrow.up") }
          .foregroundStyle(VersoPalette.muted(dark))
      }
      .buttonStyle(.plain)
      .font(.system(size: 12))
      .foregroundStyle(accent.color(dark: dark))
      .padding(.top, 10)
    }
    .frame(width: 292)
    .notePanel(padding: 14)
    .panelKeys { key in
      guard key == .escape else { return false }
      rn.closeHighlightPanel()
      return true
    }
    // 右键菜单「记想法…」：面板出来后焦点放进想法框
    .onChange(of: rn.wantsNoteFocus, initial: true) { _, on in
      guard on else { return }
      rn.wantsNoteFocus = false
      DispatchQueue.main.async { noteFocused = true }
    }
  }
}

/// 浮层显示期间：在主窗口里按下鼠标、且不在浮层自己身上 → 收起；在正文（WKWebView）上滚动 → 收起。
/// 浮层的位置用 SwiftUI 的 .global 坐标（窗口内容区左上角为原点）记下，和事件坐标（左下角为原点）换算后比较。
@MainActor
final class OutsideEventMonitor {
  private nonisolated(unsafe) var token: Any?
  var selectionFrame = CGRect.null
  var panelFrame = CGRect.null
  /// 浮层容器（= 正文栏里 WebView 的区域），smoke 用它核对坐标换算
  var containerFrame = CGRect.null

  func start(webView: WKWebView, onOutside: @escaping () -> Void) {
    stop()
    token = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self, weak webView] event in
      nonisolated(unsafe) let e = event
      MainActor.assumeIsolated {
        guard let self, let webView, let win = webView.window, e.window === win else { return }
        if e.type == .scrollWheel {
          guard let hit = win.contentView?.hitTest(e.locationInWindow), hit.isDescendant(of: webView) else { return }
          onOutside()
        } else if !self.isOnOverlay(e.locationInWindow, in: win) {
          onOutside()
        }
      }
      return event
    }
  }

  /// 事件坐标（窗口左下角原点）换成内容区左上角原点
  static func topLeft(_ p: CGPoint, in win: NSWindow) -> CGPoint {
    guard let content = win.contentView else { return p }
    let q = content.convert(p, from: nil)
    return content.isFlipped ? q : CGPoint(x: q.x, y: content.bounds.height - q.y)
  }

  func isOnOverlay(_ p: CGPoint, in win: NSWindow) -> Bool {
    let q = Self.topLeft(p, in: win)
    return selectionFrame.contains(q) || panelFrame.contains(q)
  }

  func stop() {
    if let token { NSEvent.removeMonitor(token) }
    token = nil
  }

  deinit {
    if let token { NSEvent.removeMonitor(token) }
  }
}
