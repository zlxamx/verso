// M3 阅读页：栏自动收起、外观映射、bridge 消息解析（含选区回传）、真 WKWebView 里的手机样式 / 模式切换 / 选区上报，
// ReaderStore 用假服务验证模式切换与自动翻译、没 Key 的横幅。
import Foundation
import Testing
import VersoModels
import WebKit
@testable import VersoPhone

// MARK: - 纯逻辑

struct BarAutoHideTests {
  /// 依次喂 y，返回每一步之后的 hidden
  func run(_ steps: [(Double, Bool)]) -> [Bool] {
    var b = BarAutoHide()
    return steps.map { y, user in
      _ = b.update(y: y, userDriven: user)
      return b.hidden
    }
  }

  @Test func hidesWhenReadingDownAndShowsWhenScrollingUp() {
    // 60 以内不收；往下超过 6pt 收；抖动 6pt 以内不变；往上超过 6pt 出现
    #expect(run([(40, true), (120, true), (123, true), (100, true)]) == [false, true, true, false])
  }

  @Test func programmaticScrollDoesNotHideButTopAlwaysShows() {
    // 程序滚动不收；手指往下收；回到顶部（点状态栏）总会出现
    #expect(run([(800, false), (900, true), (0, false)]) == [false, true, false])
  }
}

@MainActor
struct ReaderAppearanceTests {
  @Test func phoneUsesLargerBodyAndNeverQuoteStyle() {
    var s = VersoModels.Settings()
    s.readerFontSize = 16
    s.translationQuoteStyle = true
    s.readerFont = .serif
    let a = ReaderStore.appearance(s, systemReduceMotion: true)
    #expect(a.fontSize == 17)
    #expect(a.quoteStyle == false)
    #expect(a.font == "serif")
    #expect(a.reduceMotion)
  }

  @Test func headerDateAndReadingTime() {
    let cal = Calendar.current
    let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 18))!
    let d = cal.date(from: DateComponents(year: 2026, month: 12, day: 15))!
    #expect(ReaderStore.dateText(d, now: now) == "12 月 15 日")
    #expect(ReaderStore.dateText(d, now: cal.date(from: DateComponents(year: 2027, month: 1, day: 2))!) == "2026 年 12 月 15 日")
    let a = FakeArticles.article(words: 1380)
    let h = ReaderStore.header(for: a, feed: nil, titleZh: "标题", now: now)
    #expect(h.readingText == "约 6 分钟")
    #expect(h.titleZh == "标题")
  }

  @Test func modeLabels() {
    #expect(ReadMode.allCases.map(\.label) == ["对照", "译文", "原文"])
    #expect(!ReadMode.original.wantsTranslation)
  }
}

@MainActor
struct ReaderBridgeMessageTests {
  @Test func parsesSelectionOnTranslationSide() {
    let body: [String: Any] = [
      "type": "selectionChanged",
      "rect": ["x": 10, "y": 20, "width": 100, "height": 18],
      "quoteText": "Most of what we highlight is never read again.",
      "quoteTranslated": "我们划过的句子",
      "startBlockId": "b3", "startOffset": 0, "endBlockId": "b3", "endOffset": 46,
      "prefixText": "", "suffixText": "", "side": "translation",
    ]
    guard case .selectionChanged(let sel)? = ReaderBridge.parse(body) else {
      Issue.record("没解析出选区")
      return
    }
    #expect(sel.startBlockId == "b3")
    #expect(sel.endOffset == 46)
    #expect(sel.quoteSide == .translation)
    #expect(sel.quoteTranslated == "我们划过的句子")
    #expect(sel.rect.cgRect.width == 100)
  }

