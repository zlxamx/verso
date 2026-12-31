// 阅读页桥接（契约 §4）：整个生命周期只有一个 WKWebView，只加载一次本地 reader-shell.html，
// 换文章时调用 VersoReader.loadArticle，不重新加载页面。
// 读书用另一个 ReaderBridge(book:)：外壳是 book-shell.html（CSP 更严），图片只从那本书里取。

import AppKit
import VersoModels
import WebKit

@MainActor
final class ReaderBridge: NSObject {
  let webView: WKWebView
  private(set) var isReady = false
  private var readyWaiters: [CheckedContinuation<Void, Never>] = []
  private var lastAppearance: Appearance?
  var onMessage: ((Message) -> Void)?
  /// 网页进程退出、外壳重新加载好以后调用：网页是空的，由调用方重新画文章
  var onProcessTerminated: (() -> Void)?
  private var needsTerminationRecovery = false
  private var focusOn = false
  private var side: CGFloat = 0
  private let schemeHandler: ReaderSchemeHandler
  private let shellURL: URL
  /// 读的是哪本书；nil = 读文章
  let bookId: Int64?

  /// JS → Swift（§4.2）
  enum Message {
    case openImage(src: String, srcset: String, linkHref: String?)
    case retryBlock(String)
    case openFeed(Int64)
    case fetchFullText
    case openAudio
    case scrollProgress(sticky: Bool, percent: Int)
    /// N1-02：选区稳定（防抖约 150ms）或滚动停下后上报；负载里已带完整锚点，保存时用这份缓存，不回头再读选区
    case selectionChanged(Selection)
    /// 选区收起、开始滚动、换文章
    case selectionCleared
    /// 点了已有高亮（链接里的高亮按链接处理）
    /// margin：书的正文旁边放得下时，编辑它的面板放那里
    case highlightClicked(excerptId: Int64, rect: Rect, margin: Rect?, bounds: Rect? = nil)
    /// N6-03：在已有高亮上右键（JS 已拦下 WebKit 的菜单）：point 是右键处（视口 CSS 像素），rect 同 highlightClicked
    case highlightContextMenu(excerptId: Int64, point: CGPoint, rect: Rect)
    /// 滚动停下、换文章前：读到哪了
    case readingPosition(Position)
    /// 点了文末的上一篇 / 下一篇
    case openNeighbor(articleId: Int64, targetId: Int64)
    /// 专注时读到最后一篇，点了「回到列表」
    case backToList
    /// 书：点了书内链接（含注释号，看 link.isNote）；rect 是链接的位置，注释浮层贴着它放
    case openBookLink(BookLink, rect: Rect)
    /// 书：点了某条注释底下的「到书末注释里看」
    case openNote(BookLink)
    /// 书：注释都收起了（点别处、滚远、换章）
    case noteClosed
    /// 点了写在小图标里的注释，网页自己放出来了
    case noteOpened
    /// 书、双页：现在是第几页；nil = 换回滚动了
    case pages(Pages?)
    /// 书、双页：已经是这一章的头（尾），还往外翻
    case pageEdge(chapterId: Int64, up: Bool)
    /// 正文变了（译文到了、换模式、换章），查找的结果跟着变
    case find(FindResult)
  }

  /// 第几处（从 1 起，0 = 没有）、一共几处
  struct FindResult: Decodable, Equatable {
    var at = 0
    var total = 0
  }

  // MARK: - 文末的上一篇 / 下一篇

  struct Nav: Encodable, Equatable {
    struct Link: Encodable, Equatable {
      var id: Int64
      var title: String
      /// 「3 天前」
      var time: String
      /// 来自哪个订阅：专注时才标
      var feedTitle: String?
      var feedIcon: String?
    }
    /// 没有就不显示那一侧
    var prev: Link?
    var next: Link?
    /// 专注时真的读到了列表最后一篇：列表的名字
    var lastOf: String?
    /// 「上一篇」里的「篇」换成什么：书是「章」
    var unit: String?
    /// 书的最后一章：代替「下一章」
    var finished: Finished?
    struct Finished: Encodable, Equatable {
      var title: String
      var text: String
      /// 按钮，点了发 backToList
      var action: String
    }
  }

  // MARK: - 阅读位置

