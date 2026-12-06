// 外观（主题）与 Dock 角标。角标只订阅 CountsService.observe()（S2 起），开关设置在 S4 做成界面。

import AppKit
import VersoModels

enum Appearance {
  /// 跟随系统 = nil：切换系统外观时立即跟着变（WKWebView 的 prefers-color-scheme 也跟着变）
  static func apply(theme: Theme) {
    let target: NSAppearance? =
      switch theme {
      case .system: nil
      case .light: NSAppearance(named: .aqua)
      case .dark: NSAppearance(named: .darkAqua)
      }
    if NSApp.appearance != target { NSApp.appearance = target }
  }
}

enum DockBadge {
  static func update(unread: Int, enabled: Bool) {
    let label = enabled && unread > 0 ? (unread > 9999 ? "9999+" : "\(unread)") : nil
    if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
  }
}
