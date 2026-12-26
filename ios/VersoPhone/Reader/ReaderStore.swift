// 手机阅读页的状态（移植自 Mac 的 Sources/VersoApp/Stores/ReaderStore.swift，去掉 AppStore 依赖）：
// 打开文章 → TranslationService.view（切段 + 已有译文）→ VersoReader.loadArticle → 标为已读；
// 翻译事件直接订阅 EventBus（只认本篇）；对照 / 译文 / 原文切换；顶栏 / 底栏自动收起；选区与高亮（给 M4）。
//
// 与 Mac 的不同：手机上没有「翻译」按钮——文章可译、当前模式要看译文（对照 / 译文）且还没译完时，打开就自动开始翻译
// （超长文仍先确认）；切到「原文」不翻。没有 Key 时横幅提示去设置，从设置回来自动接着翻。

import Foundation
import Observation
import VersoDOM
import VersoFeeds
import VersoModels
import VersoStorage
import VersoTranslation

/// 对照 / 只看译文 / 只看原文（rawValue 与 reader-bridge.js 的 setMode 一致）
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

  /// 这个模式要看译文
  var wantsTranslation: Bool { self != .original }
}

/// 往下读收起顶栏 / 底栏，往上滑或回到顶部时出现（与设计稿 Main.dc.html 的 onScroll 相同的阈值）
struct BarAutoHide: Equatable {
  private(set) var hidden = false
  private var lastY: Double = 0

  /// 返回 true 表示 hidden 变了。程序滚动（userDriven = false）只更新基准，不收起；回到顶部总会出现
  mutating func update(y: Double, userDriven: Bool) -> Bool {
    defer { lastY = y }
    let was = hidden
    if y < 20 {
      hidden = false
    } else if userDriven {
      if y > lastY + 6, y > 60 { hidden = true } else if y < lastY - 6 { hidden = false }
    }
    return hidden != was
  }

  mutating func show() { hidden = false }
}

@MainActor
@Observable
final class ReaderStore {
  /// 依赖（测试里换成假的）
  struct Services {
    var articles: (any ArticleService)?
    var translation: (any TranslationService)?
    /// 每段 id → para_hash（TranslationCoordinator.blockHashes，复用切段缓存）
    var blockHashes: ((Int64) async -> [String: String]?)?
    var feed: ((Int64) async -> Feed?)?
    var notes: (any NoteService)?
    var settings: (any SettingsService)?
    var events: (any EventBus)?
    var autoFullTextAttempts = AutoFullTextAttempts()
  }

  let articleId: Int64
  @ObservationIgnored let bridge: ReaderBridge
  @ObservationIgnored private let svc: Services

  private(set) var article: Article?
  private(set) var feed: Feed?
  private(set) var error: String?
  private(set) var mode: ReadMode = .bilingual

  // MARK: 翻译状态（逐段内容不进 Observation，避免流式更新时重算 SwiftUI）
  private(set) var status: TranslationStatus = .none
  private(set) var counts = TranslationCounts(total: 0, done: 0, failed: 0)
  private(set) var estimate: Estimate?
  private(set) var sourceIsChinese = false
  /// NO_KEY / AUTH / BALANCE（横幅）
  private(set) var banner: VersoError?
  /// 其他没开始成的翻译（离线、超时等）：一行提示 + 重试
  private(set) var notice: String?
  var confirmLong = false
  var confirmRetranslate = false
  @ObservationIgnored private var blocks: [String: BlockView] = [:]
  @ObservationIgnored private var segmentedHtml: String?
  @ObservationIgnored private var titleZh: String?
  /// 第一段译文上屏的段落 id（测试核对用）
  @ObservationIgnored private(set) var firstDoneBlockId: String?

  // MARK: 栏
  /// 滚动基准不进 Observation（每帧都变），只有 hidden 变了才更新 barsHiddenByScroll
  @ObservationIgnored private var bars = BarAutoHide()
  private(set) var barsHiddenByScroll = false
  /// 有选区、点开了已有高亮时栏不收起（M4 的摘录栏在底栏位置）
  var barsHidden: Bool { barsHiddenByScroll && selection == nil && clickedHighlight == nil }

  // MARK: 设置
  private(set) var settings = VersoModels.Settings()
  @ObservationIgnored var systemReduceMotion = false

