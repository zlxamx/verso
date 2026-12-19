// 订阅源图标，各页面共用：有 favicon 用 favicon，没有（或加载失败）显示首字母色块；同一个源在各页颜色相同。
import SwiftUI

struct FeedIcon: View {
  let title: String
  let url: URL?
  var size: CGFloat = 22

  var body: some View {
    AsyncImage(url: url) { phase in
      if let image = phase.image {
        image.resizable().scaledToFit()
      } else {
        letter
      }
    }
    .frame(width: size, height: size)
    .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
    .accessibilityHidden(true)
  }

  private var letter: some View {
    Text(title.first.map { String($0).uppercased() } ?? "?")
      .font(.system(size: size * 0.55, weight: .bold))
      .foregroundStyle(.white)
      .frame(width: size, height: size)
      .background(Self.color(for: title))
  }

  /// 按名字挑一个固定的柔和颜色
  static func color(for title: String) -> Color {
    let palette: [(Double, Double, Double)] = [
      (0.29, 0.44, 0.65), (0.60, 0.36, 0.24), (0.24, 0.42, 0.31), (0.48, 0.31, 0.56), (0.23, 0.33, 0.41), (0.69, 0.38, 0.16),
    ]
    let sum = title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
    let c = palette[sum % palette.count]
    return Color(red: c.0, green: c.1, blue: c.2)
  }
}
