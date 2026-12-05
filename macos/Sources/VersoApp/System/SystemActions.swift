// 系统集成（契约 §2.10 的 SystemActions）：登录启动（SMAppService）、版本号、打开数据目录、封面图给「正在播放」。

import AppKit
import MediaPlayer
import Nuke
import ServiceManagement

enum LoginItem {
  /// 系统设置里的登录项是否开着（以系统为准，S4-16）
  static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

  /// 需要用户去系统设置里批准时返回提示文字
  static func set(_ on: Bool) throws {
    if on {
      if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
    } else if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
      try SMAppService.mainApp.unregister()
    }
  }

  static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }
}

enum AppInfo {
  /// 「0.4.0（1）」
  static var version: String {
    let info = Bundle.main.infoDictionary ?? [:]
    let short = info["CFBundleShortVersionString"] as? String ?? "?"
    let build = info["CFBundleVersion"] as? String ?? "?"
    return "\(short)（\(build)）"
  }
}

enum Artwork {
  /// 控制中心「正在播放」的封面
  static func load(_ url: URL) async -> MPMediaItemArtwork? {
    guard let image = try? await ImagePipeline.shared.image(for: url) else { return nil }
    return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
  }
}
