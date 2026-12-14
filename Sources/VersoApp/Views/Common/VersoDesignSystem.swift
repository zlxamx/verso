// Verso 统一设计系统（路线 A：延续 Electron 版 HeroUI 的极简现代风格）
// 包含语义色板、五态胶囊按钮、顶栏图标按钮、沉浸式悬浮滚动条、窗口标题栏拖拽区与列宽分隔条。

import AppKit
import SwiftUI
import VersoModels

// MARK: - 语义色板（与 src/renderer/src/index.css 及 reader.css 严格一致）

enum VersoPalette {
  static func bg(_ dark: Bool) -> Color { Color(hex: dark ? 0x18181B : 0xFBFBFA) }
  static func side(_ dark: Bool) -> Color { Color(hex: dark ? 0x131315 : 0xF4F4F5) }
  static func list(_ dark: Bool) -> Color { Color(hex: dark ? 0x161618 : 0xFAFAFA) }
  static func field(_ dark: Bool) -> Color { Color(hex: dark ? 0x131315 : 0xFFFFFF) }
  static func line(_ dark: Bool) -> Color { Color(hex: dark ? 0x2B2B32 : 0xE6E6E2) }
  static func ink(_ dark: Bool) -> Color { Color(hex: dark ? 0xEEEEF0 : 0x1A1A1A) }
  static func muted(_ dark: Bool) -> Color { Color(hex: dark ? 0xA4A4B2 : 0x5E5E68) }
  static func faint(_ dark: Bool) -> Color { Color(hex: dark ? 0x82828E : 0x7C7C86) }
  static func zh(_ dark: Bool) -> Color { Color(hex: dark ? 0x9E9EAC : 0x52525B) }
  static func sel(_ dark: Bool) -> Color { Color(hex: dark ? 0x2A2A2F : 0xE4E4E7) }
  static func skel(_ dark: Bool) -> Color { Color(hex: dark ? 0x2A2A2E : 0xECECEE) }
  static func danger(_ dark: Bool) -> Color { Color(hex: dark ? 0xFF8A7A : 0xB42318) }
  static func dangerSoft(_ dark: Bool) -> Color { Color(hex: dark ? 0x3A1F1C : 0xFDECEA) }
  static func ok(_ dark: Bool) -> Color { Color(hex: dark ? 0x6EE7A8 : 0x15803D) }
  static func amberStar(_ dark: Bool) -> Color { Color(hex: dark ? 0xFBBF24 : 0xF59E0B) }

  static func nsSel(_ dark: Bool) -> NSColor { NSColor(hex: dark ? 0x2A2A2F : 0xE4E4E7) }
  static func nsHover(_ dark: Bool) -> NSColor { NSColor(hex: dark ? 0x2A2A2F : 0xE4E4E7, alpha: 0.5) }
  static func nsLine(_ dark: Bool) -> NSColor { NSColor(hex: dark ? 0x2C2C30 : 0xE4E4E7, alpha: 0.55) }
}

extension AccentColor {
  nonisolated func color(dark: Bool) -> Color {
    switch self {
    case .blue: Color(hex: dark ? 0x8FA3FF : 0x3150C9)
    case .orange: Color(hex: dark ? 0xFF7A2E : 0xFF5C00)
    case .teal: Color(hex: dark ? 0x2DD4BF : 0x0D9488)
    case .purple: Color(hex: dark ? 0xA78BFA : 0x7C3AED)
    case .pink: Color(hex: dark ? 0xF472B6 : 0xDB2777)
    case .amber: Color(hex: dark ? 0xFBBF24 : 0xD97706)
    case .slate: Color(hex: dark ? 0x94A3B8 : 0x475569)
    }
  }

  nonisolated func strongColor(dark: Bool) -> Color {
    switch self {
    case .blue: Color(hex: dark ? 0xB4C1FF : 0x2A44AD)
    case .orange: Color(hex: dark ? 0xFF9C63 : 0xE04F00)
    case .teal: Color(hex: dark ? 0x5EEAD4 : 0x0F766E)
    case .purple: Color(hex: dark ? 0xC4B5FD : 0x6D28D9)
    case .pink: Color(hex: dark ? 0xF9A8D4 : 0xBE185D)
    case .amber: Color(hex: dark ? 0xFCD34D : 0xB45309)
    case .slate: Color(hex: dark ? 0xCBD5E1 : 0x334155)
    }
  }