  @Test func parsesOtherMessagesAndRejectsBadLinks() {
    #expect(ReaderBridge.parse(["type": "selectionCleared"]) == .selectionCleared)
    #expect(ReaderBridge.parse(["type": "retryBlock", "blockId": "b2"]) == .retryBlock("b2"))
    #expect(ReaderBridge.parse(["type": "openFeed", "feedId": NSNumber(value: 7)]) == .openFeed(7))
    #expect(ReaderBridge.parse(["type": "openLink", "url": "javascript:alert(1)"]) == nil)
    #expect(ReaderBridge.parse(["type": "openLink", "url": "https://example.com/a"]) == .openLink(URL(string: "https://example.com/a")!))
    #expect(
      ReaderBridge.parse(["type": "highlightClicked", "excerptId": 5, "rect": ["x": 0, "y": 0, "width": 1, "height": 1]])
        == .highlightClicked(excerptId: 5, rect: .init(x: 0, y: 0, width: 1, height: 1)))
  }

  @Test func schemeHandlerServesReaderFilesAndPhoneStyleOnly() {
    #expect(ReaderSchemeHandler.fileURL(forPath: "/reader-shell.html") != nil)
    #expect(ReaderSchemeHandler.fileURL(forPath: "/reader-phone.css") != nil)
    #expect(ReaderSchemeHandler.fileURL(forPath: "/../Info.plist") == nil)
    #expect(ReaderSchemeHandler.fileURL(forPath: "/dom-worker.js") == nil)  // 不在 reader/ 里
  }
}

// MARK: - 真 WKWebView

nonisolated let sampleHTML = """
  <h2 data-block-id="b0">A heading</h2>
  <p data-block-id="b1">Most of what we highlight is never read again.</p>
  <p data-block-id="b2">The problem is not the tool.</p>
  """

@MainActor
@Suite(.serialized)
struct ReaderWebTests {
  static let html = sampleHTML
  static let blocks: [String: BlockView] = [
    "b0": BlockView(status: .done, html: "一个标题"),
    "b1": BlockView(status: .done, html: "我们划过的句子，大多不会再读第二遍。"),
    "b2": BlockView(status: .done, html: "问题不在工具。"),
  ]

  func loaded(mode: ReadMode = .bilingual) async -> ReaderBridge {
    let b = ReaderBridge()
    await b.setAppearance(ReaderStore.appearance(VersoModels.Settings(), systemReduceMotion: false))
    await b.loadArticle(
      .init(articleId: 1, segmentedHtml: Self.html, blocks: Self.blocks, running: false, mode: mode.rawValue, lang: "en", header: nil))
    return b
  }

  func js(_ b: ReaderBridge, _ code: String) async -> Any? {
    try? await b.webView.callAsyncJavaScript(code, contentWorld: .page)
  }

  /// 等手机样式表加载完（link 是异步的）
  func waitForPhoneStyle(_ b: ReaderBridge) async {
    for _ in 0..<50 {
      if (await js(b, "return getComputedStyle(document.getElementById('verso-page')).maxWidth") as? String) == "none" { return }
      try? await Task.sleep(for: .milliseconds(50))
    }
  }

  @Test func phoneStyleTranslationWithoutLeftRuleAndSmaller() async {
    let b = await loaded()
    await waitForPhoneStyle(b)
    #expect((await js(b, "return document.documentElement.classList.contains('verso-phone')")) as? Bool == true)
    let style = await js(b, """
      var zh = document.querySelector('[data-block-id=b1] + .verso-zh') || document.querySelector('p .verso-zh, .verso-zh:not(.verso-zh-heading)');
      var cs = getComputedStyle(zh);
      var body = getComputedStyle(document.querySelector('[data-block-id=b1]'));
      return [cs.borderLeftWidth, cs.paddingLeft, parseFloat(cs.fontSize), parseFloat(body.fontSize)];
      """) as? [Any]
    #expect(style?[0] as? String == "0px")
    #expect(style?[1] as? String == "0px")
    let zhSize = (style?[2] as? NSNumber)?.doubleValue ?? 0
    #expect((style?[3] as? NSNumber)?.doubleValue == 17)
    #expect(abs(zhSize - 15.5) < 0.1)
  }