  struct Position: Codable, Equatable {
    var articleId: Int64
    /// 正文末尾已经露出来
    var end: Bool
    var percent: Double
    var blockHash: String?
    var blockOffset: Double
    /// 书：不是滚到的，是停了一会儿、章末就在眼前（一屏放得下）
    var settled: Bool? = nil
  }

  /// 双页版式里眼前是哪几页，和两边的留白
  struct Pages: Decodable, Equatable {
    var first: Int
    var last: Int
    var total: Int
    var left: Double
    var right: Double
    /// 「本章第 5–6 页，共 14 页」
    var text: String { "本章第 \(first == last ? "\(first)" : "\(first)–\(last)") 页，共 \(total) 页" }
  }

  /// 打开文章时要回到的位置
  struct Restore: Encodable {
    var percent: Double
    var blockHash: String?
    var blockOffset: Double
    init(_ p: ReadingProgress) {
      percent = p.percent
      blockHash = p.blockHash
      blockOffset = p.blockOffset
    }
  }

  // MARK: - 摘录（N1-02，设计方案 §3.1 / §3.3）

  /// 视口 CSS 像素（WKWebView 左上角为原点）
  struct Rect: Codable, Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
  }

  /// JS `selectionChanged` 的负载。偏移是「段落原文纯文本」里的 UTF-16 下标（跳过译文、空白折叠）。
  /// 划在原文上：quoteText 非空、quoteTranslated 为空；只划在译文上：quoteText 为空、quoteTranslated 非空、偏移为空、前后缀为空串。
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
    /// original | translation（划在哪一侧；旧版脚本没有这个字段时按原文）
    var side: String? = nil
    /// 选中的文字在眼前占的那一块：操作条贴着它放
    var bounds: Rect? = nil
  }

  /// `VersoReader.setHighlights` 的一项：段落用当前的 data-block-id（由 ReaderStore 从 hash 换算，可为空）
  struct Highlight: Codable, Equatable {
    var excerptId: Int64
    /// yellow | green | blue | pink，其他值按 yellow 画
    var color: String
    var hasNote: Bool
    /// 书：写在正文旁边的想法；文章不传
    var note: String? = nil
    var quoteText: String
    var prefixText: String
    var suffixText: String
    var startBlockId: String?
    var startOffset: Int?
    var endBlockId: String?
    var endOffset: Int?
    /// 对应的译文：在对应段落的译文里找到就画译文侧的高亮（N3-02）
    var quoteTranslated: String? = nil
    /// original | translation：划在译文上的只在译文上画、任何模式都显示（2026-12-17）
    var side: String = QuoteSide.original.rawValue
    /// fill | line | wave，其他值按 fill 画
    var style: String = HighlightStyle.default.rawValue
  }

  /// book 不为空 = 用来读这一本书：页面只能显示它的图片，远程资源都不加载
  init(book: (id: Int64, images: any BookImageProviding)? = nil) {
    bookId = book?.id
    schemeHandler = ReaderSchemeHandler(book: book)
    shellURL = book == nil ? ReaderSchemeHandler.shellURL : ReaderSchemeHandler.bookShellURL
    let config = WKWebViewConfiguration()
    config.setURLSchemeHandler(schemeHandler, forURLScheme: ReaderSchemeHandler.scheme)
    config.websiteDataStore = .nonPersistent()
    let controller = WKUserContentController()
    config.userContentController = controller
    webView = ReaderWKWebView(frame: .zero, configuration: config)
    super.init()
    controller.add(WeakMessageHandler(self), name: "verso")
    webView.navigationDelegate = self
    webView.setValue(false, forKey: "drawsBackground")
    webView.allowsMagnification = false
    #if DEBUG
      webView.isInspectable = true
    #endif
    webView.load(URLRequest(url: shellURL))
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

  /// 文章头部（标题、源、作者、时间、阅读时长、音频卡片）：由 reader-bridge.js 用 textContent 生成，不经过 HTML 拼接
  struct Header: Encodable {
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
    /// 读书时是章的 id：上报的位置（Position.articleId）、文末导航里的 id 也都是章的
    var articleId: Int64
    var segmentedHtml: String
    var blocks: [String: BlockView]
    var running: Bool
    var mode: String
    var lang: String
    var header: Header?
    /// 文末的上一篇 / 下一篇；nil = 没有
    var nav: Nav?
    /// 记录阅读位置，配 blockHashes（段落 id → 内容 hash）
    var track = true
    var blockHashes: [String: String]
    var restore: Restore?
    /// 同一篇换了正文，停在原来读到的地方
    var reload: Bool
    /// 读书时填 ReaderBridge.bookId
    var book: Int64? = nil
  }

  struct Appearance: Encodable, Equatable {
    var font: String
    var fontSize: Int
    var lineHeight: String
    var accent: String
    var quoteStyle: Bool
    var scheme: String
    var reduceMotion: Bool
    /// 书按页显示；文章不传
    var paged: Bool? = nil
    /// 读书的背景；文章不传（带了就用书的行距）
    var bookTheme: String? = nil
    var bookIndent: Bool? = nil
  }

  func loadArticle(_ p: LoadPayload) async {
    await call("return VersoReader.loadArticle(JSON.parse(p))", ["p": Self.json(p)])
  }

  func applyBlock(_ id: String, _ block: BlockView, running: Bool) async {
    await call("VersoReader.applyBlock(id, JSON.parse(b), r)", ["id": id, "b": Self.json(block), "r": running])
  }

  func setRunning(_ running: Bool) async { await call("VersoReader.setRunning(r)", ["r": running]) }

  /// 标题译文到了：只重画文章头部（S3 起）
  func setTitleZh(_ text: String?) async { await call("VersoReader.setTitleZh(t)", ["t": text ?? ""]) }

  func setMode(_ mode: String) async { await call("VersoReader.setMode(m)", ["m": mode]) }

  func setAppearance(_ a: Appearance) async {
    guard a != lastAppearance else { return }
    lastAppearance = a
    await call("VersoReader.setAppearance(JSON.parse(a))", ["a": Self.json(a)])
  }

  func visibleBlockIds() async -> [String] {
    (await call("return VersoReader.visibleBlockIds()") as? [String]) ?? []
  }

  func scrollPage(up: Bool) async { await call("VersoReader.scrollPage(d)", ["d": up ? "up" : "down"]) }

  /// 书、双页：翻一页。到头了发 pageEdge；held = 按住不放，到头就停
  func turnPage(up: Bool, held: Bool) async { await call("VersoReader.turnPage(u, h)", ["u": up, "h": held]) }

  func setNav(_ nav: Nav?) async { await call("VersoReader.setNav(JSON.parse(n))", ["n": Self.json(nav)]) }

  /// 进入 / 退出专注，连同那时的文末内容。不等结果、当场发出：网页要在布局改变之前收到，才能盯住正在读的那一段
  func setFocus(_ on: Bool, nav: Nav?) {
    focusOn = on
    // 外壳还没加载好时，等 ready 再告诉它
    guard isReady else { return }
    webView.callAsyncJavaScript(
      "VersoReader.setFocus(o, JSON.parse(n))", arguments: ["o": on, "n": Self.json(nav)], in: nil, in: .page, completionHandler: nil)
  }

  /// 还没上报的阅读位置（退出 App 前取）
  func takePosition() async -> Position? {
    guard isReady, let msg = await call("return VersoReader.takePosition()") as? [String: Any] else { return nil }
    return Self.decodeMessage(msg, as: Position.self)
  }

  func forgetPosition() async { await call("VersoReader.forgetPosition()") }

  /// 正文查找；text 为空 = 收起。words：空白分开的词各找各的。jump：first 去第一处，here 从眼前往后找，nil 不动
  func find(_ text: String, words: Bool, jump: String?) async -> FindResult? {
    let r = await call("return VersoReader.find(t, w, j)", ["t": text, "w": words, "j": jump ?? ""]) as? [String: Any]
    return r.flatMap { Self.decodeMessage($0, as: FindResult.self) }
  }
  func findStep(_ delta: Int) async -> FindResult? {
    let r = await call("return VersoReader.findStep(d)", ["d": delta]) as? [String: Any]
    return r.flatMap { Self.decodeMessage($0, as: FindResult.self) }
  }

  func setPrintMode(_ on: Bool) async { await call("return VersoReader.setPrintMode(o)", ["o": on]) }

  /// 画高亮（重复调用先清掉旧的）；返回本文里找不到原句的 excerptId
  func setHighlights(_ items: [Highlight]) async -> [Int64] {
    let r = await call("return VersoReader.setHighlights(JSON.parse(h))", ["h": Self.json(items)])
    return (r as? [Any])?.compactMap { ($0 as? NSNumber)?.int64Value } ?? []
  }

  /// 滚到某条摘录并短暂脉冲；只有段落锚点时滚到该段。本文里找不到返回 false
  func scrollToHighlight(_ excerptId: Int64) async -> Bool {
    (await call("return VersoReader.scrollToHighlight(i)", ["i": NSNumber(value: excerptId)]) as? Bool) ?? false
  }

  /// 书：滚到章内的一处（目录条目、书内链接的 anchor）
  func scrollToAnchor(_ anchor: String) async -> Bool {
    (await call("return VersoReader.scrollToAnchor(a)", ["a": anchor]) as? Bool) ?? false
  }

  /// 书：现在停在哪，不管动没动过
  func currentPosition() async -> Position? {
    guard isReady, let msg = await call("return VersoReader.position()") as? [String: Any] else { return nil }
    return Self.decodeMessage(msg, as: Position.self)
  }

  /// 书：在这一章里回到一处；nil = 章的开头
  func goTo(_ place: Restore?) async { await call("VersoReader.goTo(JSON.parse(p))", ["p": Self.json(place)]) }

  /// 书：章末的「下一章」已经整个露出来
  func atChapterEnd() async -> Bool { (await call("return VersoReader.atEnd()") as? Bool) ?? false }

  /// 书：放出 link 那条注释（网页里再净化一遍）：右边够宽放旁边，不够就在注释号旁边弹出
  func showNote(_ html: String, action: String, for link: BookLink) async {
    await call("VersoReader.showNote(h, a, u)", ["h": html, "a": action, "u": link.url])
  }
  func hideNotes() async { await call("VersoReader.hideNote()") }
  func setNoteTranslation(_ parts: [String], for link: BookLink) async {
    await call("VersoReader.setNoteTranslation(u, p)", ["u": link.url, "p": parts])
  }

  /// 书：右边要开（width > 0）、关（0）笔记抽屉。同 setFocus，当场发出：网页要在变窄、变宽之前知道，正文才能停在原处
  func setSide(_ width: CGFloat, was old: CGFloat) {
    side = width
    guard isReady else { return }
    webView.callAsyncJavaScript(
      "VersoReader.setSide(w, t)", arguments: ["w": Double(width), "t": Double(webView.bounds.width + old - width)], in: nil, in: .page, completionHandler: nil)
  }

  /// 保存摘录后清掉网页里的选区
  func clearSelection() async { await call("VersoReader.clearSelection()") }

  static func decodeMessage<T: Decodable>(_ msg: [String: Any], as type: T.Type) -> T? {
    guard JSONSerialization.isValidJSONObject(msg), let data = try? JSONSerialization.data(withJSONObject: msg) else { return nil }
    return try? JSONDecoder().decode(T.self, from: data)
  }

  fileprivate func handle(_ body: Any) {
    guard let msg = body as? [String: Any], let type = msg["type"] as? String else { return }
    switch type {
    case "ready":
      Log.info("阅读页 ready")
      isReady = true
      if focusOn { setFocus(true, nav: nil) }
      if side > 0 { setSide(side, was: side) }
      if let a = lastAppearance {
        lastAppearance = nil
        Task { await setAppearance(a) }
      }
      readyWaiters.forEach { $0.resume() }
      readyWaiters.removeAll()
      if needsTerminationRecovery {
        needsTerminationRecovery = false
        onProcessTerminated?()
      }
    case "openLink":
      if let s = msg["url"] as? String, let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased()) {
        NSWorkspace.shared.open(u)
      }
    case "retryBlock":
      if let id = msg["blockId"] as? String { onMessage?(.retryBlock(id)) }
    case "openImage":
      if let src = msg["src"] as? String {
        onMessage?(.openImage(src: src, srcset: msg["srcset"] as? String ?? "", linkHref: msg["linkHref"] as? String))
      }
    case "openFeed":
      if let id = (msg["feedId"] as? NSNumber)?.int64Value { onMessage?(.openFeed(id)) }
    case "fetchFullText":
      onMessage?(.fetchFullText)
    case "openAudio":
      onMessage?(.openAudio)
    case "scrollProgress":
      let sticky = (msg["sticky"] as? Bool) ?? false
      let pct = (msg["percent"] as? NSNumber)?.intValue ?? 0
      onMessage?(.scrollProgress(sticky: sticky, percent: pct))
    case "selectionChanged":
      if let sel = Self.decodeMessage(msg, as: Selection.self) { onMessage?(.selectionChanged(sel)) }
    case "readingPosition":
      if let p = Self.decodeMessage(msg, as: Position.self) { onMessage?(.readingPosition(p)) }
    case "openNeighbor":
      if let id = (msg["articleId"] as? NSNumber)?.int64Value, let target = (msg["targetId"] as? NSNumber)?.int64Value {
        onMessage?(.openNeighbor(articleId: id, targetId: target))
      }
    case "backToList":
      onMessage?(.backToList)
    case "bookLink":
      struct Click: Decodable {
        var url: String
        var rect: Rect
      }
      if let c = Self.decodeMessage(msg, as: Click.self), let link = BookLink(url: c.url) { onMessage?(.openBookLink(link, rect: c.rect)) }
    case "openNote":
      if let link = BookLink(url: msg["url"] as? String ?? "") { onMessage?(.openNote(link)) }
    case "noteClosed":
      onMessage?(.noteClosed)
    case "noteOpened":
      onMessage?(.noteOpened)
    case "pages":
      onMessage?(.pages(Self.decodeMessage(msg, as: Pages.self)))
    case "pageEdge":
      if let id = (msg["articleId"] as? NSNumber)?.int64Value { onMessage?(.pageEdge(chapterId: id, up: msg["up"] as? Bool ?? false)) }
    case "find":
      if let r = Self.decodeMessage(msg, as: FindResult.self) { onMessage?(.find(r)) }
    case "selectionCleared":
      onMessage?(.selectionCleared)
    case "highlightClicked":
      struct Click: Decodable {
        var excerptId: Int64
        var rect: Rect
        var margin: Rect?
        /// 整条高亮在眼前的那一块；rect 只是点的那一行
        var bounds: Rect?
      }
      if let c = Self.decodeMessage(msg, as: Click.self) { onMessage?(.highlightClicked(excerptId: c.excerptId, rect: c.rect, margin: c.margin, bounds: c.bounds)) }
    case "highlightContextMenu":
      struct Menu: Decodable {
        var excerptId: Int64
        var x: Double
        var y: Double
        var rect: Rect
      }
      if let m = Self.decodeMessage(msg, as: Menu.self) {
        onMessage?(.highlightContextMenu(excerptId: m.excerptId, point: CGPoint(x: m.x, y: m.y), rect: m.rect))
      }
    default: break
    }
  }
}

