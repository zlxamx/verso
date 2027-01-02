// 订阅（§2.1）、文章（§2.3）、OPML（§2.7）服务实现，对应 src/main/services/feeds/index.ts、articles.ts、opml.ts。

public import Foundation
public import VersoDOM
public import VersoModels
public import VersoStorage

/// 一次装配好的订阅相关服务（App 和测试都用它）
public struct FeedsKit: Sendable {
  public let feeds: LiveFeedService
  public let articles: LiveArticleService
  public let folders: LiveFolderService
  public let counts: LiveCountsService
  public let opml: LiveOPMLService
  public let pages: LivePageService
  public let coordinator: RefreshCoordinator

  public init(
    db: LibraryDatabase, http: any HTTPFetching, worker: DOMWorker, events: any EventBus, clock: any VersoClock = SystemClock(),
    limits: RefreshCoordinator.Limits = .init(), timeZone: TimeZone = .current
  ) {
    let coordinator = RefreshCoordinator(db: db, http: http, worker: worker, events: events, clock: clock, limits: limits, timeZone: timeZone)
    let feeds = LiveFeedService(
      db: db, coordinator: coordinator,
      discoverer: FeedDiscoverer(http: http, worker: worker, feeds: FeedRepository(db), clock: clock), clock: clock)
    self.coordinator = coordinator
    self.feeds = feeds
    let pages = LivePageService(db: db, http: http, worker: worker, clock: clock)
    self.pages = pages
    self.articles = LiveArticleService(db: db, fullText: FullTextService(http: http, worker: worker), pages: pages, clock: clock)
    self.folders = LiveFolderService(db)
    self.counts = LiveCountsService(db)
    self.opml = LiveOPMLService(db: db, feeds: feeds, events: events, clock: clock)
  }
}

public struct LiveFeedService: FeedService {
  let repo: FeedRepository
  let coordinator: RefreshCoordinator
  let discoverer: FeedDiscoverer
  let clock: any VersoClock

  init(db: LibraryDatabase, coordinator: RefreshCoordinator, discoverer: FeedDiscoverer, clock: any VersoClock) {
    self.repo = FeedRepository(db)
    self.coordinator = coordinator
    self.discoverer = discoverer
    self.clock = clock
  }

  public func tree() async throws(VersoError) -> FeedTree { try repo.tree() }
  public func observeTree() -> AsyncStream<FeedTree> { repo.observeTree() }
  public func discover(_ input: String) async throws(VersoError) -> [DiscoverCandidate] { try await discoverer.discover(input) }

  /// 入库后立即抓一次；抓取失败也入库，错误写进 lastError；已订阅 → DUPLICATE
  public func add(_ input: AddFeedInput) async throws(VersoError) -> Feed {
    let feedUrl = try URLTools.normalizeHttpUrl(input.feedUrl)
    if let existing = try repo.id(forFeedUrl: feedUrl) {
      throw VersoError(.duplicate, "你已经订阅了这个源。", detail: "feedId=\(existing)")
    }
    if let folderId = input.folderId, !(try repo.folderExists(folderId)) {
      throw VersoError(.validation, "所选文件夹不存在。", detail: "folderId=\(folderId)")
    }
    let trimmed = input.title.jsTrimmed
    let title = trimmed.isEmpty ? (WHATWGURL(feedUrl)?.hostname ?? feedUrl) : trimmed
    let id = try repo.insert(folderId: input.folderId, title: title, feedUrl: feedUrl, alwaysFullText: input.alwaysFullText, now: clock.now())
    if let row = try repo.row(id) { _ = await coordinator.fetchAndStore(row) }
    return try repo.feed(id)
  }

  public func update(_ id: Int64, _ patch: FeedPatch) async throws(VersoError) -> Feed {
    guard let existing = try repo.row(id) else { throw VersoError(.validation, "找不到这个订阅源。", detail: "feed id=\(id)") }
    let title = patch.title?.jsTrimmed
    if let title, title.isEmpty { throw VersoError(.validation, "订阅名称不能为空。") }
    if let f = patch.folderId, let f, !(try repo.folderExists(f)) {
      throw VersoError(.validation, "所选文件夹不存在。", detail: "folderId=\(f)")
    }
    var current = existing
    if let raw = patch.feedUrl {
      let url = try URLTools.normalizeHttpUrl(raw)
      if url != existing.feedUrl {
        if let other = try repo.id(forFeedUrl: url) { throw VersoError(.duplicate, "你已经订阅了这个源。", detail: "feedId=\(other)") }
        try await coordinator.changeAddress(existing, to: url)
        // 抓取要几秒，这期间可能被拖进了别的文件夹
        current = try repo.row(id) ?? existing
      }
    }
    try repo.update(
      id, title: title ?? current.title, folderId: patch.folderId ?? current.folderId,
      alwaysFullText: patch.alwaysFullText ?? current.alwaysFullText)
    return try repo.feed(id)
  }

