// EPUB → 章和目录；按记下的起止位置取某一章。
// 章不重叠、连起来就是全书：目录里算「章」的条目是切开的地方，两个切口之间不管是半个文件还是好几个文件都归前一章。

import Foundation
import VersoModels
import VersoStorage

/// 一章在原文件里的位置：依次由这些片段拼成。存进 book_chapters.source，以后改分章规则也不影响已导入的书
struct EPUBSource: Codable, Equatable, Sendable {
  /// 从哪切开。都为 nil = 文件的开头 / 结尾
  struct Mark: Codable, Hashable, Sendable {
    var id: String?
    /// 第几个标题
    var h: Int?
    /// 第几个最外层块
    var b: Int?
  }
  struct Part: Codable, Equatable, Sendable {
    /// spine 序号
    var f: Int
    var from: Mark?
    var to: Mark?
  }
  var parts: [Part]
}

extension BookMarkup {
  /// 切口对应的记号下标；找不到时 nil
  func position(_ m: EPUBSource.Mark?) -> Int? {
    guard let m else { return nil }
    if let id = m.id { return ids[id].map(cut) }
    if let h = m.h { return headings.indices.contains(h) ? cut(headings[h]) : nil }
    if let b = m.b { return blocks.indices.contains(b) ? blocks[b] : nil }
    return nil
  }
  func range(_ p: EPUBSource.Part) -> Range<Int> {
    let lo = position(p.from) ?? 0
    return lo..<max(lo, position(p.to) ?? tokens.count)
  }
}

struct EPUBBook: Sendable {
  let package: EPUBPackage

  init(_ data: Data) throws(VersoError) { package = try EPUBPackage(data) }

  func markup(_ file: Int) throws(VersoError) -> BookMarkup {
    guard package.spine.indices.contains(file), let d = try package.zip.read(package.spine[file].path, limit: ZipArchive.Limit.text) else {
      throw VersoError(.validation, "书里缺了这一部分。", detail: "spine \(file)")
    }
    return BookMarkup(d)
  }

  /// 一个文件用到的样式合在一起；读不到的跳过
  private func style(_ m: BookMarkup, _ file: Int) -> BookStyleSheet {
    BookStyleSheet(m.sheets.prefix(32).compactMap { s in
      switch s {
      case .text(let css): return css
      case .link(let href):
        guard let path = BookPath.resolve(href, from: package.spine[file].path)?.path, let d = try? package.zip.read(path, limit: Self.styleLimit) else { return nil }
        return String(decoding: d, as: UTF8.self)
      }
    })
  }
  private static let styleLimit = 2 << 20

  func context(_ file: Int, bookId: Int64, style: BookStyleSheet? = nil) -> BookMarkup.Context {
    BookMarkup.Context(
      file: file, path: package.spine[file].path,
      image: { p in package.imagePath(p).map { BookImageURL.make(bookId: bookId, path: $0) } },
      spine: { package.spineIndex($0) }, style: style)
  }

  func html(_ s: EPUBSource, bookId: Int64) throws(VersoError) -> String {
    var out = ""
    for p in s.parts {
      let m = try markup(p.f)
      // 指向整个文件的链接要有地方落脚
      if p.from == nil { out += "<a data-verso-anchor=\"\(BookLink.anchor(file: p.f, ""))\"></a>" }
      out += m.html(m.range(p), context(p.f, bookId: bookId, style: style(m, p.f)))
    }
    return out
  }

  /// 书内链接落在哪一章；(章的下标, 章内锚点)
  func resolve(_ link: BookLink, in sources: [EPUBSource]) throws(VersoError) -> (chapter: Int, anchor: String?)? {
    let candidates = sources.enumerated().flatMap { i, s in s.parts.filter { $0.f == link.file }.map { (i, $0) } }
    guard let first = candidates.first else { return nil }
    let m = try markup(link.file)
    guard let id = link.fragment, let token = m.ids[id] else {
      return (first.0, sources[first.0].parts[0].f == link.file ? nil : BookLink.anchor(file: link.file, ""))
    }
    for (i, p) in candidates {
      let r = m.range(p)
      guard r.contains(token) else { continue }
      let atStart = p == sources[i].parts[0] && !m.hasContent(r.lowerBound..<token)
      return (i, atStart ? nil : BookLink.anchor(file: link.file, id))
    }
    return nil
  }