  nonisolated func softColor(dark: Bool) -> Color {
    switch self {
    case .blue: Color(hex: dark ? 0x262C4D : 0xECEFFB)
    case .orange: Color(hex: dark ? 0x3D2214 : 0xFFF1EB)
    case .teal: Color(hex: dark ? 0x133633 : 0xE6F7F5)
    case .purple: Color(hex: dark ? 0x2A1F47 : 0xF3EDFF)
    case .pink: Color(hex: dark ? 0x3D1A2C : 0xFDF0F6)
    case .amber: Color(hex: dark ? 0x3B2B10 : 0xFEF6E6)
    case .slate: Color(hex: dark ? 0x262E3A : 0xF1F5F9)
    }
  }

  nonisolated func onAccentColor(dark: Bool) -> Color {
    switch self {
    case .blue: Color(hex: dark ? 0x0F1222 : 0xFFFFFF)
    case .orange: Color(hex: dark ? 0x1C0C04 : 0xFFFFFF)
    case .teal: Color(hex: dark ? 0x041F1C : 0xFFFFFF)
    case .purple: Color(hex: dark ? 0x140B29 : 0xFFFFFF)
    case .pink: Color(hex: dark ? 0x240917 : 0xFFFFFF)
    case .amber: Color(hex: dark ? 0x1F1503 : 0xFFFFFF)
    case .slate: Color(hex: dark ? 0x0F172A : 0xFFFFFF)
    }
  }

  nonisolated var displayName: String {
    switch self {
    case .blue: "Verso 蓝"
    case .orange: "活力橙"
    case .teal: "青绿"
    case .purple: "紫罗兰"
    case .pink: "玫瑰粉"
    case .amber: "琥珀金"
    case .slate: "石板灰"
    }
  }
}

extension Color {
  nonisolated init(hex: UInt32, opacity: Double = 1.0) {
    let red = Double((hex >> 16) & 0xFF) / 255.0
    let green = Double((hex >> 8) & 0xFF) / 255.0
    let blue = Double(hex & 0xFF) / 255.0
    self.init(.sRGB, red: red, green: green, blue: blue, opacity: opacity)
  }
}

extension NSColor {
  convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
    let red = CGFloat((hex >> 16) & 0xFF) / 255.0
    let green = CGFloat((hex >> 8) & 0xFF) / 255.0
    let blue = CGFloat(hex & 0xFF) / 255.0
    self.init(srgbRed: red, green: green, blue: blue, alpha: alpha)
  }
}

// MARK: - SF Symbols 版本兼容（macOS 14.0+）

enum VersoSymbols {
  /// `"translate"` 是 SF Symbols 5.3（macOS 14.4+）新增；macOS 14.0–14.3 回退为 `"globe"`
  static var translate: String {
    if #available(macOS 14.4, *) { "translate" } else { "globe" }
  }

  /// `"photo.badge.exclamationmark"` 是 SF Symbols 6（macOS 15.0+）新增；macOS 14 回退为 `"exclamationmark.triangle"`
  static var brokenImage: String {
    if #available(macOS 15, *) { "photo.badge.exclamationmark" } else { "exclamationmark.triangle" }
  }
}

// MARK: - 环境值（将当前强调色与减弱动画传给全应用按钮组件）

private struct VersoAccentKey: EnvironmentKey {
  static let defaultValue: AccentColor = .blue
}

private struct VersoReduceMotionKey: EnvironmentKey {
  static let defaultValue: Bool = false
}

extension EnvironmentValues {
  var versoAccent: AccentColor {
    get { self[VersoAccentKey.self] }
    set { self[VersoAccentKey.self] = newValue }
  }