  public func remove(_ id: Int64) async throws(VersoError) { try repo.delete(id) }

  /// 不抛错；找不到的 id 忽略（TS 版会报 VALIDATION，但契约规定 refresh 不抛错）
  public func refresh(_ target: RefreshTarget) async -> RefreshSummary {
    let rows: [FeedRow]
    switch target {
    case .all: rows = (try? repo.allRows()) ?? []
    case .feeds(let ids): rows = ids.compactMap { try? repo.row($0) }
    }
    return await coordinator.refresh(rows.filter { $0.feedUrl != SavedPages.feedUrl })
  }

  /// 导入后的全量刷新：刚导入的源这一轮不自动抓全文（历史文章可能上千篇），旧文章在打开时再抓
  func refreshAfterImport(newIds: Set<Int64>) async {
    var rows = (try? repo.allRows()) ?? []
    rows.removeAll { $0.feedUrl == SavedPages.feedUrl }
    for i in rows.indices where newIds.contains(rows[i].id) { rows[i].alwaysFullText = false }
    _ = await coordinator.refresh(rows)
  }
}

public actor LiveArticleService: ArticleService {
  let repo: ArticleRepository
  let fullText: FullTextService
  let pages: LivePageService
  let clock: any VersoClock
  private var undoStore: [String: (ids: [Int64], expiresAt: EpochMillis)] = [:]

  /// 撤销有效期（毫秒）
  public static let undoTTL: EpochMillis = 10_000

  init(db: LibraryDatabase, fullText: FullTextService, pages: LivePageService, clock: any VersoClock) {
    self.repo = ArticleRepository(db)
    self.fullText = fullText
    self.pages = pages
    self.clock = clock
  }

  public nonisolated func list(_ query: ListQuery) async throws(VersoError) -> Page<ArticleListItem> { try repo.list(query) }
  public nonisolated func get(_ id: Int64) async throws(VersoError) -> Article { try repo.get(id) }
  public nonisolated func markRead(_ ids: [Int64], _ read: Bool) async throws(VersoError) { try repo.setRead(ids, read) }
  public nonisolated func star(_ id: Int64, _ starred: Bool) async throws(VersoError) { try repo.star(id, starred) }
  public nonisolated func recordOpen(_ id: Int64) async throws(VersoError) { try repo.recordOpen(id, at: clock.now()) }
  public nonisolated func readingScores(days: Int) async throws(VersoError) -> [Int64: Int] {
    try repo.readingScores(since: clock.now() - EpochMillis(days) * 86_400_000)
  }

  public func markAllRead(_ scope: Scope) async throws(VersoError) -> (count: Int, undoToken: String) {
    let now = clock.now()
    undoStore = undoStore.filter { now <= $0.value.expiresAt }
    let ids = try repo.unreadIds(in: scope)
    try repo.setRead(ids, true)
    let token = UUID().uuidString.lowercased()
    undoStore[token] = (ids, now + Self.undoTTL)
    return (ids.count, token)
  }

  /// token 只能用一次，10 秒后失效；失效或未知的 token 静默忽略
  public func undo(_ token: String) async throws(VersoError) {
    guard let entry = undoStore.removeValue(forKey: token) else { return }
    guard clock.now() <= entry.expiresAt else { return }
    try repo.setRead(entry.ids, false)
  }

  /// 抓全文并保存；正文变了，已翻译的文章降为 partial；播客不换封面
  public nonisolated func fetchFullText(_ id: Int64) async throws(VersoError) -> Article {
    let src = try repo.source(id)
    // 公众号文章按存网页的办法取：Readability 认不出它的正文容器
    if let url = src.url, URLTools.hostOf(url) == "mp.weixin.qq.com" {
      let page = try await pages.fetch(url)
      // 和一般网页一样：比原来的短（只剩试读、只剩图）就算失败，不覆盖
      let old = try await pages.worker.htmlToPlainText(src.contentHtml)
      guard page.html.plainText.utf16.count >= old.utf16.count else {
        throw VersoError(.fulltextFailed, fullTextFailedMessage, detail: "extracted text is shorter than existing content")
      }
      try repo.saveManualFullText(
        id, contentHtml: page.html.contentHtml, wordCount: page.html.wordCount, coverUrl: src.coverUrl ?? page.html.firstImageUrl)
      return try repo.get(id)
    }
    let full = try await fullText.extract(articleUrl: src.url, existingHtml: src.contentHtml)
    let cover = src.hasAudio ? src.coverUrl : await fullText.coverAfterFullText(oldCover: src.coverUrl, oldHtml: src.contentHtml, newHtml: full.contentHtml)
    try repo.saveManualFullText(id, contentHtml: full.contentHtml, wordCount: full.wordCount, coverUrl: cover)
    return try repo.get(id)
  }
}

