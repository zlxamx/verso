// 文章列表行视图：提供常规列表行、速览列表行与速览表头（初稿出自 Gemini）。

import Foundation
import NukeUI
import SwiftUI
import VersoPlayer

private enum SkimLayout {
  static let columnSpacing: CGFloat = 16
  static let leadingPadding: CGFloat = 22
  static let trailingPadding: CGFloat = 16
  static let feedColumnWidth: CGFloat = 170
  static let dateColumnWidth: CGFloat = 112
}

struct ArticleRowView: View, Equatable {
  let row: ArticleRowModel
  let selected: Bool
  /// 播放器是全局单例；行视图只按 row / selected 判断是否重画，播放状态由封面子视图自己观察
  var player: PlayerController?

  static func == (a: Self, b: Self) -> Bool { a.row == b.row && a.selected == b.selected }

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      FeedIcon(title: row.feedTitle, iconURL: row.feedIconURL, size: 24)
        .padding(.trailing, 8)

      middleColumn

      if let thumbnailURL = row.thumbnailURL {
        ArticleThumbnailView(url: thumbnailURL)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 12)
    .padding(.leading, 20)
    .padding(.trailing, 14)
    .overlay(alignment: .topLeading) {
      unreadDot
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(accessibilitySummary)
  }

  @ViewBuilder
  private var unreadDot: some View {
    if !row.isRead {
      Group {
        if selected {
          Circle().fill(.white)
        } else {
          Circle().fill(.tint)
        }
      }
      .frame(width: 8, height: 8)
      .offset(x: 6, y: 20)
      .accessibilityHidden(true)
    }
  }

