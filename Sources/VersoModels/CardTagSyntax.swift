// 卡片正文里的 #标签（设计方案 §4.10，N6-01），规则同 Obsidian：
// - `#` 前面是行首或空白（`C#`、`网址#锚点`、`[[卡片#小节]]` 都不算），后面紧跟文字才算——`# 标题` 是 Markdown 标题；
// - 标签由字母（含中日韩文字）、数字、`_`、`-`、`/` 组成，遇到空白、标点、符号就结束；`/` 分层级（`#读书/认知科学`），末尾的 `/` 不算；
// - 纯数字（`#1`、`#2026/12`）不算：至少要有一个不是数字、不是 `/` 的字符；
// - 围栏代码块、行内代码、[[双链]] 里的不算（代码的判断与双链预览、导出同一套：CardMarkdown.fenceRun、CardLinkSyntax.codeSpans）。
// 比较不区分大小写（只折叠 ASCII，同 CardLinkSyntax.fold），显示用第一次出现的写法。
// 只有卡片正文有标签；摘录的想法里写 # 不当标签。存储层、界面层（预览、补全、搜索）都用这里的同一套规则，纯函数。

public import Foundation

public enum CardTagSyntax {
  /// 正文里的一处标签
  public struct Occurrence: Hashable, Sendable {
    /// `#标签` 在正文里的范围（含 #）
    public var range: Range<String.Index>
    /// 不含 # 的标签文字，原样写法
    public var name: String
  }

  /// 一个标签和用到它的卡片数（补全用）
  public struct Usage: Hashable, Sendable {
    public var name: String
    public var count: Int
    public init(name: String, count: Int) {
      self.name = name
      self.count = count
    }
  }

  /// 比较键：只折叠 ASCII 大小写
  public static func key(_ name: some StringProtocol) -> String { CardLinkSyntax.fold(name) }

  /// 标签里能用的字符
  static func isTagChar(_ ch: Character) -> Bool {
    ch.isLetter || ch.isNumber || ch == "_" || ch == "-" || ch == "/"
  }

  /// 不含 # 的标签文字是否成立：非空、不以 / 开头、只含标签字符、不是纯数字（至少一个字符不是十进制数字也不是 /）
  public static func isValidName(_ name: some StringProtocol) -> Bool {
    !name.isEmpty && name.first != "/" && name.allSatisfy(isTagChar) && name.contains { !(isDigit($0) || $0 == "/") }
  }

  /// 十进制数字（含全角）。汉字「一」「二」虽然有数值，但不算数字：`#一` 是标签
  static func isDigit(_ ch: Character) -> Bool {
    ch.unicodeScalars.allSatisfy { $0.properties.numericType == .decimal }
  }

  // MARK: - 解析

  /// 正文里的全部标签，按出现顺序（同一标签出现几次就有几处）。
  /// 按 UTF-8 字节跳到每个 #，只有真有像标签的 # 时才去找代码和双链的范围（解析全库正文是补全的主要开销）
  public static func occurrences(in text: String) -> [Occurrence] {
    let u = text.utf8
    guard var h = u.firstIndex(of: 0x23) else { return [] }
    var skip: [Range<String.Index>]?
    var out: [Occurrence] = []
    while true {
      var next = u.index(after: h)
      if let o = tag(at: h, in: text) {
        if skip == nil { skip = excludedRanges(in: text) }
        if skip?.contains(where: { $0.contains(h) }) == false { out.append(o) }
        next = o.range.upperBound
      }
      guard let n = u[next...].firstIndex(of: 0x23) else { break }
      h = n
    }
    return out
  }

  /// h 处的 # 起头的标签（不看代码和双链）：# 前面是开头或空白，后面是成立的标签文字
  static func tag(at h: String.Index, in text: String) -> Occurrence? {
    if h > text.startIndex, !text[text.index(before: h)].isWhitespace { return nil }
    let nameStart = text.utf8.index(after: h)
    var j = nameStart
    while j < text.endIndex, isTagChar(text[j]) { j = text.index(after: j) }
    var end = j
    while end > nameStart, text[text.index(before: end)] == "/" { end = text.index(before: end) }
    let name = text[nameStart..<end]
    return isValidName(name) ? Occurrence(range: h..<end, name: String(name)) : nil
  }

  /// 正文的标签：去重（不区分大小写，用第一次出现的写法），按第一次出现的顺序
  public static func tags(in body: String) -> [String] {
    var seen = Set<String>()
    return occurrences(in: body).compactMap { seen.insert(key($0.name)).inserted ? $0.name : nil }
  }

