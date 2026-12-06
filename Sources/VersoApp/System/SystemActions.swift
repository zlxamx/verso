// 系统集成（契约 §2.10 的 SystemActions）：登录启动（SMAppService）、版本号。

import AppKit
import ServiceManagement
import VersoModels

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
  static var shortVersion: String {
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
  }

  static var buildNumber: String {
    Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
  }

  static var semVer: SemVer {
    SemVer(shortVersion) ?? SemVer(major: 0, minor: 0, patch: 0)
  }

  /// 「0.4.0（1）」
  static var version: String {
    "\(shortVersion)（\(buildNumber)）"
  }
}
