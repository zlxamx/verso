// 书的封面：有图片用图片；没有、或图片坏了，用书名和作者画一张（颜色由书名定，每次一样）。
// 三种大小：书架网格 148、「上次读到」90、目录和笔记页 44–56、侧栏 12。

import Nuke
import NukeUI
import SwiftUI

struct BookCover: View {
  let model: BookCoverModel
  let size: CGSize

  @Environment(\.colorScheme) private var scheme

  private var radius: CGFloat { size.width < 30 ? 2 : 4 }

  var body: some View {
    Group {
      if let url = model.url {
        LazyImage(url: url) { state in
          if let image = state.image {
            image.resizable().aspectRatio(contentMode: .fill)
          } else if state.error != nil {
            GeneratedCover(model: model, size: size)
          } else {
            VersoPalette.sel(scheme == .dark)
          }
        }
        .processors([.resize(width: size.width)])
      } else {
        GeneratedCover(model: model, size: size)
      }
    }
    .frame(width: size.width, height: size.height)
    .clipShape(.rect(cornerRadius: radius))
    .overlay {
      // 白底封面在浅色背景上要有边
      if model.url != nil {
        RoundedRectangle(cornerRadius: radius).strokeBorder(.primary.opacity(0.14), lineWidth: size.width < 30 ? 0.5 : 1)
      }
    }
    .accessibilityHidden(true)
  }
}

private struct GeneratedCover: View {
  let model: BookCoverModel
  let size: CGSize

  /// 侧栏的小色块不写字
  private var isTiny: Bool { size.width < 30 }
  private var isLarge: Bool { size.width >= 120 }
  private var spine: CGFloat { isLarge ? 8 : isTiny ? 3 : 5 }

  var body: some View {
    HStack(spacing: 0) {
      Rectangle().fill(.black.opacity(0.28)).frame(width: spine)
      if isTiny { Spacer(minLength: 0) } else { text }
    }
    .frame(width: size.width, height: size.height)
    .background(FeedIcon.color(for: model.title))
  }

  private var text: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(model.title)
        .font(NoteType.serif(isLarge ? 22 : size.width < 80 ? 12 : 14, .semibold))
        .lineSpacing(isLarge ? 3 : 1)
        .minimumScaleFactor(0.6)
        .lineLimit(isLarge ? 5 : 4)
      Spacer(minLength: 4)
      if isLarge, !model.author.isEmpty {
        Text(model.author).font(.system(size: 12, weight: .medium)).lineLimit(1)
      }
    }
    .foregroundStyle(.white)
    .padding(.leading, isLarge ? 12 : 6)
    .padding(.trailing, isLarge ? 12 : 4)
    .padding(.top, isLarge ? 20 : 10)
    .padding(.bottom, isLarge ? 14 : 8)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}
