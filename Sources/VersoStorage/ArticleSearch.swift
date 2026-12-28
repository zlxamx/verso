// 文章搜索：在标题、译文标题、作者、摘要、正文、译文里找。空白分开的几个词都要有，可以在不同的地方。
// 正文和译文是 HTML，直接 LIKE 会搜到标签名和网址，也搜不到被 <b> 拆开的词，所以注册一个 SQLite 函数只看文字。

import GRDB
import VersoModels
import Foundation

enum ArticleSearch {
  static func terms(_ query: String) -> [String] {
    query.split(whereSeparator: \.isWhitespace).map(String.init)
  }

  /// verso_has(文字, 词, 是不是 HTML)
  static let function = DatabaseFunction("verso_has", argumentCount: 3, pure: true) { values in
    guard let text = String.fromDatabaseValue(values[0]), let term = String.fromDatabaseValue(values[1]) else { return false }
    let needle = bytes(term, html: false)
    let hay = bytes(text, html: Int64.fromDatabaseValue(values[2]) == 1)
    return contains(hay, needle)
  }

  /// 每个词一组条件
  static func condition(_ terms: [String]) -> (sql: String, args: [any DatabaseValueConvertible]) {
    let one = """
      (verso_has(a.title, ?, 0) OR verso_has(a.title_zh, ?, 0) OR verso_has(a.author, ?, 0) OR verso_has(a.snippet, ?, 0)
        OR EXISTS (SELECT 1 FROM article_bodies b WHERE b.article_id = a.id AND verso_has(b.content_html, ?, 1))
        OR EXISTS (SELECT 1 FROM translations t WHERE t.article_id = a.id AND verso_has(t.translated_html, ?, 1)))
      """
    return (terms.map { _ in one }.joined(separator: " AND "), terms.flatMap { Array(repeating: $0, count: 6) })
  }

  /// 标题里看不出为什么搜到时，摘要换成命中的那一句
  static func context(_ db: Database, _ item: ArticleListItem, _ terms: [String]) throws -> String? {
    let title = bytes(item.title + "\n" + (item.titleZh ?? ""), html: false)
    guard let term = terms.first(where: { !contains(title, bytes($0, html: false)) }) else { return nil }
    if let body = try String.fetchOne(db, sql: "SELECT content_html FROM article_bodies WHERE article_id = ?", arguments: [item.id]),
      let s = excerpt(body, term)
    {
      return s
    }
    let zh = try String.fetchCursor(db, sql: "SELECT translated_html FROM translations WHERE article_id = ?", arguments: [item.id])
    while let html = try zh.next() { if let s = excerpt(html, term) { return s } }
    return nil
  }

  /// 列表里摘要只有一行，命中的词要靠前
  static func excerpt(_ html: String, _ term: String) -> String? {
    let text = String(decoding: bytes(html, html: true, lower: false), as: UTF8.self).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    let word = String(decoding: bytes(term, html: false, lower: false), as: UTF8.self)
    guard let hit = text.range(of: word, options: [.caseInsensitive, .literal]) else { return nil }
    let from = text.index(hit.lowerBound, offsetBy: -12, limitedBy: text.startIndex) ?? text.startIndex
    let to = text.index(hit.upperBound, offsetBy: 120, limitedBy: text.endIndex) ?? text.endIndex
    return (from > text.startIndex ? "…" : "") + text[from..<to] + (to < text.endIndex ? "…" : "")
  }

  // MARK: - 只留看得见的文字

  /// 统一大小写（只管英文字母）和弯引号；和 reader-bridge.js 里查找的规则一致，搜到的打开后才标得出来
  static func bytes(_ s: String, html: Bool, lower: Bool = true) -> [UInt8] {
    var s = s
    return s.withUTF8 { visible($0, html: html, lower: lower) }
  }

  static func contains(_ hay: [UInt8], _ needle: [UInt8]) -> Bool {
    guard !needle.isEmpty, hay.count >= needle.count else { return false }
    return hay.withUnsafeBytes { h in needle.withUnsafeBytes { n in memmem(h.baseAddress!, h.count, n.baseAddress!, n.count) != nil } }
  }

