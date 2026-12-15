// 笔记与卡片库的数据模型（设计方案 §2、§5）：摘录（依附文章的高亮 + 想法）与卡片（自己的话，下挂摘录，[[标题]] 双链）。

public enum HighlightColor: String, Codable, CaseIterable, Sendable {
  case yellow, green, blue, pink
  /// 新高亮一律用默认色（§3.1）
  public static let `default`: HighlightColor = .yellow
}

/// inbox = 待整理；archived = 已整理（关联卡片或手动标为已整理）
public enum ExcerptStatus: String, Codable, Sendable { case inbox, archived }

/// 笔记页中栏的三个分段（§4.2）
public enum NoteSegment: String, Codable, CaseIterable, Sendable { case inbox, cards, excerpts }

/// 摘录的语言显示模式（同时有原文和译文时生效）：对照 / 仅译文 / 仅原文
public enum ExcerptLanguageMode: String, Codable, CaseIterable, Sendable {
  case bilingual, translation, original
  public var title: String {
    switch self {
    case .bilingual: "对照"
    case .translation: "译文"
    case .original: "原文"
    }
  }
}

/// 摘录的一段（对照模式且原文/译文段落数一致时逐段配对；仅原文/仅译文时只填 original）
public struct BilingualBlock: Hashable, Sendable {
  public var original: String?
  public var translation: String?
  public init(original: String? = nil, translation: String? = nil) {
    self.original = original
    self.translation = translation
  }
}

public enum BilingualText {
  /// 按换行拆成非空段落
  public static func paragraphs(_ text: String?) -> [String] {
    guard let text else { return [] }
    return text.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
  }

  /// 将原文和译文按语言模式拆成渲染块：
  /// - 只有一侧时直接按段展示该侧；
  /// - 对照模式下原文和译文段落数相等时逐段配对，否则原文按段在前、译文按段在后（兼容旧数据或部分未译）。
  public static func blocks(quote: String, translation: String?, mode: ExcerptLanguageMode = .bilingual) -> [BilingualBlock] {
    let orig = paragraphs(quote)
    let tr = paragraphs(translation)
    if tr.isEmpty { return orig.map { BilingualBlock(original: $0) } }
    if orig.isEmpty { return tr.map { BilingualBlock(original: $0) } }
    switch mode {
    case .original:
      return orig.map { BilingualBlock(original: $0) }
    case .translation:
      return tr.map { BilingualBlock(original: $0) }
    case .bilingual:
      if orig.count == tr.count {
        return zip(orig, tr).map { BilingualBlock(original: $0, translation: $1) }
      }
      return orig.map { BilingualBlock(original: $0) } + tr.map { BilingualBlock(translation: $0) }
    }
  }
}

/// 锚点（§3.1）：文本引用为主（quoteText + 前后缀），段落 hash + 偏移为辅。
/// 划在译文上时 quoteText 为空，起止段有 hash、偏移为空。
public struct ExcerptAnchor: Hashable, Sendable {
  public var quoteText: String
  /// 选区前后各 32 个字符（原文，空白已规范化）
  public var prefixText: String
  public var suffixText: String
  public var startBlockHash: String?
  public var startOffset: Int?
  public var endBlockHash: String?
  public var endOffset: Int?
  public init(
    quoteText: String, prefixText: String = "", suffixText: String = "",
    startBlockHash: String? = nil, startOffset: Int? = nil, endBlockHash: String? = nil, endOffset: Int? = nil
  ) {
    self.quoteText = quoteText
    self.prefixText = prefixText
    self.suffixText = suffixText
    self.startBlockHash = startBlockHash
    self.startOffset = startOffset
    self.endBlockHash = endBlockHash
    self.endOffset = endOffset
  }
}

/// 卡片的最小引用（摘录上的「已关联卡片」胶囊、卡片正文里能解析到的双链）
public struct CardRef: Identifiable, Hashable, Sendable {
  public var id: Int64
  public var title: String
  public init(id: Int64, title: String) {
    self.id = id
    self.title = title
  }
}

public struct Excerpt: Identifiable, Hashable, Sendable {
  public var id: Int64
  /// 文章被删除（或所在订阅源被删除）后为 nil；下面三个快照字段仍完整
  public var articleId: Int64?
  public var sourceTitle: String
  public var sourceUrl: String?
  public var feedTitle: String
  public var anchor: ExcerptAnchor
  /// 只划在译文上时有值（此时 anchor.quoteText 为空）
  public var quoteTranslated: String?
  public var note: String
  public var color: HighlightColor
  public var status: ExcerptStatus
  public var createdAt: EpochMillis
  public var updatedAt: EpochMillis
  /// 已关联的卡片，按关联时间排列
  public var cards: [CardRef]
  public init(
    id: Int64, articleId: Int64?, sourceTitle: String, sourceUrl: String?, feedTitle: String, anchor: ExcerptAnchor,
    quoteTranslated: String?, note: String, color: HighlightColor, status: ExcerptStatus,
    createdAt: EpochMillis, updatedAt: EpochMillis, cards: [CardRef]
  ) {
    self.id = id
    self.articleId = articleId
    self.sourceTitle = sourceTitle
    self.sourceUrl = sourceUrl
    self.feedTitle = feedTitle
    self.anchor = anchor
    self.quoteTranslated = quoteTranslated
    self.note = note
    self.color = color
    self.status = status
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    self.cards = cards
  }
}