  static let noteLimit = 2_000

  func footnote(_ link: BookLink, bookId: Int64) throws(VersoError) -> String? {
    guard let id = link.fragment, package.spine.indices.contains(link.file) else { return nil }
    let m = try markup(link.file)
    guard let token = m.ids[id] else { return nil }
    let r = m.noteBlock(token)
    let chars = m.count(r).chars
    guard chars > 0, chars <= Self.noteLimit else { return nil }
    return m.html(r, context(link.file, bookId: bookId))
  }
}

// MARK: - 分章

/// 分章的结果；章的 source 都已编码好
struct BookStructure: Sendable {
  var chapters: [NewBook.Chapter] = []
  var toc: [NewBook.Toc] = []
  var split: BookSplit
  var warnings: [String] = []
}

struct EPUBStructureBuilder {
  /// 一个切口到下一个切口
  private struct Piece {
    var file: Int
    var mark: EPUBSource.Mark?
    var token: Int
    var count: TextCount
    var hasContent: Bool
    var heading: String
    /// 目录里有「注释」时才算
    var notes = BookMarkup.NoteShare()
  }
  private struct Entry {
    var level: Int
    var title: String
    var file: Int
    var fragment: String?
    var piece = -1
    var isPart = false
    /// 自己是一章的开头
    var startsChapter = false
  }
  private struct Unit {
    var pieces: [Int]
    var title: String
    var count = TextCount()
    var linear = true
  }

  let book: EPUBBook
  private var warnings: [String]

  /// 全部正文解开后最多这么大
  static let totalText = 96 << 20
  /// 没有目录时，一个文件超过这么多字才在里面再分
  static let longFile = 40_000
  static let sliceChars = 8_000

  init(_ book: EPUBBook) {
    self.book = book
    warnings = book.package.warnings
  }

  static func isPartTitle(_ s: String) -> Bool {
    s.firstMatch(of: /^(第[^章回节節\s]{1,9}[部卷编編篇集辑輯]|[上中下][部卷编篇]|卷[^\s]{1,4}(\s|$)|(?i:part|volume)\b|(?i:book)\s+\w+$)/) != nil
  }
  static func isChapterTitle(_ s: String) -> Bool {
    s.firstMatch(of: /^(第.{1,9}[章回节節话話]|(?i:chapter)\b|[0-9]{1,3}[\s.、:：])/) != nil
  }
  static func isNotesTitle(_ s: String) -> Bool {
    let words = s.split(whereSeparator: \.isWhitespace)
    return words.joined().wholeMatch(of: /(全书|本书|书末|书后|各章|章节)?(注释|註釋|尾注|尾註|脚注|脚註|腳註|注解|註解|附注|附註)/) != nil
      || words.joined(separator: " ").wholeMatch(of: /(?i:(chapter )?notes|foot ?notes|end ?notes)/) != nil
  }

