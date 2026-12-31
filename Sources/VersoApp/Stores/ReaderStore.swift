// 阅读页：打开文章 → TranslationService.view（切段 + 已有译文，有缓存不发请求）→ VersoReader.loadArticle（单例 WKWebView，不重新加载页面）→ 标为已读。
// 翻译：顶栏状态与按钮、横幅、超长文确认、停止 / 继续 / 重试 / 重新翻译 / 清除、对照 / 译文 / 原文切换；
// 事件由 AppStore 从 EventBus 分发过来（translationBlock / Status / Fatal）。对应 Reader.tsx + useTranslation.ts。

import AppKit
import Foundation
import VersoDOM
import VersoFeeds
import VersoModels
import VersoTranslation

/// 对照 / 只看译文 / 只看原文
enum ReadMode: String {
  case bilingual, zh, original

  var label: String {
    switch self {
    case .bilingual: "对照"
    case .zh: "译文"
    case .original: "原文"
    }
  }

  var next: ReadMode {
    switch self {
    case .bilingual: .zh
    case .zh: .original
    case .original: .bilingual
    }
  }
}

@MainActor
@Observable
final class ReaderStore: TranslationControlling {
  weak var app: AppStore?
  /// 单例 WKWebView 的桥。S5-06：不在启动时建（建 WKWebView 要占主线程几十毫秒），列表上屏后或第一次用到时才建
  @ObservationIgnored private var madeBridge: ReaderBridge?
  /// 桥建好了，正文栏才挂上 WKWebView
  private(set) var bridgeCreated = false
  @ObservationIgnored private var pendingAppearance: ReaderBridge.Appearance?
  var bridge: ReaderBridge {
    if let madeBridge { return madeBridge }
    let b = ReaderBridge()
    b.onMessage = { [weak self] msg in self?.handle(msg) }
    b.onProcessTerminated = { [weak self] in self?.recoverAfterProcessTermination() }
    madeBridge = b
    bridgeCreated = true
    if let a = pendingAppearance { Task { await b.setAppearance(a) } }
    return b
  }

  /// 正文查找（⌘F）
  @ObservationIgnored private(set) lazy var find = FindStore { [weak self] in self?.madeBridge }

  /// 列表第一次上屏后调用：空闲时把 WKWebView 建好并开始加载 reader-shell.html
  func prepareBridge() { _ = bridge }
  private let articles: (any ArticleService)?
  private let translation: (any TranslationService)?

  private(set) var article: Article?
  private(set) var loadingId: Int64?
  private(set) var error: String?
  private(set) var fetchingFullTextId: Int64?
  var fetchingFullText: Bool { fetchingFullTextId != nil && fetchingFullTextId == article?.id }
  /// 滚动越过正文大标题时吸顶显示标题与阅读百分比
  private(set) var headerSticky = false
  private(set) var scrollPercent = 0
  /// 最近一次打开的耗时（S2-16 记录）
  private(set) var lastOpenMs: Double?
  private var openTask: Task<Void, Never>?
  /// 打开后停留够久才算读过（j / k 扫过去的不算）
  @ObservationIgnored private var dwellTask: Task<Void, Never>?
  @ObservationIgnored private var prefetchTask: Task<Void, Never>?
  @ObservationIgnored private var autoFullTextTask: Task<Void, Never>?
  /// 本次会话已自动尝试过抓全文的文章（articleId → feedId），避免反复失败造成重复请求
  @ObservationIgnored private var autoFullTextAttempted: [Int64: Int64] = [:]

  // MARK: 翻译状态（只放顶栏要用的；逐段内容不进 Observation，避免流式更新时重算 SwiftUI）
  private(set) var status: TranslationStatus = .none
  private(set) var counts = TranslationCounts(total: 0, done: 0, failed: 0)
  private(set) var estimate: Estimate?
  private(set) var titleZh: String?
  /// NO_KEY / AUTH / BALANCE
  private(set) var banner: VersoError?
  private(set) var mode: ReadMode = .bilingual
  var confirmLong = false
  var confirmRetranslate = false
  var confirmClear = false
  @ObservationIgnored private var blocks: [String: BlockView] = [:]
  /// 网页上现在这份正文（切段后）。段落 id 按位置编号，正文换了就不能再按 id 逐段对齐
  @ObservationIgnored private var shownHtml: String?
  /// 翻译途中抓到了全文：先停下翻译，停稳后换上新正文再接着翻
  @ObservationIgnored private var continueAfterReload = false
  /// 上次因网页进程退出而重画的文章和时间：同一篇马上又退出时不再重画，避免无限循环
  @ObservationIgnored private var lastCrash: (id: Int64, at: ContinuousClock.Instant)?
  /// 第一段译文上屏的段落 id（make smoke-translate 核对「视口优先」用）
  @ObservationIgnored private(set) var firstDoneBlockId: String?

