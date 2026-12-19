// 把 ReaderBridge 的 WKWebView 挂进 SwiftUI。外面包一层容器：拿窗口的 safe area（状态栏、Home 条），
// 换算成正文上下留白交给网页（顶栏 / 底栏盖在网页上面，收起时正文不跳）。
// 另外：顶栏收起（导航栏隐藏）时 UIKit 会停掉左边缘右滑返回，容器在窗口上时接管返回手势的 delegate，离开时还原。

import SwiftUI
import UIKit

struct ReaderWebView: UIViewRepresentable {
  let bridge: ReaderBridge
  /// 窗口 safe area 变了（旋转、首次上屏）
  var onWindowInsets: (UIEdgeInsets) -> Void

  func makeUIView(context: Context) -> Container {
    let c = Container(webView: bridge.webView)
    c.onWindowInsets = onWindowInsets
    return c
  }

  func updateUIView(_ view: Container, context: Context) {
    view.onWindowInsets = onWindowInsets
  }

  final class Container: UIView {
    var onWindowInsets: ((UIEdgeInsets) -> Void)?
    private var lastInsets: UIEdgeInsets?

    init(webView: UIView) {
      super.init(frame: .zero)
      webView.translatesAutoresizingMaskIntoConstraints = false
      addSubview(webView)
      NSLayoutConstraint.activate([
        webView.leadingAnchor.constraint(equalTo: leadingAnchor), webView.trailingAnchor.constraint(equalTo: trailingAnchor),
        webView.topAnchor.constraint(equalTo: topAnchor), webView.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var attachedNavKey: ObjectIdentifier?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      let owner = ObjectIdentifier(self)
      if window != nil, let nav = navigationController {
        let key = ObjectIdentifier(nav)
        if attachedNavKey != key {
          if let old = attachedNavKey { PopGestureRegistry.shared.detach(owner: owner, navKey: old) }
          PopGestureRegistry.shared.attach(owner: owner, nav: nav)
          attachedNavKey = key
        }
      } else if window == nil, let key = attachedNavKey {
        PopGestureRegistry.shared.detach(owner: owner, navKey: key)
        attachedNavKey = nil
      }
    }

    private var navigationController: UINavigationController? {
      var r: UIResponder? = self
      while let next = r?.next {
        if let vc = next as? UIViewController, let nav = vc.navigationController { return nav }
        r = next
      }
      return nil
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      reportInsetsIfNeeded()
    }

    override func safeAreaInsetsDidChange() {
      super.safeAreaInsetsDidChange()
      reportInsetsIfNeeded()
    }

    private func reportInsetsIfNeeded() {
      guard let insets = window?.safeAreaInsets, insets != lastInsets else { return }
      lastInsets = insets
      onWindowInsets?(insets)
    }
  }
}

/// 按 UINavigationController 保存一次原始代理（非 PopGestureDelegate），避免多阅读页转场重叠时链式覆盖；
/// 仅在最后一个阅读页离开窗口且手势代理仍是本代理时还原。
@MainActor
final class PopGestureRegistry {
  static let shared = PopGestureRegistry()

  private final class Entry {
    weak var nav: UINavigationController?
    weak var gesture: UIGestureRecognizer?
    weak var originalDelegate: (any UIGestureRecognizerDelegate)?
    let delegate: PopGestureDelegate
    var owners: Set<ObjectIdentifier> = []

    init(nav: UINavigationController, gesture: UIGestureRecognizer, originalDelegate: (any UIGestureRecognizerDelegate)?) {
      self.nav = nav
      self.gesture = gesture
      self.originalDelegate = originalDelegate
      self.delegate = PopGestureDelegate(nav: nav)
    }
  }

  private var entries: [ObjectIdentifier: Entry] = [:]

  func attach(owner: ObjectIdentifier, nav: UINavigationController) {
    entries = entries.filter { $0.value.nav != nil }
    guard let g = nav.interactivePopGestureRecognizer else { return }
    let key = ObjectIdentifier(nav)
    let entry: Entry
    if let existing = entries[key], existing.nav === nav, existing.gesture === g {
      entry = existing
    } else {
      let orig = (g.delegate is PopGestureDelegate) ? nil : g.delegate
      entry = Entry(nav: nav, gesture: g, originalDelegate: orig)
      entries[key] = entry
    }
    entry.owners.insert(owner)
    if g.delegate !== entry.delegate {
      g.delegate = entry.delegate
    }
  }

  func detach(owner: ObjectIdentifier, navKey: ObjectIdentifier) {
    guard let entry = entries[navKey] else { return }
    entry.owners.remove(owner)
    guard entry.owners.isEmpty else { return }
    entries.removeValue(forKey: navKey)
    if let g = entry.gesture, g.delegate === entry.delegate {
      g.delegate = entry.originalDelegate
    }
  }
}

/// 导航栏隐藏时也允许右滑返回；栈里只剩根页面或正在转场时不响应（否则导航栈可能卡死）
@MainActor
final class PopGestureDelegate: NSObject, UIGestureRecognizerDelegate {
  weak var nav: UINavigationController?

  init(nav: UINavigationController) { self.nav = nav }

  func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
    guard let nav else { return false }
    return nav.viewControllers.count > 1 && nav.transitionCoordinator == nil
  }
}
