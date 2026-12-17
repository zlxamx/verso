// 「记想法」小面板（§3.2，视觉稿 Main.dc.html 的 thought 场景）与面板通用部件。升级为卡片不再用小面板（2026-12-17 直接进卡片编辑页）。
// 草稿用 Binding 交给外面保存：浮层收起后再展开同一选区时草稿还在。

import AppKit
import SwiftUI
import VersoModels

/// 面板按键：本地事件监视器先于输入框拿到按键（输入法组字时一律放行），返回 true 表示已处理
enum PanelKey { case up, down, tab, enter, commandEnter, escape }

private struct PanelKeysModifier: ViewModifier {
  let handle: (PanelKey) -> Bool
  @State private var box = PanelKeyBox()

  func body(content: Content) -> some View {
    // 每次刷新都换成最新的闭包（里面捕获的摘录、状态可能变了）
    box.handle = handle
    return content
      .background(WindowAccessor { box.window = $0 })
      .onAppear { box.start() }
      .onDisappear { box.stop() }
  }
  static func key(_ e: NSEvent) -> PanelKey? {
    guard !IMEState.composing else { return nil }
    let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
    switch e.keyCode {
    case 53: return mods.isEmpty ? .escape : nil
    case 36, 76: return mods == .command ? .commandEnter : mods.isEmpty ? .enter : nil
    case 48: return mods.subtracting(.shift).isEmpty ? .tab : nil
    case 126: return mods.isEmpty ? .up : nil
    case 125: return mods.isEmpty ? .down : nil
    default: return nil
    }
  }
}

/// 按键监视器的状态：只处理面板所在窗口的按键，窗口上挂着确认框（SwiftUI 的 alert 是 sheet）或有模态窗口时一律放行
@MainActor
private final class PanelKeyBox {
  var handle: (PanelKey) -> Bool = { _ in false }
  weak var window: NSWindow?
  private var monitor: Any?

  func start() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      nonisolated(unsafe) let e = event
      let handled = MainActor.assumeIsolated { () -> Bool in
        guard let self, let w = self.window, e.window === w, w.attachedSheet == nil, NSApp.modalWindow == nil,
          let key = PanelKeysModifier.key(e)
        else { return false }
        return self.handle(key)
      }
      return handled ? nil : event
    }
  }

  func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }
}

extension View {
  func panelKeys(_ handle: @escaping (PanelKey) -> Bool) -> some View { modifier(PanelKeysModifier(handle: handle)) }
}

/// 小标签（11pt 淡色）
struct PanelLabel: View {
  let text: String
  var trailing: String? = nil
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    HStack {
      Text(text)
      Spacer()
      if let trailing { Text(trailing) }
    }
    .font(.system(size: 11))
    .foregroundStyle(VersoPalette.faint(scheme == .dark))
  }
}

/// 底部：快捷键提示 + 主按钮
struct PanelFooter: View {
  let hint: String
  let action: String
  var enabled = true
  var busy = false
  let run: () -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    HStack {
      Text(hint).font(.system(size: 11)).foregroundStyle(VersoPalette.faint(scheme == .dark))
      Spacer()
      Button(action: run) { Text(action) }
        .buttonStyle(.verso(.primary, size: .sm))
        .disabled(!enabled || busy)
    }
  }
}

/// 「记想法」：给这句话回一句（⌘↩ 保存 · Esc 取消）
struct ThoughtPanel: View {
  @Binding var text: String
  let onSave: () -> Void
  let onCancel: () -> Void
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      PanelLabel(text: "给这句话回一句")
      NoteTextEditor(text: $text, minLines: 3, focus: $focused)
      PanelFooter(hint: "⌘↩ 保存 · Esc 取消", action: "保存", enabled: !trimmed.isEmpty, run: onSave)
        .padding(.top, 4)
    }
    .frame(width: 336)
    .notePanel()
    .panelKeys { key in
      switch key {
      case .commandEnter:
        if !trimmed.isEmpty { onSave() }
        return true
      case .escape:
        onCancel()
        return true
      default: return false
      }
    }
    .onAppear { DispatchQueue.main.async { focused = true } }
  }

  private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}