  /// 不算标签的地方：围栏代码块（整行，含围栏行）、行内代码、[[双链]]。按位置排好。
  /// 围栏规则同 CardMarkdown.fenceRun / rewriteLinksOutsideCode（行内代码按段落配对），这里按 UTF-8 字节判断行，不为每行建字符串
  static func excludedRanges(in text: String) -> [Range<String.Index>] {
    let u = text.utf8
    // 没有反引号、波浪线就没有代码，只剩 [[双链]]
    guard u.contains(0x60) || u.contains(0x7E) else {
      return u.contains(0x5B) ? text.matches(of: CardLinkSyntax.linkRegex()).map(\.range) : []
    }
    var out: [Range<String.Index>] = []
    var fence: (char: UInt8, count: Int)?
    var para: Range<String.Index>?
    func flushPara() {
      guard let r = para else { return }
      let p = text[r]
      out += CardLinkSyntax.codeSpans(in: p)
      if p.utf8.contains(0x5B) { out += p.matches(of: CardLinkSyntax.linkRegex()).map(\.range) }
      para = nil
    }
    func isBlank(_ s: Substring.UTF8View) -> Bool { s.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D } }
    var lineStart = u.startIndex
    while true {
      let nl = u[lineStart...].firstIndex(of: 0x0A) ?? u.endIndex
      // CRLF 在 Swift 里是一个字符：行尾取 \r 的位置，范围落在字符边界上
      var lineEnd = nl
      if nl < u.endIndex, nl > lineStart, u[u.index(before: nl)] == 0x0D { lineEnd = u.index(before: nl) }
      let line = u[lineStart..<lineEnd]
      if let f = fence {
        if let close = fenceRun(line), close.char == f.char, close.count >= f.count, isBlank(close.rest) { fence = nil }
        out.append(lineStart..<lineEnd)
      } else if let open = fenceRun(line), !(open.char == 0x60 && open.rest.contains(0x60)) {
        flushPara()
        fence = (open.char, open.count)
        out.append(lineStart..<lineEnd)
      } else if isBlank(line) {
        flushPara()
      } else {
        para = (para?.lowerBound ?? lineStart)..<lineEnd
      }
      guard nl < u.endIndex else { break }
      lineStart = u.index(after: nl)
    }
    flushPara()
    return out.sorted { $0.lowerBound < $1.lowerBound }
  }

  /// 围栏行（同 CardMarkdown.fenceRun）：最多 3 个空格缩进，然后 ≥3 个相同的 ` 或 ~；返回字符、个数和其后的字节
  static func fenceRun(_ line: Substring.UTF8View) -> (char: UInt8, count: Int, rest: Substring.UTF8View)? {
    var i = line.startIndex
    var spaces = 0
    while i < line.endIndex, line[i] == 0x20 {
      spaces += 1
      i = line.index(after: i)
    }
    guard spaces <= 3, i < line.endIndex, line[i] == 0x60 || line[i] == 0x7E else { return nil }
    let c = line[i]
    var n = 0
    while i < line.endIndex, line[i] == c {
      n += 1
      i = line.index(after: i)
    }
    return n >= 3 ? (c, n, line[i...]) : nil
  }

  // MARK: - 筛选

  /// 卡片的标签里有没有 filter：同名，或者是它的下级（`#读书` 匹配 `#读书/认知科学`）
  public static func matches(_ tags: [String], filter: String) -> Bool {
    let f = key(filter)
    return tags.contains { t in
      let k = key(t)
      return k == f || k.hasPrefix(f + "/")
    }
  }

  /// 搜索词拆成标签条件和普通词：整个词就是一个 #标签 的算标签条件，其余（含 `#1`、`#`、`#词,`）按普通文字搜
  public static func parseQuery(_ query: String) -> (tags: [String], text: String) {
    var tags: [String] = []
    var words: [String] = []
    for w in query.split(whereSeparator: \.isWhitespace) {
      let s = String(w)
      if let o = occurrences(in: s).first, o.range == s.startIndex..<s.endIndex {
        tags.append(o.name)
      } else {
        words.append(s)
      }
    }
    return (tags, words.joined(separator: " "))
  }

  /// 正文的标签同时满足所有标签条件
  public static func matchesAll(_ body: String, filters: [String]) -> Bool {
    guard !filters.isEmpty else { return true }
    let tags = tags(in: body)
    return filters.allSatisfy { matches(tags, filter: $0) }
  }

  // MARK: - 预览

  public static let scheme = "verso-tag"

  public static func url(_ name: String) -> URL {
    URL(string: "\(scheme):" + (name.addingPercentEncoding(withAllowedCharacters: urlSafe) ?? ""))!
  }

  public static func name(of url: URL) -> String? {
    guard url.scheme == scheme else { return nil }
    let raw = url.absoluteString.dropFirst(scheme.count + 1)
    guard let t = String(raw).removingPercentEncoding, isValidName(t) else { return nil }
    return t
  }

  /// 预览用的 Markdown 行内文字：每个标签换成 [#标签](verso-tag:标签)（点击按它筛选）；代码、[[双链]] 里的不动
  public static func previewInline(_ text: String) -> String {
    let occ = occurrences(in: text)
    guard !occ.isEmpty else { return text }
    var out = ""
    var cursor = text.startIndex
    for o in occ {
      out += text[cursor..<o.range.lowerBound]
      out += "[#\(CardLinkSyntax.escapeMarkdown(o.name))](\(url(o.name).absoluteString))"
      cursor = o.range.upperBound
    }
    out += text[cursor...]
    return out
  }

  private static let urlSafe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

  // MARK: - 编辑时补全

  /// 光标前正在写的标签：返回 # 的位置和 # 后已输入的词（UTF-16，与 NSTextView 一致；词可以为空——刚敲下 #）。
  /// # 前面不是行首或空白、# 后面紧跟空格（标题）、在代码或 [[双链]] 里时不算
  public static func openTag(in text: String, caret: Int) -> (start: Int, query: String)? {
    let ns = text as NSString
    guard caret >= 1, caret <= ns.length else { return nil }
    let head = ns.substring(to: caret)
    var q = head.endIndex
    while q > head.startIndex, isTagChar(head[head.index(before: q)]) { q = head.index(before: q) }
    guard q > head.startIndex, head[head.index(before: q)] == "#" else { return nil }
    let hash = head.index(before: q)
    if hash > head.startIndex, !head[head.index(before: hash)].isWhitespace { return nil }
    let query = String(head[q...])
    guard query.count <= 80, query.first != "/" else { return nil }
    let start = head.utf16.distance(from: head.startIndex, to: hash)
    let at = String.Index(utf16Offset: start, in: text)
    guard !excludedRanges(in: text).contains(where: { $0.contains(at) }) else { return nil }
    return (start, query)
  }

  /// 补全选中后要做的替换：把 #词（连同光标后紧跟着的标签字符）换成 #标签，后面不是空白时补一个空格。
  /// 范围是 UTF-16；光标不在 # 之后、或超出正文时返回 nil
  public static func completionEdit(_ name: String, in text: String, start: Int, caret: Int) -> (range: NSRange, text: String)? {
    let ns = text as NSString
    guard start >= 0, caret >= start + 1, caret <= ns.length, ns.substring(with: NSRange(location: start, length: 1)) == "#" else { return nil }
    let tail = ns.substring(from: caret)
    let rest = tail.prefix(while: isTagChar)
    let end = caret + (String(rest) as NSString).length
    let after = ns.substring(from: end).first
    let space = (after?.isWhitespace ?? false) ? "" : " "
    return (NSRange(location: start, length: end - start), "#\(name)\(space)")
  }

  /// 每个标签用在几张卡片里：按卡片数从多到少，一样多的按第一次出现的先后；写法取第一次出现的（bodies 按卡片先后给）
  public static func usage(_ tagLists: [[String]]) -> [Usage] {
    var order: [String] = []
    var byKey: [String: Usage] = [:]
    for tags in tagLists {
      for t in tags {
        let k = key(t)
        if byKey[k] == nil {
          order.append(k)
          byKey[k] = Usage(name: t, count: 0)
        }
        byKey[k]!.count += 1
      }
    }
    let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
    return order.compactMap { byKey[$0] }.sorted { a, b in
      a.count != b.count ? a.count > b.count : rank[key(a.name)]! < rank[key(b.name)]!
    }
  }

  /// 补全候选：同名的最前，其次以词开头的，再其次某一级以词开头的（`认知` 找到 `读书/认知科学`），最后包含这个词的；
  /// 不区分大小写；同一组里保持 pool 的顺序（用得多的在前）。词为空时就是 pool 的前几个
  public static func suggestions(_ query: String, in pool: [Usage], limit: Int = 6) -> [Usage] {
    let q = key(query)
    guard !q.isEmpty else { return Array(pool.prefix(limit)) }
    var groups: [[Usage]] = [[], [], [], []]
    for u in pool {
      let k = key(u.name)
      if k == q {
        groups[0].append(u)
      } else if k.hasPrefix(q) {
        groups[1].append(u)
      } else if k.split(separator: "/").contains(where: { $0.hasPrefix(q) }) {
        groups[2].append(u)
      } else if k.contains(q) {
        groups[3].append(u)
      }
    }
    return Array(groups.joined().prefix(limit))
  }
}

/// 全部卡片的标签，每张卡片解析出的标签按正文缓存：正文没变就不再解析（补全每次弹出都要全库的标签，参照 CardChainIndex）
public actor CardTagIndex {
  private var cache: [Int64: (body: String, tags: [String])] = [:]
  /// 实际解析过的正文数（测试用）
  public private(set) var parsed = 0

  public init() {}

  /// 全部卡片（按创建先后，即 id 顺序）的标签用量；excluding 的那张不算（正在编辑的卡片用界面里的草稿另算）
  public func usage(of cards: [Card], excluding: Int64? = nil) -> [CardTagSyntax.Usage] {
    var fresh: [Int64: (body: String, tags: [String])] = [:]
    for c in cards {
      if let old = cache[c.id], old.body == c.body {
        fresh[c.id] = old
      } else {
        fresh[c.id] = (c.body, CardTagSyntax.tags(in: c.body))
        parsed += 1
      }
    }
    cache = fresh
    return CardTagSyntax.usage(cards.filter { $0.id != excluding }.map { fresh[$0.id]?.tags ?? [] })
  }
}
