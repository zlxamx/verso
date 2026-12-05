// 单页阅读器（S0 原型）：打开文章 → DOMWorker 切段 → 挂上缓存译文 → 交给 WKWebView。
// 翻译：视口优先分批，3 批并发，SSE 流式逐段上屏。S0 不写库（S3 接 TranslationService）。

import AppKit
import Foundation
import VersoDOM
import VersoFeeds
import VersoModels
import VersoStorage
import VersoTranslation

@Observable
final class ReaderStore {
  let bridge = ReaderBridge()
  private(set) var article: Article?
  private(set) var running = false
  private(set) var status = ""
  private(set) var metrics: [String] = []
  private(set) var banner: String?
  var mode: ReadMode = .bilingual

  private var segmented: Segmented?
  private var blocks: [String: BlockView] = [:]
  private var job: Task<Void, Never>?
  private var translateStart: ContinuousClock.Instant?
  private var firstBlockMs: Double?
  private let env: AppEnvironment

  init(env: AppEnvironment) {
    self.env = env
    bridge.onRetryBlock = { [weak self] id in self?.retry(id) }
  }

  var isIdle: Bool { !running }
  var translatable: Int { segmented?.blocks.filter { !$0.skipped }.count ?? 0 }
  var doneCount: Int { blocks.values.filter { $0.status == .done }.count }

  // MARK: - 打开文章

  func open(_ id: Int64) async {
    stop()
    guard let repo = env.articles else { return }
    let t0 = ContinuousClock.now
    do {
      let a = try repo.get(id)
      await show(a, cached: try repo.translations(articleId: id), t0: t0)
    } catch {
      banner = "打开文章失败：\(error.message)"
    }
  }

  private func show(_ a: Article, cached: [String: String], t0: ContinuousClock.Instant) async {
    guard let worker = env.worker else { return }
    article = a
    banner = nil
    do {
      let seg = try await worker.segment(a.contentHtml)
      let segMs = millis(since: t0)
      segmented = seg
      blocks = [:]
      for b in seg.blocks where !b.skipped {
        if let html = cached[b.hash] { blocks[b.id] = BlockView(status: .done, html: html) }
      }
      await bridge.loadArticle(.init(articleId: a.id, segmentedHtml: seg.segmentedHtml, blocks: blocks, running: false, mode: mode.rawValue, lang: "en"))
      metrics = [String(format: "打开：切段 %.0f ms，总计 %.0f ms（%d 段，缓存译文 %d 段）", segMs, millis(since: t0), seg.blocks.count, blocks.count)]
      updateStatus()
      Log.info(metrics[0])
    } catch {
      banner = "切段失败：\(error.detail ?? error.message)"
    }
  }

  // MARK: - 翻译

  /// override：只给 make smoke 的模拟服务器用（不读钥匙串、不读设置里的接口地址）
  func translate(override: (baseUrl: String, key: String)? = nil) {
    guard !running, let a = article, let seg = segmented else { return }
    var key: String? = override?.key
    if key == nil {
      do { key = try env.secrets.read() } catch {
        banner = error.message
        return
      }
    }
    guard let key, !key.isEmpty else {
      banner = "还没有设置 API Key。点右上角「设置」填写。"
      return
    }
    guard var cfg = try? env.db?.translationConfig() else { return }
    if let o = override { cfg.baseUrl = o.baseUrl }
    running = true
    banner = nil
    translateStart = .now
    firstBlockMs = nil
    job = Task { await self.run(a, seg, key: key, cfg: cfg) }
  }

  private func run(_ a: Article, _ seg: Segmented, key: String, cfg: TranslationConfig) async {
    let priority = await bridge.visibleBlockIds()
    let todo = seg.blocks.filter { !$0.skipped && blocks[$0.id]?.status != .done }
    for b in todo { blocks[b.id] = BlockView(status: .pending) }
    await bridge.applyBlocks(Dictionary(uniqueKeysWithValues: todo.map { ($0.id, BlockView(status: .pending)) }), running: true)
    updateStatus()
    let batches = BatchPlanner.plan(seg.blocks, todo: todo, priority: priority)
    Log.info("开始翻译《\(a.item.title.prefix(30))》：\(todo.count) 段，\(batches.count) 批，视口优先 \(priority.count) 段")
    let style = TranslationStyle(rawValue: cfg.style) ?? .fluent
    await withTaskGroup(of: Void.self) { group in
      var it = batches.makeIterator()
      for _ in 0..<3 { if let b = it.next() { group.addTask { await self.runBatch(b, a, key, cfg, style) } } }
      while await group.next() != nil {
        if Task.isCancelled { break }
        if let b = it.next() { group.addTask { await self.runBatch(b, a, key, cfg, style) } }
      }
    }
    finish()
  }