  mutating func build() throws(VersoError) -> BookStructure {
    var entries = resolveToc()
    // 目录只有一两行、却有好几个文件的，等于没有目录
    var split = BookSplit.toc
    let files = book.package.spine.indices.filter { f in !book.package.spine[f].isNav || entries.contains { $0.file == f } }
    let targeted = Set(entries.map(\.file))

    // 逐个文件读：切口、各段字数。读完就丢，内存里不留全书
    var pieces: [Piece] = []
    var extras: [Int] = []
    var budget = Self.totalText, lostImages = 0, vanished = 0
    let useToc = Set(entries.map { [String($0.file), $0.fragment ?? ""] }).count >= 2
    if !useToc {
      entries = []
      split = .files
    }
    let notesFrom = entries.filter { Self.isNotesTitle($0.title) }.map(\.file).min() ?? .max
    let byFile = Dictionary(grouping: entries.indices, by: { entries[$0].file })
    var fallback: [(piece: Int, title: String)] = []
    for f in files {
      if Task.isCancelled { throw VersoError(.cancelled, "已取消。") }
      budget -= book.package.zip.find(book.package.spine[f].path)?.size ?? 0
      guard budget >= 0 else { throw VersoError(.validation, "书的正文太大，无法导入。", detail: "text > \(Self.totalText)") }
      let m = try book.markup(f)
      let ctx = book.context(f, bookId: 0)
      for t in m.tokens where t.kind == .open && t.name == "img" {
        if t.attrs["src"].flatMap({ BookPath.resolve($0, from: ctx.path) }).flatMap({ ctx.image($0.path) }) == nil { lostImages += 1 }
      }
      let heading = m.headings.first.map(m.heading) ?? ""
      let title = heading.isEmpty ? m.title : heading

      var cuts: [(token: Int, mark: EPUBSource.Mark?)] = [(0, nil)]
      if useToc {
        for i in byFile[f] ?? [] {
          guard let id = entries[i].fragment else { continue }
          guard let at = m.position(.init(id: id)) else {
            vanished += 1
            entries[i].fragment = nil
            continue
          }
          cuts.append((at, .init(id: id)))
        }
      } else {
        cuts += Self.innerCuts(m)
      }
      cuts.sort { $0.token < $1.token }
      let base = pieces.count
      var kept: [(token: Int, mark: EPUBSource.Mark?)] = []
      for c in cuts where kept.last?.token != c.token { kept.append(c) }
      var nextHeading = 0
      for (k, c) in kept.enumerated() {
        let r = c.token..<(k + 1 < kept.count ? kept[k + 1].token : m.tokens.count)
        while nextHeading < m.headings.count, m.headings[nextHeading] < r.lowerBound { nextHeading += 1 }
        let h = nextHeading < m.headings.count && r.contains(m.headings[nextHeading]) ? m.heading(m.headings[nextHeading]) : ""
        pieces.append(Piece(file: f, mark: c.mark, token: c.token, count: m.count(r), hasContent: m.hasContent(r), heading: h, notes: f >= notesFrom ? m.noteShare(r) : .init()))
      }
      if useToc {
        for i in byFile[f] ?? [] {
          let at = entries[i].fragment.flatMap { m.position(.init(id: $0)) } ?? 0
          entries[i].piece = base + (kept.lastIndex { $0.token <= at } ?? 0)
        }
      }
      let untargeted = !targeted.contains(f) || !useToc
      if untargeted, !book.package.spine[f].linear || Self.isNotesTitle(title) {
        extras.append(f)
      } else if !useToc {
        for k in kept.indices {
          let h = pieces[base + k].heading
          fallback.append((base + k, h.isEmpty && k == 0 ? "" : h))
        }
      }
    }
    // 全是附属内容的书（少见）：都当正文
    if extras.count == files.count { extras = [] }
    if vanished > 0 { warnings.append("目录里有 \(vanished) 处位置找不到，已指到所在文件的开头。") }
    if lostImages > 0 { warnings.append("有 \(lostImages) 张图片不在书里，不会显示。") }

    let extraSet = Set(extras)
    let main = pieces.indices.filter { !extraSet.contains(pieces[$0].file) }
    var starts: [Int: String] = [:]
    // 「第一部」这种短短的分组页：并进它后面的一章
    var leads = Set<Int>()
    // 目录里列着的书末注释：照样列着、能打开，但不算正文
    var noteStarts = Set<Int>()
    if useToc {
      noteStarts = classify(&entries, pieces)
      for e in entries {
        if e.startsChapter { starts[e.piece] = starts[e.piece] ?? e.title } else if e.isPart { leads.insert(e.piece) }
      }
      leads.subtract(starts.keys)
    } else {
      starts = Self.fallbackStarts(fallback, pieces)
    }

    var units: [Unit] = []
    for p in main {
      if let title = starts[p] ?? (leads.contains(p) ? "" : nil) {
        units.append(Unit(pieces: [], title: title, linear: !noteStarts.contains(p)))
      } else if units.isEmpty {
        units.append(Unit(pieces: [], title: useToc ? "开头" : ""))
      }
      units[units.count - 1].pieces.append(p)
      units[units.count - 1].count = units[units.count - 1].count + pieces[p].count
    }
    // 空的和分组页并进后一章；只有封面图的第一页去掉（封面在书架上）。整本都是图的书一页也不去
    let hasText = units.contains { $0.count.chars > 0 }
    var merged: [Unit] = []
    var carry: Unit?
    for (i, var u) in units.enumerated() {
      let content = u.pieces.contains { pieces[$0].hasContent }
      let lead = u.title.isEmpty && useToc
      if i == 0, u.count.chars == 0, hasText, !lead { continue }
      if let c = carry {
        u.pieces = c.pieces + u.pieces
        u.count = c.count + u.count
        carry = nil
      }
      if (!content || lead) && i < units.count - 1 { carry = u } else { merged.append(u) }
    }
    if let last = merged.last, !last.pieces.contains(where: { pieces[$0].hasContent }), merged.count > 1 { merged.removeLast() }
    // 附属内容排在正文后面。全书只剩注释（少见）时都当正文
    if merged.contains(where: { u in u.linear && u.pieces.contains { pieces[$0].hasContent } }) {
      merged = merged.filter(\.linear) + merged.filter { !$0.linear }
    } else {
      for i in merged.indices { merged[i].linear = true }
    }
    for f in extras {
      let mine = pieces.indices.filter { pieces[$0].file == f }
      guard mine.contains(where: { pieces[$0].hasContent }) else { continue }
      let h = mine.lazy.map { pieces[$0].heading }.first { !$0.isEmpty } ?? "附录"
      merged.append(Unit(pieces: mine, title: h, count: mine.reduce(TextCount()) { $0 + pieces[$1].count }, linear: false))
    }
    guard merged.contains(where: { u in u.linear && u.pieces.contains { pieces[$0].hasContent } }) else {
      throw VersoError(.validation, "这本书是空的，没有可以读的内容。")
    }
    return assemble(merged, entries, pieces, split)
  }

