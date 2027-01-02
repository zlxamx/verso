// 数据模型（契约 §1）。字段与 TS 版 src/shared/api.ts 一一对应：number → Int64 / Int / Double，null → 可选。

import Foundation

public typealias EpochMillis = Int64

public enum TranslationState: String, Codable, Sendable { case none, partial, done }

public struct Folder: Identifiable, Hashable, Sendable {
  public var id: Int64
  public var name: String
  public var sortOrder: Int
  public var unread: Int
  public init(id: Int64, name: String, sortOrder: Int, unread: Int) {
    self.id = id
    self.name = name
    self.sortOrder = sortOrder
    self.unread = unread
  }
}

public struct Feed: Identifiable, Hashable, Sendable {
  public var id: Int64
  public var folderId: Int64?
  public var title: String
  public var feedUrl: String
  public var siteUrl: String?
  public var iconUrl: String?
  public var alwaysFullText: Bool
  public var lastFetchedAt: EpochMillis?
  /// 有值时侧栏标红
  public var lastError: VersoError?
  public var unread: Int
  public init(
    id: Int64, folderId: Int64?, title: String, feedUrl: String, siteUrl: String?, iconUrl: String?,
    alwaysFullText: Bool, lastFetchedAt: EpochMillis?, lastError: VersoError?, unread: Int
  ) {
    self.id = id
    self.folderId = folderId
    self.title = title
    self.feedUrl = feedUrl
    self.siteUrl = siteUrl
    self.iconUrl = iconUrl
    self.alwaysFullText = alwaysFullText
    self.lastFetchedAt = lastFetchedAt
    self.lastError = lastError
    self.unread = unread
  }
}

extension VersoError: Hashable {
  public func hash(into h: inout Hasher) {
    h.combine(code)
    h.combine(message)
    h.combine(detail)
  }
}

public struct FeedTree: Equatable, Sendable {
  public var folders: [Folder]
  public var feeds: [Feed]
  public init(folders: [Folder], feeds: [Feed]) {
    self.folders = folders
    self.feeds = feeds
  }
}

public struct AudioInfo: Hashable, Sendable {
  public var url: String
  public var durationSec: Int?
  public var coverUrl: String?
  public init(url: String, durationSec: Int?, coverUrl: String?) {
    self.url = url
    self.durationSec = durationSec
    self.coverUrl = coverUrl
  }
}

public struct ArticleListItem: Identifiable, Hashable, Sendable {
  public var id: Int64
  public var feedId: Int64
  public var title: String
  public var titleZh: String?
  /// 纯文本，最多 200 字
  public var snippet: String
  public var publishedAt: EpochMillis
  public var isRead: Bool
  public var isStarred: Bool
  public var translationState: TranslationState
  /// 列表缩略图
  public var imageUrl: String?
  /// 播客
  public var audio: AudioInfo?

  public init(
    id: Int64, feedId: Int64, title: String, titleZh: String?, snippet: String, publishedAt: EpochMillis,
    isRead: Bool, isStarred: Bool, translationState: TranslationState, imageUrl: String?, audio: AudioInfo?
  ) {
    self.id = id
    self.feedId = feedId
    self.title = title
    self.titleZh = titleZh
    self.snippet = snippet
    self.publishedAt = publishedAt
    self.isRead = isRead
    self.isStarred = isStarred
    self.translationState = translationState
    self.imageUrl = imageUrl
    self.audio = audio
  }
}

public struct Article: Identifiable, Sendable {
  public var id: Int64 { item.id }
  public var item: ArticleListItem
  public var url: String?
  public var author: String?
  /// 原始 HTML（已补全绝对路径，未清洗）
  public var contentHtml: String
  public var isFullText: Bool
  public var wordCount: Int

  public init(item: ArticleListItem, url: String?, author: String?, contentHtml: String, isFullText: Bool, wordCount: Int) {
    self.item = item
    self.url = url
    self.author = author
    self.contentHtml = contentHtml
    self.isFullText = isFullText
    self.wordCount = wordCount
  }
}