  @Test func modeSwitchTogglesClassesAndReturnsAnchor() async {
    let b = await loaded()
    _ = await b.setMode(ReadMode.zh.rawValue)
    #expect((await js(b, "return document.getElementById('verso-article').classList.contains('verso-only-zh')")) as? Bool == true)
    _ = await b.setMode(ReadMode.original.rawValue)
    #expect((await js(b, "return document.getElementById('verso-article').classList.contains('verso-hide-zh')")) as? Bool == true)
    _ = await b.setMode(ReadMode.bilingual.rawValue)
    let cls = await js(b, "return document.getElementById('verso-article').className") as? String ?? ""
    #expect(!cls.contains("verso-hide-zh") && !cls.contains("verso-only-zh"))
  }

  @Test func selectionIsReportedBackToSwift() async {
    let b = await loaded()
    var got: ReaderBridge.Selection?
    b.onMessage = { if case .selectionChanged(let s) = $0 { got = s } }
    _ = await js(b, """
      var t = document.querySelector('[data-block-id=b1]').firstChild;
      var r = document.createRange(); r.setStart(t, 0); r.setEnd(t, 4);
      var s = window.getSelection(); s.removeAllRanges(); s.addRange(r);
      """)
    for _ in 0..<40 where got == nil { try? await Task.sleep(for: .milliseconds(50)) }
    #expect(got?.quoteText == "Most")
    #expect(got?.startBlockId == "b1")
    #expect(got?.startOffset == 0)
    #expect(got?.endOffset == 4)
    #expect(got?.quoteSide == .original)
  }
}

// MARK: - ReaderStore（假服务）

@MainActor
struct ReaderStoreTests {
  func store(_ t: FakeTranslation, articles: FakeArticles = FakeArticles()) -> ReaderStore {
    ReaderStore(articleId: 1, services: .init(articles: articles, translation: t))
  }

  @Test func opensMarksReadAndAutoTranslatesInBilingual() async {
    let t = FakeTranslation()
    let a = FakeArticles()
    let s = store(t, articles: a)
    await s.load(markRead: true)
    #expect(s.article != nil)
    #expect(await a.readCalls == [[1]])
    try? await Task.sleep(for: .milliseconds(300))
    #expect(await t.starts == [.continue])
  }

  @Test func originalModeDoesNotTranslateButSwitchingBackDoes() async {
    let t = FakeTranslation()
    let s = store(t)
    s.setMode(.original)
    await s.load(markRead: false)
    try? await Task.sleep(for: .milliseconds(300))
    #expect(await t.starts.isEmpty)
    s.setMode(.zh)
    #expect(s.mode == .zh)
    try? await Task.sleep(for: .milliseconds(500))
    #expect(await t.starts == [.continue])
  }

  @Test func noKeyShowsBannerAndResumesAfterSettings() async {
    let t = FakeTranslation(startError: VersoError(.noKey, "还没有设置 API Key。"))
    let s = store(t)
    await s.load(markRead: false)
    try? await Task.sleep(for: .milliseconds(300))
    #expect(s.banner?.code == .noKey)
    await t.setStartError(nil)
    s.resumeAfterSettings()
    try? await Task.sleep(for: .milliseconds(300))
    #expect(s.banner == nil)
    #expect(await t.starts.count == 2)
  }

  @Test func offlineShowsNoticeNotBanner() async {
    let t = FakeTranslation(startError: VersoError(.network, "网络连接失败，请检查网络或代理。"))
    let s = store(t)
    await s.load(markRead: false)
    try? await Task.sleep(for: .milliseconds(300))
    #expect(s.banner == nil)
    #expect(s.notice == "网络连接失败，请检查网络或代理。")
  }

