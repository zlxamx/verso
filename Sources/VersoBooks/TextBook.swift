// TXT → 章：按「第几章」这类标题分，找不到就按长度分。

import Foundation
import VersoModels
import VersoStorage

struct TextSource: Codable, Equatable, Sendable {
  /// 行号，左闭右开
  var from: Int
  var to: Int
  /// 按标题分的：标题行画成标题。按长度分的不画，免得把正文里的「第一章」当成标题
  var heads: Bool
}

struct TextBook: Sendable {
  let lines: [Substring]
  /// 每行宽度差不多、靠空行分段的（多为英文公版书）：段内的换行不是分段
  let wrapped: Bool

  static let sizeLimit = 60 << 20
  static let sliceChars = 6_000

  init(_ text: String) {
    lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    let used = lines.prefix(4_000)
    var pairs = 0, full = 0, blank = 0, long = 0
    var last = 0
    for l in used {
      let n = l.utf8.count
      if l.allSatisfy(\.isWhitespace) { blank += 1 } else {
        if last > 0 { pairs += 1 }
        if (50...80).contains(n) { full += 1 }
        if n > 100 { long += 1 }
      }
      last = l.allSatisfy(\.isWhitespace) ? 0 : n
    }
    let solid = used.count - blank
    wrapped = solid > 20 && blank * 20 > solid && pairs * 2 > solid && full * 2 > solid && long * 50 < solid
  }

  private enum Rank { case part, chapter, section }

  /// 标题单独占一行、不长、不像一句话
  private static func rank(_ line: Substring) -> Rank? {
    let s = line.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{3000}\u{feff}")))
    guard !s.isEmpty, s.utf16.count <= 40, let last = s.last, !"。，；：、,;…”".contains(last) else { return nil }
    if s.firstMatch(of: /^第\s?[0-9０-９零〇○一二三四五六七八九十百千两]{1,9}\s?[部卷编編篇集](\s|　|：|:|$)/) != nil { return .part }
    if s.firstMatch(of: /^(卷[0-9０-９零一二三四五六七八九十百]{1,4})(\s|　|：|:|$)/) != nil { return .part }
    if s.firstMatch(of: /^第\s?[0-9０-９零〇○一二三四五六七八九十百千两]{1,9}\s?[章回话話]/) != nil { return .chapter }
    if s.firstMatch(of: /^(楔子|引子|序章|序幕|序言|自序|前言|后记|後記|尾声|尾聲|终章|終章|番外|附录|附錄)([\s　：:0-9０-９一二三四五六七八九十]|$)/) != nil { return .chapter }
    if s.wholeMatch(of: /(?i:part|volume|book)\s+(?i:[ivxlc]+|[0-9]+|one|two|three|four|five|six|seven|eight|nine|ten)\b.{0,30}/) != nil { return .part }
    if s.wholeMatch(of: /(?i:chapter)\s+(?i:[ivxlc]+|[0-9]+|[a-z]+(-[a-z]+)?)\b.{0,30}|(?i:prologue|epilogue|preface|introduction|afterword)\.?/) != nil { return .chapter }
    if s.firstMatch(of: /^第\s?[0-9０-９零〇○一二三四五六七八九十百千两]{1,9}\s?[节節](\s|　|：|:|$)/) != nil { return .section }
    return nil
  }

  static func clean(_ line: Substring) -> String {
    line.split { $0.isWhitespace || $0 == "\u{3000}" }.joined(separator: " ")
  }

  func build() throws(VersoError) -> BookStructure {
    var counts = [TextCount()]
    counts.reserveCapacity(lines.count + 1)
    for l in lines { counts.append(counts[counts.count - 1] + TextCount(String(l))) }
    guard counts[lines.count].chars > 0 else { throw VersoError(.validation, "这本书是空的，没有可以读的内容。") }

    var heads = lines.indices.compactMap { i in Self.rank(lines[i]).map { (line: i, rank: $0, title: Self.clean(lines[i])) } }
    // 只有「节」没有「章」时，节就是章；都有时，节不单独分
    let hasChapter = heads.contains { $0.rank == .chapter && $0.title.first == "第" || $0.title.lowercased().hasPrefix("chapter") }
    heads = heads.compactMap { h in h.rank != .section ? h : hasChapter ? nil : (h.line, .chapter, h.title) }
    // 书前面抄的一份目录：下面没有正文，后面还会再出现一次同样的标题
    var later: [String: Int] = [:]
    for (k, h) in heads.enumerated() { later[h.title] = k }
    heads = heads.enumerated().filter { k, h in
      let end = k + 1 < heads.count ? heads[k + 1].line : lines.count
      return counts[end].chars > counts[h.line + 1].chars || later[h.title] == k
    }.map(\.element)

    if heads.count(where: { $0.rank == .chapter }) >= 2 { return byHeadings(heads.map { ($0.line, $0.rank == .part, $0.title) }, counts) }
    return byLength(counts)
  }

