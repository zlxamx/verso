import Foundation
import Testing
@testable import VersoTranslation

@Suite("增量扫描器")
struct ScannerTests {
  static let stream = #"```json {"translations":[{"id":"b0","text":"你好，世界"},{"id":"b1","text":"第二段 \"引号\" 与 \\ 反斜杠 }{ 括号 ] ["},{"id":"b0","text":"dup"},{"id":"b2","text":"  "},{"id":"b3","text":" 末段 👋 "}]}"#
  static let expected: [String] = ["b0=你好，世界", #"b1=第二段 "引号" 与 \ 反斜杠 }{ 括号 ] ["#, "b3=末段 👋"]

  static func run(_ prefixes: [Int], _ bytes: [UInt8]) -> [String] {
    var s = IncrementalScanner()
    var out: [String] = []
    for k in prefixes { out += s.feed(Array(bytes.prefix(k))).map { "\($0.id)=\($0.text)" } }
    return out
  }

  @Test("一次喂完整流：空文本丢弃，同一 id 只回调一次")
  func whole() {
    let bytes = Array(Self.stream.utf8)
    #expect(Self.run([bytes.count], bytes) == Self.expected)
  }

  @Test("在任意字节处切开（含中文多字节字符中间），结果都相同")
  func everySplitPoint() {
    let bytes = Array(Self.stream.utf8)
    for k in 0...bytes.count {
      #expect(Self.run([k, bytes.count], bytes) == Self.expected, "切在第 \(k) 字节")
    }
  }

  @Test("逐字节增长喂入，结果相同")
  func byteByByte() {
    let bytes = Array(Self.stream.utf8)
    #expect(Self.run(Array(0...bytes.count), bytes) == Self.expected)
  }
}

@Suite("提示词")
struct PromptTests {
  struct Golden: Decodable {
    struct M: Decodable { var role: String; var content: String }
    var fluent: [M]
    var literal: [M]
    var titles: [M]
  }

  @Test("与 TS 版 buildMessages / buildTitleMessages 逐字相同")
  func matchesTS() throws {
    let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Golden/prompts/s0-probe.json")
    let g = try JSONDecoder().decode(Golden.self, from: Data(contentsOf: url))
    let items = [PromptItem(id: "b0", text: "See <a data-i=\"0\">this</a> \"quote\" \\ back\nslash\ttab \u{01} / 中文 👋"), PromptItem(id: "b1", text: "Second")]
    let pairs: [([ChatMessage], [Golden.M])] = [
      (Prompt.messages(style: .fluent, title: "A \"Title\" / 标题", prevContext: "Prev text", items: items), g.fluent),
      (Prompt.messages(style: .literal, title: "T", prevContext: nil, items: items), g.literal),
      (Prompt.titleMessages(style: .fluent, items: items), g.titles)
    ]
    for (mine, theirs) in pairs {
      #expect(mine.map(\.role.rawValue) == theirs.map(\.role))
      #expect(mine.map(\.content) == theirs.map(\.content))
    }
  }
}
