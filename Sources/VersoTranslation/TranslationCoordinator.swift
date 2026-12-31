// 翻译调度（契约 §2.5、§5；移植自 src/main/services/translation/translator.ts）：
// 流式单段即时落库并推事件、视口优先排期、分批、3 批并发、缺 id 补发一次、429/5xx/超时/网络退避 2s → 5s、
// 401/402 整篇停、停止/续翻、3 篇切段缓存、用量记录、列表标题批量翻译。
// 取消 = 取消 job 的 Task：已回调的段落都已落库；取消后不再写库。

public import Foundation
public import VersoDOM
public import VersoModels
public import VersoStorage

public struct TranslatorOptions: Sendable {
  /// 退避等待（毫秒），测试里换成立即返回
  public var sleep: @Sendable (Int) async -> Void
  public var concurrency: Int
  public var batchChars: Int
  public var batchMaxItems: Int
  /// 单次请求超时（秒），默认 60
  public var requestTimeout: TimeInterval
  public var segCacheSize: Int

  public init(
    sleep: @escaping @Sendable (Int) async -> Void = { try? await Task.sleep(for: .milliseconds($0)) },
    concurrency: Int = 3, batchChars: Int = 2000, batchMaxItems: Int = 8, requestTimeout: TimeInterval = 60, segCacheSize: Int = 3
  ) {
    self.sleep = sleep
    self.concurrency = concurrency
    self.batchChars = batchChars
    self.batchMaxItems = batchMaxItems
    self.requestTimeout = requestTimeout
    self.segCacheSize = segCacheSize
  }
}