  private func byHeadings(_ heads: [(line: Int, isPart: Bool, title: String)], _ counts: [TextCount]) -> BookStructure {
    var out = BookStructure(split: .headings)
    // 开头到第一个标题之前
    if counts[heads[0].line].chars > 0 { add(&out, "开头", 0, heads[0].line, counts, level: 0) }
    // 出现过「第一卷」之后的章才缩进一级
    var inPart = false
    var parts: [(line: Int, title: String)] = []
    for (k, h) in heads.enumerated() {
      let end = k + 1 < heads.count ? heads[k + 1].line : lines.count
      // 「第一部」下面紧跟着第一章：并进第一章
      if h.isPart, k + 1 < heads.count, counts[end].chars - counts[h.line + 1].chars < 200 {
        parts.append((h.line, h.title))
        continue
      }
      for p in parts { out.toc.append(.init(level: 0, title: p.title, chapter: out.chapters.count, anchor: nil, isPart: true)) }
      if !parts.isEmpty || h.isPart { inPart = true }
      add(&out, h.title, parts.first?.line ?? h.line, end, counts, level: inPart && !h.isPart ? 1 : 0)
      parts = []
    }
    return out
  }

  private func byLength(_ counts: [TextCount]) -> BookStructure {
    var out = BookStructure(split: .length)
    var from = 0
    for i in lines.indices {
      let n = counts[i + 1].chars - counts[from].chars
      let rest = counts[lines.count].chars - counts[i + 1].chars
      // 不把一段拆开；最后剩一点点的并进前一段
      let boundary = !wrapped || lines[i].allSatisfy(\.isWhitespace)
      if n >= Self.sliceChars, boundary, rest >= Self.sliceChars / 3 {
        add(&out, "第 \(out.chapters.count + 1) 段", from, i + 1, counts, level: 0)
        from = i + 1
      }
    }
    add(&out, "第 \(out.chapters.count + 1) 段", from, lines.count, counts, level: 0)
    return out
  }

  private func add(_ out: inout BookStructure, _ title: String, _ from: Int, _ to: Int, _ counts: [TextCount], level: Int) {
    let c = counts[to] - counts[from]
    out.toc.append(.init(level: level, title: title, chapter: out.chapters.count, anchor: nil, isPart: false))
    out.chapters.append(.init(title: title, source: "{\"from\":\(from),\"to\":\(to),\"heads\":\(out.split == .headings)}", charCount: c.chars, wordCount: c.words, linear: true))
  }

  /// 标题行写成 h2，其余一行一段（wrapped 时空行分段）
  func html(_ s: TextSource) -> String {
    var out = "", para: [String] = []
    func flush() {
      guard !para.isEmpty else { return }
      out += "<p>\(MarkupScanner.escape(Self.join(para)))</p>"
      para = []
    }
    for i in max(0, s.from)..<min(lines.count, max(s.from, s.to)) {
      let text = Self.clean(lines[i])
      if text.isEmpty {
        flush()
      } else if s.heads, let r = Self.rank(lines[i]) {
        flush()
        let tag = r == .part ? "h1" : r == .chapter ? "h2" : "h3"
        out += "<\(tag)>\(MarkupScanner.escape(text))</\(tag)>"
      } else {
        para.append(text)
        if !wrapped { flush() }
      }
    }
    flush()
    return out
  }

  /// 拼回被折断的行：西文之间补空格，中文不补
  private static func join(_ rows: [String]) -> String {
    rows.reduce("") { out, row in
      guard let a = out.unicodeScalars.last, let b = row.unicodeScalars.first else { return out + row }
      return a.value < 0x2e80 || b.value < 0x2e80 ? out + " " + row : out + row
    }
  }

  /// 书名、作者：先看文件名（《书名》作者：某某），再看开头几行
  static func metadata(fileName: String, lines: [Substring]) -> (title: String, author: String) {
    let base = (fileName as NSString).deletingPathExtension.trimmingCharacters(in: .whitespaces)
    var title = base, author = ""
    if let m = base.firstMatch(of: /《(.+?)》/) { title = String(m.1) }
    if let m = base.firstMatch(of: /作者\s*[:：]?\s*([^\s()（）\[\]【】]+)/) {
      author = String(m.1)
      if title == base { title = base[..<m.range.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: " _-—（([【")) }
    }
    for l in lines.prefix(30) where author.isEmpty {
      if let m = clean(l).wholeMatch(of: /(?:作者\s*[:：]|(?i:Author:))\s*(.{1,40})/) { author = String(m.1) }
    }
    return (title.isEmpty ? base : title, author)
  }
}
