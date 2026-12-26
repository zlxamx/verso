// 专注模式：收起侧栏、列表、顶栏和红绿灯，只剩正文。这里管进出、Esc 的先后、工具栏何时出现、前几次的提示。
// 只在内存里，重新打开 App 时总是平时的样子；侧栏的收起 / 展开不动，退出后自然是原来那样。

// 文章用 AppStore.focus；图书阅读视图每本书自己有一个。各自的不同（能不能进、Esc 先关什么）在 FocusHost 里。

import AppKit

@MainActor
protocol FocusHost: AnyObject {
  /// 现在能不能进；不能进时自己提示
  func canEnterFocus() -> Bool
  /// 刚改完状态，界面还没重排：先通知网页
  func focusChanged(_ on: Bool)
  /// Esc 先关打开着的东西
  func escapeInFocus() -> FocusEscape
}

enum FocusEscape {
  /// 关掉了一样
  case closed
  /// 有东西开着，但它自己接 Esc
  case leaveIt
  case nothingOpen
}

@MainActor
@Observable
final class FocusStore {
  weak var host: (any FocusHost)?
  private(set) var isActive = false
  /// 浮在正文上方的工具栏正显示着
  private(set) var barVisible = false
  /// 用 Tab 叫出来的：键盘焦点在工具栏里，鼠标不在也不收
  private(set) var barPinned = false
  /// 「按 F 或 Esc 退出…」
  private(set) var hintVisible = false

  @ObservationIgnored var defaults = UserDefaults.standard
  @ObservationIgnored private var hintTask: Task<Void, Never>?
  @ObservationIgnored private var mouseNearTop = false
  /// 菜单、确认框、面板开着
  @ObservationIgnored private var popupOpen = false
  /// 旁白打开时工具栏一直显示，否则旁白用户够不着
  @ObservationIgnored private var voiceOver = false

  static let hintKey = "verso.focusHintCount"
  static let hintTimes = 3
  static let needArticle = "先打开一篇文章，再进入专注阅读"
  /// 鼠标离窗口顶多近算「移到顶部」；出来以后，离开工具栏（52pt）一点才收
  static let revealZone: CGFloat = 24
  static let keepZone: CGFloat = 60

  // MARK: - 进入、退出

  func toggle() { isActive ? exit() : enter() }

  func enter() {
    guard !isActive, let host, host.canEnterFocus() else { return }
    isActive = true
    host.focusChanged(true)
    showHint()
  }

  func exit() {
    guard isActive else { return }
    isActive = false
    barPinned = false
    mouseNearTop = false
    // 结束的通知可能要等退出之后才来，那时已经没人听了
    popupOpen = false
    hintTask?.cancel()
    hintVisible = false
    updateBar()
    host?.focusChanged(false)
  }

  /// Esc：先收起打开着的东西，再按才退出。返回 false = 没有归这里管的，按键照常往下传
  /// （大图、弹窗在自己的窗口里接 Esc；划词浮层和高亮面板有自己的按键监视器）
  func escape() -> Bool {
    guard isActive, let host else { return false }
    switch host.escapeInFocus() {
    case .leaveIt: return false
    case .closed: break
    case .nothingOpen:
      if barPinned {
        barPinned = false
        updateBar()
      } else {
        exit()
      }
    }
    return true
  }

  // MARK: - 工具栏

  /// 鼠标在正文栏里移动：离窗口顶多远；nil = 移出去了
  func mouseMoved(fromTop y: CGFloat?) {
    mouseNearTop = y.map { $0 <= (barVisible ? Self.keepZone : Self.revealZone) } ?? false
    if y != nil { barPinned = false }
    updateBar()
  }

  /// Tab：键盘用户叫出工具栏
  func pinBar() {
    barPinned = isActive
    updateBar()
  }

  func popupChanged(open: Bool) {
    popupOpen = open
    updateBar()
  }

  func voiceOverChanged(_ on: Bool) {
    voiceOver = on
    updateBar()
  }

  private func updateBar() {
    let show = isActive && (mouseNearTop || barPinned || voiceOver || (barVisible && popupOpen))
    if barVisible != show { barVisible = show }
  }

  // MARK: - 提示

  private func showHint() {
    let shown = defaults.integer(forKey: Self.hintKey)
    guard shown < Self.hintTimes else { return }
    defaults.set(shown + 1, forKey: Self.hintKey)
    hintVisible = true
    hintTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(4))
      if !Task.isCancelled { self?.hintVisible = false }
    }
  }
}

// MARK: - 读文章时

extension AppStore: FocusHost {
  func canEnterFocus() -> Bool {
    guard selection.scope != nil else { return false }
    guard reader.article != nil || reader.loadingId != nil else {
      show(FocusStore.needArticle)
      return false
    }
    if toast?.message == FocusStore.needArticle { dismissToast() }
    // 速览里选中的文章已经在后台打开了，露出正文栏就行
    skimMode = false
    return true
  }

  func focusChanged(_ on: Bool) { reader.focusChanged(on) }

  func escapeInFocus() -> FocusEscape {
    if readerNotes.hasOverlay { return .leaveIt }
    guard articleNotes.isOpen else { return .nothingOpen }
    articleNotes.close()
    return .closed
  }
}
