// 数据模型（契约 §1）。S0 只放原型用到的部分，S1 补齐。字段与 TS 版 src/shared/api.ts 一一对应。

public typealias EpochMillis = Int64

public enum TranslationState: String, Codable, Sendable { case none, partial, done }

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
  public var imageUrl: String?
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

public enum Scope: Hashable, Sendable { case all, unread, starred, folder(Int64), feed(Int64) }

public struct ListQuery: Sendable {
  public var scope: Scope
  public var unreadOnly: Bool
  public var cursor: String?
  public var limit: Int
  public init(scope: Scope, unreadOnly: Bool, cursor: String? = nil, limit: Int = 50) {
    self.scope = scope
    self.unreadOnly = unreadOnly
    self.cursor = cursor
    self.limit = limit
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