extension ReaderBridge: WKNavigationDelegate {
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { Log.error("阅读页加载失败：\(error)") }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
    Log.error("阅读页加载失败：\(error)")
  }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    Log.error("阅读页内容进程退出，重新加载")
    isReady = false
    needsTerminationRecovery = true
    webView.load(URLRequest(url: shellURL))
  }

  /// §4.3：除了 reader-shell.html 本身，所有导航一律取消；http(s) 链接交给系统浏览器
  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    guard let url = action.request.url else { return .cancel }
    if url == shellURL, action.targetFrame?.isMainFrame == true, action.navigationType == .other { return .allow }
    if ["http", "https"].contains(url.scheme?.lowercased()), action.navigationType == .linkActivated {
      NSWorkspace.shared.open(url)
    }
    return .cancel
  }
}

/// 去掉 WKWebView 自带的「重新载入 / 后退」等右键菜单项，只留复制、查找等
final class ReaderWKWebView: WKWebView {
  /// 双页版式：滚轮、横扫是翻页。返回 false = 照常滚
  var onSwipe: ((NSEvent) -> Bool)?

  override func scrollWheel(with event: NSEvent) {
    if onSwipe?(event) != true { super.scrollWheel(with: event) }
  }

  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    let banned: Set<String> = ["WKMenuItemIdentifierReload", "WKMenuItemIdentifierGoBack", "WKMenuItemIdentifierGoForward",
      "WKMenuItemIdentifierOpenLinkInNewWindow", "WKMenuItemIdentifierOpenImageInNewWindow", "WKMenuItemIdentifierDownloadImage",
      "WKMenuItemIdentifierDownloadLinkedFile", "WKMenuItemIdentifierOpenFrameInNewWindow", "WKMenuItemIdentifierInspectElement"]
    #if DEBUG
      let keep: Set<String> = ["WKMenuItemIdentifierInspectElement"]
    #else
      let keep: Set<String> = []
    #endif
    menu.items.removeAll { banned.subtracting(keep).contains($0.identifier?.rawValue ?? "") }
    super.willOpenMenu(menu, with: event)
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
