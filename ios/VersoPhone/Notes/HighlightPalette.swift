// 高亮四色在手机界面上的圆点色（设计稿 Main.dc.html / Notes.dc.html 的 VM_HL / VN_DOT，深浅色各一套）
import SwiftUI
import VersoModels

enum HighlightPalette {
  static func dot(_ c: HighlightColor, dark: Bool) -> Color {
    switch (c, dark) {
    case (.yellow, false): Color(hex: 0xD4A106)
    case (.green, false): Color(hex: 0x5D8A43)
    case (.blue, false): Color(hex: 0x4A7FC4)
    case (.pink, false): Color(hex: 0xD0675A)
    case (.yellow, true): Color(hex: 0xE0B443)
    case (.green, true): Color(hex: 0x8FBF72)
    case (.blue, true): Color(hex: 0x85AEE8)
    case (.pink, true): Color(hex: 0xEB9184)
    }
  }

  static func name(_ c: HighlightColor) -> String {
    switch c {
    case .yellow: "黄色高亮"
    case .green: "绿色高亮"
    case .blue: "蓝色高亮"
    case .pink: "粉色高亮"
    }
  }
}

extension Color {
  fileprivate init(hex: UInt32) {
    self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
  }
}
