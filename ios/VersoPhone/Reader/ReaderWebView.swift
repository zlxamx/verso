// 把 ReaderBridge 的 WKWebView 挂进 SwiftUI。外面包一层容器：拿窗口的 safe area（状态栏、Home 条），
// 换算成正文上下留白交给网页（顶栏 / 底栏盖在网页上面，收起时正文不跳）。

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

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let insets = window?.safeAreaInsets, insets != lastInsets else { return }
      lastInsets = insets
      onWindowInsets?(insets)
    }
  }
}
