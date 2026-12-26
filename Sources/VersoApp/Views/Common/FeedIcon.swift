// 订阅源图标视图：优先加载网络图标，加载中或失败时回退为标题首字母色块（初稿出自 Gemini）。

import Foundation
import NukeUI
import SwiftUI

struct FeedIcon: View, Equatable {
  let title: String
  let iconURL: URL?
  var size: CGFloat = 16

  init(title: String, iconURL: URL? = nil, size: CGFloat = 16) {
    self.title = title
    self.iconURL = iconURL
    self.size = size
  }

  var body: some View {
    Group {
      if let iconURL {
        LazyImage(url: iconURL) { state in
          if state.error != nil {
            fallbackBlock
          } else if let image = state.image {
            image
              .resizable()
              .aspectRatio(contentMode: .fill)
              .frame(width: size, height: size)
              .clipped()
          } else {
            fallbackBlock
          }
        }
      } else {
        fallbackBlock
      }
    }
    .frame(width: size, height: size)
    .clipShape(.rect(cornerRadius: size * 0.22))
    .accessibilityHidden(true)
  }

  private var fallbackBlock: some View {
    ZStack {
      Self.color(for: title)
      Text(initialLetter)
        .font(.system(size: (size * 0.62).rounded(), weight: .bold))
        .foregroundStyle(.white)
        .lineLimit(1)
        .fixedSize()
    }
    .frame(width: size, height: size)
  }

  private var initialLetter: String {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let first = trimmed.first else { return "?" }
    return String(first).uppercased()
  }

  private static let palette: [Color] = [
    Self.rgb(0x5B3FD1),
    Self.rgb(0xC2410C),
    Self.rgb(0x0B57B8),
    Self.rgb(0xB4232C),
    Self.rgb(0x374151),
    Self.rgb(0xA16207),
    Self.rgb(0x0F766E),
    Self.rgb(0x7C2D12),
    Self.rgb(0x1F3A5F),
    Self.rgb(0x9D174D),
  ]

  /// 没有封面的书也用它（BookCover）
  static func color(for seed: String) -> Color {
    var h: UInt32 = 0
    for scalar in seed.unicodeScalars {
      let firstCodeUnit = scalar.utf16[scalar.utf16.startIndex]
      h = h &* 31 &+ UInt32(firstCodeUnit)
    }
    let index = Int(h % UInt32(palette.count))
    return palette[index]
  }

  private static func rgb(_ hex: UInt32) -> Color {
    Color(
      .sRGB,
      red: Double((hex >> 16) & 0xFF) / 255.0,
      green: Double((hex >> 8) & 0xFF) / 255.0,
      blue: Double(hex & 0xFF) / 255.0,
      opacity: 1.0
    )
  }
}
