// 轻量级原生 SwiftUI Markdown 渲染器（软件更新日志等紧凑场景；卡片预览用 MarkdownStyle.card 的正文排版）。
// 块级结构由 VersoModels.MarkdownBlockParser 解析，行内样式由 Foundation AttributedString(markdown:) 渲染。
// 卡片预览（N2-01 / N2-03）：MarkdownStyle.links 不为 nil 时，行内文字里的 [[标题]] 先换成 verso-card 链接再解析，
// 能解析到卡片的用 linkColor，悬空的用 danglingColor；点击由外面的 .environment(\.openURL) 接住。
// 标签（N6-01）：MarkdownStyle.tagColor 不为 nil 时，#标签 先换成 verso-tag 链接，显示成淡色小字，点击同样交给 openURL。

import Foundation
import SwiftUI
import VersoModels

struct MarkdownView: View, Equatable {
  private let blocks: [MarkdownBlock]
  private let style: MarkdownStyle

  init(markdown: String, style: MarkdownStyle = MarkdownStyle()) {
    self.blocks = MarkdownBlockParser.parse(markdown)
    self.style = style
  }

  init(blocks: [MarkdownBlock], style: MarkdownStyle = MarkdownStyle()) {
    self.blocks = blocks
    self.style = style
  }

  var body: some View {
    MarkdownBlockListView(blocks: blocks, depth: 0)
      .frame(maxWidth: .infinity, alignment: .leading)
      .textSelection(.enabled)
      .environment(\.markdownStyle, style)
  }
}

/// 排版：默认是更新日志的紧凑样式（callout、次要色）；卡片预览用 card(...)
struct MarkdownStyle: Equatable, Sendable {
  var bodyFont: Font = .callout
  /// nil = 次要色
  var bodyColor: Color? = nil
  var lineSpacing: CGFloat = 2
  var blockSpacing: CGFloat = 7
  /// 标题字号：false = 紧凑（与正文同级），true = 正文排版（h1 20 / h2 17 / 其余 15）
  var largeHeadings = false
  /// 不为 nil 时把 [[标题]] 换成链接（能解析到的卡片列表）
  var links: [CardRef]? = nil
  var linkColor: Color? = nil
  var danglingColor: Color? = nil
  /// 不为 nil 时把 #标签 换成可点的淡色小字（卡片预览）
  var tagColor: Color? = nil
  var tagSize: CGFloat = 13.5
  /// 正文排版的标题用衬线体（卡片）
  var serifHeadings = false
  var codeSize: CGFloat = 11.5

  /// 卡片预览（改版稿 NotesV2.dc.html）：17pt 衬线正文、行高约 1.8，段距与编辑器里一个空行一样高（切换编辑 / 预览不跳）
  /// 标签：淡色、比正文小的无衬线字（tag）
  static func card(links: [CardRef], ink: Color, link: Color, dangling: Color, tag: Color) -> MarkdownStyle {
    MarkdownStyle(
      bodyFont: NoteType.serif(NoteType.bodySize), bodyColor: ink, lineSpacing: NoteType.bodyLineSpacing, blockSpacing: NoteType.paragraphGap,
      largeHeadings: true, links: links, linkColor: link, danglingColor: dangling, tagColor: tag, serifHeadings: true, codeSize: 15)
  }

  var bodyStyle: AnyShapeStyle { bodyColor.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary) }

  func headingFont(_ level: Int) -> Font {
    if serifHeadings {
      switch level {
      case 1: return NoteType.serif(22, .semibold)
      case 2: return NoteType.serif(19, .semibold)
      default: return NoteType.serif(17, .semibold)
      }
    }
    if largeHeadings {
      switch level {
      case 1: return .system(size: 20, weight: .semibold)
      case 2: return .system(size: 17, weight: .semibold)
      default: return .system(size: 15, weight: .semibold)
      }
    }
    switch level {
    case 1: return .subheadline.weight(.semibold)
    case 2: return .callout.weight(.semibold)
    default: return .callout.weight(.medium)
    }
  }
}

private struct MarkdownStyleKey: EnvironmentKey {
  static let defaultValue = MarkdownStyle()
}

extension EnvironmentValues {
  var markdownStyle: MarkdownStyle {
    get { self[MarkdownStyleKey.self] }
    set { self[MarkdownStyleKey.self] = newValue }
  }
}

private struct MarkdownBlockListView: View {
  let blocks: [MarkdownBlock]
  let depth: Int
  @Environment(\.markdownStyle) private var style

  var body: some View {
    VStack(alignment: .leading, spacing: depth == 0 ? style.blockSpacing : 4) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
        MarkdownBlockView(block: block, isFirst: index == 0, depth: depth)
      }
    }
  }
}

private struct MarkdownBlockView: View {
  let block: MarkdownBlock
  let isFirst: Bool
  let depth: Int
  @Environment(\.markdownStyle) private var style

  var body: some View {
    switch block {
    case .heading(let level, let text):
      MarkdownHeadingView(level: level, text: text, isFirst: isFirst)
    case .paragraph(let text):
      MarkdownInlineText(text)
        .font(style.bodyFont)
        .foregroundStyle(style.bodyStyle)
        .lineSpacing(style.lineSpacing)
        .fixedSize(horizontal: false, vertical: true)
    case .unorderedList(let items):
      MarkdownListView(items: items, orderedStart: nil, depth: depth)
    case .orderedList(let start, let items):
      MarkdownListView(items: items, orderedStart: start, depth: depth)
    case .blockquote(let inner):
      MarkdownBlockquoteView(blocks: inner, depth: depth)
    case .codeBlock(let language, let code):
      MarkdownCodeBlockView(language: language, code: code)
    case .table(let headers, let rows):
      MarkdownTableView(headers: headers, rows: rows)
    case .thematicBreak:
      Divider()
        .padding(.vertical, 2)
    }
  }
}