  // MARK: 摘录（M4 用；见 ReaderSelection.swift 的说明）
  /// 当前选区（长按选中文字后由 JS 防抖上报）：哪一段、哪一侧、文字范围都在里面。收起、滚动、换文章时为 nil
  private(set) var selection: ReaderBridge.Selection?
  /// 点开的已有高亮（M4：非 nil 时底栏是这条高亮的摘录栏）。再点同一条、手指滚动、新选区、换文章时置 nil
  var clickedHighlight: HighlightClick?
  /// 摘录服务（M4 的 ReaderExcerptStore 用）
  var noteService: (any NoteService)? { svc.notes }
  /// 当前文章的段落 id ↔ hash（存摘录前把 blockId 换成 hash）
  @ObservationIgnored private(set) var blockHashMap = BlockHashMap()
  /// 当前文章里找不到原句的摘录
  private(set) var missingHighlightIds: [Int64] = []
  /// 选区变化时额外通知（M4 想在 Store 之外接收时用；界面一般直接读 selection）
  @ObservationIgnored var onSelection: ((ReaderBridge.Selection?) -> Void)?
  @ObservationIgnored private var pendingRevealExcerpt: Int64?
  /// 从笔记列表跳来的：没有「下一篇」的顺序
  let openedFromExcerpt: Bool
  @ObservationIgnored private var pendingSelectionClears = 0
  @ObservationIgnored private var highlightSeq = 0

  struct HighlightClick: Equatable {
    var excerptId: Int64
    var rect: ReaderBridge.Rect
  }

  /// 外部链接 / 打开订阅源：交给界面（openURL、Router）
  @ObservationIgnored var openURL: ((URL) -> Void)?
  @ObservationIgnored var openFeed: ((Int64) -> Void)?
  @ObservationIgnored var openNext: ((Int64) -> Void)?
  /// 外层 nil = 没有顺序（不显示）；内层 nil = 已经是最后一篇
  @ObservationIgnored private var next: NextArticle??

  @ObservationIgnored private var tasks: [Task<Void, Never>] = []
  @ObservationIgnored private var started = false
  /// 离开阅读页后置 true：挂起中的加载 / 翻译 / 抓全文返回后不再继续
  @ObservationIgnored private var isLeft = false
  /// 已向翻译服务发起过 start，尚未收到结束状态前离开时也要补发 stop
  @ObservationIgnored private var translationRequested = false
  /// 用户点了停止：之后因为换正文重新加载时不自动接着翻
  @ObservationIgnored private var stoppedByUser = false
  /// 被用户标为未读后，这次打开期间不再自动标已读
  @ObservationIgnored private var keptUnread = false

  init(articleId: Int64, excerptId: Int64? = nil, services: Services, bridge: ReaderBridge? = nil) {
    self.articleId = articleId
    self.svc = services
    self.bridge = bridge ?? ReaderBridge()
    pendingRevealExcerpt = excerptId
    openedFromExcerpt = excerptId != nil
    self.bridge.onMessage = { [weak self] in self?.handle($0) }
    self.bridge.onScroll = { [weak self] y, user in self?.scrolled(y: y, userDriven: user) }
    self.bridge.onProcessTerminated = { [weak self] in self?.recoverAfterProcessTermination() }
  }

  convenience init(articleId: Int64, excerptId: Int64?, env: PhoneEnvironment) {
    let db = env.db
    let coordinator = env.translation
    self.init(
      articleId: articleId, excerptId: excerptId,
      services: Services(
        articles: env.kit?.articles, translation: coordinator,
        blockHashes: { id in try? await coordinator?.blockHashes(id) },
        feed: { id in db.flatMap { try? FeedRepository($0).feed(id) } },
        notes: env.notes, settings: env.settings, events: env.events,
        autoFullTextAttempts: env.autoFullTextAttempts))
  }

  // MARK: - 生命周期

  /// 界面出现时调用一次：订阅翻译事件和设置，打开文章
  func start() {
    guard !started, !isLeft else { return }
    started = true
    if let events = svc.events {
      let stream = events.stream()
      tasks.append(Task { [weak self] in
        for await e in stream {
          guard let self, !self.isLeft else { return }
          self.receive(e)
        }
      })
    }
    if let s = svc.settings {
      tasks.append(Task { [weak self] in
        if let (v, _) = try? await s.get() {
          guard let self, !self.isLeft else { return }
          self.applySettings(v)
        }
        for await v in s.observe() {
          guard let self, !self.isLeft else { return }
          self.applySettings(v)
        }
      })
    }
    tasks.append(Task { [weak self] in await self?.load(markRead: true) })
  }

