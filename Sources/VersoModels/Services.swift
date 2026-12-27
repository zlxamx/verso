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

/// §2.5：同一时间只有一篇文章（或一章）在翻译。进度走 EventBus 的 translation* 事件。
public protocol TranslationService: Sendable {
  /// 打开文章或一章时调用；有缓存直接带上译文，不发请求
  func view(_ content: ContentID) async throws(VersoError) -> TranslationView
  /// 只算还没翻的部分
  func estimate(_ content: ContentID) async throws(VersoError) -> Estimate
  /// 立即返回。没有 Key → 立即抛 NO_KEY，不发请求；另一篇在翻译时先停掉它
  func start(_ content: ContentID, mode: TranslateMode, priorityBlockIds: [String]) async throws(VersoError)
  func retryBlock(_ content: ContentID, _ blockId: String) async throws(VersoError)
  /// 书里一条注释的译文，一段一项；注释在 content 这一章里，译文和这一章共用一份缓存，没翻过的当场翻。本来就是中文时为空
  func translateNote(_ html: String, of content: ContentID) async throws(VersoError) -> [String]
  /// 中止未返回的请求，已完成的段落保留
  func stop(_ content: ContentID) async
  /// 删除它的全部译文（文章连同 titleZh），状态回到 none
  func clear(_ content: ContentID) async throws(VersoError)
  /// 一次流式请求带上全部（每次最多 100 条）；每译出一条存库并发 `.titleTranslated`；
  /// 跳过已有 titleZh、无标题、本来就是中文的；返回本次新译出的
  func translateTitles(_ ids: [Int64]) async throws(VersoError) -> [Int64: String]
  /// §2.6：NO_KEY / AUTH / NETWORK / TIMEOUT
  func testConnection() async throws(VersoError) -> ConnectionTest
  /// §2.6：GET {baseUrl}/models
  func listModels() async throws(VersoError) -> [String]
}

/// 文章的简写
extension TranslationService {
  public func translateNote(_ html: String, of content: ContentID) async throws(VersoError) -> [String] { [] }
  public func view(_ articleId: Int64) async throws(VersoError) -> TranslationView { try await view(.article(articleId)) }
  public func estimate(_ articleId: Int64) async throws(VersoError) -> Estimate { try await estimate(.article(articleId)) }
  public func start(_ articleId: Int64, mode: TranslateMode, priorityBlockIds: [String]) async throws(VersoError) {
    try await start(.article(articleId), mode: mode, priorityBlockIds: priorityBlockIds)
  }
  public func retryBlock(_ articleId: Int64, _ blockId: String) async throws(VersoError) { try await retryBlock(.article(articleId), blockId) }
  public func stop(_ articleId: Int64) async { await stop(.article(articleId)) }
  public func clear(_ articleId: Int64) async throws(VersoError) { try await clear(.article(articleId)) }
}

/// §2.6
public protocol UsageService: Sendable {
  /// 本月（本地时间自然月）用量；按北京时间峰谷分别计价
  func month() async throws(VersoError) -> MonthUsage
}

/// 笔记与卡片库（设计方案 §2、§5）。卡片标题去首尾空白后保存，比较不区分大小写（只折叠 ASCII，与 SQLite NOCASE 相同）。
public protocol NoteService: Sendable {
  // 摘录
  /// 来源快照（文章标题、URL、订阅源名；书名、作者、章名）从库里读；文章或章不存在 → VALIDATION
  func createExcerpt(_ input: NewExcerpt) async throws(VersoError) -> Excerpt
  func updateExcerpt(_ id: Int64, _ patch: ExcerptPatch) async throws(VersoError) -> Excerpt
  /// 卡片里的关联一起去掉，卡片本身不动
  func deleteExcerpt(_ id: Int64) async throws(VersoError)
  func excerpt(_ id: Int64) async throws(VersoError) -> Excerpt
  /// 本文全部摘录，按创建时间先后（阅读页画高亮用）
  func excerpts(forArticle articleId: Int64) async throws(VersoError) -> [Excerpt]
  /// 一章里的全部摘录，按文中先后
  func excerpts(forChapter chapterId: Int64) async throws(VersoError) -> [Excerpt]
  /// 一本书的全部摘录，按章、章内先后；书删掉后仍能取到（uid 见 Book.uid / ExcerptBook.uid）
  func excerpts(forBook uid: String) async throws(VersoError) -> [Excerpt]
  /// .excerpts 列全部摘录；.cards 返回空。按更新时间倒序
  func excerpts(_ segment: NoteSegment) async throws(VersoError) -> [Excerpt]