  private var middleColumn: some View {
    VStack(alignment: .leading, spacing: 3) {
      metadataRow
      primaryTitleRow

      if let secondaryTitle = row.secondaryTitle, !secondaryTitle.isEmpty {
        Text(secondaryTitle)
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
          .lineLimit(2)
      }

      if !row.snippet.isEmpty {
        Text(row.snippet)
          .font(.system(size: 13))
          .foregroundStyle(row.isRead ? .tertiary : .secondary)
          .lineLimit(1)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var metadataRow: some View {
    HStack(spacing: 4) {
      if !row.feedTitle.isEmpty {
        Text(row.feedTitle)
          .lineLimit(1)
          .truncationMode(.tail)
        Text("·")
          .accessibilityHidden(true)
      }

      Text(row.timeText)
        .fixedSize(horizontal: true, vertical: false)
        .help(row.fullDateText)

      if let badge = row.badge {
        HStack(spacing: 3) {
          Image(systemName: "character.book.closed")
            .font(.system(size: 10))
            .accessibilityHidden(true)
          Text(badge)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.leading, 2)
      }
    }
    .font(.system(size: 11, weight: .medium))
    .foregroundStyle(row.isRead ? .tertiary : .secondary)
  }

  private var primaryTitleRow: some View {
    HStack(alignment: .top, spacing: 6) {
      Text(row.primaryTitle)
        .font(row.untitled ? .system(size: 13, weight: .regular) : .system(size: 14, weight: .medium))
        .foregroundStyle(row.isRead ? .secondary : .primary)
        .lineLimit(3)
        .frame(maxWidth: .infinity, alignment: .leading)

      if row.isStarred {
        Image(systemName: "star.fill")
          .font(.system(size: 12))
          .foregroundStyle(.tint)
          .padding(.top, 2)
          .accessibilityLabel("已加星标")
      }
    }
  }

  private var accessibilitySummary: String {
    var parts: [String] = [row.isRead ? "已读" : "未读"]
    if row.isStarred {
      parts.append("已加星标")
    }
    parts.append(row.primaryTitle)
    if let secondaryTitle = row.secondaryTitle, !secondaryTitle.isEmpty {
      parts.append(secondaryTitle)
    }
    if !row.feedTitle.isEmpty {
      parts.append(row.feedTitle)
    }
    parts.append(row.timeText)
    if let badge = row.badge {
      parts.append(badge)
    }
    return parts.joined(separator: "，")
  }
}

private struct ArticleThumbnailView: View, Equatable {
  let url: URL

  var body: some View {
    LazyImage(url: url) { state in
      if state.error != nil {
        EmptyView()
      } else if let image = state.image {
        image
          .resizable()
          .aspectRatio(contentMode: .fill)
          .frame(width: 56, height: 56)
          .clipShape(.rect(cornerRadius: 6))
          .padding(.leading, 10)
      } else {
        RoundedRectangle(cornerRadius: 6)
          .fill(.quaternary)
          .frame(width: 56, height: 56)
          .padding(.leading, 10)
      }
    }
    .accessibilityHidden(true)
  }
}

struct SkimRowView: View, Equatable {
  let row: ArticleRowModel
  let selected: Bool
  let onToggleStar: () -> Void

  static func == (lhs: SkimRowView, rhs: SkimRowView) -> Bool {
    lhs.row == rhs.row && lhs.selected == rhs.selected
  }

  var body: some View {
    HStack(spacing: SkimLayout.columnSpacing) {
      feedColumn
      titleColumn
      translationColumn
      dateColumn
    }
    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
    .padding(.leading, SkimLayout.leadingPadding)
    .padding(.trailing, SkimLayout.trailingPadding)
    .overlay(alignment: .leading) {
      unreadDot
    }
    .accessibilityElement(children: .contain)
  }

  @ViewBuilder
  private var unreadDot: some View {
    if !row.isRead {
      Group {
        if selected {
          Circle().fill(.white)
        } else {
          Circle().fill(.tint)
        }
      }
      .frame(width: 6, height: 6)
      .padding(.leading, 8)
      .accessibilityHidden(true)
    }
  }

  private var feedColumn: some View {
    HStack(spacing: 8) {
      FeedIcon(title: row.feedTitle, iconURL: row.feedIconURL, size: 16)
      Text(row.feedTitle)
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .frame(width: SkimLayout.feedColumnWidth, alignment: .leading)
  }

  private var titleColumn: some View {
    let displayTitle = row.untitled || row.originalTitle.isEmpty ? row.primaryTitle : row.originalTitle
    let starHelpText = row.isStarred ? "取消星标（S）" : "添加星标（S）"

    return HStack(spacing: 6) {
      Button(action: onToggleStar) {
        Group {
          if row.isStarred {
            Image(systemName: "star.fill")
              .foregroundStyle(.tint)
          } else {
            Image(systemName: "star")
              .foregroundStyle(.tertiary)
          }
        }
        .font(.system(size: 12))
        .frame(width: 20, height: 20)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help(starHelpText)
      .accessibilityLabel(starHelpText)

      Text(displayTitle)
        .font(.system(size: 13, weight: row.isRead ? .regular : .medium))
        .foregroundStyle(row.isRead ? .secondary : .primary)
        .lineLimit(1)
        .truncationMode(.tail)
        .help(displayTitle)
    }
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
  }

  private var translationColumn: some View {
    Group {
      if let titleZh = row.titleZh, !titleZh.isEmpty {
        Text(titleZh)
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.tail)
          .help(titleZh)
      }
    }
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
  }

  private var dateColumn: some View {
    Text(row.timeText)
      .font(.system(size: 12))
      .monospacedDigit()
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .help(row.fullDateText)
      .frame(width: SkimLayout.dateColumnWidth, alignment: .trailing)
  }
}

struct SkimHeaderView: View {
  var body: some View {
    HStack(spacing: SkimLayout.columnSpacing) {
      Text("订阅")
        .frame(width: SkimLayout.feedColumnWidth, alignment: .leading)
      Text("标题")
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
      Text("译文")
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
      Text("日期")
        .frame(width: SkimLayout.dateColumnWidth, alignment: .trailing)
    }
    .font(.system(size: 11, weight: .semibold))
    .foregroundStyle(.secondary)
    .padding(.leading, SkimLayout.leadingPadding)
    .padding(.trailing, SkimLayout.trailingPadding)
    .padding(.vertical, 6)
    .background(.bar)
    .overlay(alignment: .bottom) {
      Divider()
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
  }
}
