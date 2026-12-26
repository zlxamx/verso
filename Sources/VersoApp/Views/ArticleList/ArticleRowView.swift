// 文章列表行视图（路线 A）：常规列表行、速览行（星标按悬停/选中浮现）与速览表头。

import Foundation
import NukeUI
import SwiftUI
import VersoModels

private enum SkimLayout {
  static let columnSpacing: CGFloat = 16
  static let leadingPadding: CGFloat = 26
  static let trailingPadding: CGFloat = 20
  static let feedColumnWidth: CGFloat = 170
  static let dateColumnWidth: CGFloat = 112
}

struct ArticleRowView: View, Equatable {
  let row: ArticleRowModel

  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  static func == (lhs: ArticleRowView, rhs: ArticleRowView) -> Bool {
    lhs.row == rhs.row
  }

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      FeedIcon(title: row.feedTitle, iconURL: row.feedIconURL, size: 24)
        .padding(.trailing, 8)

      middleColumn

      if let thumbnailURL = row.thumbnailURL {
        ArticleThumbnailView(url: thumbnailURL)
          .opacity(row.isRead ? 0.55 : 1)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 13)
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
      Circle()
        .fill(accent.color(dark: isDark))
        .frame(width: 7, height: 7)
        .offset(x: 7, y: 21)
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
          .foregroundStyle(VersoPalette.zh(isDark))
          .lineLimit(2)
      }

      if !row.snippet.isEmpty {
        Text(row.snippet)
          .font(.system(size: 13))
          .foregroundStyle(row.isRead ? VersoPalette.faint(isDark).opacity(0.85) : VersoPalette.muted(isDark))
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

      // 放不下时先截源名，再截日期（窄列表里日期、翻译标记、读到哪可能同时有）
      Text(row.timeText)
        .lineLimit(1)
        .layoutPriority(1)
        .help(row.fullDateText)

      if let badge = row.badge {
        HStack(spacing: 3) {
          Image(systemName: VersoSymbols.translate)
            .font(.system(size: 10))
            .accessibilityHidden(true)
          // 有「读到 40%」时只留图标，把地方让给日期
          if row.progressText == nil { Text(badge) }
        }
        .help(badge)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.leading, 2)
      }

      if let progressText = row.progressText {
        Text("·")
          .accessibilityHidden(true)
        Text(progressText)
          .fixedSize(horizontal: true, vertical: false)
          .foregroundStyle(accent.color(dark: isDark))
      }
    }
    .font(.system(size: 11, weight: .medium))
    .foregroundStyle(row.isRead ? VersoPalette.faint(isDark).opacity(0.75) : VersoPalette.faint(isDark))
  }

  private var primaryTitleRow: some View {
    HStack(alignment: .top, spacing: 6) {
      Text(row.primaryTitle)
        .font(row.untitled ? .system(size: 13, weight: .regular) : .system(size: 14, weight: .medium))
        .foregroundStyle(row.isRead ? VersoPalette.muted(isDark) : VersoPalette.ink(isDark))
        .lineLimit(row.secondaryTitle == nil ? 3 : 2)
        .frame(maxWidth: .infinity, alignment: .leading)

      if row.isStarred {
        Image(systemName: "star.fill")
          .font(.system(size: 11.5))
          .foregroundStyle(accent.color(dark: isDark))
          .padding(.top, 2)
          .accessibilityLabel("已加星标")
      }
    }
  }

  private var accessibilitySummary: String {
    var parts: [String] = [row.isRead ? "已读" : "未读"]
    if row.isStarred { parts.append("已加星标") }
    parts.append(row.primaryTitle)
    if let secondaryTitle = row.secondaryTitle, !secondaryTitle.isEmpty { parts.append(secondaryTitle) }
    if !row.feedTitle.isEmpty { parts.append(row.feedTitle) }
    parts.append(row.timeText)
    if let badge = row.badge { parts.append(badge) }
    if let progressText = row.progressText { parts.append(progressText) }
    return parts.joined(separator: "，")
  }
}

private struct ArticleThumbnailView: View {
  let url: URL
  @Environment(\.colorScheme) private var scheme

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
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(VersoPalette.skel(scheme == .dark))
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
  let hovered: Bool
  let onToggleStar: () -> Void

  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent
  @State private var starHovered = false

  private var isDark: Bool { scheme == .dark }

  static func == (lhs: SkimRowView, rhs: SkimRowView) -> Bool {
    lhs.row == rhs.row && lhs.selected == rhs.selected && lhs.hovered == rhs.hovered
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
      Circle()
        .fill(accent.color(dark: isDark))
        .frame(width: 6, height: 6)
        .padding(.leading, 11)
        .accessibilityHidden(true)
    }
  }

  private var feedColumn: some View {
    HStack(spacing: 8) {
      FeedIcon(title: row.feedTitle, iconURL: row.feedIconURL, size: 16)
      Text(row.feedTitle)
        .font(.system(size: 12))
        .foregroundStyle(VersoPalette.faint(isDark))
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .frame(width: SkimLayout.feedColumnWidth, alignment: .leading)
  }

  private var titleColumn: some View {
    let displayTitle = row.untitled || row.originalTitle.isEmpty ? row.primaryTitle : row.originalTitle
    let starHelpText = (row.isStarred ? "取消星标" : "添加星标") + KeyboardShortcuts.hint(.toggleStar)
    let showStar = row.isStarred || hovered || selected

    return HStack(spacing: 6) {
      Button(action: onToggleStar) {
        Image(systemName: row.isStarred ? "star.fill" : "star")
          .font(.system(size: 12))
          .foregroundStyle(
            row.isStarred
              ? accent.color(dark: isDark)
              : starHovered ? VersoPalette.ink(isDark) : VersoPalette.faint(isDark)
          )
          .frame(width: 22, height: 22)
          .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
              .fill(starHovered ? VersoPalette.sel(isDark) : .clear)
          )
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .opacity(showStar ? 1 : 0)
      .allowsHitTesting(showStar)
      .onHover { starHovered = $0 }
      .help(starHelpText)
      .accessibilityLabel(starHelpText)

      Text(displayTitle)
        .font(.system(size: 13, weight: row.isRead ? .regular : .medium))
        .foregroundStyle(row.isRead ? VersoPalette.muted(isDark) : VersoPalette.ink(isDark))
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
          .foregroundStyle(VersoPalette.zh(isDark))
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
      .foregroundStyle(VersoPalette.faint(isDark))
      .lineLimit(1)
      .help(row.fullDateText)
      .frame(width: SkimLayout.dateColumnWidth, alignment: .trailing)
  }
}

struct SkimHeaderView: View {
  var translating: Bool = false
  @Environment(\.colorScheme) private var scheme

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    HStack(spacing: SkimLayout.columnSpacing) {
      Text("订阅")
        .frame(width: SkimLayout.feedColumnWidth, alignment: .leading)
      Text("标题")
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 6) {
        Text("译文")
        if translating {
          ProgressView().controlSize(.mini).scaleEffect(0.75)
        }
      }
      .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
      Text("日期")
        .frame(width: SkimLayout.dateColumnWidth, alignment: .trailing)
    }
    .font(.system(size: 11, weight: .semibold))
    .foregroundStyle(VersoPalette.faint(isDark))
    .padding(.leading, SkimLayout.leadingPadding)
    .padding(.trailing, SkimLayout.trailingPadding)
    .padding(.vertical, 6)
    .background(VersoPalette.list(isDark))
    .overlay(alignment: .bottom) {
      Rectangle().fill(VersoPalette.line(isDark)).frame(height: 1)
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
  }
}