  /// 目录条目 → spine 里的文件。没有链接的分组标题用它下面第一个有链接的
  private mutating func resolveToc() -> [Entry] {
    let toc = book.package.toc
    var out: [Entry] = []
    var lost = 0
    for (i, t) in toc.enumerated() {
      var target = t.target.flatMap { t in book.package.spineIndex(t.path).map { ($0, t.fragment) } }
      if target == nil {
        for next in toc[(i + 1)...].prefix(100) {
          guard next.level > t.level else { break }
          if let n = next.target, let f = book.package.spineIndex(n.path) {
            target = (f, n.fragment)
            break
          }
        }
      }
      guard let (file, fragment) = target else {
        lost += 1
        continue
      }
      out.append(Entry(level: t.level, title: t.title.isEmpty ? "无标题" : t.title, file: file, fragment: fragment))
    }
    if lost > 0 { warnings.append("目录里有 \(lost) 条指向书里没有的内容，已去掉。") }
    return out
  }

  /// 目录可以有好几级：哪些是「章」，哪些只是分组或小节。返回书末注释从哪几个切口开始
  private func classify(_ entries: inout [Entry], _ pieces: [Piece]) -> Set<Int> {
    var noteStarts = Set<Int>()
    // 某个条目自己的内容 = 到下一个切口为止；含下级 = 到同级下一条为止
    var sums = [0]
    for p in pieces { sums.append(sums[sums.count - 1] + p.count.chars) }
    func chars(_ from: Int, _ to: Int) -> Int { from < to ? sums[to] - sums[from] : 0 }
    let sorted = Set(entries.map(\.piece)).sorted()
    let after = Dictionary(uniqueKeysWithValues: zip(sorted, sorted.dropFirst() + [pieces.count]))
    func own(_ p: Int) -> Int { chars(p, after[p] ?? pieces.count) }

    var i = 0
    while i < entries.count {
      let e = entries[i]
      var end = i + 1
      while end < entries.count, entries[end].level > e.level { end += 1 }
      // 名字叫「注释」、内容也多半是一条条注释，才算附属内容；下面按章分的小节都归它
      if Self.isNotesTitle(e.title), !entries[..<i].contains(where: { $0.piece == e.piece && !$0.isPart }) {
        let outside = (entries[..<i] + entries[end...]).lazy.map(\.piece).filter { $0 > e.piece }.min() ?? pieces.count
        if pieces[e.piece..<outside].reduce(BookMarkup.NoteShare(), { $0 + $1.notes }).mostlyNotes {
          noteStarts.insert(e.piece)
          entries[i].startsChapter = true
          i = end
          continue
        }
      }
      let children = entries[(i + 1)..<end].filter { $0.level == entries[i + 1].level }
      let part: Bool
      if children.isEmpty {
        // 目录被拍平、「第一部」和「第一章」并列的书
        part = Self.isPartTitle(e.title) && own(e.piece) < 200
      } else if Self.isPartTitle(e.title) {
        part = true
      } else if i == 0, end == entries.count, children.count > 1 {
        // 整个目录套在书名下面
        part = true
      } else if Self.isChapterTitle(e.title) {
        part = false
      } else {
        let apart = children.allSatisfy { $0.file != e.file } || children.first?.piece == e.piece && Set(children.map(\.file)).count == children.count
        let whole = chars(e.piece, end < entries.count ? entries[end].piece : pieces.count)
        part = apart && children.count > 1 && own(e.piece) < 200 || whole > 60_000 && children.count >= 5
      }
      if part {
        entries[i].isPart = true
        // 分组自己有像样的内容（卷首语）时，也单独成一章
        if own(e.piece) >= 200, children.first?.piece != e.piece {
          entries[i].startsChapter = true
          entries[i].isPart = false
        }
        i += 1
      } else {
        entries[i].startsChapter = true
        i = end
      }
    }
    return noteStarts
  }