  /// 离开阅读页（从导航栈移除）：正在翻译就停下，已翻好的段落保留；停掉订阅
  func leave() {
    isLeft = true
    if (status == .running || translationRequested), let t = svc.translation {
      let id = articleId
      Task { await t.stop(id) }
    }
    translationRequested = false
    tasks.forEach { $0.cancel() }
    tasks.removeAll()
    bridge.invalidate()
  }

  /// 从设置页回来：之前因为没 Key / 验证失败 / 余额不足停下的，接着翻
  func resumeAfterSettings() {
    guard let code = banner?.code, [.noKey, .auth, .balance].contains(code) else { return }
    banner = nil
    autoTranslateIfNeeded()
  }

  // MARK: - 打开

  func load(markRead: Bool, allowAutoFullText: Bool = true) async {
    guard !Task.isCancelled, !isLeft else { return }
    guard let articles = svc.articles, let translation = svc.translation else {
      error = "服务没有准备好"
      return
    }
    do throws(VersoError) {
      var a = try await articles.get(articleId)
      guard !Task.isCancelled, !isLeft else { return }
      let v = try await translation.view(articleId)
      guard !Task.isCancelled, !isLeft else { return }
      let hashes = await svc.blockHashes?(articleId) ?? [:]
      guard !Task.isCancelled, !isLeft else { return }
      let f = await svc.feed?(a.item.feedId)
      guard !Task.isCancelled, !isLeft else { return }
      if markRead, !a.item.isRead, !keptUnread {
        try? await articles.markRead([articleId], true)
        a.item.isRead = true
      }
      guard !Task.isCancelled, !isLeft else { return }
      apply(view: v)
      segmentedHtml = v.segmentedHtml
      titleZh = v.titleZh
      feed = f
      let payload = ReaderBridge.LoadPayload(
        articleId: a.id, segmentedHtml: v.segmentedHtml, blocks: v.blocks, running: v.status == .running, mode: mode.rawValue,
        lang: v.counts.total > 0 ? "en" : "zh", header: Self.header(for: a, feed: f, titleZh: v.titleZh))
      beginNewContent()
      blockHashMap = BlockHashMap(hashes)
      await bridge.loadArticle(payload)
      guard !Task.isCancelled, !isLeft else { return }
      article = a
      await refreshHighlights()
      guard !Task.isCancelled, !isLeft else { return }
      // 要自动抓全文时，定位摘录和自动翻译都等抓完（原句可能只在全文里，也避免先翻一遍摘要）
      if allowAutoFullText, autoFetchFullText(a, feed: f) {
        await refreshEstimate()
        return
      }
      await revealPending()
      guard !Task.isCancelled, !isLeft else { return }
      await refreshEstimate()
      guard !Task.isCancelled, !isLeft else { return }
      if !stoppedByUser { autoTranslateIfNeeded() }
    } catch {
      guard !Task.isCancelled, !isLeft else { return }
      self.error = error.message
    }
  }

  /// 正文画好后在文末放「下一篇」
  func showNext(from sequence: any ReadingSequence) async {
    guard article != nil, next == nil else { return }
    let n = await sequence.next(after: articleId)
    guard !Task.isCancelled, !isLeft else { return }
    next = .some(n)
    await bridge.setNext(n)
  }

  /// WebContent 进程被回收后重放正文、译文、外观、留白与高亮（不重复标已读）
  private func recoverAfterProcessTermination() {
    guard !isLeft, article != nil, segmentedHtml != nil else { return }
    tasks.append(Task { [weak self] in
      await self?.replayContent()
    })
  }

  private func replayContent() async {
    guard !Task.isCancelled, !isLeft, let a = article, let html = segmentedHtml else { return }
    beginNewContent()
    await bridge.setAppearance(Self.appearance(settings, systemReduceMotion: systemReduceMotion))
    await bridge.reapplyInsets()
    guard !Task.isCancelled, !isLeft else { return }
    let payload = ReaderBridge.LoadPayload(
      articleId: a.id, segmentedHtml: html, blocks: blocks, running: status == .running, mode: mode.rawValue,
      lang: counts.total > 0 ? "en" : "zh", header: Self.header(for: a, feed: feed, titleZh: titleZh))
    await bridge.loadArticle(payload)
    guard !Task.isCancelled, !isLeft else { return }
    await refreshHighlights()
    if let next { await bridge.setNext(next) }
  }

