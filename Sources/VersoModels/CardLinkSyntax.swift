// [[双链]] 的文本规则（设计方案 §2.2、§4.3、§5）：存储层解析出链、改名同步，界面层预览时把 [[标题]] 换成链接、编辑时补全，
// 都用这里的同一套规则。标题比较不区分大小写，只折叠 ASCII（与 SQLite NOCASE、LIKE 一致）。

public import Foundation

public enum CardLinkSyntax {
  /// 只把 A–Z 变成 a–z（与 SQLite NOCASE、LIKE 的大小写规则相同）
  public static func fold(_ s: some StringProtocol) -> String {
    String(String.UnicodeScalarView(s.unicodeScalars.map { ("A"..."Z").contains($0) ? Unicode.Scalar($0.value + 32)! : $0 }))
  }

  /// 链接目标的比较键：去首尾空白后折叠大小写
  public static func key(_ raw: some StringProtocol) -> String {
    fold(raw.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  /// [[标题]] 的正则：中间不能有 [ ] 和换行（\v：\n、\r\n、\r、U+2028 等），与补全的 openLink 一致——跨行的不算双链
  public static func linkRegex() -> Regex<(Substring, Substring)> { #/\[\[([^\[\]\v]+)\]\]/# }

  /// 正文里的 [[标题]]：去首尾空白，空的不算
  public static func titles(in body: String) -> [String] {
    body.matches(of: linkRegex()).compactMap { m in
      let t = m.1.trimmingCharacters(in: .whitespacesAndNewlines)
      return t.isEmpty ? nil : t
    }
  }

  // MARK: - 预览

  public static let cardScheme = "verso-card"
  public static let newCardScheme = "verso-card-new"

  /// 预览里点到的链接：能解析的去那张卡片，悬空的以这个标题新建卡片
  public enum Target: Equatable, Sendable {
    case card(Int64)
    case newCard(String)
  }

  public static func url(_ target: Target) -> URL {
    switch target {
    case .card(let id): URL(string: "\(cardScheme)://\(id)")!
    case .newCard(let title): URL(string: "\(newCardScheme):" + (title.addingPercentEncoding(withAllowedCharacters: urlSafe) ?? ""))!
    }
  }

  public static func target(of url: URL) -> Target? {
    switch url.scheme {
    case cardScheme: return url.host().flatMap { Int64($0) }.map(Target.card)
    case newCardScheme:
      let raw = url.absoluteString.dropFirst(newCardScheme.count + 1)
      guard let t = String(raw).removingPercentEncoding, !t.isEmpty else { return nil }
      return .newCard(t)
    default: return nil
    }
  }

  /// 预览用的 Markdown 行内文字：能解析到卡片的 [[T]] 换成 [T](verso-card://id)，解析不到的换成 [T](verso-card-new:T)。
  /// 行内代码（`…`、``…``）里的不动
  public static func previewInline(_ text: String, links: [CardRef]) -> String {
    guard text.contains("[[") else { return text }
    let ids = Dictionary(links.map { (key($0.title), $0.id) }, uniquingKeysWith: { a, _ in a })
    return replacingLinks(in: text) { t, _ in
      let target: Target = ids[fold(t)].map(Target.card) ?? .newCard(t)
      return "[\(escapeMarkdown(t))](\(url(target).absoluteString))"
    }
  }

  /// 显示用的纯文字：行内代码之外的 [[T]] 换成 T（列表摘要、被引用片段里不露出方括号）
  public static func plainText(_ text: String) -> String {
    replacingLinks(in: text) { t, _ in t }
  }

  /// 截断过的片段（卡片列表摘要、被引用的句子）：先同 plainText，再去掉截断留下的半个链接——
  /// 末尾没闭合的 [[（连同它后面那一个 ]）、开头没配对的 ]]（连同它前面那一个 [，片段开头的「…」保留）。成对的 [[ ]]（如代码里的）不动
  public static func plainSnippet(_ text: String) -> String {
    var s = plainText(text)
    if let open = s.range(of: "[[", options: .backwards), s[open.upperBound...].range(of: "]]") == nil {
      var tail = String(s[open.upperBound...])
      let ellipsis = tail.hasSuffix("…")
      if ellipsis { tail.removeLast() }
      if tail.hasSuffix("]") { tail.removeLast() }
      s = String(s[..<open.lowerBound]) + tail + (ellipsis ? "…" : "")
    }
    if let close = s.range(of: "]]"), s[..<close.lowerBound].range(of: "[[") == nil {
      var head = String(s[..<close.lowerBound])
      let ellipsis = head.hasPrefix("…")
      if ellipsis { head.removeFirst() }
      if head.hasPrefix("[") { head.removeFirst() }
      s = (ellipsis ? "…" : "") + head + String(s[close.upperBound...])
    }
    return s
  }

  /// 把行内代码之外的每个 [[T]] 换成 transform(T 去首尾空白, 原文)；T 为空的原样保留
  public static func replacingLinks(in text: String, _ transform: (String, Substring) -> String) -> String {
    guard text.contains("[[") else { return text }
    var out = ""
    var cursor = text.startIndex
    func rewrite(_ part: Substring) -> String {
      String(part).replacing(linkRegex()) { m in
        let t = m.1.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? String(m.0) : transform(t, m.0)
      }
    }
    for code in codeSpans(in: text) {
      out += rewrite(text[cursor..<code.lowerBound])
      out += text[code]
      cursor = code.upperBound
    }
    out += rewrite(text[cursor...])
    return out
  }

  /// 行内代码的范围（CommonMark：k 个反引号开头，到下一处恰好 k 个反引号结束；配不上的反引号按普通文字算；\` 不算开头）
  public static func codeSpans(in text: String) -> [Range<String.Index>] { codeSpans(in: text[...]) }

  /// 同上，在一段子串里找（返回的范围就是原字符串里的位置）
  public static func codeSpans(in text: Substring) -> [Range<String.Index>] {
    var spans: [Range<String.Index>] = []
    var i = text.startIndex
    func run(at j: String.Index) -> String.Index {
      var k = j
      while k < text.endIndex, text[k] == "`" { k = text.index(after: k) }
      return k
    }
    while i < text.endIndex {
      let ch = text[i]
      if ch == "\\" {
        i = text.index(after: i)
        if i < text.endIndex { i = text.index(after: i) }
        continue
      }
      guard ch == "`" else {
        i = text.index(after: i)
        continue
      }
      let openEnd = run(at: i)
      let n = text.distance(from: i, to: openEnd)
      var j = openEnd
      var close: String.Index?
      while j < text.endIndex {
        guard text[j] == "`" else {
          j = text.index(after: j)
          continue
        }
        let e = run(at: j)
        if text.distance(from: j, to: e) == n {
          close = e
          break
        }
        j = e
      }
      if let close {
        spans.append(i..<close)
        i = close
      } else {
        i = openEnd
      }
    }
    return spans
  }

  /// 链接 URL 只留 ASCII 字母数字，其余一律百分号编码（Markdown 链接地址里不能有括号、空格）
  private static let urlSafe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

  /// 链接文字里的 Markdown 标点按字面显示
  static func escapeMarkdown(_ s: String) -> String {
    var out = ""
    for ch in s {
      if "\\`*_{}()#+-.!<>~|".contains(ch) { out.append("\\") }
      out.append(ch)
    }
    return out
  }

  // MARK: - 编辑时补全

  /// 光标前未闭合的 [[：返回 [[ 的位置和已输入的词（UTF-16 偏移，与 NSTextView 一致）；中间有 [ ] 或换行时不算
  public static func openLink(in text: String, caret: Int) -> (start: Int, query: String)? {
    let ns = text as NSString
    guard caret >= 2, caret <= ns.length else { return nil }
    let head = ns.substring(to: caret) as NSString
    let r = head.range(of: "[[", options: .backwards)
    guard r.location != NSNotFound else { return nil }
    let query = head.substring(from: r.location + 2)
    guard query.count <= 80, !query.contains(where: { $0 == "[" || $0 == "]" || $0.isNewline }) else { return nil }
    return (r.location, query)
  }

  /// 补全选中后要做的替换：把 [[词 换成 [[标题]]（光标后已有 ]] 时一起吞掉）。范围是 UTF-16，与 NSTextView 一致。
  /// 光标不在 [[ 之后、或超出正文时返回 nil（异步建卡期间光标可能被移走）
  public static func completionEdit(_ title: String, in text: String, start: Int, caret: Int) -> (range: NSRange, text: String)? {
    let ns = text as NSString
    guard start >= 0, caret >= start + 2, caret <= ns.length else { return nil }
    var end = caret
    if ns.length >= caret + 2, ns.substring(with: NSRange(location: caret, length: 2)) == "]]" { end += 2 }
    return (NSRange(location: start, length: end - start), "[[\(title)]]")
  }

  /// 补全候选：与词同名的排最前，其次标题以词开头的，再其次包含这个词的；不区分大小写；排除当前卡片
  public static func suggestions(_ query: String, in cards: [CardRef], excluding id: Int64?, limit: Int = 6) -> [CardRef] {
    let q = key(query)
    let pool = cards.filter { $0.id != id }
    guard !q.isEmpty else { return Array(pool.prefix(limit)) }
    let keyed = pool.map { ($0, key($0.title)) }
    let exact = keyed.filter { $0.1 == q }.map(\.0)
    let prefix = keyed.filter { $0.1 != q && $0.1.hasPrefix(q) }.map(\.0)
    let contains = keyed.filter { !$0.1.hasPrefix(q) && $0.1.contains(q) }.map(\.0)
    return Array((exact + prefix + contains).prefix(limit))
  }

  /// 有没有与词同名的卡片（含当前卡片、不受候选条数限制）：有就不给「新建卡片并链接」
  public static func hasExactTitle(_ query: String, in cards: [CardRef]) -> Bool {
    let q = key(query)
    return cards.contains { key($0.title) == q }
  }
}