  /// 没有目录：大文件里按标题切，没有标题按长度切
  private static func innerCuts(_ m: BookMarkup) -> [(token: Int, mark: EPUBSource.Mark?)] {
    guard m.count(0..<m.tokens.count).chars > longFile else { return [] }
    for level in ["h1", "h2", "h3"] {
      let hits = m.headings.indices.filter { m.tokens[m.headings[$0]].name == level }
      if hits.count >= 2 { return hits.map { (m.cut(m.headings[$0]), .init(h: $0)) } }
    }
    var out: [(token: Int, mark: EPUBSource.Mark?)] = [], last = 0
    for (n, b) in m.blocks.enumerated() where m.count(last..<b).chars >= sliceChars {
      out.append((b, .init(b: n)))
      last = b
    }
    return out
  }

  /// 有标题的开新的一章；没标题的接在前一章后面，前一章太长时另起
  private static func fallbackStarts(_ list: [(piece: Int, title: String)], _ pieces: [Piece]) -> [Int: String] {
    var out: [Int: String] = [:]
    var running = 0
    for (p, title) in list {
      let n = pieces[p].count.chars
      if !title.isEmpty || running + n > sliceChars * 2 || (running == 0 && n > 0) {
        out[p] = title
        running = n
      } else {
        running += n
      }
    }
    return out
  }

  private func assemble(_ units: [Unit], _ entries: [Entry], _ pieces: [Piece], _ split: BookSplit) -> BookStructure {
    var out = BookStructure(split: split, warnings: warnings)
    var unitOf: [Int: Int] = [:]
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    for (i, u) in units.enumerated() {
      var parts: [EPUBSource.Part] = []
      for p in u.pieces {
        unitOf[p] = i
        let end = pieces.indices.contains(p + 1) && pieces[p + 1].file == pieces[p].file ? pieces[p + 1].mark : nil
        if let last = parts.last, last.f == pieces[p].file {
          parts[parts.count - 1].to = end
        } else {
          parts.append(.init(f: pieces[p].file, from: pieces[p].mark, to: end))
        }
      }
      let json = (try? encoder.encode(EPUBSource(parts: parts))).map { String(decoding: $0, as: UTF8.self) } ?? ""
      out.chapters.append(
        NewBook.Chapter(
          title: u.title.isEmpty ? u.pieces.lazy.map { pieces[$0].heading }.first { !$0.isEmpty } ?? "第 \(i + 1) 节" : u.title, source: json, charCount: u.count.chars, wordCount: u.count.words, linear: u.linear))
    }
    if entries.isEmpty {
      out.toc = out.chapters.enumerated().filter(\.element.linear).map { .init(level: 0, title: $1.title, chapter: $0, anchor: nil, isPart: false) }
      return out
    }
    if units[0].title == "开头", !entries.contains(where: { unitOf[$0.piece] == 0 }) {
      out.toc.append(.init(level: 0, title: "开头", chapter: 0, anchor: nil, isPart: false))
    }
    for e in entries {
      guard let unit = unitOf[e.piece] else { continue }
      let atStart = e.piece == units[unit].pieces[0] || e.startsChapter || e.isPart
      out.toc.append(
        .init(
          level: e.level, title: e.title, chapter: unit, anchor: atStart ? nil : BookLink.anchor(file: e.file, e.fragment ?? ""),
          isPart: e.isPart))
    }
    return out
  }
}
