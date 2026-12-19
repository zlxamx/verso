// 阅读页桥接（契约 §4）：iOS 版，移植自 Mac 的 Sources/VersoApp/Reader/ReaderBridge.swift。
// 一个阅读页一个 WKWebView，只加载一次 reader-shell.html（自定义 scheme，坑 6），换文章调用 VersoReader.loadArticle。
// 与 Mac 的差别：
// - 用户脚本在页面末尾挂上 reader-phone.css（手机版式：译文不带左竖线、正文 17 / 译文 15.5 等），共享的 reader.css / reader-bridge.js 不改；
// - 滚动方向由 Swift 观察 scrollView.contentOffset 得到（顶栏 / 底栏自动收起），不经过 JS；
// - 链接用 UIApplication 打开。

import UIKit
import VersoModels
import VersoStorage
import WebKit

@MainActor
final class ReaderBridge: NSObject {
  let webView: WKWebView
  private(set) var isReady = false
  private var readyWaiters: [(id: UUID, cont: CheckedContinuation<Bool, Never>)] = []
  var hasReadyWaiters: Bool { !readyWaiters.isEmpty }
  private var invalidated = false
  private var needsTerminationRecovery = false
  private var lastAppearance: Appearance?
  private var lastInsets: (top: Double, bottom: Double)?
  private var offsetObservation: NSKeyValueObservation?
  var onMessage: ((Message) -> Void)?
  /// 正文滚动：y = contentOffset.y；userDriven = 手指在拖或松手后的惯性（切模式对齐、滚到摘录这类程序滚动为 false）
  var onScroll: ((_ y: Double, _ userDriven: Bool) -> Void)?
  /// WebContent 进程被系统回收并重新加载完成（ready）后触发，由调用方重放文章、外观、留白与高亮
  var onProcessTerminated: (() -> Void)?

  /// JS → Swift（§4.2）
  enum Message: Equatable {
    case openLink(URL)
    case openImage(src: String, srcset: String, linkHref: String?)
    case retryBlock(String)
    case openFeed(Int64)
    case fetchFullText
    case openAudio
    /// 点了文末的「下一篇」
    case openNext
    case scrollProgress(sticky: Bool, percent: Int)
    /// 选区稳定（JS 防抖约 150ms）或滚动停下后上报。负载里是完整锚点（哪一段、哪一侧、文字范围），M4 存摘录直接用这份
    case selectionChanged(Selection)
    /// 选区收起、开始滚动、换文章
    case selectionCleared
    /// 点了已有高亮（链接里的高亮按链接处理）
    case highlightClicked(excerptId: Int64, rect: Rect)
  }