public struct LiveOPMLService: OPMLService {
  let db: LibraryDatabase
  let repo: FeedRepository
  let feeds: LiveFeedService
  let events: any EventBus
  let clock: any VersoClock

  init(db: LibraryDatabase, feeds: LiveFeedService, events: any EventBus, clock: any VersoClock) {
    self.db = db
    self.repo = FeedRepository(db)
    self.feeds = feeds
    self.events = events
    self.clock = clock
  }

  public func importFile(_ url: URL) async throws(VersoError) -> OPMLImportResult {
    let xml: String
    do { xml = try String(contentsOf: url, encoding: .utf8) } catch {
      throw VersoError(.internal, "无法读取所选的 OPML 文件。", detail: "\(error)")
    }
    return try await importXML(xml)
  }

  /// opml.ts importOpml：只保留一层文件夹；已订阅（或网址不合法）的计入 skipped；每条推送一次进度。
  /// 取消 = 取消调用它的 Task：已导入的保留并照样触发刷新，然后抛 CANCELLED
  public func importXML(_ xml: String) async throws(VersoError) -> OPMLImportResult {
    let entries = try OPMLCodec.parse(xml)
    let total = entries.count
    var result = OPMLImportResult(feeds: 0, folders: 0, skipped: 0)
    var done = 0
    var cancelled = false
    var newIds = Set<Int64>()
    let tree = try repo.tree()
    var folderCache = Dictionary(tree.folders.map { ($0.name, $0.id) }, uniquingKeysWith: { a, _ in a })

    for entry in entries {
      if Task.isCancelled {
        cancelled = true
        break
      }
      if let normalized = try? URLTools.normalizeHttpUrl(entry.feedUrl) {
        if try repo.id(forFeedUrl: normalized) != nil {
          result.skipped += 1
        } else {
          let folderId = try ensureFolder(entry.folderName, &folderCache, &result)
          let title = entry.title.jsTrimmed
          let id = try repo.insert(
            folderId: folderId, title: title.isEmpty ? normalized : title, feedUrl: normalized, siteUrl: entry.siteUrl,
            alwaysFullText: true, now: clock.now())
          newIds.insert(id)
          result.feeds += 1
        }
      } else {
        result.skipped += 1
      }
      done += 1
      events.emit(.opmlProgress(done: done, total: total))
      await Task.yield()
    }

    if result.feeds > 0 {
      let feeds = self.feeds
      Task.detached { [newIds] in await feeds.refreshAfterImport(newIds: newIds) }
    }
    if cancelled { throw VersoError(.cancelled, "已取消导入。", detail: "imported \(result.feeds) feeds before cancel") }
    return result
  }

  private func ensureFolder(_ name: String?, _ cache: inout [String: Int64], _ result: inout OPMLImportResult) throws(VersoError) -> Int64? {
    guard let name else { return nil }
    let trimmed = name.jsTrimmed
    guard !trimmed.isEmpty else { return nil }
    if let id = cache[trimmed] { return id }
    let id = try db.insertFolder(trimmed)
    cache[trimmed] = id
    result.folders += 1
    return id
  }

  /// 标准 OPML 2.0；只导出有订阅源的文件夹
  public func exportFile(to url: URL) async throws(VersoError) {
    let xml = try exportXML()
    do { try xml.write(to: url, atomically: true, encoding: .utf8) } catch {
      throw VersoError(.internal, "保存 OPML 文件失败。", detail: "\(error)")
    }
  }

  public func exportXML() throws(VersoError) -> String {
    let tree = try repo.tree()
    let rows = try repo.allRows().filter { $0.feedUrl != SavedPages.feedUrl }
    return OPMLCodec.serialize(
      folders: tree.folders.map { OPMLFolderRow(id: $0.id, name: $0.name) },
      feeds: rows.map { OPMLFeedRow(folderId: $0.folderId, title: $0.title, feedUrl: $0.feedUrl, siteUrl: $0.siteUrl) },
      now: clock.now())
  }
}
