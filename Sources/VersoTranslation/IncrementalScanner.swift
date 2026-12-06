// 增量扫描流式生成的 {"translations":[{"id":"b0","text":"..."}, ...]}（移植自 deepseek.ts 的 IncrementalTranslationsScanner）。
// 按 UTF-8 字节扫描：JSON 的结构字符都是 ASCII，多字节字符的任何字节都不会被误认成 " \ { } [ ]。
// 与 TS 版一样，inString / objDepth / objStart 每次 feed 都从 scanPos（上一个闭合元素之后）重新开始。

import Foundation

public struct IncrementalScanner: Sendable {
  private var arrayContentStart = -1
  private var scanPos = 0
  private var emitted = Set<String>()

  public init() {}

  private static let key = Array(#""translations""#.utf8)

  /// buffer：到目前为止收到的全部内容字节（只增不减）。返回本次新闭合的元素。
  public mutating func feed(_ buffer: [UInt8]) -> [(id: String, text: String)] {
    var out: [(id: String, text: String)] = []
    if arrayContentStart == -1 {
      guard let keyIdx = Self.indexOf(Self.key, in: buffer, from: 0),
        let bracket = buffer[(keyIdx + Self.key.count)...].firstIndex(of: UInt8(ascii: "["))
      else { return out }
      arrayContentStart = bracket + 1
      scanPos = arrayContentStart
    }

    var inString = false, escaped = false
    var objDepth = 0, objStart = -1
    var i = scanPos
    while i < buffer.count {
      let ch = buffer[i]
      if inString {
        if escaped { escaped = false } else if ch == 0x5C { escaped = true } else if ch == 0x22 { inString = false }
        i += 1
        continue
      }
      switch ch {
      case 0x22: inString = true
      case 0x7B:  // {
        if objDepth == 0 { objStart = i }
        objDepth += 1
      case 0x7D where objDepth > 0:  // }
        objDepth -= 1
        if objDepth == 0, objStart != -1 {
          let raw = Data(buffer[objStart...i])
          scanPos = i + 1
          objStart = -1
          if let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
            let id = obj["id"] as? String, let text = obj["text"] as? String
          {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty, !emitted.contains(id) {
              emitted.insert(id)
              out.append((id, t))
            }
          }
        }
      case 0x5D where objDepth == 0:  // ]
        scanPos = i + 1
        return out
      default: break
      }
      i += 1
    }
    return out
  }

  private static func indexOf(_ needle: [UInt8], in hay: [UInt8], from: Int) -> Int? {
    guard needle.count <= hay.count else { return nil }
    var i = from
    while i <= hay.count - needle.count {
      if hay[i] == needle[0], Array(hay[i..<i + needle.count]) == needle { return i }
      i += 1
    }
    return nil
  }
}