  /// 正文在库里换了（抓到全文）：重新加载。翻译还在进行时先停下，等它的结束事件到了由 syncTranslation 换正文，
  /// 免得旧正文的译文事件落到新正文的段落上（段落 id 按位置编号）
  private func reloadBody() async {
    guard !isLeft else { return }
    if status == .running {
      await svc.translation?.stop(articleId)
    } else {
      await load(markRead: false, allowAutoFullText: false)
    }
  }

  private func apply(view v: TranslationView) {
    blocks = v.blocks
    status = v.status
    counts = v.counts
    sourceIsChinese = v.sourceIsChinese
  }

  private func refreshEstimate() async {
    guard let t = svc.translation, let e = try? await t.estimate(articleId) else { return }
    estimate = e
  }

  static func isUntitled(_ title: String) -> Bool {
    let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty || t == "(无标题)"
  }

  static func isAllowedHTTPURL(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased() else { return false }
    return scheme == "http" || scheme == "https"
  }

  /// 头部：标题、译文标题、源 · 日期 · 约 N 分钟
  static func header(for a: Article, feed f: Feed?, titleZh: String?, now: Date = Date()) -> ReaderBridge.Header {
    let untitled = isUntitled(a.item.title)
    let date = Date(timeIntervalSince1970: Double(a.item.publishedAt) / 1000)
    let audioUrl: String? = {
      guard let s = a.item.audio?.url, let u = URL(string: s), isAllowedHTTPURL(u) else { return nil }
      return s
    }()
    return ReaderBridge.Header(
      title: untitled ? "" : a.item.title, titleZh: untitled ? nil : titleZh, url: a.url,
      feedId: f?.id, feedTitle: f?.title, feedIcon: f?.iconUrl, author: a.author,
      dateText: dateText(date, now: now), dateTitle: dateText(date, now: .distantPast),
      readingText: "约 \(max(1, Int((Double(a.wordCount) / 230).rounded()))) 分钟",
      summaryOnly: FullTextPolicy.looksLikeSummary(article: a) && FullTextPolicy.hasFetchableURL(a.url),
      audioUrl: audioUrl, audioDuration: nil)
  }

  /// 「12 月 15 日」；不是今年的带上年份
  static func dateText(_ d: Date, now: Date) -> String {
    let cal = Calendar.current
    let c = cal.dateComponents([.year, .month, .day], from: d)
    let thisYear = cal.component(.year, from: now) == c.year
    return (thisYear ? "" : "\(c.year ?? 0) 年 ") + "\(c.month ?? 0) 月 \(c.day ?? 0) 日"
  }

  // MARK: - 翻译

  var translatable: Bool { counts.total > 0 && !sourceIsChinese }
  var hasSome: Bool { counts.done > 0 }
  var remaining: Int { estimate?.remainingBlocks ?? 0 }
  var estimatedTokens: Int { (estimate?.inputTokens ?? 0) + (estimate?.outputTokens ?? 0) }
  var retranslateTokens: Int { (estimate?.inputTokens ?? 0) + counts.total * 120 }

  /// 打开后 / 切到对照或译文后：没译完就开始翻（超长文先确认；已经失败过、有横幅时不自动重来）
  func autoTranslateIfNeeded() {
    guard !isLeft, article != nil, translatable, mode.wantsTranslation, banner == nil, !autoFetchingFullText else { return }
    guard status == .none || status == .partial else { return }
    translate()
  }

  /// 剩余正文超过 15000 词先确认（S3-18）
  func translate() {
    if estimate?.needsConfirm == true {
      confirmLong = true
    } else {
      startTranslation(.continue)
    }
  }