/// 新建摘录的输入。来源快照（文章标题、URL、订阅源名）由服务从库里读，不由调用方传。
public struct NewExcerpt: Hashable, Sendable {
  public var articleId: Int64
  public var anchor: ExcerptAnchor
  public var quoteTranslated: String?
  public var note: String
  public var color: HighlightColor
  public init(
    articleId: Int64, anchor: ExcerptAnchor, quoteTranslated: String? = nil, note: String = "", color: HighlightColor = .default
  ) {
    self.articleId = articleId
    self.anchor = anchor
    self.quoteTranslated = quoteTranslated
    self.note = note
    self.color = color
  }
}

/// 改摘录：nil 表示不改
public struct ExcerptPatch: Hashable, Sendable {
  public var note: String?
  public var color: HighlightColor?
  public var status: ExcerptStatus?
  public init(note: String? = nil, color: HighlightColor? = nil, status: ExcerptStatus? = nil) {
    self.note = note
    self.color = color
    self.status = status
  }
}

public struct Card: Identifiable, Hashable, Sendable {
  public var id: Int64
  public var title: String
  public var body: String
  public var createdAt: EpochMillis
  public var updatedAt: EpochMillis
  public init(id: Int64, title: String, body: String, createdAt: EpochMillis, updatedAt: EpochMillis) {
    self.id = id
    self.title = title
    self.body = body
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }
}

/// 卡片列表行（§4.2）：标题 + 正文前两行 + 「关联 X 条摘录 · Y 条链接 · 更新时间」
public struct CardSummary: Identifiable, Hashable, Sendable {
  public var id: Int64
  public var title: String
  /// 正文前两个非空行（最多 200 字符）
  public var bodyPreview: String
  public var excerptCount: Int
  /// 与它有双链往来（指向它或被它指向）的其他卡片数
  public var linkCount: Int
  public var createdAt: EpochMillis
  public var updatedAt: EpochMillis
  public init(
    id: Int64, title: String, bodyPreview: String, excerptCount: Int, linkCount: Int, createdAt: EpochMillis, updatedAt: EpochMillis
  ) {
    self.id = id
    self.title = title
    self.bodyPreview = bodyPreview
    self.excerptCount = excerptCount
    self.linkCount = linkCount
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }
}

/// 反向链接（§4.3）：正文包含 [[本卡片]] 的其他卡片，以及匹配处所在的句子片段
public struct BacklinkItem: Identifiable, Hashable, Sendable {
  public var id: Int64 { sourceCardId }
  public var sourceCardId: Int64
  public var sourceTitle: String
  public var snippet: String
  public var updatedAt: EpochMillis
  public init(sourceCardId: Int64, sourceTitle: String, snippet: String, updatedAt: EpochMillis) {
    self.sourceCardId = sourceCardId
    self.sourceTitle = sourceTitle
    self.snippet = snippet
    self.updatedAt = updatedAt
  }
}

public struct CardDetail: Identifiable, Hashable, Sendable {
  public var id: Int64 { card.id }
  public var card: Card
  /// 挂在这张卡片下的摘录，按关联时间先后排列
  public var excerpts: [Excerpt]
  /// 所有出链卡片（含正文 [[双链]] 与手动关联；预览时把 [[标题]] 换成链接用）
  public var links: [CardRef]
  /// 通过「关联卡片」手动关联的卡片（独立于正文，支持直接解除关联）
  public var manualLinks: [CardRef]
  /// 其他卡片指向它的链接，按来源卡片更新时间倒序
  public var backlinks: [BacklinkItem]
  public init(card: Card, excerpts: [Excerpt], links: [CardRef], manualLinks: [CardRef] = [], backlinks: [BacklinkItem]) {
    self.card = card
    self.excerpts = excerpts
    self.links = links
    self.manualLinks = manualLinks
    self.backlinks = backlinks
  }
}

/// 搜索结果（§2.3）：待整理、摘录分段返回摘录；卡片分段返回卡片（经摘录命中的也按卡片去重）
public enum NoteSearchHit: Identifiable, Hashable, Sendable {
  case excerpt(Excerpt)
  case card(CardSummary)
  public var id: String {
    switch self {
    case .excerpt(let e): "excerpt-\(e.id)"
    case .card(let c): "card-\(c.id)"
    }
  }
}

/// 各分段总数（搜索框占位符「在 12 条待整理中搜索」用；侧栏不显示数量）
public struct NoteTotals: Hashable, Sendable {
  public var inbox: Int
  public var cards: Int
  public var excerpts: Int
  public init(inbox: Int, cards: Int, excerpts: Int) {
    self.inbox = inbox
    self.cards = cards
    self.excerpts = excerpts
  }
}
