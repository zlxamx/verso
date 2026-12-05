import NukeUI
import SwiftUI

/// 列表行：只接收值类型，Equatable 让流式翻译等无关变化不触发重绘
struct ArticleRow: View, Equatable {
  let row: ArticleRowModel

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      VStack(alignment: .leading, spacing: 3) {
        meta
        Text(row.title).font(.system(size: 13, weight: row.isRead ? .regular : .semibold)).lineLimit(2)
        if let zh = row.titleZh { Text(zh).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2) }
        if !row.snippet.isEmpty { Text(row.snippet).font(.system(size: 12)).foregroundStyle(.tertiary).lineLimit(2) }
      }
      Spacer(minLength: 0)
      if let url = row.imageUrl { Thumbnail(url: url) }
    }
    .padding(.vertical, 4)
    .opacity(row.isRead ? 0.75 : 1)
  }

  private var meta: some View {
    HStack(spacing: 6) {
      if !row.isRead { Circle().fill(.tint).frame(width: 6, height: 6) }
      Text(row.feedTitle).lineLimit(1)
      Text("·")
      Text(row.timeText)
      if row.translation != .none { Text(row.translation == .done ? "已译" : "部分已译").foregroundStyle(.tint) }
      if row.isStarred { Image(systemName: "star.fill").foregroundStyle(.yellow) }
    }
    .font(.system(size: 11))
    .foregroundStyle(.secondary)
  }
}

/// 缩略图：Nuke 磁盘缓存，后台缩小到 56pt @2x
struct Thumbnail: View {
  let url: URL
  var body: some View {
    LazyImage(url: url) { state in
      if let image = state.image {
        image.resizable().aspectRatio(contentMode: .fill)
      } else {
        Color.secondary.opacity(0.08)
      }
    }
    .processors([.resize(size: CGSize(width: 56, height: 56), unit: .points, contentMode: .aspectFill, crop: true)])
    .frame(width: 56, height: 56)
    .clipShape(.rect(cornerRadius: 6))
  }
}
