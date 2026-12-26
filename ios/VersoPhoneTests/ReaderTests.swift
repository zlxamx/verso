// M3 阅读页：栏自动收起、外观映射、bridge 消息解析（含选区回传）、真 WKWebView 里的手机样式 / 模式切换 / 选区上报，
// ReaderStore 用假服务验证模式切换与自动翻译、没 Key 的横幅。
import Foundation
import Testing
import UIKit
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

  /// 对照时译文用最深的标题墨色、原文退成灰；只看原文、没有译文的文章，原文仍是正文墨色
  @Test func bilingualTranslationIsStrongerThanOriginal() async {
    let colors = """
      var probe = document.body.appendChild(document.createElement('i'));
      var token = n => { probe.style.color = 'var(' + n + ')'; return getComputedStyle(probe).color; };
      var zh = document.querySelector('.verso-zh:not(.verso-zh-heading)');
      var r = [getComputedStyle(document.querySelector('[data-block-id=b1]')).color, zh ? getComputedStyle(zh).color : '',
        token('--color-ink'), token('--color-zh'), token('--color-heading')];
      probe.remove();
      return r;
      """
    let b = await loaded()
    await waitForPhoneStyle(b)
    let both = await js(b, colors) as? [String] ?? []
    #expect(both.count == 5 && both[0] == both[3] && both[1] == both[4] && both[0] != both[1])

    let original = await loaded(mode: .original)
    await waitForPhoneStyle(original)
    let only = await js(original, colors) as? [String] ?? []
    #expect(only.count == 5 && only[0] == only[2])

    await b.loadArticle(
      .init(articleId: 2, segmentedHtml: Self.html, blocks: [:], running: false, mode: ReadMode.bilingual.rawValue, lang: "zh", header: nil))
    let plain = await js(b, colors) as? [String] ?? []
    #expect(plain.count == 5 && plain[0] == plain[2])
  }

  @Test func nextCardShowsTitlesByModeAndReportsTap() async {
    let b = await loaded()
    await waitForPhoneStyle(b)
    var got: [ReaderBridge.Message] = []
    b.onMessage = { got.append($0) }
    await b.setNext(NextArticle(id: 2, title: "A <b>Next</b>", titleZh: "下一个", feedTitle: "Field Notes"))
    await b.setNext(NextArticle(id: 2, title: "A <b>Next</b>", titleZh: "下一个", feedTitle: "Field Notes"))
    #expect(await js(b, "return document.querySelectorAll('#verso-next').length") as? Int == 1)
    let shown = "return [...document.querySelectorAll('#verso-next span')].filter(e => getComputedStyle(e).display !== 'none').map(e => e.textContent)"
    #expect(await js(b, shown) as? [String] == ["下一篇 · Field Notes", "A <b>Next</b>", "下一个"])
    await b.setMode(ReadMode.zh.rawValue)
    #expect(await js(b, shown) as? [String] == ["下一篇 · Field Notes", "下一个"])
    await b.setMode(ReadMode.original.rawValue)
    #expect(await js(b, shown) as? [String] == ["下一篇 · Field Notes", "A <b>Next</b>"])

    _ = await js(b, "document.getElementById('verso-next').click()")
    for _ in 0..<40 where !got.contains(.openNext) { try? await Task.sleep(for: .milliseconds(25)) }
    #expect(got.contains(.openNext))

    await b.setNext(nil)
    #expect(await js(b, "return document.getElementById('verso-next').textContent") as? String == "已经是最后一篇")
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

  @Test func bridgeWaitUntilReadyReturnsFalseOnInvalidateAndDidFail() async {
    let b1 = ReaderBridge()
    let w1 = Task { await b1.waitUntilReady() }
    for _ in 0..<100 where !b1.hasReadyWaiters && !b1.isReady { await Task.yield() }
    b1.invalidate()
    #expect(await w1.value == false)

    let b2 = ReaderBridge()
    let w2 = Task { await b2.waitUntilReady() }
    for _ in 0..<100 where !b2.hasReadyWaiters && !b2.isReady { await Task.yield() }
    b2.webView(b2.webView, didFailProvisionalNavigation: nil, withError: URLError(.cannotLoadFromNetwork))
    #expect(await w2.value == false)
  }

  @Test func processTerminationReplaysContentBlocksInsetsAndHighlightsWithoutRemarkingRead() async {
    let articles = FakeArticles()
    let translation = FakeTranslation()
    let notes = FakeNotes()
    _ = await notes.seed(note: "", quote: "highlight")
    let store = ReaderStore(
      articleId: 1,
      services: .init(
        articles: articles, translation: translation, blockHashes: { _ in ["b0": "h0", "b1": "h1", "b2": "h2"] }, notes: notes))
    await store.load(markRead: true)
    #expect(await articles.readCalls == [[1]])
    await store.bridge.setInsets(top: 100, bottom: 130)
    store.receive(.translationBlock(.article(1), blockId: "b1", block: BlockView(status: .done, html: "恢复后的译文")))
    // 在旧上下文打标记，确认后续确实经历了重新加载
    _ = await js(store.bridge, "window.__versoBeforeTerminate = true; return true;")

    // 模拟 WebContent 进程被系统回收
    store.bridge.webViewWebContentProcessDidTerminate(store.bridge.webView)
    var recovered = false
    for _ in 0..<80 {
      let r = await js(
        store.bridge,
        """
        var fresh = window.__versoBeforeTerminate !== true;
        var a = document.getElementById('verso-article');
        var top = document.documentElement.style.getPropertyValue('--phone-top');
        var hl = document.querySelector('mark[data-excerpt-id]');
        return [fresh, a ? a.textContent.includes('恢复后的译文') : false, top, hl != null];
        """) as? [Any]
      if (r?[0] as? Bool) == true, (r?[1] as? Bool) == true, (r?[2] as? String) == "100px", (r?[3] as? Bool) == true {
        recovered = true
        break
      }
      try? await Task.sleep(for: .milliseconds(50))
    }
    #expect(recovered)
    #expect(await articles.readCalls == [[1]])
  }

  /// 翻译途中正文换成了全文：旧译文事件只落在旧正文上，停稳后换成新正文、译文按新段落显示，再接着翻
  @Test func fullTextDuringTranslationReloadsInsteadOfShiftingBlocks() async {
    let articles = FakeArticles()
    let t = FakeTranslation()
    let store = ReaderStore(articleId: 1, services: .init(articles: articles, translation: t))
    await store.load(markRead: false)
    for _ in 0..<80 where await t.starts.isEmpty { try? await Task.sleep(for: .milliseconds(25)) }
    store.receive(.translationStatus(.article(1), status: .running, counts: .init(total: 3, done: 0, failed: 0)))

    // 全文在前面多出一段：原来的 b1 变成 b2
    await t.setView(
      html: "<p data-block-id=\"b0\">New first paragraph.</p><h2 data-block-id=\"b1\">A heading</h2><p data-block-id=\"b2\">Most of what we highlight is never read again.</p>",
      blocks: ["b2": BlockView(status: .done, html: "译：划过的句子")], status: .partial)
    store.handle(.fetchFullText)
    for _ in 0..<80 where await t.stops == 0 { try? await Task.sleep(for: .milliseconds(25)) }
    #expect(await t.stops == 1)
    let text = "return document.getElementById('verso-article').textContent"
    #expect((await js(store.bridge, text) as? String)?.contains("New first") == false)  // 停稳前不换正文

    // 停下前最后一段译文（旧编号 b1）和结束事件
    store.receive(.translationBlock(.article(1), blockId: "b1", block: BlockView(status: .done, html: "译：划过的句子")))
    store.receive(.translationStatus(.article(1), status: .partial, counts: .init(total: 3, done: 1, failed: 0)))
    for _ in 0..<80 where await t.starts.count < 2 { try? await Task.sleep(for: .milliseconds(25)) }
    #expect(await t.starts == [.continue, .continue])
    let zh = await js(store.bridge, """
      return [...document.querySelectorAll('[data-verso-for]')].filter(e => e.textContent.includes('译：')).map(e => e.getAttribute('data-verso-for'))
      """) as? [String]
    #expect(zh == ["b2"])
    #expect((await js(store.bridge, text) as? String)?.contains("New first") == true)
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

  @Test func summaryArticleFetchesFullTextBeforeTranslating() async {
    let t = FakeTranslation()
    let a = FakeArticles(summary: true)
    await a.setHoldFetch(true)
    let s = store(t, articles: a)
    await s.load(markRead: false)
    try? await Task.sleep(for: .milliseconds(200))
    #expect(await a.fetchCount == 1)
    #expect(await t.starts.isEmpty)
    await a.releaseFetch()
    try? await Task.sleep(for: .milliseconds(500))
    #expect(s.article?.isFullText == true)
    #expect(await t.starts == [.continue])
  }

  @Test func failedAutoFullTextStaysSilentTranslatesAndIsNotRetried() async {
    let t = FakeTranslation()
    let a = FakeArticles(summary: true, fetchFails: true)
    let attempts = AutoFullTextAttempts()
    for _ in 0..<2 {
      let s = ReaderStore(articleId: 1, services: .init(articles: a, translation: t, autoFullTextAttempts: attempts))
      await s.load(markRead: false)
      try? await Task.sleep(for: .milliseconds(400))
      #expect(s.notice == nil)
      #expect(s.article?.isFullText == false)
    }
    #expect(await a.fetchCount == 1)
    #expect(await t.starts.count == 2)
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
    s.receive(.translationStatus(.article(2), status: .running, counts: .init(total: 5, done: 1, failed: 0)))
    #expect(s.status == .none)
    s.receive(.translationStatus(.article(1), status: .running, counts: .init(total: 5, done: 1, failed: 0)))
    #expect(s.status == .running)
    #expect(s.counts.done == 1)
  }

  @Test func leavingBeforeLoadCompletesDoesNotStartTranslation() async {
    let articles = FakeArticles()
    await articles.setHoldGet(true)
    let translation = FakeTranslation()
    let s = store(translation, articles: articles)
    s.start()
    for _ in 0..<100 where !(await articles.hasGetWaiter) { await Task.yield() }
    s.leave()
    await articles.releaseGet()
    try? await Task.sleep(for: .milliseconds(100))
    #expect(await translation.starts.isEmpty)
  }

  @Test func balanceBannerResumesAfterSettings() async {
    let t = FakeTranslation(startError: VersoError(.balance, "余额不足"))
    let s = store(t)
    await s.load(markRead: false)
    try? await Task.sleep(for: .milliseconds(300))
    #expect(s.banner?.code == .balance)
    await t.setStartError(nil)
    s.resumeAfterSettings()
    try? await Task.sleep(for: .milliseconds(300))
    #expect(s.banner == nil)
    #expect(await t.starts.count == 2)
  }

  @Test func disallowedSchemesAreBlockedForLinksImagesAndAudio() async {
    #expect(ReaderStore.isAllowedHTTPURL(URL(string: "https://example.com/a")!))
    #expect(ReaderStore.isAllowedHTTPURL(URL(string: "http://example.com/a")!))
    #expect(!ReaderStore.isAllowedHTTPURL(URL(string: "tel:12345")!))
    #expect(!ReaderStore.isAllowedHTTPURL(URL(string: "javascript:alert(1)")!))

    let s = store(FakeTranslation())
    var opened: [URL] = []
    s.openURL = { opened.append($0) }
    s.handle(.openLink(URL(string: "tel:12345")!))
    s.handle(.openImage(src: "tel:12345", srcset: "", linkHref: nil))
    s.handle(.openImage(src: "https://example.com/pic.png", srcset: "facetime://bad 2x", linkHref: nil))
    #expect(opened.isEmpty)
    s.handle(.openImage(src: "https://example.com/pic.png", srcset: "", linkHref: nil))
    #expect(opened == [URL(string: "https://example.com/pic.png")!])
  }

  @Test func updateSettingsRollsBackOnError() async {
    let s = ReaderStore(
      articleId: 1,
      services: .init(articles: FakeArticles(), translation: FakeTranslation(), settings: FailingSettingsService()))
    let originalFont = s.settings.readerFont
    s.updateSettings { $0.readerFont = .serif }
    for _ in 0..<100 where s.notice == nil { await Task.yield() }
    #expect(s.settings.readerFont == originalFont)
    #expect(s.notice == "设置写入失败")
  }

  /// 「下一篇」替换当前这层，不压栈；替换后旧的一层算已离开
  @Test func replaceReaderKeepsStackDepth() {
    final class Seq: ReadingSequence {
      var openedIds: [Int64] = []
      func next(after id: Int64) async -> NextArticle? { nil }
      func opened(_ id: Int64) { openedIds.append(id) }
      func returned() {}
    }
    let router = Router()
    let seq = Seq()
    router.push(.articles(.unread))
    router.openArticle(1, from: seq)
    router.replaceReader(at: 1, with: 2, from: seq)
    #expect(router.path == [.articles(.unread), .reader(articleId: 2)])
    #expect(seq.openedIds == [1, 2] && router.sequence === seq)
    #expect(!ReaderScreen.isStillInStack(path: router.path, stackIndex: 1, articleId: 1))
    router.replaceReader(at: 0, with: 3, from: seq)  // 那一层不是阅读页：不动
    #expect(router.path.count == 2 && seq.openedIds == [1, 2])
  }

  @Test func stackIndexDistinguishesDuplicateReaderRoutes() {
    let outerPath: [Route] = [.articles(.all), .reader(articleId: 1, excerptId: nil)]
    let outerIdx = ReaderScreen.stackIndex(in: outerPath, articleId: 1)
    #expect(outerIdx == 1)

    let nestedPath: [Route] = [.articles(.all), .reader(articleId: 1, excerptId: nil), .articles(.feed(5)), .reader(articleId: 1, excerptId: nil)]
    let innerIdx = ReaderScreen.stackIndex(in: nestedPath, articleId: 1)
    #expect(innerIdx == 3)

    // 被设置页盖住：仍在栈中
    #expect(ReaderScreen.isStillInStack(path: nestedPath + [.settings], stackIndex: innerIdx, articleId: 1))

    // 弹出内层阅读页：内层应离开，外层仍在栈中
    let afterPopInner: [Route] = [.articles(.all), .reader(articleId: 1, excerptId: nil), .articles(.feed(5))]
    #expect(!ReaderScreen.isStillInStack(path: afterPopInner, stackIndex: innerIdx, articleId: 1))
    #expect(ReaderScreen.isStillInStack(path: afterPopInner, stackIndex: outerIdx, articleId: 1))
  }

  @Test func popGestureRegistryPreservesOriginalDelegateAcrossOverlappingReaders() {
    let nav = UINavigationController(rootViewController: UIViewController())
    _ = nav.view
    guard let gesture = nav.interactivePopGestureRecognizer else {
      Issue.record("缺少 interactivePopGestureRecognizer")
      return
    }
    let original = gesture.delegate
    let registry = PopGestureRegistry()
    let objA = NSObject()
    let objB = NSObject()
    let ownerA = ObjectIdentifier(objA)
    let ownerB = ObjectIdentifier(objB)
    let navKey = ObjectIdentifier(nav)

    registry.attach(owner: ownerA, nav: nav)
    let installed = gesture.delegate
    #expect(installed is PopGestureDelegate)
    registry.attach(owner: ownerB, nav: nav)
    #expect(gesture.delegate === installed)
    registry.detach(owner: ownerA, navKey: navKey)
    #expect(gesture.delegate === installed)
    registry.detach(owner: ownerB, navKey: navKey)
    #expect(gesture.delegate === original)

    let popDelegate = PopGestureDelegate(nav: nav)
    #expect(!popDelegate.gestureRecognizerShouldBegin(gesture))
    nav.pushViewController(UIViewController(), animated: false)
    #expect(popDelegate.gestureRecognizerShouldBegin(gesture))
  }
}

// MARK: - 假服务

actor FakeTranslation: TranslationService {
  private(set) var starts: [TranslateMode] = []
  private(set) var stops = 0
  private var startError: VersoError?
  private var html = sampleHTML
  private var blocks: [String: BlockView] = [:]
  private var status = TranslationStatus.none

  func setView(html: String, blocks: [String: BlockView], status: TranslationStatus) {
    (self.html, self.blocks, self.status) = (html, blocks, status)
  }

  init(startError: VersoError? = nil) { self.startError = startError }
  func setStartError(_ e: VersoError?) { startError = e }

  func view(_ content: ContentID) async throws(VersoError) -> TranslationView {
    TranslationView(
      content: content, segmentedHtml: html, titleZh: nil, blocks: blocks, status: status,
      counts: .init(total: 3, done: blocks.count, failed: 0))
  }
  func estimate(_ content: ContentID) async throws(VersoError) -> Estimate {
    Estimate(remainingBlocks: 3, inputTokens: 100, outputTokens: 100, needsConfirm: false)
  }
  func start(_ content: ContentID, mode: TranslateMode, priorityBlockIds: [String]) async throws(VersoError) {
    starts.append(mode)
    if let startError { throw startError }
  }
  func retryBlock(_ content: ContentID, _ blockId: String) async throws(VersoError) {}
  func stop(_ content: ContentID) async { stops += 1 }
  func clear(_ content: ContentID) async throws(VersoError) {}
  func translateTitles(_ ids: [Int64]) async throws(VersoError) -> [Int64: String] { [:] }
  func testConnection() async throws(VersoError) -> ConnectionTest { ConnectionTest(latencyMs: 1, model: "m") }
  func listModels() async throws(VersoError) -> [String] { [] }
}

actor FakeArticles: ArticleService {
  private(set) var readCalls: [[Int64]] = []
  private var holdGet = false
  private var getWaiter: CheckedContinuation<Void, Never>?

  private var summary: Bool
  private let fetchFails: Bool
  private(set) var fetchCount = 0
  private var holdFetch = false
  private var fetchWaiter: CheckedContinuation<Void, Never>?

  init(summary: Bool = false, fetchFails: Bool = false) {
    self.summary = summary
    self.fetchFails = fetchFails
  }
  func setHoldFetch(_ on: Bool) { holdFetch = on }
  func releaseFetch() {
    holdFetch = false
    fetchWaiter?.resume()
    fetchWaiter = nil
  }

  var hasGetWaiter: Bool { getWaiter != nil }
  func setHoldGet(_ on: Bool) { holdGet = on }
  func releaseGet() {
    holdGet = false
    getWaiter?.resume()
    getWaiter = nil
  }

  static func article(words: Int = 500, isFullText: Bool = true) -> Article {
    Article(
      item: ArticleListItem(
        id: 1, feedId: 1, title: "The Notes We Never Return To", titleZh: nil, snippet: "", publishedAt: 1_765_000_000_000,
        isRead: false, isStarred: false, translationState: .none, imageUrl: nil, audio: nil),
      url: "https://example.com/notes", author: nil, contentHtml: sampleHTML, isFullText: isFullText, wordCount: words)
  }

  func list(_ query: ListQuery) async throws(VersoError) -> Page<ArticleListItem> { Page(items: [], nextCursor: nil) }
  func get(_ id: Int64) async throws(VersoError) -> Article {
    if holdGet {
      await withCheckedContinuation { getWaiter = $0 }
    }
    return summary ? Self.article(words: 30, isFullText: false) : Self.article()
  }
  func markRead(_ ids: [Int64], _ read: Bool) async throws(VersoError) { readCalls.append(ids) }
  func markAllRead(_ scope: Scope) async throws(VersoError) -> (count: Int, undoToken: String) { (0, "") }
  func undo(_ token: String) async throws(VersoError) {}
  func star(_ id: Int64, _ starred: Bool) async throws(VersoError) {}
  func fetchFullText(_ id: Int64) async throws(VersoError) -> Article {
    fetchCount += 1
    if holdFetch { await withCheckedContinuation { fetchWaiter = $0 } }
    if fetchFails { throw VersoError(.fulltextFailed, "没能抓取到全文") }
    summary = false
    return Self.article()
  }
  func recordOpen(_ id: Int64) async throws(VersoError) {}
  func readingScores(days: Int) async throws(VersoError) -> [Int64: Int] { [:] }
}

private actor FailingSettingsService: SettingsService {
  func get() async throws(VersoError) -> (VersoModels.Settings, ApiKeyStatus) {
    (VersoModels.Settings(), ApiKeyStatus(configured: false, masked: nil))
  }
  func update(_ edit: @Sendable (inout VersoModels.Settings) -> Void) async throws(VersoError) -> VersoModels.Settings {
    throw VersoError(.validation, "设置写入失败")
  }
  nonisolated func observe() -> AsyncStream<VersoModels.Settings> { AsyncStream { _ in } }
  func setApiKey(_ key: String) async throws(VersoError) -> ApiKeyStatus { ApiKeyStatus(configured: false, masked: nil) }
  func clearApiKey() async throws(VersoError) -> ApiKeyStatus { ApiKeyStatus(configured: false, masked: nil) }
}