  func startTranslation(_ m: TranslateMode) {
    guard !isLeft, article != nil, let t = svc.translation else { return }
    banner = nil
    notice = nil
    stoppedByUser = false
    firstDoneBlockId = nil
    let id = articleId
    tasks.append(Task { [weak self] in
      guard let self, !Task.isCancelled, !self.isLeft else { return }
      let ids = await self.bridge.visibleBlockIds()
      guard !Task.isCancelled, !self.isLeft else { return }
      self.translationRequested = true
      do throws(VersoError) {
        try await t.start(id, mode: m, priorityBlockIds: ids)
        if Task.isCancelled || self.isLeft { await t.stop(id) }
      } catch {
        guard !Task.isCancelled, !self.isLeft else { return }
        self.translationRequested = false
        self.fail(error)
      }
    })
  }

  func stopTranslation() {
    guard let t = svc.translation else { return }
    stoppedByUser = true
    translationRequested = false
    let id = articleId
    Task { await t.stop(id) }
  }

  private func retryBlock(_ blockId: String) {
    guard !isLeft, let t = svc.translation else { return }
    banner = nil
    // 先本地标成「等待中」：再次失败时网页才会画出新的「重试」按钮
    let pending = BlockView(status: .pending)
    blocks[blockId] = pending
    let id = articleId
    tasks.append(Task { [weak self] in
      guard let self, !Task.isCancelled, !self.isLeft else { return }
      await self.bridge.applyBlock(blockId, pending, running: true)
      guard !Task.isCancelled, !self.isLeft else { return }
      do throws(VersoError) {
        try await t.retryBlock(id, blockId)
      } catch {
        guard !Task.isCancelled, !self.isLeft else { return }
        self.fail(error)
        await self.syncTranslation()
      }
    })
  }

  private func fail(_ e: VersoError) {
    if [.noKey, .auth, .balance].contains(e.code) {
      banner = e
    } else if e.code != .cancelled {
      notice = e.message
    }
  }

  func dismissBanner() { banner = nil }
  func dismissNotice() { notice = nil }

  // MARK: - 翻译事件

  func receive(_ e: VersoEvent) {
    guard !isLeft else { return }
    switch e {
    case .translationBlock(.article(let aid), let bid, let block) where aid == articleId:
      blocks[bid] = block
      if block.status == .done, firstDoneBlockId == nil { firstDoneBlockId = bid }
      let running = status == .running
      Task { [weak self] in await self?.bridge.applyBlock(bid, block, running: running) }
    case .translationStatus(.article(let aid), let s, let c) where aid == articleId:
      let was = status
      status = s
      counts = c
      if s != .running { translationRequested = false }
      if s == .running, was != .running { Task { [weak self] in await self?.bridge.setRunning(true) } }
      // 结束（含停止、失败）：重新取一次视图，补上标题译文、失败原因、剩余估算
      if s != .running { Task { [weak self] in await self?.syncTranslation() } }
    case .titleTranslated(let aid, let zh) where aid == articleId:
      guard article?.item.titleZh != zh || titleZh != zh else { return }
      article?.item.titleZh = zh
      titleZh = zh
      if !Self.isUntitled(article?.item.title ?? "") { Task { [weak self] in await self?.bridge.setTitleZh(zh) } }
    case .translationFatal(.article(let aid), let err) where aid == articleId:
      banner = err
    default:
      break
    }
  }

  /// 按最新视图逐段对齐网页（不重新加载、不动滚动位置）；正文已经换了的话整篇重新加载
  private func syncTranslation() async {
    guard !isLeft, let t = svc.translation, let v = try? await t.view(articleId) else { return }
    guard !isLeft else { return }
    // 正文已经换了：段落对不上，整篇重新加载（又开始翻了就等那一次结束）
    if let segmentedHtml, v.segmentedHtml != segmentedHtml {
      guard v.status != .running else { return }
      status = v.status
      await load(markRead: false, allowAutoFullText: false)
      return
    }
    let old = blocks
    apply(view: v)
    let running = v.status == .running
    await bridge.setRunning(running)
    for (bid, b) in v.blocks where old[bid] != b { await bridge.applyBlock(bid, b, running: running) }
    if article?.item.titleZh != v.titleZh || titleZh != v.titleZh {
      article?.item.titleZh = v.titleZh
      titleZh = v.titleZh
      if !Self.isUntitled(article?.item.title ?? "") { await bridge.setTitleZh(v.titleZh) }
    }
    await refreshEstimate()
  }

  // MARK: - 模式