  private func runBatch(_ batch: Batch, _ a: Article, _ key: String, _ cfg: TranslationConfig, _ style: TranslationStyle) async {
    let items = batch.blocks.map { PromptItem(id: $0.id, text: $0.source) }
    let req = ChatRequest(
      baseUrl: cfg.baseUrl, apiKey: key, model: cfg.model,
      messages: Prompt.messages(style: style, title: a.item.title, prevContext: batch.prevContext, items: items), json: true, stream: true)
    let seen = SeenIds()
    let byId = Dictionary(uniqueKeysWithValues: batch.blocks.map { ($0.id, $0) })
    do {
      let res = try await DeepSeekClient().chat(req) { id, text in
        guard let block = byId[id], seen.insert(id) else { return }
        Task { @MainActor in await self.receive(block, text) }
      }
      let parsed = (try? parseTranslations(res.content)) ?? [:]
      for b in batch.blocks where !seen.contains(b.id) {
        if let t = parsed[b.id] { await receive(b, t) } else { await fail(b, VersoError(.upstream, "模型漏掉了这一段。")) }
      }
    } catch {
      if error.code == .cancelled || Task.isCancelled { return }
      if error.code == .auth || error.code == .balance {
        banner = error.message
        job?.cancel()
        return
      }
      for b in batch.blocks where !seen.contains(b.id) { await fail(b, error) }
    }
  }

  private func receive(_ block: SegBlock, _ text: String) async {
    guard running, let worker = env.worker else { return }
    let html = (try? await worker.restore(text, source: block.source, links: block.links).html) ?? text
    let view = BlockView(status: .done, html: html)
    blocks[block.id] = view
    await bridge.applyBlock(block.id, view, running: true)
    if firstBlockMs == nil, let t0 = translateStart {
      firstBlockMs = millis(since: t0)
      let line = String(format: "首段译文：%.2f 秒（%@）", firstBlockMs! / 1000, block.id)
      metrics.append(line)
      Log.info(line)
    }
    updateStatus()
  }

  private func fail(_ block: SegBlock, _ error: VersoError) async {
    let view = BlockView(status: .failed, error: error)
    blocks[block.id] = view
    await bridge.applyBlock(block.id, view, running: running)
    Log.error("段落 \(block.id) 翻译失败：\(error.code.rawValue) \(error.message)")
  }

  private func retry(_ id: String) {
    Log.info("重试 \(id)（S3 实现单段重试）")
  }

  func stop() {
    job?.cancel()
    job = nil
    if running { finish() }
  }

  private func finish() {
    guard running else { return }
    running = false
    for (id, b) in blocks where b.status == .pending { blocks[id] = nil }
    Task { await bridge.setRunning(false) }
    if let t0 = translateStart { metrics.append(String(format: "翻译结束：%.1f 秒，完成 %d/%d 段", millis(since: t0) / 1000, doneCount, translatable)) }
    updateStatus()
  }

  private func updateStatus() {
    status = running ? "正在翻译 \(doneCount)/\(translatable) 段" : (translatable == 0 ? "" : "已译 \(doneCount)/\(translatable) 段")
  }

  // MARK: - 模式、PDF、全文

  func setMode(_ m: ReadMode) async {
    mode = m
    if let r = await bridge.setMode(m) {
      let line = String(format: "切换到「%@」：锚点段落 %@ 位移 %.1f px%@", m.label, r.anchorId, r.shift, r.clampedAtBottom ? "（已到页面底部，无法补偿）" : "")
      metrics.append(line)
      Log.info(line)
    }
  }

  func exportPDF() async {
    guard let a = article else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.pdf]
    panel.nameFieldStringValue = "\(a.item.title.prefix(60)).pdf"
    guard await panel.begin() == .OK, let url = panel.url else { return }
    do {
      try await bridge.exportPDF(to: url)
      metrics.append("已导出 PDF：\(url.lastPathComponent)")
    } catch {
      banner = "导出 PDF 失败：\(error.localizedDescription)"
    }
  }

  func fetchFullText(url override: String? = nil) async {
    guard let a = article, let worker = env.worker, let url = override ?? a.url else { return }
    status = "正在抓取全文…"
    do {
      let r = try await FullTextExtractor(worker: worker).extract(url)
      var copy = a
      copy.contentHtml = r.contentHtml
      copy.isFullText = true
      await show(copy, cached: [:], t0: .now)
      metrics.append("全文抽取：抓取 \(r.fetchMs) ms，抽取 \(r.extractMs) ms，\(r.contentHtml.utf8.count / 1024) KB（未保存）")
    } catch {
      banner = "\(error.message)（\(error.detail ?? "")）"
      updateStatus()
    }
  }
}

/// 流式回调在网络线程上，用锁记下已回调的 id
nonisolated final class SeenIds: @unchecked Sendable {
  private let lock = NSLock()
  private var ids = Set<String>()
  func insert(_ id: String) -> Bool { lock.withLock { ids.insert(id).inserted } }
  func contains(_ id: String) -> Bool { lock.withLock { ids.contains(id) } }
}