  var versoReduceMotion: Bool {
    get { self[VersoReduceMotionKey.self] }
    set { self[VersoReduceMotionKey.self] = newValue }
  }
}

// MARK: - 统一胶囊按钮（对应原版 HeroUI Button：primary / soft / secondary / ghost / danger / dangerSoft）

enum VersoButtonVariant {
  case primary
  case soft
  case secondary
  case ghost
  case danger
  case dangerSoft
}

enum VersoButtonSize {
  case sm
  case md

  var height: CGFloat {
    switch self {
    case .sm: 26
    case .md: 32
    }
  }

  var horizontalPadding: CGFloat {
    switch self {
    case .sm: 11
    case .md: 14
    }
  }

  var fontSize: CGFloat {
    switch self {
    case .sm: 12
    case .md: 13
    }
  }
}

struct VersoButtonStyle: ButtonStyle {
  var variant: VersoButtonVariant = .secondary
  var size: VersoButtonSize = .md

  func makeBody(configuration: Configuration) -> some View {
    VersoButtonBody(configuration: configuration, variant: variant, size: size)
  }
}

private struct VersoButtonBody: View {
  let configuration: ButtonStyle.Configuration
  let variant: VersoButtonVariant
  let size: VersoButtonSize

  @Environment(\.colorScheme) private var scheme
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.versoAccent) private var accent
  @Environment(\.versoReduceMotion) private var reduceMotion
  @State private var hovered = false

  private var isDark: Bool { scheme == .dark }

  private var foreground: Color {
    switch variant {
    case .primary: accent.onAccentColor(dark: isDark)
    case .soft: accent.strongColor(dark: isDark)
    case .secondary: VersoPalette.ink(isDark)
    case .ghost: hovered ? VersoPalette.ink(isDark) : VersoPalette.muted(isDark)
    case .danger: .white
    case .dangerSoft: VersoPalette.danger(isDark)
    }
  }

  private var background: Color {
    switch variant {
    case .primary:
      hovered ? accent.strongColor(dark: isDark) : accent.color(dark: isDark)
    case .soft:
      hovered ? accent.color(dark: isDark).opacity(isDark ? 0.28 : 0.16) : accent.softColor(dark: isDark)
    case .secondary:
      hovered ? VersoPalette.sel(isDark) : VersoPalette.sel(isDark).opacity(isDark ? 0.65 : 0.58)
    case .ghost:
      hovered ? VersoPalette.sel(isDark).opacity(0.6) : .clear
    case .danger:
      hovered ? VersoPalette.danger(isDark).opacity(0.86) : VersoPalette.danger(isDark)
    case .dangerSoft:
      hovered ? VersoPalette.dangerSoft(isDark) : .clear
    }
  }

  var body: some View {
    configuration.label
      .font(.system(size: size.fontSize, weight: .medium))
      .foregroundStyle(foreground)
      .lineLimit(1)
      .padding(.horizontal, size.horizontalPadding)
      .frame(height: size.height)
      .background(background, in: Capsule())
      .opacity(isEnabled ? (configuration.isPressed ? 0.88 : 1.0) : 0.42)
      .scaleEffect(!reduceMotion && configuration.isPressed && isEnabled ? 0.97 : 1.0)
      .contentShape(Capsule())
      .onHover { hovered = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: configuration.isPressed)
  }
}

extension ButtonStyle where Self == VersoButtonStyle {
  static func verso(_ variant: VersoButtonVariant = .secondary, size: VersoButtonSize = .md) -> VersoButtonStyle {
    VersoButtonStyle(variant: variant, size: size)
  }
}

// MARK: - 顶栏与工具图标按钮（对应原版 IconButton：平时透明、悬停柔灰、激活仅图标变强调色）

struct VersoIconButton: View {
  let systemImage: String
  let helpText: String
  var active: Bool = false
  var loading: Bool = false
  var spinning: Bool = false
  var size: CGFloat = 30
  var iconSize: CGFloat = 15
  var action: () -> Void