  /// 视口 CSS 像素（WKWebView 左上角为原点；手机上 1 CSS 像素 = 1 pt）
  struct Rect: Codable, Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
  }

  /// JS `selectionChanged` 的负载（与 Mac 相同）。偏移是「段落原文纯文本」里的 UTF-16 下标（跳过译文、空白折叠）。
  /// 划在原文上：side = original，quoteText 非空，quoteTranslated 是覆盖段落的译文（没译则空）；
  /// 只划在译文上：side = translation，quoteTranslated 是选中的译文，quoteText 是起止段落的整段原文（找不到原文时为空串、偏移为空）。
  struct Selection: Codable, Equatable {
    var rect: Rect
    var quoteText: String
    var quoteTranslated: String?
    var startBlockId: String?
    var startOffset: Int?
    var endBlockId: String?
    var endOffset: Int?
    var prefixText: String
    var suffixText: String
    /// original | translation（旧版脚本没有这个字段时按原文）
    var side: String? = nil

    var quoteSide: QuoteSide { side.flatMap(QuoteSide.init(rawValue:)) ?? .original }
  }

  /// `VersoReader.setHighlights` 的一项：段落用当前的 data-block-id（由 BlockHashMap 从 hash 换算，可为空）
  struct Highlight: Codable, Equatable {
    var excerptId: Int64
    /// yellow | green | blue | pink，其他值按 yellow 画
    var color: String
    var hasNote: Bool
    var quoteText: String
    var prefixText: String
    var suffixText: String
    var startBlockId: String?
    var startOffset: Int?
    var endBlockId: String?
    var endOffset: Int?
    var quoteTranslated: String? = nil
    var side: String = QuoteSide.original.rawValue
  }

  /// 文章头部：由 reader-bridge.js 用 textContent 生成，不经过 HTML 拼接
  struct Header: Encodable, Equatable {
    var title: String
    var titleZh: String?
    var url: String?
    var feedId: Int64?
    var feedTitle: String?
    var feedIcon: String?
    var author: String?
    var dateText: String
    var dateTitle: String
    var readingText: String
    var summaryOnly: Bool
    var audioUrl: String?
    var audioDuration: String?
  }

  struct LoadPayload: Encodable {
    var articleId: Int64
    var segmentedHtml: String
    var blocks: [String: BlockView]
    var running: Bool
    var mode: String
    var lang: String
    var header: Header?
  }

  struct Appearance: Encodable, Equatable {
    var font: String
    var fontSize: Int
    var lineHeight: String
    var accent: String
    /// 手机上恒为 false：译文不用引用格式（设计稿已定）
    var quoteStyle: Bool
    var scheme: String
    var reduceMotion: Bool
  }

  /// 页面解析完后挂上手机样式表（CSP 的 style-src 'self' 允许同源 link）。用户脚本不受页面 CSP 的 script-src 限制
  static let phoneStyleScript = """
    (function () {
      var l = document.createElement('link');
      l.rel = 'stylesheet';
      l.href = '\(ReaderSchemeHandler.phoneStyle)';
      document.head.appendChild(l);
      document.documentElement.classList.add('verso-phone');
    })();
    """

  override init() {
    let config = WKWebViewConfiguration()
    config.setURLSchemeHandler(ReaderSchemeHandler(), forURLScheme: ReaderSchemeHandler.scheme)
    config.websiteDataStore = .nonPersistent()
    config.dataDetectorTypes = []
    let controller = WKUserContentController()
    controller.addUserScript(WKUserScript(source: Self.phoneStyleScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    config.userContentController = controller
    webView = WKWebView(frame: .zero, configuration: config)
    super.init()
    controller.add(WeakMessageHandler(self), name: "verso")
    webView.navigationDelegate = self
    webView.isOpaque = false
    webView.backgroundColor = .clear
    webView.scrollView.backgroundColor = .clear
    // 顶栏 / 底栏收起时 safe area 会变，自动 inset 会让正文跳一下；改由 reader-phone.css 的上下留白（--phone-top / --phone-bottom）
    webView.scrollView.contentInsetAdjustmentBehavior = .never
    webView.allowsLinkPreview = false
    #if DEBUG
      webView.isInspectable = true
    #endif
    offsetObservation = webView.scrollView.observe(\.contentOffset, options: [.new]) { [weak self] sv, _ in
      let y = Double(sv.contentOffset.y)
      let user = sv.isDragging || sv.isDecelerating
      MainActor.assumeIsolated { self?.onScroll?(y, user) }
    }
    webView.load(URLRequest(url: ReaderSchemeHandler.shellURL))
  }

  @discardableResult
  func waitUntilReady() async -> Bool {
    if invalidated { return false }
    if isReady { return true }
    if Task.isCancelled { return false }
    let id = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { cont in
        if invalidated || Task.isCancelled {
          cont.resume(returning: false)
        } else if isReady {
          cont.resume(returning: true)
        } else {
          readyWaiters.append((id, cont))
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        self?.cancelReadyWaiter(id)
      }
    }
  }

  /// 离开阅读页时调用：唤醒所有等待 ready 的续体并停止加载，避免 continuation 泄漏
  func invalidate() {
    invalidated = true
    isReady = false
    needsTerminationRecovery = false
    offsetObservation?.invalidate()
    offsetObservation = nil
    webView.stopLoading()
    resumeReadyWaiters(ready: false)
  }

  private func cancelReadyWaiter(_ id: UUID) {
    guard let idx = readyWaiters.firstIndex(where: { $0.id == id }) else { return }
    let waiter = readyWaiters.remove(at: idx)
    waiter.cont.resume(returning: false)
  }

  private func resumeReadyWaiters(ready: Bool) {
    guard !readyWaiters.isEmpty else { return }
    let waiters = readyWaiters
    readyWaiters.removeAll()
    for w in waiters { w.cont.resume(returning: ready) }
  }

  // MARK: - Swift → JS

  @discardableResult
  func call(_ js: String, _ args: [String: Any] = [:]) async -> Any? {
    guard await waitUntilReady() else { return nil }
    do {
      return try await webView.callAsyncJavaScript(js, arguments: args, contentWorld: .page)
    } catch {
      VersoLog.error("reader", "阅读页 JS 出错：\(error.localizedDescription)")
      return nil
    }
  }

  /// 入参都转成 JSON 字符串传进去，JS 里再 JSON.parse（callAsyncJavaScript 只收 plist 类型，坑 7）
  static func json(_ value: some Encodable) -> String {
    (try? String(decoding: JSONEncoder().encode(value), as: UTF8.self)) ?? "null"
  }

  func loadArticle(_ p: LoadPayload) async {
    await call("return VersoReader.loadArticle(JSON.parse(p))", ["p": Self.json(p)])
  }

  /// 文末的「下一篇」（只有手机有，样式在 reader-phone.css）；nil = 已经是最后一篇。重复调用会替换
  func setNext(_ next: NextArticle?) async {
    await call(
      """
      var n = JSON.parse(p)
      var old = document.getElementById('verso-next')
      if (old) old.remove()
      function line(cls, text) {
        var el = document.createElement('span')
        el.className = cls
        el.textContent = text
        return el
      }
      var box = document.createElement(n ? 'button' : 'p')
      box.id = 'verso-next'
      if (n) {
        box.appendChild(line('verso-next-label', n.feedTitle ? '下一篇 · ' + n.feedTitle : '下一篇'))
        box.appendChild(line('verso-next-title', n.title))
        if (n.titleZh) box.appendChild(line('verso-next-zh', n.titleZh))
        box.addEventListener('click', function () {
          window.webkit.messageHandlers.verso.postMessage({ type: 'openNext' })
        })
      } else {
        box.textContent = '已经是最后一篇'
      }
      document.getElementById('verso-page').appendChild(box)
      """, ["p": Self.json(next)])
  }

  func applyBlock(_ id: String, _ block: BlockView, running: Bool) async {
    await call("VersoReader.applyBlock(id, JSON.parse(b), r)", ["id": id, "b": Self.json(block), "r": running])
  }

  func setRunning(_ running: Bool) async { await call("VersoReader.setRunning(r)", ["r": running]) }

  func setTitleZh(_ text: String?) async { await call("VersoReader.setTitleZh(t)", ["t": text ?? ""]) }

  /// 切模式：JS 按视口顶部第一段对齐，阅读位置不变；返回对齐用的段落 id
  @discardableResult
  func setMode(_ mode: String) async -> String? {
    await call("return VersoReader.setMode(m)", ["m": mode]) as? String
  }

  func setAppearance(_ a: Appearance) async {
    guard a != lastAppearance else { return }
    lastAppearance = a
    guard await waitUntilReady() else {
      if lastAppearance == a { lastAppearance = nil }
      return
    }
    await call("VersoReader.setAppearance(JSON.parse(a))", ["a": Self.json(a)])
  }

  /// 正文上下留白（pt）：顶栏 / 底栏的最大高度，收起时内容可以滚到栏下面
  func setInsets(top: Double, bottom: Double) async {
    lastInsets = (top, bottom)
    await call(
      "var s = document.documentElement.style; s.setProperty('--phone-top', t + 'px'); s.setProperty('--phone-bottom', b + 'px')",
      ["t": top, "b": bottom])
  }

  /// WebContent 进程重建后重放最近一次留白
  func reapplyInsets() async {
    guard let insets = lastInsets else { return }
    await setInsets(top: insets.top, bottom: insets.bottom)
  }

  func visibleBlockIds() async -> [String] {
    (await call("return VersoReader.visibleBlockIds()") as? [String]) ?? []
  }

  /// 画高亮（重复调用先清掉旧的）；返回本文里找不到原句的 excerptId
  func setHighlights(_ items: [Highlight]) async -> [Int64] {
    let r = await call("return VersoReader.setHighlights(JSON.parse(h))", ["h": Self.json(items)])
    return (r as? [Any])?.compactMap { ($0 as? NSNumber)?.int64Value } ?? []
  }

  /// 滚到某条摘录并短暂脉冲；只有段落锚点时滚到该段。本文里找不到返回 false
  func scrollToHighlight(_ excerptId: Int64) async -> Bool {
    (await call("return VersoReader.scrollToHighlight(i)", ["i": NSNumber(value: excerptId)]) as? Bool) ?? false
  }

  /// 清掉网页里的选区（M4 保存摘录后调用；JS 不再发 selectionCleared）
  func clearSelection() async { await call("VersoReader.clearSelection()") }

  static func decodeMessage<T: Decodable>(_ msg: [String: Any], as type: T.Type) -> T? {
    guard JSONSerialization.isValidJSONObject(msg), let data = try? JSONSerialization.data(withJSONObject: msg) else { return nil }
    return try? JSONDecoder().decode(T.self, from: data)
  }

  /// JS 消息 → Message（ready 在 handle 里单独处理）。拆出来是为了单测
  static func parse(_ body: Any) -> Message? {
    guard let msg = body as? [String: Any], let type = msg["type"] as? String else { return nil }
    switch type {
    case "openLink":
      guard let s = msg["url"] as? String, let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased()) else { return nil }
      return .openLink(u)
    case "retryBlock":
      return (msg["blockId"] as? String).map { .retryBlock($0) }
    case "openImage":
      guard let src = msg["src"] as? String else { return nil }
      return .openImage(src: src, srcset: msg["srcset"] as? String ?? "", linkHref: msg["linkHref"] as? String)
    case "openFeed":
      return ((msg["feedId"] as? NSNumber)?.int64Value).map { .openFeed($0) }
    case "fetchFullText":
      return .fetchFullText
    case "openAudio":
      return .openAudio
    case "openNext":
      return .openNext
    case "scrollProgress":
      return .scrollProgress(sticky: (msg["sticky"] as? Bool) ?? false, percent: (msg["percent"] as? NSNumber)?.intValue ?? 0)
    case "selectionChanged":
      return decodeMessage(msg, as: Selection.self).map { .selectionChanged($0) }
    case "selectionCleared":
      return .selectionCleared
    case "highlightClicked":
      struct Click: Decodable {
        var excerptId: Int64
        var rect: Rect
      }
      return decodeMessage(msg, as: Click.self).map { .highlightClicked(excerptId: $0.excerptId, rect: $0.rect) }
    default:
      return nil
    }
  }

  fileprivate func handle(_ body: Any) {
    if let msg = body as? [String: Any], msg["type"] as? String == "ready" {
      guard !invalidated else { return }
      isReady = true
      resumeReadyWaiters(ready: true)
      if needsTerminationRecovery {
        needsTerminationRecovery = false
        onProcessTerminated?()
      }
      return
    }
    if let m = Self.parse(body) { onMessage?(m) }
  }
}

extension ReaderBridge: WKNavigationDelegate {
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
    VersoLog.error("reader", "阅读页加载失败：\(error)")
    if (error as NSError).code != NSURLErrorCancelled {
      resumeReadyWaiters(ready: false)
    }
  }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
    VersoLog.error("reader", "阅读页加载失败：\(error)")
    if (error as NSError).code != NSURLErrorCancelled {
      resumeReadyWaiters(ready: false)
    }
  }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    guard !invalidated else { return }
    VersoLog.error("reader", "阅读页内容进程退出，重新加载")
    isReady = false
    lastAppearance = nil
    needsTerminationRecovery = true
    webView.load(URLRequest(url: ReaderSchemeHandler.shellURL))
  }

  /// §4.3：除了 reader-shell.html 本身，所有导航一律取消；点到的 http(s) 链接交给系统浏览器
  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    guard let url = action.request.url else { return .cancel }
    if url == ReaderSchemeHandler.shellURL, action.targetFrame?.isMainFrame == true, action.navigationType == .other { return .allow }
    if ["http", "https"].contains(url.scheme?.lowercased()), action.navigationType == .linkActivated {
      onMessage?(.openLink(url))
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
