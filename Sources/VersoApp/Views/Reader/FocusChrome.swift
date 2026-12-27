// 专注模式浮在正文上的东西：鼠标移到顶部才出现的工具栏、底部 2pt 阅读进度线、前几次的提示、翻译横幅；以及红绿灯的收放。
// 都是叠加层，不占正文的位置，出现、收起时正文不动。

import AppKit
import SwiftUI
import VersoModels

struct FocusChrome: ViewModifier {
  let app: AppStore
  @Environment(\.versoReduceMotion) private var reduceMotion

  private var focus: FocusStore { app.focus }

  func body(content: Content) -> some View {
    // 动画只挂在叠加层上：挂到 content 上会连正文的宽高一起做动画，每一帧都重新换行
    content
      .overlay(alignment: .bottom) {
        ZStack { if focus.isActive { FocusBottom(app: app) } }
          .animation(reduceMotion ? nil : .easeOut(duration: 0.4), value: focus.hintVisible)
      }
      .overlay(alignment: .top) {
        ZStack { if focus.barVisible { FocusBar(app: app).transition(.opacity) } }
          .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: focus.barVisible)
      }
      .background { if focus.isActive { FocusBarTriggers(focus: focus) } }
  }
}

/// 红绿灯的位置 · 退出专注 · 来源图标、标题、百分比 · 平时顶栏里的那些按钮
private struct FocusBar: View {
  let app: AppStore
  @Environment(\.colorScheme) private var scheme
  @FocusState private var exitFocused: Bool

  var body: some View {
    let isDark = scheme == .dark
    HStack(spacing: 14) {
      Button { app.focus.exit() } label: {
        HStack(spacing: 6) {
          Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: 11.5))
          Text("退出专注")
        }
      }
      .buttonStyle(.verso(.secondary, size: .sm))
      .focused($exitFocused)
      .help("退出专注" + app.settings.shortcutHint(.toggleFocus))
      .fixedSize()
      if let a = app.reader.article {
        ReaderTitleLabel(reader: app.reader)
        ReaderToolbarItems(app: app, article: a)
      } else {
        Spacer()
      }
    }
    .padding(.leading, 82)
    .padding(.trailing, 14)
    .frame(height: 52)
    .background(WindowDragArea())
    .background(VersoPalette.bg(isDark))
    .overlay(alignment: .bottom) {
      ZStack(alignment: .bottom) {
        Rectangle().fill(VersoPalette.line(isDark)).frame(height: 1)
        TranslationProgressBar(reader: app.reader)
      }
    }
    .onAppear { exitFocused = app.focus.barPinned }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("专注阅读工具栏")
  }
}

private struct FocusBottom: View {
  let app: AppStore
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let isDark = scheme == .dark
    VStack(spacing: 0) {
      // 有提示条时让给它，两个不叠在一起
      if app.focus.hintVisible, app.toast == nil {
        Text("按 \(app.settings.shortcutKey(.toggleFocus).uppercased()) 或 Esc 退出，鼠标移到顶部显示工具栏")
          .font(.system(size: 13))
          .foregroundStyle(VersoPalette.bg(isDark))
          .padding(.horizontal, 16)
          .padding(.vertical, 9)
          .background(VersoPalette.ink(isDark), in: Capsule())
          .padding(.bottom, 26)
          .allowsHitTesting(false)
          .transition(.opacity)
      }
      if let banner = app.reader.banner, app.reader.article != nil {
        Rectangle().fill(VersoPalette.line(isDark)).frame(height: 1)
        TranslationBanner(reader: app.reader, error: banner)
      }
      progressLine(accent.color(dark: isDark))
    }
  }

  private func progressLine(_ color: Color) -> some View {
    let percent = app.reader.article == nil ? 0 : app.reader.scrollPercent
    return GeometryReader { geo in
      Rectangle().fill(color).frame(width: geo.size.width * CGFloat(percent) / 100)
    }
    .frame(height: 2)
    .allowsHitTesting(false)
    .accessibilityElement()
    .accessibilityLabel("阅读进度")
    .accessibilityValue("\(percent)%")
  }
}

/// 工具栏何时出现、何时不能收：鼠标、菜单、挂在窗口上的面板、旁白
private struct FocusBarTriggers: View {
  let focus: FocusStore

  var body: some View {
    EdgeMouseTracker { top, _, _ in focus.mouseMoved(fromTop: top) }
      .modifier(FocusPopupWatcher(focus: focus))
      .onReceive(NSWorkspace.shared.publisher(for: \.isVoiceOverEnabled)) { focus.voiceOverChanged($0) }
  }
}

/// 菜单、面板开着时工具栏不收
struct FocusPopupWatcher: ViewModifier {
  let focus: FocusStore

  func body(content: Content) -> some View {
    let center = NotificationCenter.default
    content
      .onReceive(center.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in focus.popupChanged(open: true) }
      .onReceive(center.publisher(for: NSMenu.didEndTrackingNotification)) { _ in focus.popupChanged(open: false) }
      .onReceive(center.publisher(for: NSWindow.willBeginSheetNotification)) { _ in focus.popupChanged(open: true) }
      .onReceive(center.publisher(for: NSWindow.didEndSheetNotification)) { _ in focus.popupChanged(open: false) }
  }
}

/// 垫在正文后面，只看鼠标在哪（离顶、离底、离左右近的那边多远；nil = 移出去了），不接点击
struct EdgeMouseTracker: NSViewRepresentable {
  let onMove: (_ fromTop: CGFloat?, _ fromBottom: CGFloat?, _ fromSide: CGFloat?) -> Void

  func makeNSView(context: Context) -> TrackingView { TrackingView() }
  func updateNSView(_ nsView: TrackingView, context: Context) { nsView.onMove = onMove }

  final class TrackingView: NSView {
    var onMove: (CGFloat?, CGFloat?, CGFloat?) -> Void = { _, _, _ in }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      trackingAreas.forEach(removeTrackingArea)
      addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { report(event) }
    override func mouseMoved(with event: NSEvent) { report(event) }
    override func mouseExited(with event: NSEvent) {
      // 系统全屏时鼠标顶到最上面，菜单栏和标题栏会盖下来、鼠标就算移出去了：工具栏留着
      if window?.styleMask.contains(.fullScreen) == true, fromTop(event) <= FocusStore.revealZone { return }
      onMove(nil, nil, nil)
    }

    private func report(_ event: NSEvent) {
      let top = fromTop(event)
      let x = convert(event.locationInWindow, from: nil).x
      onMove(top, bounds.height - top, min(x, bounds.width - x))
    }
    private func fromTop(_ event: NSEvent) -> CGFloat { bounds.height - convert(event.locationInWindow, from: nil).y }
  }
}

/// 专注时红绿灯跟着工具栏收放。只调透明度：藏掉（isHidden）的话 ⌘W、⌘M 会失灵
struct FocusTrafficLights: ViewModifier {
  let hidden: Bool

  func body(content: Content) -> some View {
    content
      .onChange(of: hidden) { apply() }
      // 进出系统全屏时标题栏会重建
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in apply() }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in apply() }
  }

  private func apply() {
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      KeyboardShortcuts.shared.mainWindow?.standardWindowButton(kind)?.alphaValue = hidden ? 0 : 1
    }
  }
}
