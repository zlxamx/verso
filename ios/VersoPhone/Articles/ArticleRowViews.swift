// 列表的行：普通列表（List.dc.html）和速览（Skim.dc.html 方案二）。只接收值类型 ArticleRowModel。
import SwiftUI
import UIKit

/// 设计稿的颜色（浅色 / 深色）。nonisolated：App 目标默认主线程隔离，而动态颜色的闭包会被 SwiftUI
/// 在渲染线程上调用，继承主线程隔离会触发 dispatch_assert_queue 崩溃
nonisolated enum ArticleListPalette {
  static let accent = dynamic(0x3150C9, 0x8FA3FF)
  static let heading = dynamic(0x121215, 0xF4F4F6)
  static let muted = dynamic(0x5E5E68, 0xA4A4B2)
  static let zh = dynamic(0x52525B, 0x9E9EAC)
  static let star = dynamic(0xD4A106, 0xE0B443)
  static let toast = dynamic(0x2C2C31, 0xE4E4E7)
  static let toastInk = dynamic(0xF4F4F6, 0x18181B)
  static let toastAccent = dynamic(0xB4C1FF, 0x2A44AD)
  static let feedTints: [Color] = [0x3D6B4F, 0x4A6FA5, 0x7A4F8F, 0x9A5B3C, 0x3B5568, 0x6B6B3D].map { Color(uiColor: rgb($0)) }
  static var feedTintCount: Int { feedTints.count }

  private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) })
  }

  private static func rgb(_ hex: UInt32) -> UIColor {
    UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
  }
}

/// 普通列表的一行：圆点、源图标 + 源名 · 时间 · 已翻译、原标题（3 行）、译文标题（2 行）、右侧缩略图
struct ArticleRowView: View, Equatable {
  let row: ArticleRowModel

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      VStack(alignment: .leading, spacing: 3) {
        ArticleRowMeta(row: row)
        Text(row.title)
          .font(.system(size: 16, weight: row.isRead ? .medium : .semibold))
          .foregroundStyle(row.isRead ? ArticleListPalette.muted : ArticleListPalette.heading)
          .lineLimit(3)
          .lineSpacing(2)
        if let zh = row.titleZh {
          Text(zh).font(.system(size: 14)).foregroundStyle(ArticleListPalette.zh).lineLimit(2)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if let url = row.thumbnailURL { ArticleThumbnail(url: url).padding(.top, 22) }
    }
    .padding(.vertical, 4)
    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    .overlay(alignment: .topLeading) { ArticleUnreadDot(visible: !row.isRead, size: 7).offset(x: -14, y: 7) }
    .contentShape(Rectangle())
  }
}

private struct ArticleRowMeta: View {
  let row: ArticleRowModel

  var body: some View {
    HStack(spacing: 6) {
      ArticleFeedIcon(url: row.feedIconURL, initial: row.feedInitial, tint: row.feedTint)
      Text(row.feedTitle).lineLimit(1)
      Text("·")
      Text(row.timeText).lineLimit(1).layoutPriority(1)
      if row.translated { Text("· 已翻译").lineLimit(1).layoutPriority(1) }
      Spacer(minLength: 0)
      if row.isStarred { ArticleStar(size: 12) }
    }
    .font(.system(size: 12, weight: .medium))
    .foregroundStyle(ArticleListPalette.muted)
  }
}

/// 速览的一行：只显示译文标题（中文源 / 没译文显示原标题），右侧星标 + 相对时间
struct ArticleSkimRowView: View, Equatable {
  let row: ArticleRowModel

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      ArticleFeedIcon(url: row.feedIconURL, initial: row.feedInitial, tint: row.feedTint)
        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
      Text(row.skimTitle)
        .font(.system(size: 16, weight: row.isRead ? .regular : .semibold))
        .foregroundStyle(row.isRead ? ArticleListPalette.muted : ArticleListPalette.heading)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 4) {
        if row.isStarred { ArticleStar(size: 11) }
        Text(row.timeText).monospacedDigit()
      }
      .font(.system(size: 12))
      .foregroundStyle(ArticleListPalette.muted)
    }
    .padding(.vertical, 2)
    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    .overlay(alignment: .leading) { ArticleUnreadDot(visible: !row.isRead, size: 6).offset(x: -14) }
    .contentShape(Rectangle())
  }
}

struct ArticleUnreadDot: View {
  let visible: Bool
  let size: CGFloat

  var body: some View {
    Circle().fill(ArticleListPalette.accent).frame(width: size, height: size).opacity(visible ? 1 : 0)
      .accessibilityHidden(true)
  }
}

struct ArticleStar: View {
  let size: CGFloat

  var body: some View {
    Image(systemName: "star.fill")
      .font(.system(size: size))
      .foregroundStyle(ArticleListPalette.star)
      .accessibilityLabel("已加星标")
  }
}

/// 16pt 圆角源图标；没有图标或加载失败时显示首字 + 固定底色
struct ArticleFeedIcon: View {
  let url: URL?
  let initial: String
  let tint: Int

  var body: some View {
    AsyncImage(url: url) { phase in
      if let image = phase.image {
        image.resizable().scaledToFill()
      } else {
        Text(initial)
          .font(.system(size: 9, weight: .bold))
          .foregroundStyle(.white)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(ArticleListPalette.feedTints[tint % ArticleListPalette.feedTints.count])
      }
    }
    .frame(width: 16, height: 16)
    .clipShape(RoundedRectangle(cornerRadius: 4))
    .accessibilityHidden(true)
  }
}

struct ArticleThumbnail: View {
  let url: URL

  var body: some View {
    AsyncImage(url: url) { phase in
      if let image = phase.image {
        image.resizable().scaledToFill()
      } else {
        Color.secondary.opacity(0.08)
      }
    }
    .frame(width: 64, height: 64)
    .clipShape(RoundedRectangle(cornerRadius: 8))
    .accessibilityHidden(true)
  }
}
