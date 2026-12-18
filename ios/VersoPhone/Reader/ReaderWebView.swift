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

    private weak var popGesture: UIGestureRecognizer?
    private weak var savedPopDelegate: (any UIGestureRecognizerDelegate)?
    private let popDelegate = PopGestureDelegate()

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window != nil, let nav = navigationController, let g = nav.interactivePopGestureRecognizer, popGesture == nil {
        popGesture = g
        savedPopDelegate = g.delegate
        popDelegate.nav = nav
        g.delegate = popDelegate
      } else if window == nil, let g = popGesture {
        g.delegate = savedPopDelegate
        popGesture = nil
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
      guard let insets = window?.safeAreaInsets, insets != lastInsets else { return }
      lastInsets = insets
      onWindowInsets?(insets)
    }
  }
}

/// 导航栏隐藏时也允许右滑返回；栈里只剩根页面时不响应（否则界面会卡住）
private final class PopGestureDelegate: NSObject, UIGestureRecognizerDelegate {
  weak var nav: UINavigationController?

  func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
    (nav?.viewControllers.count ?? 0) > 1
  }
}
