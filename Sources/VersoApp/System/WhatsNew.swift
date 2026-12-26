// 当前版本的更新说明：随安装包带的 whats-new.md，第一行是「# 版本号」，后面是正文。不联网。

import Foundation

enum WhatsNew {
  /// 当前版本的说明；文件没跟着版本更新（开发中）时为 nil，不拿旧版本的内容冒充
  static let current: String? = Bundle.main.url(forResource: "whats-new", withExtension: "md")
    .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    .flatMap { notes(in: $0, for: AppInfo.shortVersion) }

  static func notes(in file: String, for version: String) -> String? {
    let parts = file.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "# \(version)" else { return nil }
    let body = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
    return body.isEmpty ? nil : body
  }
}
