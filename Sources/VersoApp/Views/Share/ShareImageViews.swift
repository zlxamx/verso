// 分享图（N5-01 / N5-02，设计稿 ShareImage.dc.html、ChainImage.dc.html）：照 VersoModels.ShareContent 给的内容画，540pt 宽、2× 导出。
// 字号、行高、间距、颜色照抄设计稿（CSS 的 line-height 换成 SwiftUI 的行距，再在上下各补半份行距）。
// 衬线体与卡片页一致（Charter + 宋体，NoteType），无衬线用系统字体；不依赖网页字体。
// 固定尺寸（竖版、方形）装不下时依次缩小字号（ViewThatFits），最后一档再限制行数。

import SwiftUI
import VersoModels

// MARK: - 摘录图

struct ExcerptShareImage: View {
  let content: ExcerptShareContent
  let palette: SharePalette
  let size: ShareSize

  var body: some View {
    Group {
      if let h = size.height {
        ViewThatFits(in: .vertical) {
          ExcerptShareLayout(content: content, palette: palette, k: 1, fixed: true)
          ExcerptShareLayout(content: content, palette: palette, k: 0.88, fixed: true)
          ExcerptShareLayout(content: content, palette: palette, k: 0.76, fixed: true)
          ExcerptShareLayout(content: content, palette: palette, k: 0.66, fixed: true)
          ExcerptShareLayout(content: content, palette: palette, k: 0.6, fixed: true, limited: true)
        }
        .frame(width: ShareLayout.width, height: h, alignment: .top)
        .clipped()
      } else {
        ExcerptShareLayout(content: content, palette: palette, k: 1, fixed: false)
          .frame(width: ShareLayout.width)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .background(Color(hex: palette.bg))
  }
}

/// k：字号缩放（固定尺寸装不下时缩小）；fixed：竖版 / 方形时上下留白按 0.7 : 1 分配，长图用固定间距
private struct ExcerptShareLayout: View {
  let content: ExcerptShareContent
  let palette: SharePalette
  let k: CGFloat
  let fixed: Bool
  var limited = false

  var body: some View {
    let ink = Color(hex: palette.ink)
    let sub = Color(hex: palette.sub)
    let mark = Color(hex: palette.mark)
    WeightedColumn {
      Color.clear.frame(height: 0).flexWeight(fixed ? 0.7 : 0)
      Text("“").font(NoteType.serif(72 * k)).foregroundStyle(mark)
        .frame(height: 34 * k, alignment: .top).offset(y: -6 * k)
      ShareText(content.quote, serif: true, size: 27 * k, lineHeight: 1.62, weight: .semibold, color: ink, tracking: 0.27 * k)
        .lineLimit(limited ? 8 : nil).padding(.top, 18 * k)
      if let tr = content.translation {
        ShareText(tr, serif: false, size: 14 * k, lineHeight: 1.7, color: sub).lineLimit(limited ? 3 : nil).padding(.top, 14 * k)
      }
      if let thought = content.thought {
        Rectangle().fill(mark).frame(width: 36, height: 2).padding(.top, 34 * k).padding(.bottom, 26 * k)
        ShareText(thought, serif: true, size: 19 * k, lineHeight: 1.85, color: ink).lineLimit(limited ? 6 : nil)
      }
      Color.clear.frame(height: fixed ? 0 : 36).flexWeight(fixed ? 1 : 0)
      if let source = content.source {
        ShareText(source, serif: false, size: 13, lineHeight: 1.6, color: sub).lineLimit(2)
      }
      ShareFooter(color: sub, rule: Color(hex: palette.rule)).padding(.top, content.source == nil ? 0 : 28)
    }
    .padding(.top, 56)
    .padding(.horizontal, 52)
    .padding(.bottom, 40)
  }
}

// MARK: - 卡片图

struct CardShareImage: View {
  let content: CardShareContent
  let palette: SharePalette
  let size: ShareSize

  var body: some View {
    Group {
      if let h = size.height {
        ViewThatFits(in: .vertical) {
          CardShareLayout(content: content, palette: palette, k: 1, fixed: true)
          CardShareLayout(content: content, palette: palette, k: 0.88, fixed: true)
          CardShareLayout(content: content, palette: palette, k: 0.76, fixed: true)
          CardShareLayout(content: content, palette: palette, k: 0.66, fixed: true)
        }
        .frame(width: ShareLayout.width, height: h, alignment: .top)
        .clipped()
      } else {
        CardShareLayout(content: content, palette: palette, k: 1, fixed: false)
          .frame(width: ShareLayout.width)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .background(Color(hex: palette.bg))
  }
}

private struct CardShareLayout: View {
  let content: CardShareContent
  let palette: SharePalette
  let k: CGFloat
  let fixed: Bool

  var body: some View {
    let ink = Color(hex: palette.ink)
    let sub = Color(hex: palette.sub)
    let mark = Color(hex: palette.mark)
    WeightedColumn {
      if !content.title.isEmpty {
        ShareText(content.title, serif: true, size: 30 * k, lineHeight: 1.4, weight: .bold, color: ink)
      }
      if !content.body.isEmpty {
        ShareBody(paragraphs: content.body, size: 18 * k, lineHeight: 1.9, gap: 14 * k, ink: ink, mark: mark, sub: sub)
          .padding(.top, content.title.isEmpty ? 0 : 22 * k)
      }
      if let q = content.excerpt {
        ShareQuoteView(quote: q, size: 15.5 * k, color: ink, sourceSize: 12, sourceColor: sub, bar: mark, inset: 16, sourceGap: 6)
          .padding(.top, 30 * k)
      }
      Color.clear.frame(height: 0).flexWeight(fixed ? 1 : 0)
      ShareFooter(color: sub, rule: Color(hex: palette.rule)).padding(.top, 28)
    }
    .padding(.top, 56)
    .padding(.horizontal, 52)
    .padding(.bottom, 40)
  }
}

// MARK: - 连读长图

struct ChainShareImage: View {
  let content: ChainShareContent
  let palette: ChainPalette

  var body: some View {
    let sub = Color(hex: palette.sub)
    VStack(spacing: 0) {
      ChainShareHeader(content: content, ink: Color(hex: palette.ink), sub: sub).padding(.bottom, 18)
      ForEach(content.tiles) { tile in
        if let join = tile.join { ChainShareJoin(join: join, color: Color(hex: palette.faint)) }
        ChainShareTileView(tile: tile, palette: palette)
      }
      HStack {
        Text("Verso").font(NoteType.serif(14)).tracking(0.14).foregroundStyle(sub)
        Spacer()
      }
      .padding(.top, 26)
      .padding(.horizontal, 4)
    }
    .padding(.top, 44)
    .padding(.horizontal, 28)
    .padding(.bottom, 30)
    .frame(width: ShareLayout.width)
    .fixedSize(horizontal: false, vertical: true)
    .background(Color(hex: palette.bg))
  }
}

private struct ChainShareHeader: View {
  let content: ChainShareContent
  let ink: Color
  let sub: Color

  var body: some View {
    VStack(spacing: 0) {
      ChainGlyph().stroke(sub, style: StrokeStyle(lineWidth: 1.8 * 22 / 24, lineCap: .round)).frame(width: 22, height: 22)
      ShareText(content.title, serif: true, size: 25, lineHeight: 1.35, weight: .bold, color: ink, alignment: .center).padding(.top, 8)
      Text(content.subtitle).font(.system(size: 12.5)).foregroundStyle(sub).multilineTextAlignment(.center).padding(.top, 6)
    }
    .frame(maxWidth: .infinity)
  }
}

private struct ChainShareTileView: View {
  let tile: ChainShareTile
  let palette: ChainPalette

  var body: some View {
    let ink = Color(hex: palette.ink)
    let faint = Color(hex: palette.faint)
    let mark = Color(hex: palette.mark)
    VStack(alignment: .leading, spacing: 0) {
      Text(tile.label).font(.system(size: 12)).tracking(0.36).foregroundStyle(faint)
      ShareText(tile.title, serif: true, size: 21, lineHeight: 1.45, weight: .bold, color: ink).padding(.top, 8)
      if !tile.body.isEmpty {
        ShareBody(paragraphs: tile.body, size: 15.5, lineHeight: 1.85, gap: 12, ink: ink, mark: mark, sub: faint)
          .modifier(BriefFade(on: tile.faded, height: 15.5 * 1.85 * CGFloat(ShareLayout.briefLines)))
          .padding(.top, 12)
      }
      if let q = tile.excerpt {
        ShareQuoteView(
          quote: q, size: 13.5, color: Color(hex: palette.sub2), sourceSize: 11.5, sourceColor: faint, bar: mark, inset: 12, sourceGap: 3
        )
        .padding(.top, 16)
      }
    }
    .padding(.top, 26)
    .padding(.horizontal, 26)
    .padding(.bottom, 24)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(hex: palette.tile), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
  }
}

/// 节选：只留前几行，末尾淡出（设计稿 max-height 86px + 55% 处开始的渐隐）
private struct BriefFade: ViewModifier {
  let on: Bool
  let height: CGFloat

  func body(content: Content) -> some View {
    if on {
      content
        .frame(height: height, alignment: .top)
        .clipped()
        .mask(LinearGradient(stops: [.init(color: .black, location: 0.55), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
    } else {
      content
    }
  }
}

/// 卡片之间：虚线 + 「↓」或「承接自『…』」+ 虚线
private struct ChainShareJoin: View {
  let join: ChainJoin
  let color: Color

  var body: some View {
    VStack(spacing: 6) {
      DottedLine().stroke(color, style: StrokeStyle(lineWidth: 1.5, dash: [1.5, 2.5])).frame(width: 1.5, height: 14)
      Text(join.label).font(.system(size: 12)).foregroundStyle(color).lineLimit(1)
      DottedLine().stroke(color, style: StrokeStyle(lineWidth: 1.5, dash: [1.5, 2.5])).frame(width: 1.5, height: 14)
    }
    .padding(.vertical, 10)
    .frame(maxWidth: .infinity)
  }
}

nonisolated private struct DottedLine: Shape {
  func path(in rect: CGRect) -> Path {
    var p = Path()
    p.move(to: CGPoint(x: rect.midX, y: rect.minY))
    p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
    return p
  }
}

/// 连读图标（设计稿的 SVG：三个圆点，上下两个用弧线接到右边那个）
nonisolated struct ChainGlyph: Shape {
  func path(in rect: CGRect) -> Path {
    let s = min(rect.width, rect.height) / 24
    var p = Path()
    for (x, y) in [(6.0, 5.0), (18.0, 12.0), (6.0, 19.0)] {
      p.addEllipse(in: CGRect(x: (x - 2.2) * s, y: (y - 2.2) * s, width: 4.4 * s, height: 4.4 * s))
    }
    p.move(to: CGPoint(x: 8.2 * s, y: 5 * s))
    p.addLine(to: CGPoint(x: 11 * s, y: 5 * s))
    p.addArc(center: CGPoint(x: 11 * s, y: 9 * s), radius: 4 * s, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
    p.addLine(to: CGPoint(x: 15 * s, y: 9.8 * s))
    p.move(to: CGPoint(x: 8.2 * s, y: 19 * s))
    p.addLine(to: CGPoint(x: 11 * s, y: 19 * s))
    p.addArc(center: CGPoint(x: 11 * s, y: 15 * s), radius: 4 * s, startAngle: .degrees(90), endAngle: .degrees(0), clockwise: true)
    p.addLine(to: CGPoint(x: 15 * s, y: 14.2 * s))
    return p.offsetBy(dx: rect.minX, dy: rect.minY)
  }
}

// MARK: - 共用部件

/// 页脚：一条细线 + 衬线「Verso」（和出处一样淡）
private struct ShareFooter: View {
  let color: Color
  let rule: Color

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Rectangle().fill(rule).frame(height: 1)
      Text("Verso").font(NoteType.serif(14)).tracking(0.14).foregroundStyle(color).padding(.top, 18)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// 附在卡片里的摘录：左边色线、引文、出处
private struct ShareQuoteView: View {
  let quote: ShareQuote
  let size: CGFloat
  let color: Color
  let sourceSize: CGFloat
  let sourceColor: Color
  let bar: Color
  let inset: CGFloat
  let sourceGap: CGFloat

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ShareText(quote.text, serif: true, size: size, lineHeight: 1.7, color: color)
      if let s = quote.source {
        Text(s).font(.system(size: sourceSize)).foregroundStyle(sourceColor).lineLimit(2).padding(.top, sourceGap)
      }
    }
    .padding(.leading, inset)
    .padding(.vertical, 2)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .leading) { Rectangle().fill(bar).frame(width: 2) }
  }
}

/// 一段文字：CSS 的 line-height 换成行距，上下各补半份（与网页排版的位置对得上）
struct ShareText: View {
  let text: AttributedString
  let serif: Bool
  let size: CGFloat
  let lineHeight: CGFloat
  var weight: NSFont.Weight = .regular
  let color: Color
  var tracking: CGFloat = 0
  var alignment: TextAlignment = .leading

  init(
    _ text: String, serif: Bool, size: CGFloat, lineHeight: CGFloat, weight: NSFont.Weight = .regular, color: Color, tracking: CGFloat = 0,
    alignment: TextAlignment = .leading
  ) {
    self.init(attributed: AttributedString(text), serif: serif, size: size, lineHeight: lineHeight, weight: weight, color: color, tracking: tracking, alignment: alignment)
  }

  init(
    attributed: AttributedString, serif: Bool, size: CGFloat, lineHeight: CGFloat, weight: NSFont.Weight = .regular, color: Color,
    tracking: CGFloat = 0, alignment: TextAlignment = .leading
  ) {
    self.text = attributed
    self.serif = serif
    self.size = size
    self.lineHeight = lineHeight
    self.weight = weight
    self.color = color
    self.tracking = tracking
    self.alignment = alignment
  }

  var body: some View {
    let spacing = ShareText.spacing(serif: serif, size: size, lineHeight: lineHeight, weight: weight)
    Text(text)
      .font(serif ? NoteType.serif(size, weight) : .system(size: size, weight: Font.Weight(weight)))
      .tracking(tracking)
      .lineSpacing(spacing)
      .foregroundStyle(color)
      .multilineTextAlignment(alignment)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.vertical, spacing / 2)
  }

  static func spacing(serif: Bool, size: CGFloat, lineHeight: CGFloat, weight: NSFont.Weight = .regular) -> CGFloat {
    if serif { return NoteType.lineSpacing(size, lineHeight, weight) }
    let f = NSFont.systemFont(ofSize: size, weight: weight)
    return max(0, (size * lineHeight - ceil(f.ascender - f.descender + f.leading)).rounded())
  }
}

extension Font.Weight {
  init(_ w: NSFont.Weight) {
    switch w {
    case .bold: self = .bold
    case .semibold: self = .semibold
    case .medium: self = .medium
    default: self = .regular
    }
  }
}

/// 卡片正文：段落、标题、列表项、引用、代码块。双链只留文字加一条下划线（mark 色），行内代码里的 [[ ]] 原样
struct ShareBody: View {
  let paragraphs: [ShareParagraph]
  let size: CGFloat
  let lineHeight: CGFloat
  let gap: CGFloat
  let ink: Color
  let mark: Color
  let sub: Color

  var body: some View {
    VStack(alignment: .leading, spacing: gap) {
      ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, p in
        ShareParagraphView(paragraph: p, size: size, lineHeight: lineHeight, ink: ink, mark: mark, sub: sub)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct ShareParagraphView: View {
  let paragraph: ShareParagraph
  let size: CGFloat
  let lineHeight: CGFloat
  let ink: Color
  let mark: Color
  let sub: Color

  var body: some View {
    Group {
      switch paragraph.style {
      case .body:
        ShareText(attributed: attributed, serif: true, size: size, lineHeight: lineHeight, color: ink)
      case .heading:
        ShareText(attributed: attributed, serif: true, size: size * 1.12, lineHeight: 1.5, weight: .bold, color: ink)
      case .item(let marker):
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(marker).font(NoteType.serif(size)).foregroundStyle(sub)
          ShareText(attributed: attributed, serif: true, size: size, lineHeight: lineHeight, color: ink)
        }
      case .code:
        Text(paragraph.text)
          .font(.system(size: size * 0.8, design: .monospaced))
          .lineSpacing(size * 0.3)
          .foregroundStyle(ink)
          .fixedSize(horizontal: false, vertical: true)
          .padding(10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
      }
    }
    .padding(.leading, CGFloat(paragraph.indent) * 18 + (paragraph.quoted ? 14 : 0))
    .overlay(alignment: .leading) {
      if paragraph.quoted { Rectangle().fill(sub.opacity(0.5)).frame(width: 2) }
    }
  }

  private var attributed: AttributedString { Self.inline(paragraph.text, size: size, mark: mark) }

  /// 行内 Markdown → 富文本：双链标记换成下划线，其他链接只留文字，行内代码用等宽字
  static func inline(_ source: String, size: CGFloat, mark: Color) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
    guard var attr = try? AttributedString(markdown: source, options: options) else { return AttributedString(source) }
    for run in attr.runs {
      if let url = run.link {
        attr[run.range].link = nil
        if url.scheme == ShareContent.linkScheme { attr[run.range].swiftUI.underlineStyle = Text.LineStyle(pattern: .solid, color: mark) }
      }
      if let intent = run.inlinePresentationIntent, intent.contains(.code) {
        attr[run.range].swiftUI.font = .system(size: size * 0.85, design: .monospaced)
      }
    }
    return attr
  }
}

// MARK: - 按权重分配剩余高度的竖排

/// 竖排：给了高度时，剩余高度按 flexWeight 分给各项（设计稿的 flex: .7 / flex: 1）；不给高度（量理想尺寸）时只算固定部分
nonisolated struct WeightedColumn: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let w = proposal.width ?? ShareLayout.width
    let fixed = subviews.reduce(0) { $0 + $1.sizeThatFits(ProposedViewSize(width: w, height: nil)).height }
    return CGSize(width: w, height: max(fixed, proposal.height ?? 0))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height }
    let weights = subviews.map { $0[FlexWeight.self] }
    let total = weights.reduce(0, +)
    let free = max(0, bounds.height - heights.reduce(0, +))
    var y = bounds.minY
    for (i, s) in subviews.enumerated() {
      let h = heights[i] + (total > 0 ? free * weights[i] / total : 0)
      s.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: h))
      y += h
    }
  }
}

nonisolated private struct FlexWeight: LayoutValueKey {
  static let defaultValue: CGFloat = 0
}

extension View {
  fileprivate func flexWeight(_ w: CGFloat) -> some View { layoutValue(key: FlexWeight.self, value: w) }
}
