// 刷新调度（对应 src/main/services/feeds/refresh.ts）。
// - 全局最多 16 个源同时抓、同一域名最多 2 个（按域名排队，不阻塞线程）
// - 超时 / 断网 / 5xx 等 1 秒后重试一次
// - 304 不解析、不写文章；已入库的 guid 跳过 HTML 处理；播客只留最新 50 集（星标的不删）
// - always_full_text 的源对新文章自动抓全文，最多 4 个同时进行，失败保留原内容
// - 坏源只把自己的 last_error 写成与 TS 版相同的 JSON
// - 正在刷新的源再次被请求时忽略

public import VersoDOM
public import VersoModels
public import VersoStorage
public import Foundation

public actor RefreshCoordinator {
  public struct Limits: Sendable {
    public var global = 16
    public var perHost = 2
    public var fullText = 4
    /// 临时错误后等多久重试（秒）
    public var retryDelay: Double = 1
    public init() {}
  }

  let feeds: FeedRepository
  let articles: ArticleRepository
  let http: any HTTPFetching
  let worker: DOMWorker
  let fullText: FullTextService
  let icons: SiteIconFinder
  let events: any EventBus
  let clock: any VersoClock
  let limits: Limits
  let timeZone: TimeZone

  /// 正在刷新的源：同一个源上一轮没结束时再次触发会被忽略
  private var inFlight = Set<Int64>()
  /// 本次运行里已经找过站点图标的订阅地址（找不到也不再每次刷新都去请求）
  private var iconLookedUp = Set<String>()

  public init(
    db: LibraryDatabase, http: any HTTPFetching, worker: DOMWorker, events: any EventBus, clock: any VersoClock,
    limits: Limits = Limits(), timeZone: TimeZone = .current
  ) {
    self.feeds = FeedRepository(db)
    self.articles = ArticleRepository(db)
    self.http = http
    self.worker = worker
    self.fullText = FullTextService(http: http, worker: worker)
    self.icons = SiteIconFinder(http: http, worker: worker)
    self.events = events
    self.clock = clock
    self.limits = limits
    self.timeZone = timeZone
  }

  // MARK: - 一组源

  /// startRefreshPool：都在刷新中 → 直接返回空汇总，不推送事件；否则推送一轮进度和一次完成
  public func refresh(_ requested: [FeedRow]) async -> RefreshSummary {
    if !requested.isEmpty, requested.allSatisfy({ inFlight.contains($0.id) }) { return RefreshSummary(added: 0, failed: []) }
    let pending = requested.filter { !inFlight.contains($0.id) }
    for f in pending { inFlight.insert(f.id) }
    let total = pending.count
    guard total > 0 else {
      let s = RefreshSummary(added: 0, failed: [])
      events.emit(.refreshDone(s))
      return s
    }

    let gate = HostGate(pending: pending, perHost: limits.perHost)
    var done = 0
    var added = 0
    var failed: [FeedFailure] = []
    // 任务组里同时最多 global 个任务；每结束一个就补一个，补上的任务在闸门里按域名排队
    await withTaskGroup(of: (FeedRow, String, Outcome)?.self) { group in
      let work: @Sendable () async -> (FeedRow, String, Outcome)? = { [self] in
        guard let (feed, host) = await gate.take() else { return nil }
        return (feed, host, await self.fetchAndStore(feed))
      }
      for _ in 0..<min(limits.global, total) { group.addTask(operation: work) }
      while let result = await group.next() {
        guard let (feed, host, outcome) = result else { continue }
        await gate.release(host)
        inFlight.remove(feed.id)
        switch outcome {
        case .ok(let n): added += n
        case .failed(let e): failed.append(FeedFailure(feedId: feed.id, error: e))
        }
        done += 1
        events.emit(.refreshProgress(done: done, total: total))
        group.addTask(operation: work)
      }
    }
    let summary = RefreshSummary(added: added, failed: failed)
    events.emit(.refreshDone(summary))
    return summary
  }

  // MARK: - 单个源

  public enum Outcome: Sendable {
    case ok(Int)
    case failed(VersoError)
  }

  /// fetchAndStoreFeed：抓取并入库；失败写 last_error 并返回错误，不抛
  // 解析、入库是 CPU 活，不放在 actor 上串行；只有 inFlight / iconLookedUp 走 actor
  public nonisolated func fetchAndStore(_ feed: FeedRow) async -> Outcome {
    do {
      return .ok(try await fetchAndStoreThrowing(feed))
    } catch {
      if error.code != .cancelled { try? feeds.setLastError(feed.id, error) }
      return .failed(error)
    }
  }

  public static let feedAccept = "application/rss+xml, application/atom+xml, application/feed+json, application/xml, text/xml, */*;q=0.8"

  /// 换订阅地址：新地址抓取、解析都成功才改；失败时原来的地址和 last_error 都不动
  func changeAddress(_ feed: FeedRow, to url: String) async throws(VersoError) {
    // 旧地址的刷新还没结束时换，会把旧编号的文章又存一遍
    guard !inFlight.contains(feed.id) else { throw VersoError(.validation, "这个源正在刷新，请稍后再改地址。") }
    inFlight.insert(feed.id)
    defer { inFlight.remove(feed.id) }
    var moved = feed
    moved.feedUrl = url
    moved.etag = nil
    moved.lastModified = nil
    _ = try await fetchAndStoreThrowing(moved, changingAddress: true)
  }

  private nonisolated func fetchAndStoreThrowing(_ feed: FeedRow, changingAddress: Bool = false) async throws(VersoError) -> Int {
    let res = try await fetchWithRetry(feed)
    let now = clock.now()

    if res.status == 304 {
      try feeds.markNotModified(feed.id, now: now)
      if feed.iconUrl == nil { await fillSiteIcon(feed, siteUrl: feed.siteUrl ?? URLTools.siteRoot(feed.feedUrl)) }
      return 0
    }

    // 已入库的 guid：未升级的跳过 HTML 处理；未抓全文且未翻译的若 RSS 正文明显变长则放行更新
    let known = try feeds.knownArticles(feedId: feed.id)
    let parsed = try await FeedParser.parse(
      body: res.body, feedUrl: res.url.isEmpty ? feed.feedUrl : res.url, contentType: res.header("content-type"), now: now,
      options: ParseFeedOptions(
        knownGuids: known.guids.isEmpty ? nil : known.guids,
        updatableGuidHtmlLengths: known.updatableHtmlLengths.isEmpty ? nil : known.updatableHtmlLengths,
        maxPodcastItems: ArticleRepository.podcastKeep),
      html: worker, timeZone: timeZone)

    let items = parsed.items.map {
      NewArticle(
        guid: $0.guid, title: $0.title, url: $0.url, author: $0.author, snippet: $0.snippet, contentHtml: $0.contentHtml,
        wordCount: $0.wordCount, publishedAt: $0.publishedAt, audioUrl: $0.audio?.url, audioDuration: $0.audio?.durationSec,
        coverUrl: $0.audio?.coverUrl ?? $0.imageUrl)
    }
    let inserted = try articles.storeRefresh(
      feedId: feed.id, siteUrl: parsed.siteUrl, iconUrl: parsed.iconUrl, etag: res.header("etag"),
      lastModified: res.header("last-modified"), now: now, items: items, newFeedUrl: changingAddress ? feed.feedUrl : nil)

    if feed.iconUrl == nil, parsed.iconUrl == nil {
      await fillSiteIcon(feed, siteUrl: parsed.siteUrl ?? feed.siteUrl ?? URLTools.siteRoot(feed.feedUrl))
    }
    if feed.alwaysFullText, !inserted.isEmpty { await autoFullText(inserted) }
    return inserted.count
  }

  /// 超时、断网、服务器 5xx 多是临时状况（刚唤醒、代理还没起来），重试一次再算失败
  private nonisolated func fetchWithRetry(_ feed: FeedRow) async throws(VersoError) -> HTTPResponse {
    do {
      return try await fetchOnce(feed)
    } catch {
      guard [.timeout, .network, .upstream].contains(error.code) else { throw error }
      do { try await Task.sleep(for: .seconds(limits.retryDelay)) } catch { throw VersoError(.cancelled, "请求已取消。") }
      return try await fetchOnce(feed)
    }
  }

  private nonisolated func fetchOnce(_ feed: FeedRow) async throws(VersoError) -> HTTPResponse {
    let res = try await http.get(
      feed.feedUrl, HTTPRequestOptions(accept: Self.feedAccept, etag: feed.etag, lastModified: feed.lastModified))
    if res.status != 304, !(200..<300).contains(res.status) { throw httpStatusFailure(res.status, feed.feedUrl) }
    return res
  }

  private func fillSiteIcon(_ feed: FeedRow, siteUrl: String?) async {
    guard let siteUrl, !iconLookedUp.contains(feed.feedUrl) else { return }
    iconLookedUp.insert(feed.feedUrl)
    guard let icon = await icons.find(siteUrl: siteUrl) else { return }
    try? feeds.fillIcon(feed.id, icon)
  }

  /// 新文章自动抓全文：最多 4 个同时进行；单篇失败保留原内容，不报错
  private nonisolated func autoFullText(_ inserted: [InsertedArticle]) async {
    let fullText = self.fullText
    let articles = self.articles
    await withTaskGroup(of: Void.self) { group in
      var next = 0
      func addOne() {
        guard next < inserted.count else { return }
        let art = inserted[next]
        next += 1
        group.addTask {
          guard let full = try? await fullText.extract(articleUrl: art.url, existingHtml: art.contentHtml) else { return }
          let cover = art.hasAudio ? art.coverUrl : await fullText.coverAfterFullText(oldCover: art.coverUrl, oldHtml: art.contentHtml, newHtml: full.contentHtml)
          try? articles.saveAutoFullText(art.id, contentHtml: full.contentHtml, wordCount: full.wordCount, coverUrl: cover)
        }
      }
      for _ in 0..<min(limits.fullText, inserted.count) { addOne() }
      while await group.next() != nil { addOne() }
    }
  }
}

/// 按域名限流：每次取第一个「所在域名正在抓的数量 < 上限」的源；都满了就等有源结束
actor HostGate {
  private var pending: [FeedRow]
  private var active: [String: Int] = [:]
  private var waiters: [CheckedContinuation<Void, Never>] = []
  let perHost: Int

  init(pending: [FeedRow], perHost: Int) {
    self.pending = pending
    self.perHost = perHost
  }

  func take() async -> (FeedRow, String)? {
    while !pending.isEmpty {
      if let i = pending.firstIndex(where: { active[URLTools.hostOf($0.feedUrl), default: 0] < perHost }) {
        let feed = pending.remove(at: i)
        let host = URLTools.hostOf(feed.feedUrl)
        active[host, default: 0] += 1
        return (feed, host)
      }
      await withCheckedContinuation { waiters.append($0) }
    }
    return nil
  }

  func release(_ host: String) {
    let left = (active[host] ?? 1) - 1
    active[host] = left <= 0 ? nil : left
    let w = waiters
    waiters.removeAll()
    for c in w { c.resume() }
  }
}
