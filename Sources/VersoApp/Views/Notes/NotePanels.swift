// 记想法、写成卡片两个小面板（§3.2 / §4.3，视觉稿 Main.dc.html 的 thought / newcard 场景），阅读页浮层和笔记页共用。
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

/// 「写成卡片」/「新建卡片」：标题 + 用自己的话写几句（+ 附带摘录）。撞名时提示「已有同名卡片」并能打开它
struct WriteCardPanel: View {
  @State private var localTitle: String
  @State private var localBody: String
  var title: Binding<String>?
  var bodyText: Binding<String>?
  let quote: String?
  let onCancel: () -> Void
  let onCreate: (String, String) async throws(VersoError) -> Void
  let onOpenExisting: (String) -> Void

  @State private var duplicateOf: String?
  @State private var error: String?
  @State private var busy = false
  @FocusState private var titleFocused: Bool
  @FocusState private var bodyFocused: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  /// 草稿由外面保存（阅读页浮层）
  init(
    title: Binding<String>, body: Binding<String>, quote: String?, onCancel: @escaping () -> Void,
    onCreate: @escaping (String, String) async throws(VersoError) -> Void, onOpenExisting: @escaping (String) -> Void
  ) {
    _localTitle = State(initialValue: "")
    _localBody = State(initialValue: "")
    self.title = title
    self.bodyText = body
    self.quote = quote
    self.onCancel = onCancel
    self.onCreate = onCreate
    self.onOpenExisting = onOpenExisting
  }

  /// 草稿只在面板里（笔记页的弹出框）
  init(
    initialTitle: String, initialBody: String, quote: String?, onCancel: @escaping () -> Void,
    onCreate: @escaping (String, String) async throws(VersoError) -> Void, onOpenExisting: @escaping (String) -> Void
  ) {
    _localTitle = State(initialValue: initialTitle)
    _localBody = State(initialValue: initialBody)
    self.quote = quote
    self.onCancel = onCancel
    self.onCreate = onCreate
    self.onOpenExisting = onOpenExisting
  }

  private var titleBinding: Binding<String> { title ?? $localTitle }
  private var bodyBinding: Binding<String> { bodyText ?? $localBody }
  private var trimmedTitle: String { titleBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      PanelLabel(text: "卡片标题")
      titleField
      problemLine
      PanelLabel(text: "用自己的话写几句").padding(.top, 4)
      NoteTextEditor(text: bodyBinding, minLines: 3, focus: $bodyFocused)
      if let quote, !quote.isEmpty { attachedQuote(quote) }
      PanelFooter(hint: "⌘↩ 创建 · Esc 取消", action: "创建卡片", enabled: !trimmedTitle.isEmpty, busy: busy, run: create)
        .padding(.top, 4)
    }
    .frame(width: 356)
    .notePanel()
    .panelKeys(handleKey)
    .onChange(of: titleBinding.wrappedValue) { _, _ in duplicateOf = nil; error = nil }
    .onAppear {
      DispatchQueue.main.async {
        if trimmedTitle.isEmpty { titleFocused = true } else { bodyFocused = true }
      }
    }
  }

  private var titleField: some View {
    TextField("卡片标题", text: titleBinding, prompt: Text("一句话说清这个想法"))
      .labelsHidden()
      .textFieldStyle(.plain)
      .font(.system(size: 14, weight: .semibold))
      .focused($titleFocused)
      .padding(.horizontal, 10)
      .frame(height: 32)
      .noteField(focused: titleFocused)
  }

  @ViewBuilder private var problemLine: some View {
    let dark = scheme == .dark
    if let dup = duplicateOf {
      HStack(spacing: 6) {
        Text("已有同名卡片").foregroundStyle(VersoPalette.danger(dark))
        Button("打开它") { onOpenExisting(dup) }
          .buttonStyle(.plain)
          .foregroundStyle(accent.color(dark: dark))
      }
      .font(.system(size: 12))
    } else if let error {
      Text(error).font(.system(size: 12)).foregroundStyle(VersoPalette.danger(dark))
    }
  }

  private func attachedQuote(_ q: String) -> some View {
    Text("附带摘录：" + q)
      .font(.system(size: 12))
      .lineSpacing(2)
      .lineLimit(3)
      .foregroundStyle(VersoPalette.muted(scheme == .dark))
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(VersoPalette.side(scheme == .dark), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .padding(.top, 4)
  }

  private func handleKey(_ key: PanelKey) -> Bool {
    switch key {
    case .commandEnter:
      create()
      return true
    case .escape:
      onCancel()
      return true
    case .enter where titleFocused:
      bodyFocused = true
      return true
    default: return false
    }
  }

  private func create() {
    let t = trimmedTitle
    guard !t.isEmpty, !busy else { return }
    busy = true
    Task {
      defer { busy = false }
      do throws(VersoError) {
        try await onCreate(t, bodyBinding.wrappedValue)
      } catch {
        if error.code == .duplicate { duplicateOf = t } else { self.error = error.message }
      }
    }
  }
}