  // MARK: 摘录（N1-02）

  /// 按文章取每段 id → para_hash（TranslationCoordinator.blockHashes，复用切段缓存）
  private let blockHashes: ((Int64) async -> [String: String]?)?
  /// 当前文章的段落 id ↔ hash
  @ObservationIgnored private(set) var blockHashMap = BlockHashMap()
  /// 阅读页当前选区（浮层用）：保存摘录时用这份，不回头再读选区；收起、滚动、换文章时为 nil
  private(set) var selection: ReaderBridge.Selection?
  /// 最近一次点到的已有高亮（高亮面板用，面板关闭时置 nil）
  var clickedHighlight: HighlightClick?
  /// 当前文章里找不到原句的摘录（原文已变更）
  private(set) var missingHighlightIds: [Int64] = []
  /// 按文章取要画的高亮（集成时接上笔记服务）；打开文章后自动调用
  @ObservationIgnored var highlightSource: ((Int64) async -> [HighlightAnchor])?
  /// 正文代次：换文章、重载正文（抓全文、刷新换正文）时 +1。之前发起的重画高亮、点高亮请求、选区上报都按它作废
  @ObservationIgnored private(set) var contentGen = 0
  /// 重画高亮的请求序号：只认同一代里最后发起的那次
  @ObservationIgnored private var highlightSeq = 0
  /// 还没执行完的 clearSelection()：这期间到达的 selectionChanged 是清除之前排进来的，丢掉
  @ObservationIgnored private var pendingSelectionClears = 0
  /// 从笔记库跳回原文：这篇文章打开、高亮画好后滚到这条摘录
  @ObservationIgnored private var pendingReveal: (articleId: Int64, excerptId: Int64)?

  // MARK: 文末导航、阅读位置

  private let positions: (any ReadingProgressService)?
  /// 网页上现在画着的上一篇 / 下一篇
  @ObservationIgnored private var shownNav: ReaderBridge.Nav?
  /// 存、清阅读位置排成一队：先存后清不会颠倒，重新打开前等它写完
  @ObservationIgnored private var positionTask: Task<Void, Never>?
  @ObservationIgnored private var positionSaves = 0
  /// 滚动过，网页还没报来停在哪（停下 400ms 后才报）
  @ObservationIgnored private var positionPending = false
  /// 正在作废这篇的位置：网页在那之前发出的上报不要
  @ObservationIgnored private var forgettingPosition: Int64?
  /// 退出前要不要等
  var hasUnsavedPosition: Bool { positionPending || positionSaves > 0 }

  struct HighlightClick: Equatable {
    var excerptId: Int64
    var rect: ReaderBridge.Rect
  }

  init(
    articles: (any ArticleService)?, translation: (any TranslationService)?,
    blockHashes: ((Int64) async -> [String: String]?)? = nil, positions: (any ReadingProgressService)? = nil
  ) {
    self.articles = articles
    self.translation = translation
    self.blockHashes = blockHashes
    self.positions = positions
  }