public actor TranslationCoordinator: TranslationService {
  static let retryable: Set<ErrorCode> = [.rateLimit, .upstream, .timeout, .network]
  static let fatalCodes: Set<ErrorCode> = [.auth, .balance, .noKey, .needsConsent, .systemTranslation]
  static let backoffMs = [2000, 5000]
  static let confirmWords = 15000
  /// 标题很短，一页 50 条一次带上；更多时（滚动加载）按顺序再发
  static let titlesPerRequest = 100

  let repo: TranslationRepository
  /// 书里各章的正文从这里取；nil = 不翻书（手机端）
  let chapters: (any ChapterProviding)?
  let worker: DOMWorker
  let client: DeepSeekClient
  let secrets: any SecretStoring
  let settings: @Sendable () throws(VersoError) -> Settings
  let events: any EventBus
  let clock: any VersoClock
  /// 只有手机端给：系统翻译（nil = 这台设备用不了），以及发给 AI 服务前要不要先问过用户
  let system: (any SystemTranslating)?
  let requiresConsent: Bool
  let opts: TranslatorOptions

  /// 一次翻译任务（只在 actor 里访问）
  private final class Job {
    let content: ContentID
    let token = UUID()
    var task: Task<Void, Never>?
    var queue: [[TranslationItem]] = []
    var fatal: VersoError?
    /// 有视口优先段时，其余批次等视口那批先出一段（或结束）再发，保证屏幕上的段落最先上屏（S3-07）
    var holdOthers = false
    init(_ content: ContentID) { self.content = content }
  }

  /// 一次任务里不变的上下文
  private struct Context: Sendable {
    var token: UUID
    var article: TranslationSource
    var seg: Segmented
    var route: TranslationRoute
    var style: TranslationStyle
  }

  private var current: Job?
  private var jobs: [UUID: Job] = [:]
  private var failures: [ContentID: [String: VersoError]] = [:]
  private var segCache: [(id: ContentID, html: String, seg: Segmented)] = []
  private var titlesInFlight: Set<Int64> = []

  public init(
    db: LibraryDatabase, worker: DOMWorker, client: DeepSeekClient, secrets: any SecretStoring,
    settings: @escaping @Sendable () throws(VersoError) -> Settings, events: any EventBus, clock: any VersoClock = SystemClock(),
    options: TranslatorOptions = .init(), chapters: (any ChapterProviding)? = nil,
    system: (any SystemTranslating)? = nil, requiresConsent: Bool = false
  ) {
    self.repo = TranslationRepository(db)
    self.chapters = chapters
    self.worker = worker
    self.client = client
    self.secrets = secrets
    self.settings = settings
    self.events = events
    self.clock = clock
    self.opts = options
    self.system = system
    self.requiresConsent = requiresConsent
  }

  // MARK: - 读取

  private func apiKey() throws(VersoError) -> String? {
    guard let k = try secrets.read(), !k.isEmpty else { return nil }
    return k
  }

  private static let noKey = VersoError(.noKey, "还没有设置 API Key。")

  /// 没选过的：填了 Key 用 DeepSeek，没填用系统翻译
  private func usableSystem(_ s: Settings) throws(VersoError) -> (any SystemTranslating)? {
    guard let system else { return nil }
    if let engine = s.translationEngine { return engine == .system ? system : nil }
    return try apiKey() == nil ? system : nil
  }

  /// 所有会把内容发出去的操作都先过这里
  private func route() throws(VersoError) -> TranslationRoute {
    // 读不到设置时沿用默认接口（原来的行为）；要问同意的，读不到就等于没同意
    let s = (try? settings()) ?? Settings()
    if let system = try usableSystem(s) { return .system(system) }
    guard let key = try apiKey() else { throw Self.noKey }
    if requiresConsent, !s.aiConsented { throw VersoError(.needsConsent, "还没有同意把要翻译的内容发给 \(s.aiHost)。", detail: s.aiHost) }
    return .cloud(key: key, baseUrl: s.baseUrl, model: s.model)
  }

  /// 发一次请求。两种翻译的事件相同：来一条报一条，最后一个 .done
  private func events(
    _ route: TranslationRoute, _ messages: [ChatMessage], plain: [PromptItem], separateLanguages: Bool = false
  ) -> AsyncThrowingStream<DeepSeekClient.ChatEvent, any Error> {
    switch route {
    case .cloud(let key, let baseUrl, let model):
      return client.events(
        ChatRequest(baseUrl: baseUrl, apiKey: key, model: model, messages: messages, json: true, stream: true, timeout: opts.requestTimeout))
    case .system(let system):
      return AsyncThrowingStream { cont in
        let task = Task {
          do throws(VersoError) {
            try await system.translate(plain, separateLanguages: separateLanguages) { cont.yield(.item(id: $0, text: SystemText.escape($1))) }
            cont.yield(.done(ChatResponse(content: #"{"translations":[]}"#, usage: ChatUsage())))
            cont.finish()
          } catch {
            cont.finish(throwing: error)
          }
        }
        cont.onTermination = { _ in task.cancel() }
      }
    }
  }

  private func logUsage(_ route: TranslationRoute, articleId: Int64?, _ usage: ChatUsage) throws(VersoError) {
    guard route.usesTokens else { return }
    try repo.logUsage(
      articleId: articleId, model: route.model, promptTokens: usage.promptTokens, completionTokens: usage.completionTokens, at: clock.now())
  }

  private func source(_ content: ContentID) async throws(VersoError) -> TranslationSource {
    switch content {
    case .article(let id): return try repo.article(id)
    case .chapter(let id):
      guard let chapters else { throw VersoError(.validation, "这里不能翻译书。") }
      let c = try await chapters.chapter(id)
      // 提示词里的标题带上书名，译名前后才容易一致。章名在正文里，不单独翻
      return TranslationSource(id: content, title: "\(c.bookTitle) · \(c.chapter.title)", contentHtml: c.html, titleZh: nil)
    }
  }

  /// 切段结果只缓存最近 3 篇（按正文缓存，正文变了自动失效）
  private func seg(_ a: TranslationSource) async throws(VersoError) -> Segmented {
    if let hit = segCache.first(where: { $0.id == a.id && $0.html == a.contentHtml }) { return hit.seg }
    let seg = try await worker.segment(a.contentHtml)
    segCache.removeAll { $0.id == a.id }
    segCache.append((a.id, a.contentHtml, seg))
    if segCache.count > opts.segCacheSize { segCache.removeFirst() }
    return seg
  }

  private func tally(_ seg: Segmented, done: (String) -> Bool, failed: [String: VersoError]) -> TranslationCounts {
    let live = seg.blocks.filter { !$0.skipped }
    return TranslationCounts(
      total: live.count, done: live.filter { done($0.hash) }.count,
      failed: live.filter { !done($0.hash) && failed[$0.id] != nil }.count)
  }

  private func statusOf(_ content: ContentID, _ c: TranslationCounts) -> TranslationStatus {
    if current?.content == content { return .running }
    if c.done == 0 && c.failed == 0 { return .none }
    if c.done == c.total { return .done }
    if c.failed > 0 && c.done + c.failed == c.total { return .doneWithFailures }
    return .partial
  }

  public func view(_ content: ContentID) async throws(VersoError) -> TranslationView {
    let a = try await source(content)
    let seg = try await seg(a)
    let done = try repo.doneMap(content)
    let failed = failures[content] ?? [:]
    var blocks: [String: BlockView] = [:]
    for b in seg.blocks {
      if b.skipped {
        blocks[b.id] = BlockView(status: .skipped)
      } else if let html = done[b.hash] {
        blocks[b.id] = BlockView(status: .done, html: html)
      } else if let e = failed[b.id] {
        blocks[b.id] = BlockView(status: .failed, error: e)
      } else {
        blocks[b.id] = BlockView(status: .pending)
      }
    }
    let counts = tally(seg, done: { done[$0] != nil }, failed: failed)
    return TranslationView(
      content: content, segmentedHtml: seg.segmentedHtml, titleZh: a.titleZh, blocks: blocks, status: statusOf(content, counts),
      counts: counts, sourceIsChinese: TitleFilter.isMostlyChinese(seg.blocks.map(\.text).joined(separator: " ")))
  }

  /// N1-02：本文每段的 data-block-id → para_hash（复用切段缓存）。摘录锚点按 hash 存段落，阅读页按当前 id 找段落
  public func blockHashes(_ content: ContentID) async throws(VersoError) -> [String: String] {
    let a = try await source(content)
    let seg = try await seg(a)
    return Dictionary(seg.blocks.map { ($0.id, $0.hash) }, uniquingKeysWith: { first, _ in first })
  }

  /// 文章的简写
  public func blockHashes(_ articleId: Int64) async throws(VersoError) -> [String: String] { try await blockHashes(.article(articleId)) }

  public func estimate(_ content: ContentID) async throws(VersoError) -> Estimate {
    let a = try await source(content)
    let seg = try await seg(a)
    let done = try repo.doneHashes(content)
    let remaining = seg.blocks.filter { !$0.skipped && !done.contains($0.hash) }
    let batches = BatchPlanner.batches(remaining.map { .block($0) }, fastFirst: false, maxChars: opts.batchChars, maxItems: opts.batchMaxItems)
    let textTokens = remaining.reduce(0) { $0 + Prompt.estimateTokens($1.source) }
    if let s = try? settings(), try usableSystem(s) != nil {
      return Estimate(remainingBlocks: remaining.count, inputTokens: 0, outputTokens: 0, needsConfirm: false, usesTokens: false)
    }
    let words = remaining.reduce(0) { $0 + $1.text.split(whereSeparator: { $0.isWhitespace }).count }
    return Estimate(
      remainingBlocks: remaining.count,
      inputTokens: remaining.isEmpty ? 0 : textTokens + batches.count * (Prompt.systemTokens + Prompt.perBatchOverhead),
      outputTokens: Int((Double(textTokens) * Prompt.outputRatio).rounded(.up)) + remaining.count * 8,
      needsConfirm: words > Self.confirmWords)
  }

  // MARK: - 操作

  public func start(_ content: ContentID, mode: TranslateMode, priorityBlockIds: [String]) async throws(VersoError) {
    let route = try route()
    if current?.content == content { return }
    var a = try await source(content)
    if mode == .retranslate { try await clear(content) }
    let seg = try await seg(a)
    let done = try repo.doneHashes(content)
    var failed = failures[content] ?? [:]

    var targets = seg.blocks.filter { !$0.skipped && !done.contains($0.hash) }
    if mode == .retryFailed {
      let only = targets.filter { failed[$0.id] != nil }
      if !only.isEmpty { targets = only }
    }
    for b in targets { failed[b.id] = nil }
    failures[content] = failed

    let hasPriority = !priorityBlockIds.isEmpty
    if hasPriority {
      var order: [String: Int] = [:]
      for (i, id) in priorityBlockIds.enumerated() where order[id] == nil { order[id] = i }
      let prio = targets.filter { order[$0.id] != nil }.sorted { order[$0.id]! < order[$1.id]! }
      targets = prio + targets.filter { order[$0.id] == nil }
    }

    var items = targets.map { TranslationItem.block($0) }
    a = try await source(content)
    if case .article = content, a.titleZh == nil { items.insert(.title(a.title), at: 0) }
    launch(a, seg, items, fastFirst: hasPriority, route: route)
  }

  public func retryBlock(_ content: ContentID, _ blockId: String) async throws(VersoError) {
    let route = try route()
    if current?.content == content { throw VersoError(.validation, "正在翻译这篇文章，请稍后再试。") }
    let a = try await source(content)
    let seg = try await seg(a)
    guard let block = seg.blocks.first(where: { $0.id == blockId && !$0.skipped }) else {
      throw VersoError(.validation, "找不到这一段。")
    }
    failures[content]?[blockId] = nil
    launch(a, seg, [.block(block)], fastFirst: false, route: route)
  }

  /// 单独发一次请求，不占「正在翻译」的位置，也不发事件：注释常在正在读、正在翻的那一章里
  public func translateNote(_ html: String, of content: ContentID) async throws(VersoError) -> [String] {
    let a = try await source(content)
    let blocks = try await worker.segment(html).blocks.filter { !$0.skipped }
    guard !blocks.isEmpty, !TitleFilter.isMostlyChinese(blocks.map(\.text).joined(separator: " ")) else { return [] }
    var done = try repo.doneMap(content)
    let missing = blocks.filter { done[$0.hash] == nil }
    if !missing.isEmpty {
      let route = try route()
      let style = ((try? settings()) ?? Settings()).translationStyle
      // 和整章一样分批、来一段存一段：很长的注释超时了，下次接着翻剩下的
      for batch in BatchPlanner.batches(missing.map { .block($0) }, fastFirst: false, maxChars: opts.batchChars, maxItems: opts.batchMaxItems) {
        let messages = Prompt.messages(style: style, title: a.title, prevContext: nil, items: batch.map { PromptItem(id: $0.id, text: $0.text) })
        var response: ChatResponse?
        do {
          for try await ev in events(route, messages, plain: batch.map { PromptItem(id: $0.id, text: $0.plainText) }) {
            switch ev {
            case .item(let id, let text):
              guard let b = missing.first(where: { $0.id == id }), done[b.hash] == nil else { continue }
              done[b.hash] = try await saveNote(content, b, text, model: route.model)
            case .done(let r): response = r
            }
          }
        } catch {
          throw (error as? VersoError) ?? DeepSeekClient.wrap(error)
        }
        guard let response else { throw VersoError(.cancelled, "已取消。") }
        try logUsage(route, articleId: content.articleId, response.usage)
        let texts = try parseTranslations(response.content)
        for b in missing where done[b.hash] == nil {
          if let text = texts[b.id] { done[b.hash] = try await saveNote(content, b, text, model: route.model) }
        }
      }
    }
    return blocks.compactMap { done[$0.hash] }
  }

  private func saveNote(_ content: ContentID, _ b: SegBlock, _ text: String, model: String) async throws(VersoError) -> String {
    let zh = try await worker.restore(text, source: b.source, links: b.links).html
    try repo.saveBlock(content, hash: b.hash, html: zh, model: model, at: clock.now())
    return zh
  }

  public func stop(_ content: ContentID) {
    if current?.content == content { current?.task?.cancel() }
  }

  public func clear(_ content: ContentID) async throws(VersoError) {
    stop(content)
    try repo.clear(content)
    failures[content] = nil
  }

  /// 测试用：等当前任务结束
  public func idle() async {
    while let task = current?.task { await task.value }
  }

  // MARK: - 执行

  private func launch(_ a: TranslationSource, _ seg: Segmented, _ items: [TranslationItem], fastFirst: Bool, route: TranslationRoute) {
    current?.task?.cancel()
    let s = (try? settings()) ?? Settings()
    let job = Job(a.id)
    job.queue = BatchPlanner.batches(items, fastFirst: fastFirst, maxChars: opts.batchChars, maxItems: opts.batchMaxItems)
    job.holdOthers = fastFirst
    current = job
    jobs[job.token] = job
    let ctx = Context(token: job.token, article: a, seg: seg, route: route, style: s.translationStyle)
    job.task = Task {
      await self.run(ctx)
      self.finish(ctx)
    }
    emitStatus(a.id, seg)
  }

  private func finish(_ ctx: Context) {
    jobs[ctx.token] = nil
    if current?.token == ctx.token { current = nil }
    updateState(ctx.article.id, ctx.seg)
    emitStatus(ctx.article.id, ctx.seg)
  }

  private func run(_ ctx: Context) async {
    guard let job = jobs[ctx.token], !job.queue.isEmpty else { return }
    let n = min(opts.concurrency, job.queue.count)
    await withTaskGroup(of: Void.self) { group in
      for i in 0..<n { group.addTask { await self.workerLoop(ctx, index: i) } }
    }
    if let fatal = job.fatal { events.emit(.translationFatal(ctx.article.id, error: fatal)) }
  }

  private func workerLoop(_ ctx: Context, index: Int) async {
    if index > 0 {
      // 最多等 1.5 秒：视口那批很慢时不拖住整篇
      for _ in 0..<30 where jobs[ctx.token]?.holdOthers == true && !Task.isCancelled {
        await opts.sleep(50)
      }
    }
    while !Task.isCancelled, let job = jobs[ctx.token], job.fatal == nil, !job.queue.isEmpty {
      let batch = job.queue.removeFirst()
      defer { job.holdOthers = false }
      do throws(VersoError) {
        try await runBatch(ctx, batch, isResend: false)
      } catch where Self.fatalCodes.contains(error.code) {
        job.fatal = error
        job.task?.cancel()
      } catch where error.code != .cancelled {
        // 只可能是写库失败：记下继续翻下一批（TS 版会让整个任务结束）
        TranslationLog.error("翻译批次出错：\(error.message) \(error.detail ?? "")")
      } catch {}
      updateState(ctx.article.id, ctx.seg)
      emitStatus(ctx.article.id, ctx.seg)
    }
  }

  private func runBatch(_ ctx: Context, _ batch: [TranslationItem], isResend: Bool) async throws(VersoError) {
    let itemById = Dictionary(batch.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    var saved = Set<String>()
    var result: [String: String]?
    var lastErr: VersoError?

    for attempt in 0...Self.backoffMs.count {
      if Task.isCancelled { return }
      let remaining = batch.filter { !saved.contains($0.id) }
      if remaining.isEmpty {
        result = [:]
        break
      }
      let prompt = remaining.map { PromptItem(id: $0.id, text: $0.text) }
      var prev: String?
      if case .block(let first) = remaining.first(where: { if case .block = $0 { true } else { false } }),
        let idx = ctx.seg.blocks.firstIndex(of: first), idx > 0
      {
        prev = BatchPlanner.jsSlice(ctx.seg.blocks[idx - 1].text, 300)
      }
      let messages = Prompt.messages(style: ctx.style, title: ctx.article.title, prevContext: prev, items: prompt)
      do {
        var response: ChatResponse?
        for try await ev in events(ctx.route, messages, plain: remaining.map { PromptItem(id: $0.id, text: $0.plainText) }) {
          switch ev {
          case .item(let id, let text):
            if try await save(ctx, itemById, id, text, &saved), id != TranslationItem.titleId {
              updateState(ctx.article.id, ctx.seg)
              emitStatus(ctx.article.id, ctx.seg)
            }
          case .done(let r):
            response = r
          }
        }
        guard let response else { return }  // 迭代被取消
        try logUsage(ctx.route, articleId: ctx.article.id.articleId, response.usage)
        result = try parseTranslations(response.content)
        break
      } catch {
        let e = (error as? VersoError) ?? DeepSeekClient.wrap(error)
        if e.code == .cancelled || Task.isCancelled { return }
        if Self.fatalCodes.contains(e.code) { throw e }
        lastErr = e
        if !Self.retryable.contains(e.code) || attempt == Self.backoffMs.count { break }
        await opts.sleep(Self.backoffMs[attempt])
      }
    }
    if Task.isCancelled { return }

    var missing: [TranslationItem] = []
    for it in batch where !saved.contains(it.id) {
      if let text = result?[it.id] {
        _ = try await save(ctx, itemById, it.id, text, &saved)
      } else if case .block(let b) = it {
        if result != nil && !isResend {
          missing.append(it)
        } else {
          failBlock(ctx.article.id, b, lastErr ?? VersoError(.upstream, "模型漏掉了这一段。"))
        }
      }
    }
    if !missing.isEmpty { try await runBatch(ctx, missing, isResend: true) }
  }

  /// 返回 true = 这次新存了一条
  private func save(
    _ ctx: Context, _ items: [String: TranslationItem], _ id: String, _ text: String, _ saved: inout Set<String>
  ) async throws(VersoError) -> Bool {
    guard !Task.isCancelled, !saved.contains(id), let it = items[id] else { return false }
    saved.insert(id)
    switch it {
    case .title(let title):
      let html = try await worker.restore(text, source: title, links: []).html
      guard let articleId = ctx.article.id.articleId else { return true }
      try repo.saveTitleZh(articleId: articleId, html: html)
      events.emit(.titleTranslated(articleId: articleId, titleZh: html))
    case .block(let b):
      let html = try await worker.restore(text, source: b.source, links: b.links).html
      do throws(VersoError) {
        try repo.saveBlock(ctx.article.id, hash: b.hash, html: html, model: ctx.route.model, at: clock.now())
      } catch {
        // 书翻到一半被删了：停下，别再接着发请求花钱
        if error.code == .validation { jobs[ctx.token]?.task?.cancel() }
        throw error
      }
      jobs[ctx.token]?.holdOthers = false
      failures[ctx.article.id]?[b.id] = nil
      events.emit(.translationBlock(ctx.article.id, blockId: b.id, block: BlockView(status: .done, html: html)))
    }
    return true
  }

  private func failBlock(_ content: ContentID, _ b: SegBlock, _ error: VersoError) {
    var shown = error
    if error.code == .timeout { shown.message = "请求超时" }
    failures[content, default: [:]][b.id] = shown
    events.emit(.translationBlock(content, blockId: b.id, block: BlockView(status: .failed, error: shown)))
  }

  private func updateState(_ content: ContentID, _ seg: Segmented) {
    // 书的译文状态不存库，view 时现算
    guard let articleId = content.articleId, let done = try? repo.doneHashes(content) else { return }
    let c = tally(seg, done: done.contains, failed: [:])
    try? repo.setState(articleId: articleId, c.done == 0 ? .none : c.done == c.total ? .done : .partial)
  }

  private func emitStatus(_ content: ContentID, _ seg: Segmented) {
    guard let done = try? repo.doneHashes(content) else { return }
    let c = tally(seg, done: done.contains, failed: failures[content] ?? [:])
    events.emit(.translationStatus(content, status: statusOf(content, c), counts: c))
  }

  // MARK: - 列表标题

  /// 一次流式请求带上全部标题（每次最多 titlesPerRequest 条，超出的按顺序再发），模型每吐出一条就存库并发
  /// `.titleTranslated`，列表据此从上往下逐条显示。可重试的错误按退避只重发还没译出的条目；模型漏掉的不写入。
  public func translateTitles(_ articleIds: [Int64]) async throws(VersoError) -> [Int64: String] {
    let route = try route()
    var seen = Set<Int64>()
    let ids = articleIds.filter { seen.insert($0).inserted && !titlesInFlight.contains($0) }
    guard !ids.isEmpty else { return [:] }
    // untranslatedTitles 不保证顺序，按入参（列表从上到下）排回来
    let pending = Dictionary(
      try repo.untranslatedTitles(ids).filter { !TitleFilter.isUntitled($0.title) && !TitleFilter.isMostlyChinese($0.title) }
        .map { ($0.id, $0.title) },
      uniquingKeysWith: { a, _ in a })
    let todo = ids.compactMap { id in pending[id].map { (id: id, title: $0) } }
    guard !todo.isEmpty else { return [:] }
    for r in todo { titlesInFlight.insert(r.id) }
    defer { for r in todo { titlesInFlight.remove(r.id) } }

    let style = ((try? settings()) ?? Settings()).translationStyle
    var out: [Int64: String] = [:]
    for start in stride(from: 0, to: todo.count, by: Self.titlesPerRequest) {
      if Task.isCancelled { break }
      let chunk = Array(todo[start..<min(start + Self.titlesPerRequest, todo.count)])
      try await streamTitles(chunk, route: route, style: style, into: &out)
    }
    return out
  }

  private func streamTitles(
    _ chunk: [(id: Int64, title: String)], route: TranslationRoute, style: TranslationStyle, into out: inout [Int64: String]
  ) async throws(VersoError) {
    let byId = Dictionary(chunk.map { (String($0.id), $0) }, uniquingKeysWith: { a, _ in a })
    for attempt in 0...Self.backoffMs.count {
      if Task.isCancelled { return }
      let remaining = chunk.filter { out[$0.id] == nil }
      if remaining.isEmpty { return }
      let items = remaining.map { PromptItem(id: String($0.id), text: $0.title) }
      do {
        var response: ChatResponse?
        for try await ev in events(route, Prompt.titleMessages(style: style, items: items), plain: items, separateLanguages: true) {
          switch ev {
          case .item(let id, let text): await saveTitle(byId[id], text, &out)
          case .done(let r): response = r
          }
        }
        guard let response else { return }  // 迭代被取消
        try logUsage(route, articleId: nil, response.usage)
        // 非流式回复（或扫描没认出来的条目）：从完整内容补存；坏 JSON → UPSTREAM，可重试
        let map = try parseTranslations(response.content)
        for row in remaining { if let text = map[String(row.id)] { await saveTitle(row, text, &out) } }
        return
      } catch {
        let e = (error as? VersoError) ?? DeepSeekClient.wrap(error)
        if e.code == .cancelled || Task.isCancelled { return }
        if Self.fatalCodes.contains(e.code) { throw e }
        TranslationLog.error("标题批量翻译失败：\(e.message) \(e.detail ?? "")")
        if !Self.retryable.contains(e.code) || attempt == Self.backoffMs.count { return }
        await opts.sleep(Self.backoffMs[attempt])
      }
    }
  }

  private func saveTitle(_ row: (id: Int64, title: String)?, _ zh: String, _ out: inout [Int64: String]) async {
    guard let row, out[row.id] == nil, !Task.isCancelled else { return }
    do throws(VersoError) {
      let html = try await worker.restore(zh, source: row.title, links: []).html
      try repo.saveTitleZh(articleId: row.id, html: html)
      out[row.id] = html
      events.emit(.titleTranslated(articleId: row.id, titleZh: html))
    } catch {
      TranslationLog.error("保存标题译文失败：\(error.message)")
    }
  }

  // MARK: - 设置页

  public func testConnection() async throws(VersoError) -> ConnectionTest {
    guard let key = try apiKey() else { throw Self.noKey }
    let s = try settings()
    let t0 = ContinuousClock.now
    _ = try await client.chat(
      ChatRequest(
        baseUrl: s.baseUrl, apiKey: key, model: s.model, messages: [ChatMessage(role: .user, content: "ping")], json: false, maxTokens: 1,
        timeout: 15))
    return ConnectionTest(latencyMs: Int(((ContinuousClock.now - t0) / .milliseconds(1)).rounded()), model: s.model)
  }

  public func listModels() async throws(VersoError) -> [String] {
    guard let key = try apiKey() else { throw Self.noKey }
    return try await client.listModels(baseUrl: try settings().baseUrl, apiKey: key)
  }
}

/// 列表标题哪些不用翻（translator.ts 的 isMostlyChinese / isUntitled）
public enum TitleFilter {
  private static let kanaHangul = try! NSRegularExpression(pattern: "[\\u3040-\\u30ff\\uac00-\\ud7af]")
  private static let han = try! NSRegularExpression(pattern: "\\p{Script=Han}")
  private static let latin = try! NSRegularExpression(pattern: "[A-Za-z]")

  /// 主要是中文（汉字多于等于拉丁字母，且没有假名 / 谚文）
  public static func isMostlyChinese(_ text: String) -> Bool {
    let r = NSRange(text.startIndex..., in: text)
    if kanaHangul.firstMatch(in: text, range: r) != nil { return false }
    let h = han.numberOfMatches(in: text, range: r)
    return h > 0 && h >= latin.numberOfMatches(in: text, range: r)
  }

  public static func isUntitled(_ title: String) -> Bool {
    let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty || t == "(无标题)"
  }
}

/// 写进 JSONL 文件日志（VersoLog 负责 `sk-` 脱敏，S4-19）
enum TranslationLog {
  static func error(_ s: String) { VersoLog.error("translation", s) }
}