/// 「存下的网页」：存在一个特殊的源里，地址不是真的，不联网刷新、不导出
public enum SavedPages {
  public static let feedUrl = "verso://saved"
  public static let title = "存下的网页"
}
extension Feed {
  public var isSavedPages: Bool { feedUrl == SavedPages.feedUrl }
}

public enum Scope: Hashable, Sendable { case all, unread, starred, folder(Int64), feed(Int64) }

/// 一个源的阅读情况（整理订阅）
public struct FeedReview: Equatable, Sendable {
  public var total: Int
  /// 这段时间里发布的、打开过的
  public var arrived: Int
  public var opened: Int
  public var lastOpenedAt: EpochMillis?
  public var starred: Int
  public var excerpts: Int
  /// 什么时候订阅的
  public var addedAt: EpochMillis
  public init(total: Int, arrived: Int, opened: Int, lastOpenedAt: EpochMillis?, starred: Int, excerpts: Int, addedAt: EpochMillis) {
    self.total = total
    self.arrived = arrived
    self.opened = opened
    self.lastOpenedAt = lastOpenedAt
    self.starred = starred
    self.excerpts = excerpts
    self.addedAt = addedAt
  }
}

public struct ListQuery: Sendable {
  public var scope: Scope
  public var unreadOnly: Bool
  public var cursor: String?
  public var limit: Int
  /// 只列出含有这些词的（空白分开，都要有）；空 = 不搜
  public var search: String
  public init(scope: Scope, unreadOnly: Bool, cursor: String? = nil, limit: Int = 50, search: String = "") {
    self.scope = scope
    self.unreadOnly = unreadOnly
    self.cursor = cursor
    self.limit = limit
    self.search = search
  }
}

public struct Page<T: Sendable>: Sendable {
  public var items: [T]
  public var nextCursor: String?
  public init(items: [T], nextCursor: String?) {
    self.items = items
    self.nextCursor = nextCursor
  }
}

public struct Counts: Equatable, Sendable {
  public var unread: Int
  public var starred: Int
  public var byFeed: [Int64: Int]
  public var byFolder: [Int64: Int]
  public init(unread: Int, starred: Int, byFeed: [Int64: Int], byFolder: [Int64: Int]) {
    self.unread = unread
    self.starred = starred
    self.byFeed = byFeed
    self.byFolder = byFolder
  }
}

public struct DiscoverCandidate: Hashable, Sendable {
  public var feedUrl: String
  public var title: String
  public var siteUrl: String?
  public var iconUrl: String?
  public var itemCount: Int
  public var lastUpdatedAt: EpochMillis?
  /// 平均正文 < 80 词 → 默认勾选「总是抓取全文」
  public var summaryOnly: Bool
  public var alreadySubscribedFeedId: Int64?
  public init(
    feedUrl: String, title: String, siteUrl: String?, iconUrl: String?, itemCount: Int, lastUpdatedAt: EpochMillis?,
    summaryOnly: Bool, alreadySubscribedFeedId: Int64?
  ) {
    self.feedUrl = feedUrl
    self.title = title
    self.siteUrl = siteUrl
    self.iconUrl = iconUrl
    self.itemCount = itemCount
    self.lastUpdatedAt = lastUpdatedAt
    self.summaryOnly = summaryOnly
    self.alreadySubscribedFeedId = alreadySubscribedFeedId
  }
}

public struct AddFeedInput: Sendable {
  public var feedUrl: String
  public var title: String
  public var folderId: Int64?
  public var alwaysFullText: Bool
  public init(feedUrl: String, title: String, folderId: Int64?, alwaysFullText: Bool) {
    self.feedUrl = feedUrl
    self.title = title
    self.folderId = folderId
    self.alwaysFullText = alwaysFullText
  }
}

/// folderId: `.some(nil)` = 移出文件夹；`nil` = 不改
public struct FeedPatch: Sendable {
  public var title: String?
  public var folderId: Int64??
  public var alwaysFullText: Bool?
  /// 换订阅地址：先抓一次新地址，抓不到就整个不改；链接相同的旧文章留在原来那一行
  public var feedUrl: String?
  public init(title: String? = nil, folderId: Int64?? = nil, alwaysFullText: Bool? = nil, feedUrl: String? = nil) {
    self.feedUrl = feedUrl
    self.title = title
    self.folderId = folderId
    self.alwaysFullText = alwaysFullText
  }
}

