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
          let spot = SelectionPlace(sel.area, size: selectionSize, in: geo.size)
          SelectionPopover(app: app, selection: sel, arrow: spot.arrow)
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { selectionSize = $0 }
            // 在 offset 里面量：offset 不改外层量到的布局位置
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { monitor.selectionFrame = $0 }
            .offset(spot.offset)
            .opacity(selectionSize == .zero ? 0 : 1)
            .onDisappear { monitor.selectionFrame = .null }
        }
        if let m = rn.marked {
          let spot = SelectionPlace(m.area, size: selectionSize, in: geo.size)
          SelectionBar(
            text: m.excerpt.pickedText, marked: m.excerpt, arrow: spot.arrow,
            actions: .init(
              copy: { rn.copyMarked() },
              mark: { Task { await rn.deleteMarked() } },
              restyle: { p in Task { await rn.restyleMarked(p) } },
              thought: rn.thoughtOnMarked,
              lookUp: { app.reader.bridge.lookUp($0, at: m.area) },
              share: rn.shareMarked))
            .panelKeys { key in
              guard key == .escape else { return false }
              rn.marked = nil
              return true
            }
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { selectionSize = $0 }
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { monitor.markedFrame = $0 }
            .offset(spot.offset)
            .onDisappear { monitor.markedFrame = .null }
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

/// 操作条 + 展开的「写想法」面板。阅读页只产生摘录，不出现卡片（2026-12-17）：关联、升级都在笔记页的摘录里做
private struct SelectionPopover: View {
  let app: AppStore
  let selection: ReaderBridge.Selection
  let arrow: SelectionPlace.Arrow?
  private var rn: ReaderNotesStore { app.readerNotes }

  var body: some View {
    @Bindable var rn = rn
    VStack(alignment: .leading, spacing: 8) {
      SelectionBar(
        text: selection.pickedText, thoughtOpen: rn.panel == .thought, arrow: rn.panel == .thought ? nil : arrow,
        actions: .init(
          copy: { Task { await rn.copySelection() } },
          mark: { Task { await rn.markSelection() } },
          restyle: { _ in },
          thought: { rn.open(.thought) },
          lookUp: { app.reader.bridge.lookUp($0, at: selection.area) },
          share: rn.shareSelection))
        .disabled(rn.saving)
      switch rn.panel {
      case .none:
        // 只有操作条时：Esc 收起
        Color.clear.frame(width: 0, height: 0).panelKeys { key in
          guard key == .escape else { return false }
          rn.cancelSelection()
          return true
        }
      case .thought:
        ThoughtPanel(text: $rn.thought, onSave: { Task { await rn.saveThought() } }, onCancel: rn.cancelSelection)
      }
    }
  }
}

/// 点已有高亮：换 4 色、删除、我的想法（自动保存），右下「分享为图片」。不显示卡片（2026-12-17）
private struct HighlightPanel: View {
  let app: AppStore
  private var rn: ReaderNotesStore { app.readerNotes }

  var body: some View {
    if let e = rn.highlight { HighlightMain(rn: rn, excerpt: e) }
  }
}

private struct HighlightMain: View {
  @Bindable var rn: ReaderNotesStore
  let excerpt: Excerpt
  @FocusState private var noteFocused: Bool
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        ColorSwatches(current: excerpt.color, size: 22) { c in Task { await rn.setHighlightColor(c) } }
        HighlightStylePicker(excerpt: excerpt) { st in Task { await rn.setHighlightStyle(st) } }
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
      Rectangle().fill(VersoPalette.line(dark)).frame(height: 1).padding(.top, 10)
      HStack(spacing: 16) {
        Spacer(minLength: 0)
        Button { rn.shareHighlight() } label: { Label("分享为图片", systemImage: "square.and.arrow.up") }
          .foregroundStyle(VersoPalette.muted(dark))
      }
      .buttonStyle(.plain)
      .font(.system(size: 12))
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
  var markedFrame = CGRect.null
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
    return selectionFrame.contains(q) || panelFrame.contains(q) || markedFrame.contains(q)
  }

  func stop() {
    if let token { NSEvent.removeMonitor(token) }
    token = nil
  }

  deinit {
    if let token { NSEvent.removeMonitor(token) }
  }
}