  /// 不隔开文字的标签；其余的（段落、换行、单元格）前后算一个空格
  private static let inline: Set<String> = [
    "a", "abbr", "b", "bdi", "bdo", "cite", "code", "del", "dfn", "em", "font", "i", "ins", "kbd", "mark", "q", "s", "small", "span", "strong",
    "sub", "sup", "time", "u", "var", "wbr",
  ]
  private static let entities: [String: String] = [
    "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "lsquo": "'", "rsquo": "'", "ldquo": "\"", "rdquo": "\"",
    "mdash": "—", "ndash": "–", "hellip": "…",
  ]

  private static func visible(_ p: UnsafeBufferPointer<UInt8>, html: Bool, lower: Bool) -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(p.count)
    let n = p.count
    var i = 0
    while i < n {
      let c = p[i]
      if html, c == 0x3C, i + 1 < n, isLetter(p[i + 1]) || p[i + 1] == 0x2F || p[i + 1] == 0x21 {
        i = skipTag(p, i, &out)
      } else if html, c == 0x26, let (text, next) = entity(p, i) {
        out += bytes(text, html: false, lower: lower)
        i = next
      } else if c == 0xE2, i + 2 < n, p[i + 1] == 0x80, (0x98...0x9D).contains(p[i + 2]) {
        // ‘’‚‛ “”
        out.append(p[i + 2] < 0x9C ? 0x27 : 0x22)
        i += 3
      } else if c == 0xC2, i + 1 < n, p[i + 1] == 0xA0 {
        out.append(0x20)
        i += 2
      } else {
        out.append(lower && c >= 0x41 && c <= 0x5A ? c + 32 : c)
        i += 1
      }
    }
    return out
  }

  private static func isLetter(_ c: UInt8) -> Bool { (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) }

  private static func find(_ p: UnsafeBufferPointer<UInt8>, _ s: StaticString, from i: Int) -> Int? {
    guard i < p.count, let hit = memmem(p.baseAddress! + i, p.count - i, s.utf8Start, s.utf8CodeUnitCount) else { return nil }
    return UnsafeRawPointer(p.baseAddress!).distance(to: UnsafeRawPointer(hit))
  }

  /// 从 < 跳到标签后面；script、style 连内容一起跳过
  private static func skipTag(_ p: UnsafeBufferPointer<UInt8>, _ start: Int, _ out: inout [UInt8]) -> Int {
    let n = p.count
    if start + 3 < n, p[start + 1] == 0x21, p[start + 2] == 0x2D, p[start + 3] == 0x2D { return find(p, "-->", from: start + 4).map { $0 + 3 } ?? n }
    let closing = p[start + 1] == 0x2F
    var i = start + (closing ? 2 : 1)
    let nameStart = i
    while i < n, isLetter(p[i]) || (0x30...0x39).contains(p[i]) { i += 1 }
    let name = String(decoding: p[nameStart..<i], as: UTF8.self).lowercased()
    var quote: UInt8 = 0
    while i < n {
      let c = p[i]
      if quote != 0 { if c == quote { quote = 0 } } else if c == 0x22 || c == 0x27 { quote = c } else if c == 0x3E { break }
      i += 1
    }
    i = min(n, i + 1)
    if !inline.contains(name) { out.append(0x20) }
    if !closing, name == "script" { return find(p, "</script", from: i) ?? n }
    if !closing, name == "style" { return find(p, "</style", from: i) ?? n }
    return i
  }

  private static func entity(_ p: UnsafeBufferPointer<UInt8>, _ start: Int) -> (String, Int)? {
    var i = start + 1
    while i < p.count, i - start <= 9, p[i] != 0x3B { i += 1 }
    guard i < p.count, p[i] == 0x3B, i > start + 1 else { return nil }
    let name = String(decoding: p[(start + 1)..<i], as: UTF8.self)
    if let s = entities[name] { return (s, i + 1) }
    guard name.hasPrefix("#") else { return nil }
    let hex = name.dropFirst().first == "x" || name.dropFirst().first == "X"
    guard let v = UInt32(name.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10), let u = Unicode.Scalar(v) else { return nil }
    return (String(Character(u)), i + 1)
  }
}