  @Test func selectionMessageFlowsIntoStoreAndKeepsBarsVisible() {
    let s = store(FakeTranslation())
    s.scrolled(y: 0, userDriven: true)
    s.scrolled(y: 300, userDriven: true)
    #expect(s.barsHidden)
    var seen: [ReaderBridge.Selection?] = []
    s.onSelection = { seen.append($0) }
    let sel = ReaderBridge.Selection(
      rect: .init(x: 0, y: 0, width: 10, height: 10), quoteText: "Most", quoteTranslated: nil, startBlockId: "b1", startOffset: 0,
      endBlockId: "b1", endOffset: 4, prefixText: "", suffixText: " of what", side: "original")
    s.handle(.selectionChanged(sel))
    #expect(s.selection == sel)
    #expect(!s.barsHidden)
    s.handle(.selectionCleared)
    #expect(s.selection == nil)
    #expect(seen == [sel, nil])
  }

  @Test func translationEventsForOtherArticlesAreIgnored() {
    let s = store(FakeTranslation())
    s.receive(.translationStatus(articleId: 2, status: .running, counts: .init(total: 5, done: 1, failed: 0)))
    #expect(s.status == .none)
    s.receive(.translationStatus(articleId: 1, status: .running, counts: .init(total: 5, done: 1, failed: 0)))
    #expect(s.status == .running)
    #expect(s.counts.done == 1)
  }
}

// MARK: - 假服务

actor FakeTranslation: TranslationService {
  private(set) var starts: [TranslateMode] = []
  private var startError: VersoError?

  init(startError: VersoError? = nil) { self.startError = startError }
  func setStartError(_ e: VersoError?) { startError = e }

  func view(_ articleId: Int64) async throws(VersoError) -> TranslationView {
    TranslationView(
      articleId: articleId, segmentedHtml: sampleHTML, titleZh: nil, blocks: [:], status: .none,
      counts: .init(total: 3, done: 0, failed: 0))
  }
  func estimate(_ articleId: Int64) async throws(VersoError) -> Estimate {
    Estimate(remainingBlocks: 3, inputTokens: 100, outputTokens: 100, needsConfirm: false)
  }
  func start(_ articleId: Int64, mode: TranslateMode, priorityBlockIds: [String]) async throws(VersoError) {
    starts.append(mode)
    if let startError { throw startError }
  }
  func retryBlock(_ articleId: Int64, _ blockId: String) async throws(VersoError) {}
  func stop(_ articleId: Int64) async {}
  func clear(_ articleId: Int64) async throws(VersoError) {}
  func translateTitles(_ ids: [Int64]) async throws(VersoError) -> [Int64: String] { [:] }
  func testConnection() async throws(VersoError) -> ConnectionTest { ConnectionTest(latencyMs: 1, model: "m") }
  func listModels() async throws(VersoError) -> [String] { [] }
}

actor FakeArticles: ArticleService {
  private(set) var readCalls: [[Int64]] = []

  static func article(words: Int = 500) -> Article {
    Article(
      item: ArticleListItem(
        id: 1, feedId: 1, title: "The Notes We Never Return To", titleZh: nil, snippet: "", publishedAt: 1_765_000_000_000,
        isRead: false, isStarred: false, translationState: .none, imageUrl: nil, audio: nil),
      url: "https://example.com/notes", author: nil, contentHtml: sampleHTML, isFullText: true, wordCount: words)
  }

  func list(_ query: ListQuery) async throws(VersoError) -> Page<ArticleListItem> { Page(items: [], nextCursor: nil) }
  func get(_ id: Int64) async throws(VersoError) -> Article { Self.article() }
  func markRead(_ ids: [Int64], _ read: Bool) async throws(VersoError) { readCalls.append(ids) }
  func markAllRead(_ scope: Scope) async throws(VersoError) -> (count: Int, undoToken: String) { (0, "") }
  func undo(_ token: String) async throws(VersoError) {}
  func star(_ id: Int64, _ starred: Bool) async throws(VersoError) {}
  func fetchFullText(_ id: Int64) async throws(VersoError) -> Article { Self.article() }
  func recordOpen(_ id: Int64) async throws(VersoError) {}
  func readingScores(days: Int) async throws(VersoError) -> [Int64: Int] { [:] }
}
