// 分享为图片（N5-01 / N5-02，设计方案 §4.9，设计稿 ShareImage / ChainImage / ShareSheet / ChainShareSheet.dc.html）：
// 图片里放哪些元素、用什么配色、面板上有哪些选项。纯函数和值类型，不依赖界面；视图只照着这里给的内容画。
// 图片按 540pt 宽排版、2× 输出，导出宽度 1080 像素。

public import Foundation

// MARK: - 选项

/// 样式：纸张 / 夜色 / 摘录色（摘录色只有摘录有，取这条摘录的高亮颜色做底）
public enum ShareLook: String, CaseIterable, Sendable {
  case paper, night, tint
  public var title: String {
    switch self {
    case .paper: "纸张"
    case .night: "夜色"
    case .tint: "摘录色"
    }
  }
}

/// 尺寸：竖版 3:4 / 方形 1:1 / 长图（高度随内容）
public enum ShareSize: String, CaseIterable, Sendable {
  case portrait, square, long
  public var title: String {
    switch self {
    case .portrait: "竖版 3:4"
    case .square: "方形 1:1"
    case .long: "长图"
    }
  }

  /// 排版高度（pt）；长图为 nil
  public var height: Double? {
    switch self {
    case .portrait: ShareLayout.width * 4 / 3
    case .square: ShareLayout.width
    case .long: nil
    }
  }

  /// 面板里尺寸下面的一行小字
  public var caption: String {
    guard let h = height else { return "宽 \(ShareLayout.pixelWidth) 像素，高度随内容" }
    return "\(ShareLayout.pixelWidth) × \(Int(h * ShareLayout.scale)) 像素"
  }
}

public enum ShareKind: Sendable { case excerpt, card }

/// 内容开关
public enum ShareToggle: String, CaseIterable, Sendable {
  case thought, source
  public var title: String {
    switch self {
    case .thought: "我的想法"
    case .source: "来源"
    }
  }
}

/// 单张分享的选项
public struct ShareOptions: Hashable, Sendable {
  public var look: ShareLook
  public var size: ShareSize
  public var language: ExcerptLanguageMode
  public var showThought = true
  public var showSource = true
  public init(look: ShareLook = .paper, size: ShareSize = .portrait, language: ExcerptLanguageMode = .bilingual) {
    self.look = look
    self.size = size
    self.language = language
  }

  public func isOn(_ t: ShareToggle) -> Bool {
    switch t {
    case .thought: showThought
    case .source: showSource
    }
  }

  public mutating func set(_ t: ShareToggle, _ on: Bool) {
    switch t {
    case .thought: showThought = on
    case .source: showSource = on
    }
  }
}

/// 连读的正文：节选（长卡片只留前几行、末尾淡出）/ 全文
public enum ChainBodyMode: String, CaseIterable, Sendable {
  case brief, full
  public var title: String { self == .brief ? "节选" : "全文" }
}

/// 连读分享的选项（样式只有纸张、夜色）
public struct ChainShareOptions: Hashable, Sendable {
  public var look: ShareLook
  public var body: ChainBodyMode
  public var showExcerpts = true
  public init(look: ShareLook = .paper, body: ChainBodyMode = .brief) {
    self.look = look == .tint ? .paper : look
    self.body = body
  }
}

// MARK: - 配色（照抄设计稿）

/// 单张分享图的配色（0xRRGGBB）
public struct SharePalette: Hashable, Sendable {
  public var bg: UInt32
  public var ink: UInt32
  /// 译文、出处、页脚
  public var sub: UInt32
  /// 大引号、短色线、双链下划线、摘录竖线
  public var mark: UInt32
  /// 页脚上方的细线
  public var rule: UInt32
}

/// 连读长图的配色
public struct ChainPalette: Hashable, Sendable {
  public var bg: UInt32
  /// 每张卡片的底
  public var tile: UInt32
  public var ink: UInt32
  public var sub: UInt32
  /// 摘录引文
  public var sub2: UInt32
  /// 「k / N」、连接处、摘录出处
  public var faint: UInt32
  public var mark: UInt32
}

public enum ShareLayout {
  /// 排版宽度（pt）与导出倍数：540 × 2 = 1080 像素
  public static let width: Double = 540
  public static let scale: Double = 2
  public static var pixelWidth: Int { Int(width * scale) }
  /// 连读节选：每张卡片正文最多显示几行（其余淡出）
  public static let briefLines = 3

  public static func looks(for kind: ShareKind) -> [ShareLook] {
    kind == .excerpt ? [.paper, .night, .tint] : [.paper, .night]
  }