  /// 切换「对照 / 译文 / 原文」：JS 按视口顶部第一段对齐，阅读位置不变；切到要看译文的模式时没译完就开始翻
  func setMode(_ m: ReadMode) {
    guard m != mode else { return }
    mode = m
    tasks.append(Task { [weak self] in
      guard let self, !Task.isCancelled, !self.isLeft else { return }
      await self.bridge.setMode(m.rawValue)
      guard !Task.isCancelled, !self.isLeft else { return }
      self.autoTranslateIfNeeded()
    })
  }

  // MARK: - 菜单操作

  func toggleStar() {
    guard let a = article, let articles = svc.articles else { return }
    let next = !a.item.isStarred
    article?.item.isStarred = next
    Task {
      do throws(VersoError) {
        try await articles.star(a.id, next)
      } catch {
        article?.item.isStarred = !next
        notice = error.message
      }
    }
  }

  func markUnread() {
    guard let articles = svc.articles else { return }
    keptUnread = true
    article?.item.isRead = false
    let id = articleId
    Task { try? await articles.markRead([id], false) }
  }

  // MARK: - 栏

  func scrolled(y: Double, userDriven: Bool) {
    if userDriven, clickedHighlight != nil { clickedHighlight = nil }
    if bars.update(y: y, userDriven: userDriven) { barsHiddenByScroll = bars.hidden }
  }

  func showBars() {
    bars.show()
    if barsHiddenByScroll { barsHiddenByScroll = false }
  }

  // MARK: - 外观

  private func applySettings(_ s: VersoModels.Settings) {
    settings = s
    let a = Self.appearance(s, systemReduceMotion: systemReduceMotion)
    Task { await bridge.setAppearance(a) }
  }

  func setSystemReduceMotion(_ on: Bool) {
    systemReduceMotion = on
    applySettings(settings)
  }

  /// 手机正文比 Mac 大 1px（设置里的 16 → 17px，与设计稿一致）；译文恒不用引用格式
  static func appearance(_ s: VersoModels.Settings, systemReduceMotion: Bool) -> ReaderBridge.Appearance {
    ReaderBridge.Appearance(
      font: s.readerFont.rawValue, fontSize: phoneFontSize(s.readerFontSize), lineHeight: s.readerLineHeight.rawValue,
      accent: s.accentColor.rawValue, quoteStyle: false, scheme: s.theme.rawValue, reduceMotion: s.reduceMotion || systemReduceMotion)
  }

  static func phoneFontSize(_ setting: Int) -> Int { setting + 1 }

  /// Aa 面板：改阅读设置（与 Mac 共用同一组设置项；范围 15…18）
  func updateSettings(_ edit: @escaping @Sendable (inout VersoModels.Settings) -> Void) {
    guard let s = svc.settings else { return }
    let prev = settings
    var local = prev
    edit(&local)
    applySettings(local)
    Task { [weak self] in
      do throws(VersoError) {
        _ = try await s.update(edit)
      } catch {
        guard let self, !self.isLeft else { return }
        self.applySettings(prev)
        self.notice = error.message
      }
    }
  }

  // MARK: - 摘录 / 高亮（M4）

  /// 按本文摘录重画高亮：打开文章后自动调用；M4 增删改摘录后也调用
  func refreshHighlights() async {
    guard article != nil || pendingRevealExcerpt != nil, let notes = svc.notes else { return }
    highlightSeq += 1
    let seq = highlightSeq
    let anchors = ((try? await notes.excerpts(forArticle: articleId)) ?? []).map(HighlightAnchor.init)
    guard seq == highlightSeq else { return }
    let missing = await bridge.setHighlights(anchors.map { blockHashMap.highlight($0) })
    guard seq == highlightSeq else { return }
    missingHighlightIds = missing
  }

  /// excerptId 入口：高亮画好后滚到那一句（找不到就提示）
  private func revealPending() async {
    guard let ex = pendingRevealExcerpt else { return }
    pendingRevealExcerpt = nil
    var found = false
    if !missingHighlightIds.contains(ex) { found = await bridge.scrollToHighlight(ex) }
    if !found { notice = "原文已变更，找不到这段了" }
  }

  /// 清掉缓存的选区和网页里的选区（M4 保存摘录后调用）
  func clearSelection() {
    setSelection(nil)
    pendingSelectionClears += 1
    Task {
      await bridge.clearSelection()
      pendingSelectionClears -= 1
    }
  }