  @Environment(\.colorScheme) private var scheme
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.versoAccent) private var accent
  @Environment(\.versoReduceMotion) private var reduceMotion
  @State private var hovered = false

  private var isDark: Bool { scheme == .dark }

  private var iconColor: Color {
    if active { return accent.color(dark: isDark) }
    return hovered ? VersoPalette.ink(isDark) : VersoPalette.muted(isDark)
  }

  var body: some View {
    Button(action: action) {
      Group {
        if loading {
          ProgressView().controlSize(.small).scaleEffect(0.75)
        } else {
          Image(systemName: systemImage)
            .font(.system(size: iconSize, weight: .regular))
            .foregroundStyle(iconColor)
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .animation(
              spinning && !reduceMotion ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default,
              value: spinning
            )
        }
      }
      .frame(width: size, height: size)
      .background(
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .fill(hovered && isEnabled ? VersoPalette.sel(isDark).opacity(0.65) : .clear)
      )
      .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    .buttonStyle(.plain)
    .opacity(isEnabled ? 1.0 : 0.38)
    .onHover { hovered = $0 }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: hovered)
    .help(helpText)
    .accessibilityLabel(helpText)
  }
}

// MARK: - 沉浸式悬浮滚动条（强制 overlay 样式，避免外接鼠标/系统设置出现经典灰槽道）

/// 挂在任意 ScrollView / List 内部（如 .background(OverlayScrollEnforcer())），把所在 NSScrollView 强制为 overlay 样式
struct OverlayScrollEnforcer: NSViewRepresentable {
  func makeNSView(context: Context) -> OverlayScrollProbeView { OverlayScrollProbeView() }
  func updateNSView(_ nsView: OverlayScrollProbeView, context: Context) { nsView.apply() }
}

final class OverlayScrollProbeView: NSView {
  private var observer: (any NSObjectProtocol)?

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    apply()
    guard observer == nil else { return }
    observer = NotificationCenter.default.addObserver(
      forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.apply() }
    }
  }

  isolated deinit {
    if let observer { NotificationCenter.default.removeObserver(observer) }
  }

  func apply() {
    var current = superview
    while let v = current {
      if let scroll = v as? NSScrollView {
        if !(scroll.verticalScroller is SlimOverlayScroller) {
          scroll.verticalScroller = SlimOverlayScroller()
        }
        if scroll.scrollerStyle != .overlay { scroll.scrollerStyle = .overlay }
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return
      }
      current = v.superview
    }
  }
}

/// 极简 4pt 悬浮胶囊滚动条：无槽道、无边框、平时自动隐去，滚动或悬停时呈现细条（悬停略微加粗到 5.5pt 便于拖拽）
final class SlimOverlayScroller: NSScroller {
  private var tracking: NSTrackingArea?
  private var isHovered = false

  override class var isCompatibleWithOverlayScrollers: Bool { true }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) {
    isHovered = true
    needsDisplay = true
    super.mouseEntered(with: event)
  }

  override func mouseExited(with event: NSEvent) {
    isHovered = false
    needsDisplay = true
    super.mouseExited(with: event)
  }

  override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
    // 刻意留空：不画任何灰色轨道与边框
  }

  override func drawKnob() {
    let raw = rect(for: .knob)
    guard raw.height > 4 else { return }
    let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let width: CGFloat = isHovered ? 5.5 : 4.0
    let rightInset: CGFloat = 3.0
    let pill = NSRect(
      x: bounds.maxX - rightInset - width,
      y: raw.origin.y + 2,
      width: width,
      height: max(20, raw.height - 4)
    )
    let color = dark
      ? NSColor(srgbRed: 0.93, green: 0.93, blue: 0.95, alpha: isHovered ? 0.42 : 0.24)
      : NSColor(srgbRed: 0.11, green: 0.10, blue: 0.09, alpha: isHovered ? 0.40 : 0.22)
    color.setFill()
    NSBezierPath(roundedRect: pill, xRadius: width / 2, yRadius: width / 2).fill()
  }
}