  public static let chainLooks: [ShareLook] = [.paper, .night]

  /// 卡片没有「我的想法」开关
  public static func toggles(for kind: ShareKind) -> [ShareToggle] {
    kind == .excerpt ? [.thought, .source] : [.source]
  }

  /// 没记过尺寸时：卡片默认长图，摘录默认竖版
  public static func defaultSize(for kind: ShareKind) -> ShareSize { kind == .card ? .long : .portrait }

  /// 记住的样式在这种内容上没有（卡片没有摘录色）时退回纸张
  public static func look(_ stored: ShareLook?, for kind: ShareKind) -> ShareLook {
    guard let stored, looks(for: kind).contains(stored) else { return .paper }
    return stored
  }

  public static func palette(_ look: ShareLook, color: HighlightColor = .default) -> SharePalette {
    switch look {
    case .paper: SharePalette(bg: 0xFAF8F3, ink: 0x1F1E1B, sub: 0x8A867D, mark: 0xE2B93B, rule: 0xE8E4DA)
    case .night: SharePalette(bg: 0x16181D, ink: 0xECEAE4, sub: 0x8E929B, mark: 0xE8C547, rule: 0x2A2D34)
    case .tint: tint(color)
    }
  }

  /// 摘录色：底色取高亮颜色的浅色，墨色、色线用同色系的深色（黄色照抄设计稿，其余三色按同样的明度关系配）
  static func tint(_ c: HighlightColor) -> SharePalette {
    switch c {
    case .yellow: SharePalette(bg: 0xF6E7A6, ink: 0x2A2414, sub: 0x6E6240, mark: 0x2A2414, rule: 0xE3D08A)
    case .green: SharePalette(bg: 0xD8EBCB, ink: 0x1C2A16, sub: 0x56684B, mark: 0x1C2A16, rule: 0xBDD8AB)
    case .blue: SharePalette(bg: 0xD6E4F6, ink: 0x16202E, sub: 0x4F6079, mark: 0x16202E, rule: 0xB7CCEA)
    case .pink: SharePalette(bg: 0xF7D9D3, ink: 0x2E1A17, sub: 0x7A5550, mark: 0x2E1A17, rule: 0xE9BDB5)
    }
  }

  public static func chainPalette(_ look: ShareLook) -> ChainPalette {
    look == .night
      ? ChainPalette(bg: 0x111317, tile: 0x1D2026, ink: 0xECEAE4, sub: 0x9A9EA7, sub2: 0xC2C0BA, faint: 0x6B707A, mark: 0xE8C547)
      : ChainPalette(bg: 0xEEEEEA, tile: 0xFFFFFF, ink: 0x1F1E1B, sub: 0x86837B, sub2: 0x4A4842, faint: 0xA8A59D, mark: 0xE2B93B)
  }

  /// 固定尺寸（竖版、方形）最小一档字号仍装不下时：几块可压缩的内容（引文、译文、想法，或卡片的标题、正文、摘录）
  /// 总高超过 available，就按同一个上限削平——矮的不动，高的削到同一高度，总高正好等于 available（出处和页脚因此总留在画布内）
  /// weights：各项分到的份额（不给就平分）；份额大的项先保住，例如原文 3、想法 2、译文 1
  public static func shrink(_ heights: [Double], weights: [Double]? = nil, toFit available: Double) -> [Double] {
    guard heights.reduce(0, +) > available else { return heights }
    let w = (weights?.count == heights.count ? weights! : Array(repeating: 1, count: heights.count)).map { max($0, 0.0001) }
    var rest = max(0, available)
    var left = w.reduce(0, +)
    var unit = 0.0
    for i in heights.indices.sorted(by: { heights[$0] / w[$0] < heights[$1] / w[$1] }) {
      if heights[i] <= w[i] * rest / left {
        rest -= heights[i]
        left -= w[i]
      } else {
        unit = rest / left
        break
      }
    }
    return heights.indices.map { min(heights[$0], w[$0] * unit) }
  }

  /// 存储时的默认文件名：标题或原文的前 20 个字（文件名不能用的字符换成全角，同导出 Markdown），后缀 .png
  public static func fileName(_ text: String) -> String {
    let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    let head = flat.count > 20 ? String(flat.prefix(20)) : flat
    return (flat.isEmpty ? "Verso" : CardMarkdown.baseName(head)) + ".png"
  }
}

// MARK: - 内容