  // 卡片
  /// 新建卡片；带 excerptId 时同一事务里挂上这条摘录（摘录 status 记为 archived）。撞名 → DUPLICATE
  func createCard(title: String, body: String, excerptId: Int64?) async throws(VersoError) -> Card
  /// 「升级为卡片」：新摘录 + 新卡片 + 关联，一个事务
  func writeCard(from excerpt: NewExcerpt, title: String, body: String) async throws(VersoError) -> CardDetail
  /// 已有摘录「升级为卡片」（§4.11 搬家，不复制）：新卡片 + 关联（摘录 status 记为 archived）+ 清空摘录的想法，一个事务。
  /// 想法由调用方预填进 body；撞名 → DUPLICATE，摘录不存在 → VALIDATION，都不留半截
  func writeCard(fromExcerpt excerptId: Int64, title: String, body: String) async throws(VersoError) -> Card
  /// 保存标题与正文：重写本卡双链；改名时把引用处的 [[旧标题]] 换成新标题；让别处悬空的 [[新标题]] 生效
  func saveCard(_ id: Int64, title: String, body: String) async throws(VersoError) -> Card
  /// 摘录保留；别的卡片正文不动（指向它的 [[链接]] 变成悬空）
  func deleteCard(_ id: Int64) async throws(VersoError)
  func card(_ id: Int64) async throws(VersoError) -> CardDetail
  /// 全部卡片，按更新时间倒序
  func cards() async throws(VersoError) -> [CardSummary]
  /// 全部卡片的完整标题和正文，按 id 先后（连读按正文顺序展开出链用）
  func allCards() async throws(VersoError) -> [Card]
  /// 按 id 一次取多张卡片的详情，顺序与 ids 相同；不存在的跳过（连读页用）
  func cards(ids: [Int64]) async throws(VersoError) -> [CardDetail]
  /// 按标题找卡片（不区分大小写，去首尾空白）：撞名时「打开它」、关联选择器判断是否已有同名卡片
  func cardId(titled title: String) async throws(VersoError) -> Int64?
  /// 随机重温；没有卡片（或只有被排除的那张）时为 nil
  func randomCardId(excluding: Int64?) async throws(VersoError) -> Int64?

  // 关联
  /// 摘录挂进卡片，摘录 status 记为 archived；已关联时只更新状态
  func link(excerptId: Int64, cardId: Int64) async throws(VersoError)
  /// 解除关联，摘录本身和它的状态不变
  func unlink(excerptId: Int64, cardId: Int64) async throws(VersoError)
  /// 手动关联两张卡片（独立于正文 [[…]]）
  func linkCards(from sourceId: Int64, to targetId: Int64) async throws(VersoError)
  /// 解除两张卡片的手动关联（不影响正文里手写的 [[…]]）
  func unlinkCards(from sourceId: Int64, to targetId: Int64) async throws(VersoError)
  /// 全部手动卡片关联（source_card_id → target_card_id 列表，供思维链连读合并）
  func allManualCardLinks() async throws(VersoError) -> [Int64: [Int64]]

  // 搜索与计数
  /// 只搜当前分段；空格分隔的词都要包含；空查询返回该分段全部。按更新时间倒序
  func search(_ segment: NoteSegment, _ query: String) async throws(VersoError) -> [NoteSearchHit]
  func totals() async throws(VersoError) -> NoteTotals
  /// 摘录、卡片、关联、双链任何写入提交后推送一次当前总数（不去重，界面收到后重读当前列表）
  func observe() -> AsyncStream<NoteTotals>
}

/// 阅读位置：每篇文章读到哪了；书只记一处（读到哪一章的哪里）
public protocol ReadingProgressService: Sendable {
  /// 没有记录的不在结果里；章节只有是那本书正读到的那一章时才有
  func progress(_ contents: [ContentID]) async throws(VersoError) -> [ContentID: ReadingProgress]
  /// 文章或书已被删除时什么也不做。存章节的位置 = 那本书读到这里（percent 是章内百分比）；
  /// 书末注释这类附属内容（linear = false）不记
  func saveProgress(_ content: ContentID, _ progress: ReadingProgress) async throws(VersoError)
  /// 章节：那本书正读到这一章时才清
  func clearProgress(_ content: ContentID) async throws(VersoError)
}

/// 文章的简写
extension ReadingProgressService {
  public func progress(_ articleIds: [Int64]) async throws(VersoError) -> [Int64: ReadingProgress] {
    let found = try await progress(articleIds.map(ContentID.article))
    return Dictionary(uniqueKeysWithValues: found.compactMap { k, v in k.articleId.map { ($0, v) } })
  }
  public func saveProgress(_ articleId: Int64, _ p: ReadingProgress) async throws(VersoError) { try await saveProgress(.article(articleId), p) }
  public func clearProgress(_ articleId: Int64) async throws(VersoError) { try await clearProgress(.article(articleId)) }
}
