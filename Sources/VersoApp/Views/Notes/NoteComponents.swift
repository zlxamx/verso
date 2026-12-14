// 笔记界面共用的小组件：高亮 4 色、换色圆点、轻分段切换、浮层面板外框、输入框外框（视觉稿 Notes.dc.html / Main.dc.html）。

import AppKit
import SwiftUI
import VersoModels

/// 高亮 4 色（与 reader.css 的 --hl-* 同一组色相；浅色 / 深色分别调）
enum NotePalette {
  /// 换色圆点
  static func swatch(_ c: HighlightColor, _ dark: Bool) -> Color {
    switch c {
    case .yellow: Color(hex: dark ? 0xD9BC4A : 0xF5DC6A)
    case .green: Color(hex: dark ? 0x8DBA7C : 0xA9D59A)
    case .blue: Color(hex: dark ? 0x86A6D6 : 0xA8C4EC)
    case .pink: Color(hex: dark ? 0xDB958A : 0xF2B5AC)
    }
  }

  /// 列表行左侧竖条
  static func bar(_ c: HighlightColor, _ dark: Bool) -> Color {
    switch c {
    case .yellow: Color(hex: dark ? 0xC9A93A : 0xE8C547)
    case .green: Color(hex: dark ? 0x7FAE6C : 0x8CC07A)
    case .blue: Color(hex: dark ? 0x6F98D2 : 0x7FAEE0)
    case .pink: Color(hex: dark ? 0xD0857A : 0xE89A8F)
    }
  }

  /// 引用块、卡片里摘录的底色
  static func soft(_ c: HighlightColor, _ dark: Bool) -> Color {
    switch c {
    case .yellow: Color(hex: dark ? 0x37311C : 0xFBF3D0)
    case .green: Color(hex: dark ? 0x243126 : 0xE3F0DC)
    case .blue: Color(hex: dark ? 0x1F2A3B : 0xE1EBF8)
    case .pink: Color(hex: dark ? 0x382321 : 0xFBE3DF)
    }
  }

  static func name(_ c: HighlightColor) -> String {
    switch c {
    case .yellow: "黄色"
    case .green: "绿色"
    case .blue: "蓝色"
    case .pink: "粉色"
    }
  }

  /// 不含中日韩文字的引文用衬线体（视觉稿英文摘录用 Source Serif）
  static func prefersSerif(_ s: String) -> Bool {
    !s.unicodeScalars.contains { (0x3040...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }
  }
}

/// 4 色圆点：当前色描深色边
struct ColorSwatches: View {
  let current: HighlightColor
  var size: CGFloat = 18
  let onPick: (HighlightColor) -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: 8) {
      ForEach(HighlightColor.allCases, id: \.self) { c in
        Button { onPick(c) } label: {
          Circle()
            .fill(NotePalette.swatch(c, dark))
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(c == current ? VersoPalette.ink(dark) : .clear, lineWidth: 2))
            .overlay(Circle().strokeBorder(c == current ? .clear : VersoPalette.line(dark), lineWidth: 1).padding(-1))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(NotePalette.name(c))
        .accessibilityLabel(NotePalette.name(c) + (c == current ? "（当前）" : ""))
      }
    }
  }
}