/// 正文里的一段（卡片正文按 Markdown 块拆开后拍平；双链已换成下划线标记）
public struct ShareParagraph: Hashable, Sendable {
  public enum Style: Hashable, Sendable {
    case body
    case heading
    /// 列表项：圆点或「1.」
    case item(String)
    case code
  }
  public var style: Style
  /// 行内 Markdown（双链换成 [T](verso-share:link)）；代码块是原文
  public var text: String
  /// 列表嵌套层级
  public var indent: Int
  /// 在引用块里
  public var quoted: Bool
  public init(style: Style, text: String, indent: Int = 0, quoted: Bool = false) {
    self.style = style
    self.text = text
    self.indent = indent
    self.quoted = quoted
  }
}

/// 摘录（卡片图、连读里附的那一条）：引文段落块 + 可选的出处（文章标题）
public struct ShareQuote: Hashable, Sendable {
  public var blocks: [BilingualBlock]
  public var text: String
  public var source: String?
  public var color: HighlightColor
  public init(blocks: [BilingualBlock], text: String, source: String?, color: HighlightColor) {
    self.blocks = blocks
    self.text = text
    self.source = source
    self.color = color
  }
}

/// 摘录图出处：文章标题与订阅源分两行排版，避免书名号包英文和订阅源在行尾被拆断
public struct ShareSource: Hashable, Sendable {
  public var title: String
  public var feed: String?
  public init(title: String, feed: String? = nil) {
    self.title = title
    self.feed = feed
  }
}

/// 摘录图：大号引号、原文/译文段落块、短色线 + 想法（想法为空时都不显示）、出处
public struct ExcerptShareContent: Hashable, Sendable {
  public var blocks: [BilingualBlock]
  public var quote: String
  public var translation: String?
  public var thought: String?
  public var source: ShareSource?
  public var color: HighlightColor
  /// 是否属于长内容（多段或总字数较多）：排版降字号，打开面板时优先建议长图
  public var isLong: Bool {
    let total = blocks.reduce(0) { $0 + ($1.original?.count ?? 0) + ($1.translation?.count ?? 0) }
    return blocks.count > 1 || total > 180
  }
}

/// 卡片图：标题、正文（双链只留文字加下划线），有摘录时附第一条
public struct CardShareContent: Hashable, Sendable {
  public var title: String
  public var body: [ShareParagraph]
  public var excerpt: ShareQuote?
}

/// 连读长图的连接处：上一张直接链过来的是「↓」，否则写「承接自『标题』」
public enum ChainJoin: Hashable, Sendable {
  case arrow
  case resume(String)
  public var label: String {
    switch self {
    case .arrow: "↓"
    case .resume(let t): "承接自「\(t)」"
    }
  }
}

/// 连读长图里的一张卡片
public struct ChainShareTile: Hashable, Sendable, Identifiable {
  public var id: Int64
  /// 「k / N」
  public var label: String
  public var title: String
  public var body: [ShareParagraph]
  public var excerpt: ShareQuote?
  /// 和上一张之间的连接（第一张为 nil）
  public var join: ChainJoin?
  /// 节选模式下正文超过 briefLines 行：只显示前几行、末尾淡出
  public var faded: Bool
}

public struct ChainShareContent: Hashable, Sendable {
  public var title: String
  /// 「N 张卡片 · 写于 X 至 Y」
  public var subtitle: String
  public var tiles: [ChainShareTile]
}

/// 连读里的一张卡片（取自连读页，按阅读顺序）
public struct ChainShareCard: Hashable, Sendable {
  public var id: Int64
  public var title: String
  public var body: String
  public var createdAt: EpochMillis
  /// 从哪张链过来的（起点为 nil）
  public var viaId: Int64?
  public var viaTitle: String?
  public var firstExcerpt: Excerpt?
  public init(id: Int64, title: String, body: String, createdAt: EpochMillis, viaId: Int64?, viaTitle: String?, firstExcerpt: Excerpt?) {
    self.id = id
    self.title = title
    self.body = body
    self.createdAt = createdAt
    self.viaId = viaId
    self.viaTitle = viaTitle
    self.firstExcerpt = firstExcerpt
  }
}

public enum ShareContent {
  /// 双链在图片里的标记（视图把这种链接换成下划线）
  public static let linkScheme = "verso-share"

  // MARK: 摘录