  private func setSelection(_ s: ReaderBridge.Selection?) {
    guard selection != s else { return }
    selection = s
    if s != nil {
      clickedHighlight = nil
      showBars()
    }
    onSelection?(s)
  }

  private func beginNewContent() {
    setSelection(nil)
    clickedHighlight = nil
    missingHighlightIds = []
  }

  // MARK: - 阅读页消息

  func handle(_ msg: ReaderBridge.Message) {
    switch msg {
    case .openLink(let url):
      if Self.isAllowedHTTPURL(url) { openURL?(url) }
    case .openImage(let src, let srcset, let linkHref):
      // 第一版不做看图器：用系统浏览器打开原图
      if let pick = SrcsetParser.pickOriginalImage(src: src, srcset: srcset, linkHref: linkHref),
         let u = URL(string: pick.src), Self.isAllowedHTTPURL(u) {
        openURL?(u)
      }
    case .openFeed(let id):
      openFeed?(id)
    case .fetchFullText:
      fetchFullText()
    case .openAudio:
      if let s = article?.item.audio?.url, let u = URL(string: s), Self.isAllowedHTTPURL(u) { openURL?(u) }
    case .openNext:
      if let n = next ?? nil { openNext?(n.id) }
    case .scrollProgress:
      break
    case .retryBlock(let id):
      retryBlock(id)
    case .selectionChanged(let sel):
      // 清选区还没执行完时到达的，是清除之前排进来的旧上报
      guard pendingSelectionClears == 0 else { return }
      setSelection(sel)
    case .selectionCleared:
      setSelection(nil)
    case .highlightClicked(let excerptId, let rect):
      // 再点同一条收起；点别的换成那条
      if clickedHighlight?.excerptId == excerptId {
        clickedHighlight = nil
      } else {
        clickedHighlight = HighlightClick(excerptId: excerptId, rect: rect)
        showBars()
      }
    }
  }

  private(set) var fetchingFullText = false
  /// 打开文章时的自动抓取正在进行：自动翻译先等着
  @ObservationIgnored private var autoFetchingFullText = false
  /// 自动抓取最多等多久，超过就按现有正文翻译
  static let autoFullTextTimeout: Duration = .seconds(6)

  /// 打开疑似摘要的文章，或源开了「总是抓取全文」时自动抓（判断同 Mac）；失败静默，保留 RSS 原文。
  /// 已有译文的不抓，免得已译好的文章降为部分已译、再花一次钱。返回是否开始抓
  private func autoFetchFullText(_ a: Article, feed f: Feed?) -> Bool {
    guard let articles = svc.articles, counts.done == 0, status != .running, !fetchingFullText,
      FullTextPolicy.shouldAutoFetchOnOpen(article: a, feedAlwaysFullText: f?.alwaysFullText ?? false),
      svc.autoFullTextAttempts.ids.insert(a.id).inserted
    else { return false }
    fetchingFullText = true
    autoFetchingFullText = true
    let id = articleId
    let fetch = Task { try await articles.fetchFullText(id) }
    let timeout = Task {
      try? await Task.sleep(for: Self.autoFullTextTimeout)
      fetch.cancel()
    }
    tasks.append(Task { [weak self] in
      let ok = (try? await fetch.value) != nil
      timeout.cancel()
      guard let self else { return }
      self.fetchingFullText = false
      self.autoFetchingFullText = false
      guard !Task.isCancelled, !self.isLeft else { return }
      if ok {
        await self.reloadBody()
      } else {
        await self.revealPending()
        self.autoTranslateIfNeeded()
      }
    })
    return true
  }

  func fetchFullText() {
    guard !isLeft, let articles = svc.articles, article?.url != nil, !fetchingFullText else { return }
    fetchingFullText = true
    let id = articleId
    tasks.append(Task { [weak self] in
      defer { self?.fetchingFullText = false }
      do throws(VersoError) {
        _ = try await articles.fetchFullText(id)
        guard let self, !Task.isCancelled else { return }
        await self.reloadBody()
      } catch {
        guard let self, !Task.isCancelled, !self.isLeft else { return }
        self.notice = error.message
      }
    })
  }
}

/// 本次运行里已经自动抓过全文的文章 id；每次打开都新建 ReaderStore，所以放在 PhoneEnvironment 里共用
final class AutoFullTextAttempts {
  var ids = Set<Int64>()
}
