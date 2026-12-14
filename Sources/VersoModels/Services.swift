// 核心服务协议（契约 §2）。实现分别在 VersoStorage（文件夹、计数、设置）和 VersoFeeds（订阅、文章、OPML）。
// 方法都是 async throws(VersoError)；observe… 返回的流不抛错，订阅方取消 Task 即结束。

public import Foundation

// MARK: - 时钟、事件

/// 注入的时钟（撤销过期、峰谷计价、定时刷新都用它，测试换成假时钟）
public protocol VersoClock: Sendable {
  func now() -> EpochMillis
}

public struct SystemClock: VersoClock {
  public init() {}
  public func now() -> EpochMillis { EpochMillis((Date().timeIntervalSince1970 * 1000).rounded(.down)) }
}

/// 契约 §2.9：每次调用 stream() 得到一个独立订阅
public protocol EventBus: Sendable {
  func stream() -> AsyncStream<VersoEvent>
  func emit(_ event: VersoEvent)
}

public final class LocalEventBus: EventBus, @unchecked Sendable {
  private let lock = NSLock()
  private var subscribers: [UUID: AsyncStream<VersoEvent>.Continuation] = [:]

  public init() {}

  public func stream() -> AsyncStream<VersoEvent> {
    let (stream, continuation) = AsyncStream<VersoEvent>.makeStream(bufferingPolicy: .unbounded)
    let id = UUID()
    lock.withLock { subscribers[id] = continuation }
    continuation.onTermination = { [weak self] _ in
      guard let self else { return }
      _ = self.lock.withLock { self.subscribers.removeValue(forKey: id) }
    }
    return stream
  }

  public func emit(_ event: VersoEvent) {
    for c in lock.withLock({ Array(subscribers.values) }) { c.yield(event) }
  }
}

// MARK: - 服务

/// §2.1
public protocol FeedService: Sendable {
  func tree() async throws(VersoError) -> FeedTree
  func observeTree() -> AsyncStream<FeedTree>
  func discover(_ input: String) async throws(VersoError) -> [DiscoverCandidate]
  func add(_ input: AddFeedInput) async throws(VersoError) -> Feed
  func update(_ id: Int64, _ patch: FeedPatch) async throws(VersoError) -> Feed
  func remove(_ id: Int64) async throws(VersoError)
  /// 不抛错：单个源的失败在 failed 里；进度和结果同时走事件
  func refresh(_ target: RefreshTarget) async -> RefreshSummary
}

/// §2.2
public protocol FolderService: Sendable {
  func create(_ name: String) async throws(VersoError) -> Folder
  func rename(_ id: Int64, _ name: String) async throws(VersoError) -> Folder
  /// 里面的源变成「不放入文件夹」
  func remove(_ id: Int64) async throws(VersoError)
  func reorder(_ ids: [Int64]) async throws(VersoError)
}

/// §2.3
public protocol ArticleService: Sendable {
  func list(_ query: ListQuery) async throws(VersoError) -> Page<ArticleListItem>
  func get(_ id: Int64) async throws(VersoError) -> Article
  func markRead(_ ids: [Int64], _ read: Bool) async throws(VersoError)
  func markAllRead(_ scope: Scope) async throws(VersoError) -> (count: Int, undoToken: String)
  /// 失效或未知的 token 静默忽略
  func undo(_ token: String) async throws(VersoError)
  func star(_ id: Int64, _ starred: Bool) async throws(VersoError)
  func fetchFullText(_ id: Int64) async throws(VersoError) -> Article
  /// 文章被真正读到（停留几秒，或翻译 / 星标 / 浏览器打开）时调用，供「最常读」排序
  func recordOpen(_ id: Int64) async throws(VersoError)
  /// 每个源最近 days 天的阅读分（打开篇数，翻译过的多算 1）
  func readingScores(days: Int) async throws(VersoError) -> [Int64: Int]
}

/// §2.4
public protocol CountsService: Sendable {
  func get() async throws(VersoError) -> Counts
  /// 任何影响未读、星标的写入提交后推送
  func observe() -> AsyncStream<Counts>
}

/// §2.6（testConnection / listModels 需要 DeepSeekClient 和 Key，放在 TranslationService 上，与 TS 版相同）
public protocol SettingsService: Sendable {
  func get() async throws(VersoError) -> (Settings, ApiKeyStatus)
  func update(_ edit: @Sendable (inout Settings) -> Void) async throws(VersoError) -> Settings
  func observe() -> AsyncStream<Settings>
  func setApiKey(_ key: String) async throws(VersoError) -> ApiKeyStatus
  func clearApiKey() async throws(VersoError) -> ApiKeyStatus
}

/// §2.7
public protocol OPMLService: Sendable {
  /// 取消 = 取消调用它的 Task（抛 CANCELLED，已导入的保留）；导入完成后触发一次全量刷新
  func importFile(_ url: URL) async throws(VersoError) -> OPMLImportResult
  func exportFile(to url: URL) async throws(VersoError)
}

/// §2.5：同一时间只有一篇文章在翻译。进度走 EventBus 的 translation* 事件。
public protocol TranslationService: Sendable {
  /// 打开文章时调用；有缓存直接带上译文，不发请求
  func view(_ articleId: Int64) async throws(VersoError) -> TranslationView
  /// 只算还没翻的部分
  func estimate(_ articleId: Int64) async throws(VersoError) -> Estimate
  /// 立即返回。没有 Key → 立即抛 NO_KEY，不发请求；另一篇在翻译时先停掉它
  func start(_ articleId: Int64, mode: TranslateMode, priorityBlockIds: [String]) async throws(VersoError)
  func retryBlock(_ articleId: Int64, _ blockId: String) async throws(VersoError)
  /// 中止未返回的请求，已完成的段落保留
  func stop(_ articleId: Int64) async
  /// 删除该文章全部译文和 titleZh，状态回到 none
  func clear(_ articleId: Int64) async throws(VersoError)
  /// 一次流式请求带上全部（每次最多 100 条）；每译出一条存库并发 `.titleTranslated`；
  /// 跳过已有 titleZh、无标题、本来就是中文的；返回本次新译出的
  func translateTitles(_ ids: [Int64]) async throws(VersoError) -> [Int64: String]
  /// §2.6：NO_KEY / AUTH / NETWORK / TIMEOUT
  func testConnection() async throws(VersoError) -> ConnectionTest
  /// §2.6：GET {baseUrl}/models
  func listModels() async throws(VersoError) -> [String]
}

/// §2.6
public protocol UsageService: Sendable {
  /// 本月（本地时间自然月）用量；按北京时间峰谷分别计价
  func month() async throws(VersoError) -> MonthUsage
}