  /// 摘录图。thought：当前的想法（可能还没存）；想法为空或关掉时不显示短色线和想法
  public static func excerpt(_ e: Excerpt, thought: String, options: ShareOptions) -> ExcerptShareContent {
    let orig = e.anchor.quoteText.trimmingCharacters(in: .whitespacesAndNewlines)
    let tr = (e.quoteTranslated ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let hasBoth = !orig.isEmpty && !tr.isEmpty
    let lead = e.anchor.side == .translation
    let blocks = BilingualText.blocks(quote: orig, translation: tr.isEmpty ? nil : tr, mode: options.language, leadTranslation: lead)
    let quote: String
    let translation: String?
    if hasBoth {
      switch options.language {
      case .original: (quote, translation) = (orig, nil)
      case .translation: (quote, translation) = (tr, nil)
      case .bilingual: (quote, translation) = lead ? (tr, orig) : (orig, tr)
      }
    } else {
      quote = orig.isEmpty ? tr : orig
      translation = nil
    }
    let note = thought.trimmingCharacters(in: .whitespacesAndNewlines)
    return ExcerptShareContent(
      blocks: blocks,
      quote: quote,
      translation: translation,
      thought: options.showThought && !note.isEmpty ? note : nil,
      source: options.showSource ? excerptSource(e) : nil,
      color: e.color)
  }

  /// 是否同时有原文和译文（此时面板显示「对照 / 译文 / 原文」切换）
  public static func hasBilingual(_ e: Excerpt) -> Bool {
    !e.anchor.quoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !(e.quoteTranslated ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// 「我的想法」只在想法不空时可用
  public static func available(_ t: ShareToggle, excerpt e: Excerpt, thought: String) -> Bool {
    switch t {
    case .thought: !thought.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    case .source: true
    }
  }

  /// 摘录图出处：标题与订阅源（书是书名与「作者 · 章名」）分成两个字段，视图按两行分层排版
  public static func excerptSource(_ e: Excerpt) -> ShareSource {
    let title = e.sourceNames.title.trimmingCharacters(in: .whitespacesAndNewlines)
    let feed = e.sourceNames.detail.trimmingCharacters(in: .whitespacesAndNewlines)
    return ShareSource(title: title.isEmpty ? "未命名文章" : title, feed: feed.isEmpty ? nil : feed)
  }

  /// 卡片和连读附带的摘录出处：只写文章标题，不加书名号
  public static func source(_ e: Excerpt, withFeed: Bool) -> String {
    let title = e.sourceNames.title.trimmingCharacters(in: .whitespacesAndNewlines)
    let display = title.isEmpty ? "未命名文章" : title
    let feed = e.sourceNames.detail.trimmingCharacters(in: .whitespacesAndNewlines)
    return withFeed && !feed.isEmpty ? "\(display) · \(feed)" : display
  }

  static func quote(_ e: Excerpt, showSource: Bool, language: ExcerptLanguageMode = .bilingual) -> ShareQuote {
    let orig = e.anchor.quoteText.trimmingCharacters(in: .whitespacesAndNewlines)
    let tr = (e.quoteTranslated ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let lead = e.anchor.side == .translation
    let blocks = BilingualText.blocks(quote: orig, translation: tr.isEmpty ? nil : tr, mode: language, leadTranslation: lead)
    let text: String
    if !orig.isEmpty && !tr.isEmpty {
      text = language == .translation || (language == .bilingual && lead) ? tr : orig
    } else {
      text = orig.isEmpty ? tr : orig
    }
    return ShareQuote(blocks: blocks, text: text, source: showSource ? source(e, withFeed: false) : nil, color: e.color)
  }

  // MARK: 卡片

  /// 卡片图：不显示「卡片 · 日期」一行；有摘录时附第一条（出处由「来源」开关控制，双语摘录按 language 切换）
  public static func card(title: String, body: String, excerpts: [Excerpt], options: ShareOptions) -> CardShareContent {
    CardShareContent(
      title: title.trimmingCharacters(in: .whitespacesAndNewlines), body: paragraphs(body),
      excerpt: excerpts.first.map { quote($0, showSource: options.showSource, language: options.language) })
  }

  /// 卡片正文按 Markdown 块拆成段落：标题、段落、列表项、引用、代码块；分隔线不画，表格按行写成文字
  public static func paragraphs(_ body: String) -> [ShareParagraph] {
    flatten(MarkdownBlockParser.parse(body), indent: 0, quoted: false)
  }

  private static func flatten(_ blocks: [MarkdownBlock], indent: Int, quoted: Bool) -> [ShareParagraph] {
    var out: [ShareParagraph] = []
    func items(_ list: [MarkdownListItem], start: Int?) {
      for (i, item) in list.enumerated() {
        let marker = item.checked.map { $0 ? "☑" : "☐" } ?? start.map { "\($0 + i)." } ?? "•"
        out.append(ShareParagraph(style: .item(marker), text: inline(item.text), indent: indent, quoted: quoted))
        out += flatten(item.children, indent: indent + 1, quoted: quoted)
      }
    }
    for block in blocks {
      switch block {
      case .heading(_, let t): out.append(ShareParagraph(style: .heading, text: inline(t), indent: indent, quoted: quoted))
      case .paragraph(let t): out.append(ShareParagraph(style: .body, text: inline(t), indent: indent, quoted: quoted))
      case .unorderedList(let list): items(list, start: nil)
      case .orderedList(let start, let list): items(list, start: start)
      case .blockquote(let inner): out += flatten(inner, indent: indent, quoted: true)
      case .codeBlock(_, let code): out.append(ShareParagraph(style: .code, text: code, indent: indent, quoted: quoted))
      case .table(let headers, let rows):
        for row in [headers] + rows {
          out.append(ShareParagraph(style: .body, text: inline(row.joined(separator: "　")), indent: indent, quoted: quoted))
        }
      case .thematicBreak: break
      }
    }
    return out
  }

  /// 行内文字：代码之外的 [[T]] 换成 [T](verso-share:link)（视图画成带下划线的纯文字）；行内代码里的 [[ ]] 照原样留着
  public static func inline(_ text: String) -> String {
    CardLinkSyntax.replacingLinks(in: text) { t, _ in "[\(CardLinkSyntax.escapeMarkdown(t))](\(linkScheme):link)" }
  }

  /// 段落在图片里显示的文字（量行数用）：按行内 Markdown 解析（与视图同一套选项），链接只留文字、去掉 URL 和 ** ` 等格式符
  public static func plain(_ p: ShareParagraph) -> String {
    guard p.style != .code else { return p.text }
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
    return (try? AttributedString(markdown: p.text, options: options)).map { String($0.characters) } ?? p.text
  }

  // MARK: 连读

  /// 连读长图。lines：一张卡片的正文在图片里排成几行（界面层用实际字体量；测试传假的）。
  /// 每张「k / N」；下一张不是上一张直接链过去的，连接处写「承接自『链过来的那张』」；节选时超过 briefLines 行的淡出
  public static func chain(
    _ cards: [ChainShareCard], options: ChainShareOptions, calendar: Calendar = .current, lines: ([ShareParagraph]) -> Int
  ) -> ChainShareContent {
    let n = cards.count
    var tiles: [ChainShareTile] = []
    for (i, c) in cards.enumerated() {
      let body = paragraphs(c.body)
      let join: ChainJoin? = i == 0 ? nil : (c.viaId == nil || c.viaId == cards[i - 1].id ? .arrow : .resume(c.viaTitle ?? ""))
      tiles.append(
        ChainShareTile(
          id: c.id, label: "\(i + 1) / \(n)", title: c.title.trimmingCharacters(in: .whitespacesAndNewlines), body: body,
          excerpt: options.showExcerpts ? c.firstExcerpt.map { quote($0, showSource: true) } : nil,
          join: join, faded: options.body == .brief && lines(body) > ShareLayout.briefLines))
    }
    let range = dateRange(cards.map(\.createdAt), calendar: calendar)
    return ChainShareContent(
      title: cards.first?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
      subtitle: range.isEmpty ? "\(n) 张卡片" : "\(n) 张卡片 · 写于 \(range)", tiles: tiles)
  }

  /// 「11 月 20 日至 12 月 11 日」：取最早和最晚的创建日期；跨年时两头都写年份；同一天只写一个日期
  public static func dateRange(_ stamps: [EpochMillis], calendar: Calendar = .current) -> String {
    guard let lo = stamps.min(), let hi = stamps.max() else { return "" }
    func parts(_ ts: EpochMillis) -> DateComponents {
      calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(ts) / 1000))
    }
    let a = parts(lo)
    let b = parts(hi)
    let crossYear = a.year != b.year
    func text(_ c: DateComponents) -> String {
      (crossYear ? "\(c.year ?? 0) 年 " : "") + "\(c.month ?? 0) 月 \(c.day ?? 0) 日"
    }
    return (a.year, a.month, a.day) == (b.year, b.month, b.day) ? text(a) : "\(text(a))至 \(text(b))"
  }

  /// 粗估一段正文排成几行（每行约 perLine 个汉字宽，拉丁字符按半个算）；界面层量不了时的退路，也给测试用
  public static func estimatedLines(_ paragraphs: [ShareParagraph], perLine: Double = 27) -> Int {
    paragraphs.reduce(0) { sum, p in
      plain(p).split(separator: "\n", omittingEmptySubsequences: false).reduce(sum) { s, line in
        let units = line.reduce(0.0) { $0 + ($1.isASCII ? 0.5 : 1) }
        return s + max(1, Int((units / perLine).rounded(.up)))
      }
    }
  }
}
