import SwiftUI
import WebKit

/// 把单例 WKWebView 放进 SwiftUI。WebView 由 ReaderBridge 持有，视图重建时不会重新加载页面。
struct ReaderWebView: NSViewRepresentable {
  let bridge: ReaderBridge
  func makeNSView(context: Context) -> WKWebView { bridge.webView }
  func updateNSView(_ nsView: WKWebView, context: Context) {}
}
