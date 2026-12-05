// 阅读页桥接（契约 §4）：整个生命周期只有一个 WKWebView，只加载一次本地 reader-shell.html，
// 换文章时调用 VersoReader.loadArticle，不重新加载页面。

import AppKit
import VersoModels
import WebKit

enum ReadMode: String, CaseIterable, Identifiable {
  case bilingual, zh, original
  var id: String { rawValue }
  var label: String {
    switch self {
    case .bilingual: "对照"
    case .zh: "译文"
    case .original: "原文"
    }
  }
}

@MainActor
final class ReaderBridge: NSObject {
  let webView: WKWebView
  private(set) var isReady = false
  private var readyWaiters: [CheckedContinuation<Void, Never>] = []
  var onRetryBlock: ((String) -> Void)?

  override init() {
    let config = WKWebViewConfiguration()
    config.setURLSchemeHandler(ReaderSchemeHandler(), forURLScheme: ReaderSchemeHandler.scheme)
    config.websiteDataStore = .nonPersistent()
    let controller = WKUserContentController()
    config.userContentController = controller
    webView = WKWebView(frame: .zero, configuration: config)
    super.init()
    controller.add(WeakMessageHandler(self), name: "verso")
    webView.navigationDelegate = self
    webView.setValue(false, forKey: "drawsBackground")
    #if DEBUG
      webView.isInspectable = true
    #endif
    webView.load(URLRequest(url: ReaderSchemeHandler.shellURL))
  }

  func waitUntilReady() async {
    if isReady { return }
    await withCheckedContinuation { readyWaiters.append($0) }
  }

  // MARK: - Swift → JS

  @discardableResult
  func call(_ js: String, _ args: [String: Any] = [:]) async -> Any? {
    await waitUntilReady()
    do {
      return try await webView.callAsyncJavaScript(js, arguments: args, contentWorld: .page)
    } catch {
      Log.error("阅读页 JS 出错：\(error.localizedDescription)")
      return nil
    }
  }

  /// 入参都转成 JSON 字符串传进去，JS 里再 JSON.parse（callAsyncJavaScript 只收 plist 类型）
  static func json(_ value: some Encodable) -> String {
    (try? String(decoding: JSONEncoder().encode(value), as: UTF8.self)) ?? "null"
  }

  struct LoadPayload: Encodable {
    var articleId: Int64
    var segmentedHtml: String
    var blocks: [String: BlockView]
    var running: Bool
    var mode: String
    var lang: String
  }

  func loadArticle(_ p: LoadPayload) async {
    await call("return VersoReader.loadArticle(JSON.parse(p))", ["p": Self.json(p)])
  }

  func applyBlock(_ id: String, _ block: BlockView, running: Bool) async {
    await call("VersoReader.applyBlock(id, JSON.parse(b), r)", ["id": id, "b": Self.json(block), "r": running])
  }

  /// 一次 JS 调用里对多段依次调用 applyBlock（契约里的同一个函数，只是少几次跨进程往返）
  func applyBlocks(_ blocks: [String: BlockView], running: Bool) async {
    await call("const m = JSON.parse(b); for (const id in m) VersoReader.applyBlock(id, m[id], r)", ["b": Self.json(blocks), "r": running])
  }

  func setRunning(_ running: Bool) async { await call("VersoReader.setRunning(r)", ["r": running]) }

  struct ModeShift {
    var shift: Double
    var anchorId: String
    /// 页面变短、滚动被底部顶住，无法补偿
    var clampedAtBottom: Bool
  }

  /// 切换前后锚点段落在视口里的位移（像素），用来验证「切换时滚动位置不动」
  func setMode(_ mode: ReadMode) async -> ModeShift? {
    let js = """
      const a = VersoReader.anchor(); VersoReader.setMode(m);
      if (!a) return null; const b = VersoReader.anchorTopOf(a.id); if (b === null) return null;
      const max = document.documentElement.scrollHeight - window.innerHeight;
      return { shift: b - a.top, id: a.id, clamped: window.scrollY >= max - 1 }
      """
    guard let r = await call(js, ["m": mode.rawValue]) as? [String: Any], let shift = r["shift"] as? Double else { return nil }
    return ModeShift(shift: shift, anchorId: r["id"] as? String ?? "", clampedAtBottom: (r["clamped"] as? Bool) ?? false)
  }

  func visibleBlockIds() async -> [String] {
    (await call("return VersoReader.visibleBlockIds()") as? [String]) ?? []
  }

  func setPrintMode(_ on: Bool) async { await call("VersoReader.setPrintMode(o)", ["o": on]) }

  // MARK: - 导出 PDF（浅色）

  func exportPDF(to url: URL) async throws {
    let previous = webView.appearance
    webView.appearance = NSAppearance(named: .aqua)
    await setPrintMode(true)
    defer {
      webView.appearance = previous
      Task { await setPrintMode(false) }
    }
    try await Task.sleep(for: .milliseconds(150))
    let data = try await webView.pdf(configuration: WKPDFConfiguration())
    try data.write(to: url)
  }

  fileprivate func handle(_ body: Any) {
    guard let msg = body as? [String: Any], let type = msg["type"] as? String else { return }
    switch type {
    case "ready":
      Log.info("阅读页 ready")
      isReady = true
      readyWaiters.forEach { $0.resume() }
      readyWaiters.removeAll()
    case "openLink":
      if let s = msg["url"] as? String, let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased()) {
        NSWorkspace.shared.open(u)
      }
    case "retryBlock":
      if let id = msg["blockId"] as? String { onRetryBlock?(id) }
    case "openImage":
      Log.info("openImage（S2 实现原生查看层）：\(msg["src"] as? String ?? "")")
    default: break
    }
  }
}

extension ReaderBridge: WKNavigationDelegate {
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { Log.info("阅读页加载完成：\(webView.url?.absoluteString ?? "")") }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { Log.error("阅读页加载失败：\(error)") }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
    Log.error("阅读页加载失败：\(error)")
  }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    Log.error("阅读页内容进程退出，重新加载")
    isReady = false
    webView.load(URLRequest(url: ReaderSchemeHandler.shellURL))
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    guard let url = action.request.url else { return .cancel }
    if url.scheme == ReaderSchemeHandler.scheme { return .allow }
    if ["http", "https"].contains(url.scheme?.lowercased()), action.navigationType == .linkActivated {
      NSWorkspace.shared.open(url)
    }
    return .cancel
  }
}

/// WKUserContentController 会强引用 handler，用弱引用避免循环
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
  weak var bridge: ReaderBridge?
  init(_ bridge: ReaderBridge) { self.bridge = bridge }
  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    bridge?.handle(message.body)
  }
}