/// 轻分段切换（灰底 + 选中项白底投影）：笔记分段
struct LightSegments<T: Hashable>: View {
  let items: [(T, String)]
  let selection: T
  let onSelect: (T) -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: 0) {
      ForEach(items, id: \.0) { item in
        let on = item.0 == selection
        Button { onSelect(item.0) } label: {
          Text(item.1)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(on ? VersoPalette.ink(dark) : VersoPalette.muted(dark))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(
              RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(on ? (dark ? VersoPalette.sel(dark) : Color.white) : .clear)
                .shadow(color: .black.opacity(on ? 0.12 : 0), radius: 1, y: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
      }
    }
    .padding(2)
    .background(VersoPalette.skel(dark), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .fixedSize()
  }
}

/// 浮层面板外框：白底、1px 边、12pt 圆角、柔和投影
struct NotePanelChrome: ViewModifier {
  var padding: CGFloat = 12
  var radius: CGFloat = 12
  @Environment(\.colorScheme) private var scheme

  func body(content: Content) -> some View {
    let dark = scheme == .dark
    content
      .padding(padding)
      .background(VersoPalette.field(dark), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(VersoPalette.line(dark), lineWidth: 1))
      .shadow(color: .black.opacity(dark ? 0.45 : 0.12), radius: 16, y: 8)
  }
}

/// 输入框外框：聚焦时强调色描边 + 3pt 柔光
struct NoteFieldChrome: ViewModifier {
  let focused: Bool
  var radius: CGFloat = 8
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  func body(content: Content) -> some View {
    let dark = scheme == .dark
    content
      .background(VersoPalette.field(dark), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: radius, style: .continuous)
          .strokeBorder(focused ? accent.color(dark: dark) : VersoPalette.line(dark), lineWidth: 1))
      .background(
        RoundedRectangle(cornerRadius: radius + 3, style: .continuous)
          .fill(focused ? accent.softColor(dark: dark) : .clear)
          .padding(-3))
  }
}

extension View {
  func notePanel(padding: CGFloat = 12, radius: CGFloat = 12) -> some View { modifier(NotePanelChrome(padding: padding, radius: radius)) }
  func noteField(focused: Bool, radius: CGFloat = 8) -> some View { modifier(NoteFieldChrome(focused: focused, radius: radius)) }
}

/// 多行输入：TextEditor 去掉自带背景，按行数定最小高度，可随内容长高到上限
struct NoteTextEditor: View {
  @Binding var text: String
  var placeholder: String = ""
  var minLines: CGFloat = 3
  var maxHeight: CGFloat = 160
  var fontSize: CGFloat = 13
  var focus: FocusState<Bool>.Binding
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    let lineH = fontSize * 1.55
    TextEditor(text: $text)
      .font(.system(size: fontSize))
      .lineSpacing(fontSize * 0.25)
      .scrollContentBackground(.hidden)
      .scrollIndicators(.never)
      .focused(focus)
      .frame(minHeight: lineH * minLines, maxHeight: maxHeight)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, 5)
      .padding(.vertical, 6)
      .overlay(alignment: .topLeading) {
        if text.isEmpty && !placeholder.isEmpty {
          Text(placeholder)
            .font(.system(size: fontSize))
            .foregroundStyle(VersoPalette.faint(dark))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .allowsHitTesting(false)
        }
      }
      .noteField(focused: focus.wrappedValue)
  }
}

/// 输入法正在组字（↑↓、↩ 这时属于候选词，不能拦）
enum IMEState {
  static var composing: Bool {
    (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
  }
}

/// 自动保存：停顿 500ms 后保存；flush() 立即保存还没存的（可以等它存完），cancel() 丢掉还没存的；
/// settle() 存掉排队的、再等正在存的都写完（退出前用，flushSoon 发出的保存也算）
@MainActor
final class Debouncer {
  private var task: Task<Void, Never>?
  private var pending: (() async -> Void)?
  /// 正在执行的保存数
  private var running = 0
  private var idleWaiters: [CheckedContinuation<Void, Never>] = []

  var hasPending: Bool { pending != nil }
  /// 有排队的或正在执行的保存
  var isBusy: Bool { pending != nil || running > 0 }
  /// 有正在执行的保存
  var isRunning: Bool { running > 0 }

  func schedule(_ delay: Duration = .milliseconds(500), _ work: @escaping () async -> Void) {
    task?.cancel()
    pending = work
    task = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled, let self else { return }
      self.task = nil
      await self.flush()
    }
  }

  func flush() async {
    task?.cancel()
    task = nil
    guard let work = pending else { return }
    pending = nil
    running += 1
    await work()
    running -= 1
    if running == 0 {
      let waiters = idleWaiters
      idleWaiters = []
      waiters.forEach { $0.resume() }
    }
  }

  func settle() async {
    await flush()
    while running > 0 { await withCheckedContinuation { idleWaiters.append($0) } }
  }

  /// 不等保存完成（视图消失、关面板时）
  func flushSoon() {
    guard hasPending else { return }
    Task { await flush() }
  }

  func cancel() {
    task?.cancel()
    task = nil
    pending = nil
  }
}
