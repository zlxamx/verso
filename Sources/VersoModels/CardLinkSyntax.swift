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

  /// 正文里的 [[标题]]：正则 \[\[([^\[\]]+)\]\]，去首尾空白，空的不算
  public static func titles(in body: String) -> [String] {
    body.matches(of: #/\[\[([^\[\]]+)\]\]/#).compactMap { m in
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

  /// 预览用的 Markdown 行内文字：能解析到卡片的 [[T]] 换成 [T](verso-card://id)，解析不到的换成 [T](verso-card-new:T)
  public static func previewInline(_ text: String, links: [CardRef]) -> String {
    guard text.contains("[[") else { return text }
    let ids = Dictionary(links.map { (key($0.title), $0.id) }, uniquingKeysWith: { a, _ in a })
    return text.replacing(#/\[\[([^\[\]]+)\]\]/#) { m in
      let t = m.1.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !t.isEmpty else { return String(m.0) }
      let target: Target = ids[fold(t)].map(Target.card) ?? .newCard(t)
      return "[\(escapeMarkdown(t))](\(url(target).absoluteString))"
    }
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

  /// 补全选中后要做的替换：把 [[词 换成 [[标题]]（光标后已有 ]] 时一起吞掉）。范围是 UTF-16，与 NSTextView 一致
  public static func completionEdit(_ title: String, in text: String, start: Int, caret: Int) -> (range: NSRange, text: String) {
    let ns = text as NSString
    var end = caret
    if ns.length >= caret + 2, ns.substring(with: NSRange(location: caret, length: 2)) == "]]" { end += 2 }
    return (NSRange(location: start, length: end - start), "[[\(title)]]")
  }

  /// 补全候选：标题以词开头的排前面，其次是包含这个词的；不区分大小写；排除当前卡片
  public static func suggestions(_ query: String, in cards: [CardRef], excluding id: Int64?, limit: Int = 6) -> [CardRef] {
    let q = key(query)
    let pool = cards.filter { $0.id != id }
    guard !q.isEmpty else { return Array(pool.prefix(limit)) }
    let keyed = pool.map { ($0, fold($0.title)) }
    let prefix = keyed.filter { $0.1.hasPrefix(q) }.map(\.0)
    let contains = keyed.filter { !$0.1.hasPrefix(q) && $0.1.contains(q) }.map(\.0)
    return Array((prefix + contains).prefix(limit))
  }
}
