// 轻量级原生 SwiftUI Markdown 渲染器（供软件更新日志等紧凑场景使用）。
// 块级结构由 VersoModels.MarkdownBlockParser 解析，行内样式由 Foundation AttributedString(markdown:) 渲染。

import Foundation
import SwiftUI
import VersoModels

struct MarkdownView: View, Equatable {
  private let blocks: [MarkdownBlock]

  init(markdown: String) {
    self.blocks = MarkdownBlockParser.parse(markdown)
  }

  init(blocks: [MarkdownBlock]) {
    self.blocks = blocks
  }

  var body: some View {
    MarkdownBlockListView(blocks: blocks, depth: 0)
      .frame(maxWidth: .infinity, alignment: .leading)
      .textSelection(.enabled)
  }
}

private struct MarkdownBlockListView: View, Equatable {
  let blocks: [MarkdownBlock]
  let depth: Int

  var body: some View {
    VStack(alignment: .leading, spacing: depth == 0 ? 7 : 4) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
        MarkdownBlockView(block: block, isFirst: index == 0, depth: depth)
      }
    }
  }
}

private struct MarkdownBlockView: View, Equatable {
  let block: MarkdownBlock
  let isFirst: Bool
  let depth: Int

  var body: some View {
    switch block {
    case .heading(let level, let text):
      MarkdownHeadingView(level: level, text: text, isFirst: isFirst)
    case .paragraph(let text):
      MarkdownInlineText(text)
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineSpacing(2)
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

private struct MarkdownHeadingView: View, Equatable {
  let level: Int
  let text: String
  let isFirst: Bool

  var body: some View {
    MarkdownInlineText(text)
      .font(headingFont)
      .foregroundStyle(.primary)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.top, isFirst ? 0 : (level <= 2 ? 4 : 2))
  }

  private var headingFont: Font {
    switch level {
    case 1: return .subheadline.weight(.semibold)
    case 2: return .callout.weight(.semibold)
    default: return .callout.weight(.medium)
    }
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

private struct MarkdownListItemView: View, Equatable {
  let item: MarkdownListItem
  let ordinal: Int?
  let depth: Int

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        markerView
        if !item.text.isEmpty {
          MarkdownInlineText(item.text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineSpacing(2)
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
        .font(.callout.monospacedDigit())
        .foregroundStyle(.secondary)
        .frame(minWidth: 16, alignment: .trailing)
    } else {
      Text(bulletGlyph)
        .font(.callout)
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

private struct MarkdownInlineText: View, Equatable {
  let attributed: AttributedString

  init(_ source: String) {
    self.attributed = Self.parseInline(source)
  }

  var body: some View {
    Text(attributed)
  }

  private static func parseInline(_ source: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .inlineOnlyPreservingWhitespace,
      failurePolicy: .returnPartiallyParsedIfPossible
    )
    guard var attr = try? AttributedString(markdown: source, options: options) else {
      return AttributedString(source)
    }
    for run in attr.runs {
      if let intent = run.inlinePresentationIntent, intent.contains(.code) {
        attr[run.range].font = .system(size: 11.5, design: .monospaced)
        attr[run.range].backgroundColor = Color.primary.opacity(0.07)
      }
    }
    return attr
  }
}