private struct MarkdownHeadingView: View {
  let level: Int
  let text: String
  let isFirst: Bool
  @Environment(\.markdownStyle) private var style

  var body: some View {
    MarkdownInlineText(text)
      .font(style.headingFont(level))
      .foregroundStyle(style.bodyColor.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary))
      .fixedSize(horizontal: false, vertical: true)
      .padding(.top, isFirst ? 0 : (level <= 2 ? 4 : 2))
  }
}

private struct MarkdownListView: View, Equatable {
  let items: [MarkdownListItem]
  let orderedStart: Int?
  let depth: Int

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(Array(items.enumerated()), id: \.offset) { index, item in
        MarkdownListItemView(
          item: item,
          ordinal: orderedStart.map { $0 + index },
          depth: depth
        )
      }
    }
  }
}

private struct MarkdownListItemView: View {
  let item: MarkdownListItem
  let ordinal: Int?
  let depth: Int
  @Environment(\.markdownStyle) private var style

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        markerView
        if !item.text.isEmpty {
          MarkdownInlineText(item.text)
            .font(style.bodyFont)
            .foregroundStyle(style.bodyStyle)
            .lineSpacing(style.lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      if !item.children.isEmpty {
        MarkdownBlockListView(blocks: item.children, depth: depth + 1)
          .padding(.leading, 16)
      }
    }
  }

  @ViewBuilder
  private var markerView: some View {
    if let checked = item.checked {
      Image(systemName: checked ? "checkmark.square.fill" : "square")
        .font(.caption)
        .foregroundStyle(checked ? Color.accentColor : Color.secondary)
        .frame(width: 14, alignment: .center)
    } else if let ordinal {
      Text("\(ordinal).")
        .font(style.bodyFont.monospacedDigit())
        .foregroundStyle(.secondary)
        .frame(minWidth: 16, alignment: .trailing)
    } else {
      Text(bulletGlyph)
        .font(style.bodyFont)
        .foregroundStyle(.tertiary)
        .frame(width: 10, alignment: .center)
    }
  }

  private var bulletGlyph: String {
    switch depth {
    case 0: return "•"
    case 1: return "◦"
    default: return "▪"
    }
  }
}

private struct MarkdownBlockquoteView: View, Equatable {
  let blocks: [MarkdownBlock]
  let depth: Int

  var body: some View {
    MarkdownBlockListView(blocks: blocks, depth: depth + 1)
      .padding(.leading, 10)
      .padding(.vertical, 2)
      .overlay(alignment: .leading) {
        Capsule()
          .fill(Color.secondary.opacity(0.35))
          .frame(width: 2.5)
      }
  }
}

private struct MarkdownCodeBlockView: View, Equatable {
  let language: String?
  let code: String

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if let language, !language.isEmpty {
        Text(language)
          .font(.caption2.monospaced())
          .foregroundStyle(.tertiary)
      }
      ScrollView(.horizontal, showsIndicators: false) {
        Text(code)
          .font(.caption.monospaced())
          .foregroundStyle(.primary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
    .overlay(
      RoundedRectangle(cornerRadius: 6)
        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
    )
  }
}

private struct MarkdownTableView: View, Equatable {
  let headers: [String]
  let rows: [[String]]

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
        GridRow {
          ForEach(Array(headers.enumerated()), id: \.offset) { _, header in
            MarkdownInlineText(header)
              .font(.caption.weight(.semibold))
              .foregroundStyle(.primary)
          }
        }
        Divider()
          .gridCellUnsizedAxes(.horizontal)
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
          GridRow {
            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
              MarkdownInlineText(cell)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
        }
      }
      .padding(8)
    }
    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
    .overlay(
      RoundedRectangle(cornerRadius: 6)
        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
    )
  }
}

/// 不声明 Equatable：结果还取决于环境里的 markdownStyle（双链列表、配色），只比 source 会漏掉刷新
private struct MarkdownInlineText: View {
  let source: String
  @Environment(\.markdownStyle) private var style

  init(_ source: String) {
    self.source = source
  }

  var body: some View {
    Text(Self.parseInline(source, style: style))
  }

  static func parseInline(_ source: String, style: MarkdownStyle) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .inlineOnlyPreservingWhitespace,
      failurePolicy: .returnPartiallyParsedIfPossible
    )
    // 先换标签（代码、[[双链]] 里的不动），再换双链：双链的链接文字会转义 #，不会被当成标签
    let tagged = style.tagColor == nil ? source : CardTagSyntax.previewInline(source)
    let text = style.links.map { CardLinkSyntax.previewInline(tagged, links: $0) } ?? tagged
    guard var attr = try? AttributedString(markdown: text, options: options) else {
      return AttributedString(source)
    }
    for run in attr.runs {
      if let intent = run.inlinePresentationIntent, intent.contains(.code) {
        attr[run.range].font = .system(size: style.codeSize, design: .monospaced)
        attr[run.range].backgroundColor = Color.primary.opacity(0.07)
      }
      // 双链：能解析的用强调色，悬空的用淡色（都可点）
      if style.links != nil, let url = run.link, let target = CardLinkSyntax.target(of: url) {
        if case .card = target { attr[run.range].foregroundColor = style.linkColor } else { attr[run.range].foregroundColor = style.danglingColor }
      }
      if let tagColor = style.tagColor, let url = run.link, CardTagSyntax.name(of: url) != nil {
        attr[run.range].foregroundColor = tagColor
        attr[run.range].font = .system(size: style.tagSize)
      }
    }
    return attr
  }
}