/// 供 NSTableView / AppKit NSScrollView 使用：始终保持 .overlay + SlimOverlayScroller，不退回系统粗滚动条
final class OverlayNSScrollView: NSScrollView {
  private var styleObserver: (any NSObjectProtocol)?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    configureOverlay()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func configureOverlay() {
    verticalScroller = SlimOverlayScroller()
    scrollerStyle = .overlay
    autohidesScrollers = true
    drawsBackground = false
    styleObserver = NotificationCenter.default.addObserver(
      forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        if self.scrollerStyle != .overlay { self.scrollerStyle = .overlay }
        self.autohidesScrollers = true
      }
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if scrollerStyle != .overlay { scrollerStyle = .overlay }
  }

  isolated deinit {
    if let styleObserver { NotificationCenter.default.removeObserver(styleObserver) }
  }
}

// MARK: - 52pt 无边框顶栏拖拽区（拖空白处移动窗口，双击缩放，按钮照常响应）

struct WindowDragArea: NSViewRepresentable {
  func makeNSView(context: Context) -> WindowDragNSView { WindowDragNSView() }
  func updateNSView(_ nsView: WindowDragNSView, context: Context) {}
}

final class WindowDragNSView: NSView {
  override var mouseDownCanMoveWindow: Bool { true }

  override func mouseDown(with event: NSEvent) {
    if event.clickCount == 2 {
      window?.performZoom(nil)
    } else {
      window?.performDrag(with: event)
    }
  }
}

// MARK: - 1px 发丝列宽分隔条（对齐原版 ColumnResizer：悬停高亮、拖拽调宽、双击恢复默认）

struct ColumnResizer: View {
  @Binding var width: CGFloat
  let minWidth: CGFloat
  let maxWidth: CGFloat
  let defaultWidth: CGFloat
  let storageKey: String

  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent
  @State private var hovered = false
  @State private var dragging = false
  @State private var startWidth: CGFloat?
  /// 本视图压进 NSCursor 栈的调宽光标（最多一个）。拖动时分隔条比鼠标慢一帧，会反复报「移出 / 移入」，
  /// 直接按事件 push / pop 会多压几层，松手后光标一直是调宽样式。
  @State private var cursorPushed = false

  private var isDark: Bool { scheme == .dark }

  /// 悬停或拖动中显示调宽光标；只在状态变化时 push / pop，保证成对
  private func syncCursor() {
    let want = hovered || dragging
    if want, !cursorPushed {
      NSCursor.resizeLeftRight.push()
      cursorPushed = true
    } else if !want, cursorPushed {
      NSCursor.pop()
      cursorPushed = false
    }
  }

  var body: some View {
    ZStack {
      Rectangle()
        .fill(VersoPalette.line(isDark))
        .frame(width: 1)

      Rectangle()
        .fill(
          dragging
            ? accent.color(dark: isDark).opacity(0.45)
            : hovered ? accent.color(dark: isDark).opacity(0.25) : .clear
        )
        .frame(width: 5)
    }
    .frame(width: 1)
    .contentShape(Rectangle().inset(by: -4))
    .onHover { isOver in
      hovered = isOver
      syncCursor()
    }
    .onTapGesture(count: 2) {
      width = defaultWidth
      UserDefaults.standard.set(Double(defaultWidth), forKey: storageKey)
    }
    .gesture(
      DragGesture(minimumDistance: 1, coordinateSpace: .global)
        .onChanged { value in
          if startWidth == nil {
            startWidth = width
            dragging = true
            syncCursor()
          }
          let raw = (startWidth ?? width) + value.translation.width
          width = min(maxWidth, max(minWidth, raw.rounded()))
        }
        .onEnded { value in
          // 拖到最小 / 最大宽度后鼠标已经离开分隔条，拖动中的悬停事件不可靠，按位置重新判断
          let raw = (startWidth ?? width) + value.translation.width
          hovered = abs(raw - width) <= 5
          startWidth = nil
          dragging = false
          syncCursor()
          UserDefaults.standard.set(Double(width), forKey: storageKey)
        }
    )
    .onDisappear {
      hovered = false
      dragging = false
      syncCursor()
    }
    .zIndex(20)
  }
}