public enum RefreshTarget: Sendable { case all, feeds([Int64]) }

public struct FeedFailure: Equatable, Sendable {
  public var feedId: Int64
  public var error: VersoError
  public init(feedId: Int64, error: VersoError) {
    self.feedId = feedId
    self.error = error
  }
}

public struct RefreshSummary: Equatable, Sendable {
  public var added: Int
  public var failed: [FeedFailure]
  public init(added: Int, failed: [FeedFailure]) {
    self.added = added
    self.failed = failed
  }
}

public struct OPMLImportResult: Equatable, Sendable {
  public var feeds: Int
  public var folders: Int
  public var skipped: Int
  public init(feeds: Int, folders: Int, skipped: Int) {
    self.feeds = feeds
    self.folders = folders
    self.skipped = skipped
  }
}

// ---------- 翻译 ----------

public enum BlockStatus: String, Codable, Sendable { case pending, done, failed, skipped }

public struct BlockView: Equatable, Codable, Sendable {
  public var status: BlockStatus
  public var html: String?
  public var error: VersoError?
  public init(status: BlockStatus, html: String? = nil, error: VersoError? = nil) {
    self.status = status
    self.html = html
    self.error = error
  }
}

public enum TranslationStatus: String, Sendable {
  case none, running, partial, done
  case doneWithFailures = "done_with_failures"
}

/// total 不含 skipped
public struct TranslationCounts: Equatable, Sendable {
  public var total: Int
  public var done: Int
  public var failed: Int
  public init(total: Int, done: Int, failed: Int) {
    self.total = total
    self.done = done
    self.failed = failed
  }
}

public struct TranslationView: Sendable {
  public var content: ContentID
  /// 可翻译的块带 data-block-id="b0"…
  public var segmentedHtml: String
  public var titleZh: String?
  public var blocks: [String: BlockView]
  public var status: TranslationStatus
  public var counts: TranslationCounts
  /// 全文以中文为主（汉字不少于拉丁字母）：界面禁用「翻译」。切段器只逐段跳过中文段，中文文章里夹的英文小标题仍算可译段
  public var sourceIsChinese: Bool
  public init(
    content: ContentID, segmentedHtml: String, titleZh: String?, blocks: [String: BlockView], status: TranslationStatus,
    counts: TranslationCounts, sourceIsChinese: Bool = false
  ) {
    self.content = content
    self.segmentedHtml = segmentedHtml
    self.titleZh = titleZh
    self.blocks = blocks
    self.status = status
    self.counts = counts
    self.sourceIsChinese = sourceIsChinese
  }
}

/// needsConfirm：剩余正文 > 15000 词
public struct Estimate: Equatable, Sendable {
  public var remainingBlocks: Int
  public var inputTokens: Int
  public var outputTokens: Int
  public var needsConfirm: Bool
  /// 系统翻译不花 token
  public var usesTokens: Bool
  public init(remainingBlocks: Int, inputTokens: Int, outputTokens: Int, needsConfirm: Bool, usesTokens: Bool = true) {
    self.remainingBlocks = remainingBlocks
    self.inputTokens = inputTokens
    self.outputTokens = outputTokens
    self.needsConfirm = needsConfirm
    self.usesTokens = usesTokens
  }
}

public enum TranslateMode: String, Sendable {
  case `continue`
  case retryFailed = "retry_failed"
  case retranslate
}

public struct ConnectionTest: Equatable, Sendable {
  public var latencyMs: Int
  public var model: String
  public init(latencyMs: Int, model: String) {
    self.latencyMs = latencyMs
    self.model = model
  }
}

public struct MonthUsage: Equatable, Sendable {
  public var articles: Int
  public var inputTokens: Int
  public var outputTokens: Int
  /// 对应单价没填时为 nil，界面显示「—」
  public var estimatedCost: Double?
  public init(articles: Int, inputTokens: Int, outputTokens: Int, estimatedCost: Double?) {
    self.articles = articles
    self.inputTokens = inputTokens
    self.outputTokens = outputTokens
    self.estimatedCost = estimatedCost
  }
}

// ---------- 设置 ----------