  /// 顶栏里显示的标题
  var displayTitle: String {
    guard let a = article else { return "" }
    if ArticleListStore.isUntitled(a.item.title) {
      let s = String(a.item.snippet.prefix(60))
      return s.isEmpty ? (feed?.title ?? "") : s
    }
    if mode == .zh, let zh = titleZh, !zh.isEmpty { return zh }
    return a.item.title
  }
  var feed: Feed? { article.flatMap { app?.feedsById[$0.item.feedId] } }
  /// 带音频的文章：阅读页顶部「用默认播放器打开音频」（播客播放推迟后的替代，只放行 http/https）
  var audioURL: URL? {
    guard let s = article?.item.audio?.url, let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return nil }
    return u
  }
  var hasSome: Bool { counts.done > 0 }
  /// 全文以中文为主时不翻（S3-17）
  private(set) var sourceIsChinese = false
  var hasContent: Bool { article != nil }
  var isChapter: Bool { false }
  var translatable: Bool { counts.total > 0 && !sourceIsChinese }
  var remaining: Int { estimate?.remainingBlocks ?? 0 }
  var estimatedTokens: Int { (estimate?.inputTokens ?? 0) + (estimate?.outputTokens ?? 0) }
  /// 重新翻译的粗估（与 Reader.tsx 相同：剩余输入 + 每段 120）
  var retranslateTokens: Int { (estimate?.inputTokens ?? 0) + counts.total * 120 }

  // MARK: - 打开

  func open(_ id: Int64?) {
    stopIfLeaving(for: id)
    openTask?.cancel()
    dwellTask?.cancel()
    prefetchTask?.cancel()
    autoFullTextTask?.cancel()
    autoFullTextTask = nil
    error = nil
    continueAfterReload = false
    headerSticky = false
    scrollPercent = 0
    beginNewContent()
    find.close()
    app?.articleNotes.articleChanged(id)
    guard let id else {
      app?.focus.exit()
      article = nil
      loadingId = nil
      return
    }
    loadingId = id
    openTask = Task { await load(id, markRead: true) }
  }

  private func noteReadAfterDwell(_ id: Int64) {
    dwellTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(4))
      guard !Task.isCancelled else { return }
      self?.app?.noteRead(id)
    }
  }

  /// 切走时正在翻译：停止，已翻好的段落保留（S3-10）
  private func stopIfLeaving(for next: Int64?) {
    guard let a = article, a.id != next, status == .running, let translation else { return }
    let done = counts.done
    Task { await translation.stop(a.id) }
    app?.show("已停止翻译「\(BatchPlanner.jsSlice(a.item.title, 30))」，保留已译 \(done) 段")
  }

  private func load(_ id: Int64, markRead: Bool, allowAutoFullText: Bool = true) async {
    guard let articles, let translation else { return }
    let t0 = ContinuousClock.now
    do throws(VersoError) {
      var a = try await articles.get(id)
      let v = try await translation.view(id)
      let hashes = await blockHashes?(id) ?? [:]
      let progress = await savedProgress(id)
      let segMs = millis(since: t0)
      guard !Task.isCancelled else { return }
      if markRead, !a.item.isRead {
        a.item.isRead = true
        app?.list.setRead(id, true)
      }
      let keepMode = article?.id == id
      if !keepMode {
        mode = .bilingual
        banner = nil
      }
      apply(view: v)
      let nav = app?.list.nav(for: id)
      let payload = ReaderBridge.LoadPayload(
        articleId: a.id, segmentedHtml: v.segmentedHtml, blocks: v.blocks, running: v.status == .running, mode: mode.rawValue,
        lang: v.counts.total > 0 ? "en" : "zh", header: header(for: a, titleZh: v.titleZh), nav: nav, blockHashes: hashes,
        restore: progress.map(ReaderBridge.Restore.init), reload: !markRead)
      // 网页内容要换了：先作废旧的高亮、选区、点高亮状态，并换上新正文的段落 hash
      beginNewContent()
      blockHashMap = BlockHashMap(hashes)
      shownHtml = v.segmentedHtml
      shownNav = nav
      await bridge.loadArticle(payload)
      guard !Task.isCancelled else { return }
      article = a
      loadingId = nil
      navChanged()
      lastOpenMs = millis(since: t0)
      if markRead { noteReadAfterDwell(id) }
      Log.info(String(format: "打开文章 %lld：读取+切段 %.1f ms，上屏 %.1f ms（%d 段，已译 %d）", id, segMs, lastOpenMs!, v.blocks.count, v.counts.done))
      await refreshHighlights()
      if markRead, pendingReveal?.articleId != id, let q = app?.list.search, !q.isEmpty { await find.show(q) } else { find.restore() }
      guard !Task.isCancelled else { return }
      // 马上要自动抓全文时，原句可能只在全文里：先不报「找不到」，抓完重画后再判定
      await revealIfPending(id, final: !(allowAutoFullText && autoFetchWouldRun(a)))
      await refreshEstimate(id)
      prefetchNeighbor(of: id)
      if allowAutoFullText {
        maybeAutoFetchFullText(for: a, delay: .milliseconds(200))
      }
    } catch {
      guard !Task.isCancelled else { return }
      loadingId = nil
      article = nil
      self.error = error.message
    }
  }

  /// 正文在库里换了（抓到全文等）：重新加载当前这篇。翻译还在进行时先停下，
  /// 等它的结束事件到了由 syncTranslation 换正文，免得旧正文的译文事件落到新正文的段落上
  private func reloadBody(_ id: Int64) async {
    guard article?.id == id, loadingId == nil || loadingId == id else { return }
    if status == .running {
      continueAfterReload = true
      await translation?.stop(id)
      return
    }
    openTask?.cancel()
    let task = Task { await load(id, markRead: false, allowAutoFullText: false) }
    openTask = task
    await task.value
  }

  /// 网页进程退出（内存不足、崩溃）后网页是空的：重新画当前文章
  private func recoverAfterProcessTermination() {
    guard let id = article?.id, loadingId == nil else { return }
    if let last = lastCrash, last.id == id, last.at.duration(to: .now) < .seconds(10) {
      Log.error("阅读页内容进程短时间内又退出，不再自动重画 article=\(id)")
      return
    }
    lastCrash = (id, .now)
    openTask = Task { await load(id, markRead: false, allowAutoFullText: false) }
  }

  private func apply(view v: TranslationView) {
    blocks = v.blocks
    status = v.status
    counts = v.counts
    titleZh = v.titleZh
    sourceIsChinese = v.sourceIsChinese
  }

  private func refreshEstimate(_ id: Int64) async {
    guard let translation, let e = try? await translation.estimate(id), currentId == id else { return }
    estimate = e
  }

  private var currentId: Int64? { article?.id ?? loadingId }

  /// 打开后顺手把列表里的下一篇切好（TranslationService 缓存最近 3 篇的切段结果）
  private func prefetchNeighbor(of id: Int64) {
    prefetchTask?.cancel()
    guard let rows = app?.list.rows, let i = rows.firstIndex(where: { $0.id == id }), i + 1 < rows.count, let translation else { return }
    let next = rows[i + 1].id
    prefetchTask = Task {
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled else { return }
      _ = try? await translation.view(next)
    }
  }

  private func header(for a: Article, titleZh: String?) -> ReaderBridge.Header {
    let f = app?.feedsById[a.item.feedId]
    let untitled = ArticleListStore.isUntitled(a.item.title)
    let reading: String
    let audioDuration: String?
    if let audio = a.item.audio {
      let dur = (audio.durationSec ?? 0) > 0 ? Self.humanDuration(audio.durationSec!) : ""
      reading = dur
      audioDuration = dur.isEmpty ? nil : dur
    } else {
      reading = "预计阅读 \(max(1, Int((Double(a.wordCount) / 230).rounded()))) 分钟"
      audioDuration = nil
    }
    let validAudioUrl: String? = {
      guard let s = a.item.audio?.url, let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return nil }
      return s
    }()
    return ReaderBridge.Header(
      title: untitled ? "" : a.item.title, titleZh: untitled ? nil : titleZh, url: a.url,
      feedId: f?.id, feedTitle: f?.title, feedIcon: f?.iconUrl, author: a.author,
      dateText: TimeText.relative(a.item.publishedAt), dateTitle: TimeText.fullDate(a.item.publishedAt), readingText: reading,
      summaryOnly: FullTextPolicy.looksLikeSummary(article: a) && FullTextPolicy.hasFetchableURL(a.url),
      audioUrl: validAudioUrl, audioDuration: audioDuration)
  }

  static func humanDuration(_ sec: Int) -> String {
    let total = max(1, Int((Double(sec) / 60).rounded()))
    let h = total / 60, m = total % 60
    if h <= 0 { return "\(total) 分钟" }
    return m > 0 ? "\(h) 小时 \(m) 分钟" : "\(h) 小时"
  }

  // MARK: - 状态同步（列表改了已读/星标时调用）

  func patch(_ id: Int64, read: Bool?, starred: Bool?) {
    guard article?.id == id else { return }
    if let read { article?.item.isRead = read }
    if let starred { article?.item.isStarred = starred }
  }

  // MARK: - 翻译事件（AppStore 分发）

  func translationBlock(_ articleId: Int64, _ blockId: String, _ block: BlockView) {
    guard articleId == article?.id else { return }
    blocks[blockId] = block
    if block.status == .done, firstDoneBlockId == nil { firstDoneBlockId = blockId }
    let running = status == .running
    Task { await bridge.applyBlock(blockId, block, running: running) }
  }

  func translationStatus(_ articleId: Int64, _ s: TranslationStatus, _ c: TranslationCounts) {
    guard articleId == article?.id else { return }
    let was = status
    status = s
    counts = c
    if s == .running, was != .running { Task { await bridge.setRunning(true) } }
    // 结束（含停止、失败）：重新取一次视图，补上标题译文、失败原因、剩余估算
    if s != .running { Task { await syncTranslation(articleId) } }
  }

  /// 标题译文存库后立即显示（列表批量翻译到这篇时也会更新正在看的文章）
  func titleTranslated(_ articleId: Int64, _ zh: String) {
    guard articleId == article?.id, article?.item.titleZh != zh else { return }
    article?.item.titleZh = zh
    titleZh = zh
    if !ArticleListStore.isUntitled(article?.item.title ?? "") { Task { await bridge.setTitleZh(zh) } }
  }

  func translationFatal(_ articleId: Int64, _ e: VersoError) {
    guard articleId == article?.id else { return }
    banner = e
  }

  /// 按最新视图逐段对齐网页（不重新加载、不动滚动位置）；正文已经换了的话整篇重新加载
  private func syncTranslation(_ id: Int64) async {
    guard let translation, let v = try? await translation.view(id), article?.id == id else { return }
    if v.segmentedHtml != shownHtml {
      // 正在打开别的文章，或又开始翻了（等那一次结束）：不动
      guard loadingId == nil || loadingId == id, v.status != .running else { return }
      status = v.status
      let goOn = continueAfterReload
      continueAfterReload = false
      await reloadBody(id)
      app?.list.patchTranslation(id, titleZh: v.titleZh, counts: v.counts)
      if goOn, article?.id == id, loadingId == nil, status != .running, translatable, remaining > 0 { translate() }
      return
    }
    let old = blocks
    apply(view: v)
    let running = v.status == .running
    await bridge.setRunning(running)
    for (bid, b) in v.blocks where old[bid] != b { await bridge.applyBlock(bid, b, running: running) }
    if article?.item.titleZh != v.titleZh {
      article?.item.titleZh = v.titleZh
      if !ArticleListStore.isUntitled(article?.item.title ?? "") { await bridge.setTitleZh(v.titleZh) }
    }
    app?.list.patchTranslation(id, titleZh: v.titleZh, counts: v.counts)
    await refreshEstimate(id)
  }

  // MARK: - 翻译操作

  /// 点「翻译 / 继续翻译」：剩余正文超过 15000 词先确认（S3-18）
  func translate() {
    if estimate?.needsConfirm == true {
      confirmLong = true
    } else {
      start(.continue)
    }
  }

  func start(_ mode: TranslateMode) {
    guard let a = article, let translation else { return }
    banner = nil
    firstDoneBlockId = nil
    app?.noteRead(a.id)
    Task {
      // 库里的正文已经换了（后台刷新、抓全文）：先换上新正文，再按它的段落翻译
      if let v = try? await translation.view(a.id), v.status != .running, v.segmentedHtml != shownHtml { await reloadBody(a.id) }
      guard article?.id == a.id else { return }
      let ids = await bridge.visibleBlockIds()
      do throws(VersoError) {
        try await translation.start(a.id, mode: mode, priorityBlockIds: ids)
      } catch {
        handle(error)
      }
    }
  }

  func stop() {
    continueAfterReload = false
    guard let a = article, let translation else { return }
    Task { await translation.stop(a.id) }
  }

  func clearTranslation() {
    guard let a = article, let translation else { return }
    Task {
      do throws(VersoError) {
        try await translation.clear(a.id)
        await syncTranslation(a.id)
      } catch {
        handle(error)
      }
    }
  }

  private func retryBlock(_ blockId: String) {
    guard let a = article, let translation else { return }
    banner = nil
    // 先本地标成「等待中」：再次失败时网页才会画出新的「重试」按钮（同样的失败状态不会重画）
    let pending = BlockView(status: .pending)
    blocks[blockId] = pending
    Task {
      await bridge.applyBlock(blockId, pending, running: true)
      do throws(VersoError) {
        try await translation.retryBlock(a.id, blockId)
      } catch {
        handle(error)
        await syncTranslation(a.id)
      }
    }
  }

  private func handle(_ e: VersoError) {
    if [.noKey, .auth, .balance].contains(e.code) {
      banner = e
    } else if e.code != .cancelled {
      app?.show(e.message)
    }
  }

  func dismissBanner() { banner = nil }

  func cycleMode() {
    mode = mode.next
    let m = mode.rawValue
    Task { await bridge.setMode(m) }
  }

  // MARK: - 其他操作

  func fetchFullText() {
    guard let articles, let a = article, a.url != nil, fetchingFullTextId != a.id else { return }
    autoFullTextTask?.cancel()
    autoFullTextTask = nil
    let articleId = a.id
    fetchingFullTextId = articleId
    Task {
      defer { if fetchingFullTextId == articleId { fetchingFullTextId = nil } }
      do throws(VersoError) {
        _ = try await articles.fetchFullText(articleId)
        app?.show("已抓取全文")
        app?.list.fullTextSaved(articleId)
        await reloadBody(articleId)
      } catch {
        Log.error("抓取全文失败 article=\(articleId)：\(error.detail ?? error.message)", "fulltext")
        app?.show(error.message, action: "在浏览器中打开", duration: .seconds(8)) { self.app?.openExternal(a.url) }
      }
    }
  }

  /// 编辑订阅里打开「总是抓取全文」后：清掉该源的自动抓取冷却记录，若当前正打开该源文章则立刻抓全文
  func onFeedAlwaysFullTextEnabled(feedId: Int64) {
    autoFullTextAttempted = autoFullTextAttempted.filter { $0.value != feedId }
    if let current = article, current.item.feedId == feedId {
      maybeAutoFetchFullText(for: current, delay: .zero, forceFeedAlwaysFullText: true, forceRetry: true)
    }
  }

  /// 刷新完成后：若当前打开的文章在库里被更长的 RSS 正文升级了（且未在翻译中），无缝重载
  func refreshIfBodyChanged() {
    guard let articles, let current = article, status != .running, fetchingFullTextId != current.id else { return }
    let id = current.id
    let oldHtml = current.contentHtml
    Task {
      guard let latest = try? await articles.get(id), self.article?.id == id, self.status != .running else { return }
      if latest.contentHtml != oldHtml {
        await self.reloadBody(id)
      }
    }
  }

  /// 打开疑似摘要文章或开启了「总是抓取全文」的源时，后台自动尝试抓取全文；失败静默回退 RSS 原文
  /// 与 maybeAutoFetchFullText 的判断相同（不含 forceRetry）
  private func autoFetchWouldRun(_ a: Article) -> Bool {
    let feedAlways = app?.feedsById[a.item.feedId]?.alwaysFullText ?? false
    return articles != nil && FullTextPolicy.shouldAutoFetchOnOpen(article: a, feedAlwaysFullText: feedAlways)
      && autoFullTextAttempted[a.id] == nil && fetchingFullTextId != a.id
  }

  private func maybeAutoFetchFullText(
    for a: Article, delay: Duration, forceFeedAlwaysFullText: Bool = false, forceRetry: Bool = false
  ) {
    guard let articles else { return }
    let feedAlways = forceFeedAlwaysFullText || (app?.feedsById[a.item.feedId]?.alwaysFullText ?? false)
    guard FullTextPolicy.shouldAutoFetchOnOpen(article: a, feedAlwaysFullText: feedAlways) else { return }
    guard forceRetry || autoFullTextAttempted[a.id] == nil else { return }
    guard fetchingFullTextId != a.id else { return }

    autoFullTextTask?.cancel()
    let articleId = a.id
    let feedId = a.item.feedId
    autoFullTextTask = Task {
      if delay > .zero {
        try? await Task.sleep(for: delay)
      }
      guard !Task.isCancelled, self.article?.id == articleId, self.fetchingFullTextId != articleId else { return }
      self.autoFullTextAttempted[articleId] = feedId
      self.fetchingFullTextId = articleId
      defer { if self.fetchingFullTextId == articleId { self.fetchingFullTextId = nil } }
      do throws(VersoError) {
        _ = try await articles.fetchFullText(articleId)
        guard !Task.isCancelled else { return }
        self.app?.list.fullTextSaved(articleId)
        await self.reloadBody(articleId)
      } catch {
        if error.code != .cancelled {
          Log.info("自动抓取全文未命中 article=\(articleId)：\(error.detail ?? error.message)")
        }
        await self.revealIfPending(articleId, final: true)
      }
    }
  }

  // MARK: - 摘录高亮（N1-02）

  /// 按 highlightSource 重画当前文章的高亮：打开文章后自动调用；摘录增删改后也调用
  func refreshHighlights() async {
    guard let a = article, let highlightSource else { return }
    highlightSeq += 1
    let seq = highlightSeq
    let gen = contentGen
    let anchors = await highlightSource(a.id)
    guard seq == highlightSeq, gen == contentGen, article?.id == a.id else { return }
    await setHighlights(anchors, seq: seq, gen: gen)
  }

  /// 把 hash 版锚点换成当前段落 id 交给阅读页画；记下找不到原句的摘录（被更新的请求或换了正文时作废）
  private func setHighlights(_ anchors: [HighlightAnchor], seq: Int, gen: Int) async {
    let missing = await bridge.setHighlights(anchors.map { blockHashMap.highlight($0) })
    guard seq == highlightSeq, gen == contentGen else { return }
    missingHighlightIds = missing
    // 「本文笔记」抽屉：标出找不到原句的，开着时重读（不让正文等它）
    if let id = article?.id, let drawer = app?.articleNotes { Task { await drawer.highlightsDrawn(articleId: id, missing: missing) } }
  }

  /// 换文章 / 重载正文：代次 +1，立即清掉选区、点到的高亮、找不到的列表，浮层与高亮面板一起收起
  private func beginNewContent() {
    contentGen += 1
    selection = nil
    clickedHighlight = nil
    missingHighlightIds = []
    app?.readerNotes.articleChanged()
  }

  /// 从笔记库跳回原文：滚到高亮处并脉冲；当前文章里找不到返回 false
  func scrollToHighlight(_ excerptId: Int64) async -> Bool {
    await bridge.scrollToHighlight(excerptId)
  }

  /// 笔记库「跳回原文」：文章已打开就直接滚过去，否则等打开后再滚
  func reveal(_ excerptId: Int64, inArticle articleId: Int64) {
    pendingReveal = (articleId, excerptId)
    if article?.id == articleId, loadingId == nil {
      Task { await revealIfPending(articleId, final: true) }
    }
  }

  /// final 为 false：找不到时先不提示，留着等抓全文后的重载再试
  private func revealIfPending(_ articleId: Int64, final: Bool) async {
    guard let p = pendingReveal, p.articleId == articleId else { return }
    pendingReveal = nil
    // 从笔记页切回来时正文栏刚挂回窗口，等一拍布局再滚
    try? await Task.sleep(for: .milliseconds(120))
    guard article?.id == articleId else { return }
    var found = false
    if !missingHighlightIds.contains(p.excerptId) { found = await scrollToHighlight(p.excerptId) }
    if found { return }
    if final {
      app?.show("原文已变更，找不到这段了")
    } else if pendingReveal == nil {
      pendingReveal = p
    }
  }

  /// 保存摘录后：清掉缓存的选区和网页里的选区
  func clearSelection() {
    selection = nil
    pendingSelectionClears += 1
    Task {
      await bridge.clearSelection()
      pendingSelectionClears -= 1
      selection = nil
    }
  }

  // MARK: - 文末的上一篇 / 下一篇

  /// 列表的内容、顺序或范围变了：和网页上画着的不同才更新
  func navChanged() {
    guard let id = article?.id, loadingId == nil else { return }
    app?.list.loadAhead(of: id)
    let nav = app?.list.nav(for: id)
    guard nav != shownNav else { return }
    shownNav = nav
    Task { await bridge.setNav(nav) }
  }

  /// 进入 / 退出专注（FocusStore 刚改完状态，界面还没重排）
  func focusChanged(_ on: Bool) {
    // 正文要左右移动，浮层按老位置摆着就对不上了；草稿照旧留着
    app?.readerNotes.dismissForOutsideAction()
    if let id = article?.id, loadingId == nil { shownNav = app?.list.nav(for: id) }
    madeBridge?.setFocus(on, nav: shownNav)
    // 列表收起后键盘焦点会落空：交给正文，方向键、PageDown 才能滚
    if on, let web = madeBridge?.webView { web.window?.makeFirstResponder(web) }
    navChanged()
  }

  // MARK: - 阅读位置

  private func savedProgress(_ id: Int64) async -> ReadingProgress? {
    await positionTask?.value
    return try? await positions?.progress([id])[id]
  }

  /// 读到末尾、滚回开头就清掉，其余存下来
  static func progress(from p: ReaderBridge.Position) -> ReadingProgress? {
    p.end || p.percent < 1 ? nil : ReadingProgress(percent: p.percent, blockHash: p.blockHash, blockOffset: p.blockOffset)
  }

  /// 手动标为已读：清掉位置。正开着这篇时，刚滚动完还没报的位置也作废
  func clearPosition(_ id: Int64) {
    guard let madeBridge, article?.id == id else { return setPosition(id, nil) }
    forgettingPosition = id
    setPosition(id, nil) { [weak self] in
      await madeBridge.forgetPosition()
      self?.positionPending = false
      self?.forgettingPosition = nil
    }
  }

  /// 存（nil = 清掉）并更新列表里的「读到 40%」。失败不打扰用户
  private func setPosition(_ id: Int64, _ progress: ReadingProgress?, first: (() async -> Void)? = nil) {
    guard let positions else { return }
    positionSaves += 1
    let previous = positionTask
    positionTask = Task {
      await first?()
      await previous?.value
      do throws(VersoError) {
        if let progress { try await positions.saveProgress(id, progress) } else { try await positions.clearProgress(id) }
        app?.list.progressChanged(id, progress)
      } catch {
        Log.error("保存阅读位置失败：\(error.detail ?? error.message)")
      }
      positionSaves -= 1
    }
  }

  /// 退出前、正文栏拆掉前：刚滚动完还没报的位置也取来存好
  func flushPosition() async {
    if positionPending, let p = await madeBridge?.takePosition() { setPosition(p.articleId, Self.progress(from: p)) }
    positionPending = false
    await positionTask?.value
  }

  func scrollPage(up: Bool) {
    Task { await bridge.scrollPage(up: up) }
  }

  func applyAppearance(_ s: VersoModels.Settings) {
    let a = ReaderBridge.Appearance(s)
    pendingAppearance = a
    guard let b = madeBridge else { return }
    Task { await b.setAppearance(a) }
  }

  // MARK: - 阅读页消息

  private func handle(_ msg: ReaderBridge.Message) {
    switch msg {
    case .openImage(let src, let srcset, let linkHref):
      guard let pick = SrcsetParser.pickOriginalImage(src: src, srcset: srcset, linkHref: linkHref),
        let url = URL(string: pick.src)
      else { return }
      app?.image = ImageViewerItem(src: url, fallback: URL(string: pick.fallback))
    case .openFeed(let id):
      app?.select(.feed(id))
    case .fetchFullText:
      fetchFullText()
    case .openAudio:
      if let url = audioURL { NSWorkspace.shared.open(url) }
    case .scrollProgress(let sticky, let percent):
      if headerSticky != sticky { headerSticky = sticky }
      if scrollPercent != percent {
        scrollPercent = percent
        positionPending = article != nil
      }
    case .readingPosition(let p):
      positionPending = false
      guard p.articleId != forgettingPosition else { return }
      setPosition(p.articleId, Self.progress(from: p))
    case .openNeighbor(let articleId, let targetId):
      if article?.id == articleId, loadingId == nil { app?.list.select(targetId) }
    // 读文章的桥不会发
    case .openBookLink, .openNote, .noteClosed, .noteOpened, .pages, .pageEdge: break
    case .find(let r): find.changed(r)
    case .backToList:
      app?.focus.exit()
    case .retryBlock(let id):
      retryBlock(id)
    case .selectionChanged(let sel):
      // 清选区还没执行完时到达的，是清除之前排进来的旧上报
      guard pendingSelectionClears == 0 else { return }
      selection = sel
      app?.readerNotes.selectionChanged(sel, articleId: article?.id)
    case .selectionCleared:
      if selection != nil { selection = nil }
      app?.readerNotes.selectionCleared()
    case .highlightClicked(let excerptId, let rect, _, let bounds):
      clickedHighlight = HighlightClick(excerptId: excerptId, rect: rect)
      app?.readerNotes.highlightTapped(excerptId, rect: rect, bounds: bounds)
    case .highlightContextMenu(let excerptId, let point, let rect):
      app?.readerNotes.highlightContextMenu(excerptId, at: point, rect: rect)
    }
  }
}
