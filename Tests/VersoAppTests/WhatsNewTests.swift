// 关于页「更新了什么」：只认当前版本的说明；仓库里的文件要跟着 Info.plist 的版本走（发版时一起改）。

import Foundation
import Testing

@testable import VersoApp

@Suite struct WhatsNewTests {
  @Test func onlyMatchingVersion() {
    #expect(WhatsNew.notes(in: "# 1.2.0\n\n## 新增\n\n- 一\n", for: "1.2.0") == "## 新增\n\n- 一")
    #expect(WhatsNew.notes(in: "# 1.2.0\n\n- 一\n", for: "1.2.1") == nil)
    #expect(WhatsNew.notes(in: "# 1.2.0\n\n", for: "1.2.0") == nil)
    #expect(WhatsNew.notes(in: "", for: "1.2.0") == nil)
  }

  @Test func shippedFileMatchesPlist() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let plist = try #require(NSDictionary(contentsOf: root.appending(path: "Config/Info.plist")))
    let version = try #require(plist["CFBundleShortVersionString"] as? String)
    let file = try String(contentsOf: root.appending(path: "Sources/VersoApp/Resources/whats-new.md"), encoding: .utf8)
    #expect(WhatsNew.notes(in: file, for: version) != nil)
  }
}