/// 元 / 百万 tokens
public struct Price: Codable, Equatable, Sendable {
  /// 高峰
  public var inputPerM: Double?
  public var outputPerM: Double?
  /// 非高峰
  public var offPeakInputPerM: Double?
  public var offPeakOutputPerM: Double?
  public init(inputPerM: Double?, outputPerM: Double?, offPeakInputPerM: Double?, offPeakOutputPerM: Double?) {
    self.inputPerM = inputPerM
    self.outputPerM = outputPerM
    self.offPeakInputPerM = offPeakInputPerM
    self.offPeakOutputPerM = offPeakOutputPerM
  }
  /// deepseek-flash 官网价（缓存未命中）；非高峰时段为高峰的半价
  public static let `default` = Price(inputPerM: 2, outputPerM: 8, offPeakInputPerM: 1, offPeakOutputPerM: 4)
}

public enum TranslationStyle: String, Codable, Sendable, CaseIterable { case fluent, literal }
public enum ListTitleMode: String, Codable, Sendable, CaseIterable {
  case bilingual
  case translationOnly = "translation-only"
}
public enum Theme: String, Codable, Sendable, CaseIterable { case system, light, dark }
public enum AccentColor: String, Codable, Sendable, CaseIterable { case blue, orange, teal, purple, pink, amber, slate }
public enum ReaderFont: String, Codable, Sendable, CaseIterable { case sans, serif }
public enum BookLayout: String, Codable, CaseIterable, Sendable { case scroll, spread }
/// 读书的背景。auto = 跟随 App 的浅色 / 深色
public enum BookTheme: String, Codable, CaseIterable, Sendable {
  case auto, white, sepia, green, dark

  public var label: String {
    switch self {
    case .auto: "跟随外观"
    case .white: "白色"
    case .sepia: "米黄"
    case .green: "浅绿"
    case .dark: "深色"
    }
  }
  /// 要不要深色；nil = 跟随 App
  public var isDark: Bool? { self == .auto ? nil : self == .dark }

  /// 书页的底色；和 reader.css 里 .verso-book 的 --color-bg 一致
  public func page(dark: Bool) -> UInt32 {
    switch self {
    case .sepia: 0xF7EFDF
    case .green: 0xE2EEDD
    default: isDark ?? dark ? 0x1C1C1D : 0xFFFFFF
    }
  }
  /// 双页时书页外面的底色；和 --book-desk 一致
  public func desk(dark: Bool) -> UInt32 {
    switch self {
    case .sepia: 0xECE2CD
    case .green: 0xD5E3CF
    default: isDark ?? dark ? 0x262628 : 0xF4F5F7
    }
  }
}
public enum ReaderLineHeight: String, Codable, Sendable, CaseIterable { case compact, normal, relaxed }
/// 侧栏订阅源在各自文件夹内的排序；文件夹本身的顺序不变
public enum FeedSortOrder: String, Codable, Sendable, CaseIterable {
  case added, name
  case mostRead = "most-read"

  public var title: String {
    switch self {
    case .added: "添加顺序"
    case .name: "名称"
    case .mostRead: "最常读"
    }
  }
}

/// 可自定义的单键快捷键（主窗口、不在输入框时生效）。空格 / Esc / Enter 固定不可改。
public enum ShortcutAction: String, Codable, Sendable, CaseIterable {
  case next, previous, toggleRead, toggleStar, openInBrowser, editFeed, refresh, toggleSidebar, toggleSkim, toggleFocus

  public var title: String {
    switch self {
    case .next: "下一篇"
    case .previous: "上一篇"
    case .toggleRead: "标为已读 / 未读"
    case .toggleStar: "添加 / 取消星标"
    case .openInBrowser: "在浏览器中打开"
    case .editFeed: "编辑当前订阅"
    case .refresh: "刷新"
    case .toggleSidebar: "收起 / 展开侧栏"
    case .toggleSkim: "速览模式"
    case .toggleFocus: "专注阅读"
    }
  }

  public var defaultKey: String {
    switch self {
    case .next: "j"
    case .previous: "k"
    case .toggleRead: "m"
    case .toggleStar: "s"
    case .openInBrowser: "v"
    case .editFeed: "e"
    case .refresh: "r"
    case .toggleSidebar: "["
    case .toggleSkim: "l"
    case .toggleFocus: "f"
    }
  }

  /// 允许绑定的键：小写字母、数字和主键盘区不带 ⇧ 的符号
  public static func isAllowedKey(_ key: String) -> Bool {
    guard key.count == 1, let c = key.unicodeScalars.first else { return false }
    return ("a"..."z").contains(c) || ("0"..."9").contains(c) || "`-=[]\\;',./".unicodeScalars.contains(c)
  }
}

/// 存在 settings 表 'app' 键，JSON 键名与 TS 版相同。编解码规则见 VersoStorage 的 SettingsCodec。
/// 用什么翻译（只有手机端能选）
public enum TranslationEngine: String, Codable, Sendable { case system, deepseek }

public struct Settings: Equatable, Sendable {
  public var baseUrl = "https://api.deepseek.com"
  public var model = "deepseek-flash"
  public var translationStyle: TranslationStyle = .fluent
  public var translationQuoteStyle = true
  public var showTokenEstimate = false
  public var autoTranslateTitles = false
  public var listTitleMode: ListTitleMode = .bilingual
  /// 0 = 只手动刷新
  public var refreshIntervalMin = 30
  public var theme: Theme = .system
  public var accentColor: AccentColor = .blue
  public var readerFont: ReaderFont = .sans
  /// 15...18
  public var readerFontSize = 16
  public var readerLineHeight: ReaderLineHeight = .normal
  public var sidebarShowUnreadCount = true
  public var hideReadFeeds = false
  public var feedSortOrder: FeedSortOrder = .added
  public var showDockBadge = true
  public var launchAtLogin = false
  public var reduceMotion = false
  /// 文章列表显示缩略图（只有 Mac 端用）
  public var showThumbnails = true
  /// 读书的版式：左右翻页（Mac 上是双页）或上下滚动
  public var bookLayout: BookLayout = .spread
  /// 读书的字号，和文章分开
  public var bookFontSize = 18
  public static let bookFontSizes = 14...30
  public var bookTheme: BookTheme = .auto
  /// 读书时段首缩进（书里写明不缩进的段除外）
  public var bookIndent = false
  /// 只有手机端用。nil = 没选过：填了 Key 用 DeepSeek，没填用系统翻译
  public var translationEngine: TranslationEngine?
  /// 只有手机端用。同意把要翻译的内容发给哪个地址；换了接口地址要重新同意
  public var aiConsentHost = ""
  public var price = Price.default
  /// 只存改过的快捷键；没有的用 `ShortcutAction.defaultKey`
  public var shortcuts: [ShortcutAction: String] = [:]
  public init() {}

  /// 要翻译的内容发给谁
  public var aiHost: String { URL(string: baseUrl)?.host() ?? baseUrl }
  public var aiConsented: Bool { aiConsentHost == aiHost }

  public func shortcutKey(_ action: ShortcutAction) -> String { shortcuts[action] ?? action.defaultKey }

  /// 提示文字里用的写法，如「（M）」
  public func shortcutHint(_ action: ShortcutAction) -> String { "（\(shortcutKey(action).uppercased())）" }
}

/// "sk-••••••••8f2a"
public struct ApiKeyStatus: Equatable, Sendable {
  public var configured: Bool
  public var masked: String?
  public init(configured: Bool, masked: String?) {
    self.configured = configured
    self.masked = masked
  }
}

// ---------- 事件（契约 §2.9） ----------

public enum VersoEvent: Sendable {
  case refreshProgress(done: Int, total: Int)
  case refreshDone(RefreshSummary)
  case translationBlock(ContentID, blockId: String, block: BlockView)
  case translationStatus(ContentID, status: TranslationStatus, counts: TranslationCounts)
  /// 只有文章翻标题。标题译文存进库之后发（列表批量翻译、正文翻译顺带的标题都发）：界面只认这个事件更新标题，存库即显示
  case titleTranslated(articleId: Int64, titleZh: String)
  /// 只用于 NO_KEY / AUTH / BALANCE
  case translationFatal(ContentID, error: VersoError)
  case opmlProgress(done: Int, total: Int)
}
