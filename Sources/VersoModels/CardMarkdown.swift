// N3-03：卡片导出成标准 Markdown（给 Obsidian 等用）。纯函数，不碰文件系统和界面。
//
// 文件名就是卡片标题，Obsidian 里 [[标题]] 按文件名跳转。标题里有文件名不能用、或会让 Obsidian 链接失效的字符时：
// - 这些字符换成外形相近的全角字符（/ → ／，: → ：，# → ＃，| → ｜ …），控制字符和换行换成空格，开头的点换成全角点；
// - 太长（UTF-8 超过 240 字节）时截断；
// - 换完以后撞名（含只差大小写，APFS 默认不区分大小写）的，后来的加「 (2)」「 (3)」……（按卡片创建先后，先建的保留原名）；
// - 正文里指向这种卡片的 [[原标题]] 改写成 [[文件名|原标题]]（Obsidian 的别名写法：跳到文件，显示原标题），
//   frontmatter 的 aliases 里放原标题，Obsidian 里按原标题也搜得到、链得上。文件名与标题相同的卡片不加 aliases、链接不改写。
// - 代码块、行内代码里的 [[ ]] 原样保留。

public import Foundation

public enum CardMarkdown {
  /// 文件名里要换掉的字符 → 全角替代
  static let replacements: [Character: Character] = [
    "/": "／", "\\": "＼", ":": "：", "*": "＊", "?": "？", "\"": "＂", "<": "＜", ">": "＞", "|": "｜", "#": "＃", "^": "＾",
  ]
  /// 文件名（不含 .md）最多这么多 UTF-8 字节（单个文件名上限 255 字节，留出扩展名和撞名后缀）
  static let maxNameBytes = 240

  /// 标题 → 文件名主干（不含扩展名、不处理撞名）
  public static func baseName(_ title: String) -> String {
    var s = ""
    for ch in title {
      if let r = replacements[ch] {
        s.append(r)
      } else if ch.isNewline || ch.unicodeScalars.allSatisfy({ $0.properties.generalCategory == .control }) {
        s.append(" ")
      } else {
        s.append(ch)
      }
    }
    s = s.trimmingCharacters(in: .whitespaces)
    if s.hasPrefix(".") { s = "．" + s.dropFirst() }
    if s.hasSuffix(".") { s = s.dropLast() + "．" }
    while s.utf8.count > maxNameBytes { s.removeLast() }
    s = s.trimmingCharacters(in: .whitespaces)
    return s.isEmpty ? "未命名卡片" : s
  }

  /// 全部卡片的文件名（不含 .md）：按创建先后分配，撞名（不区分大小写）的加序号
  public static func fileNames(_ cards: [(id: Int64, title: String, createdAt: EpochMillis)]) -> [Int64: String] {
    var used = Set<String>()
    var out: [Int64: String] = [:]
    for c in cards.sorted(by: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }) {
      let base = baseName(c.title)
      var name = base
      var n = 2
      while used.contains(name.lowercased()) {
        name = "\(base) (\(n))"
        n += 1
      }
      used.insert(name.lowercased())
      out[c.id] = name
    }
    return out
  }

  /// 正文里的 [[T]]：T 是已有卡片且文件名与标题不同 → [[文件名|T]]；悬空的按同样规则换文件名。代码里的不动
  public static func rewriteLinks(_ body: String, names: [String: String]) -> String {
    var out: [String] = []
    var fence: String?
    for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
      let trimmed = line.drop { $0 == " " }
      if let f = fence {
        if trimmed.hasPrefix(f) { fence = nil }
        out.append(String(line))
        continue
      }
      if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
        fence = String(trimmed.prefix(3))
        out.append(String(line))
        continue
      }
      out.append(rewriteInline(String(line), names: names))
    }
    return out.joined(separator: "\n")
  }

  /// 一行里反引号之外的部分改写
  static func rewriteInline(_ line: String, names: [String: String]) -> String {
    guard line.contains("[[") else { return line }
    let parts = line.split(separator: "`", omittingEmptySubsequences: false)
    return parts.enumerated().map { i, part in
      i % 2 == 1 ? String(part) : String(part).replacing(#/\[\[([^\[\]]+)\]\]/#) { m in
        let t = m.1.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return String(m.0) }
        let name = names[CardLinkSyntax.key(t)] ?? baseName(t)
        return name == t ? "[[\(t)]]" : "[[\(name)|\(t.replacingOccurrences(of: "|", with: "｜"))]]"
      }
    }.joined(separator: "`")
  }

  /// 一张卡片的 Markdown：YAML frontmatter（标题、创建 / 更新时间、别名、摘录数）+ 正文 + 「摘录」一节（原文、译文、想法、出处链接）
  /// - names：标题键（CardLinkSyntax.key）→ 文件名，改写双链用
  public static func render(_ d: CardDetail, fileName: String, names: [String: String], timeZone: TimeZone = .current) -> String {
    var lines = ["---", "title: \(yaml(d.card.title))"]
    if fileName != d.card.title { lines.append("aliases: [\(yaml(d.card.title))]") }
    lines.append("created: \(isoTime(d.card.createdAt, timeZone))")
    lines.append("updated: \(isoTime(d.card.updatedAt, timeZone))")
    lines.append("excerpts: \(d.excerpts.count)")
    lines.append("source: Verso")
    lines.append("---")
    lines.append("")
    let body = rewriteLinks(d.card.body, names: names).trimmingCharacters(in: .whitespacesAndNewlines)
    if !body.isEmpty {
      lines.append(body)
      lines.append("")
    }
    if !d.excerpts.isEmpty {
      lines.append("## 摘录")
      lines.append("")
      for e in d.excerpts { lines.append(contentsOf: excerptLines(e, timeZone)) }
    }
    while lines.last == "" { lines.removeLast() }
    return lines.joined(separator: "\n") + "\n"
  }

  static func excerptLines(_ e: Excerpt, _ tz: TimeZone) -> [String] {
    var out: [String] = []
    let original = e.anchor.quoteText.trimmingCharacters(in: .whitespacesAndNewlines)
    let translated = (e.quoteTranslated ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if !original.isEmpty { out += quote(original) }
    if !translated.isEmpty {
      if !out.isEmpty { out.append(">") }
      out += quote(translated)
    }
    out.append("")
    let note = e.note.trimmingCharacters(in: .whitespacesAndNewlines)
    if !note.isEmpty {
      out.append(note)
      out.append("")
    }
    out.append("— " + sourceLine(e, tz))
    out.append("")
    return out
  }

  static func quote(_ s: String) -> [String] {
    s.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? ">" : "> \($0)" }
  }

  /// 出处：[文章标题](原文链接) · 订阅源 · 摘录日期；没有链接时只写标题
  static func sourceLine(_ e: Excerpt, _ tz: TimeZone) -> String {
    let title = e.sourceTitle.isEmpty ? "未命名文章" : e.sourceTitle
    var parts: [String] = []
    if let u = e.sourceUrl, let url = URL(string: u), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
      let dest = u.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
      parts.append("[\(escapeLinkText(title))](\(dest))")
    } else {
      parts.append(title)
    }
    if !e.feedTitle.isEmpty { parts.append(e.feedTitle) }
    parts.append(String(isoTime(e.createdAt, tz).prefix(10)))
    return parts.joined(separator: " · ")
  }

  static func escapeLinkText(_ s: String) -> String {
    var out = ""
    for ch in s {
      if "\\[]".contains(ch) { out.append("\\") }
      out.append(ch)
    }
    return out
  }

  /// YAML 双引号字符串
  static func yaml(_ s: String) -> String {
    var out = "\""
    for ch in s {
      switch ch {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\n", "\r\n": out += "\\n"
      case "\t": out += "\\t"
      default: out.append(ch)
      }
    }
    return out + "\""
  }

  /// 2026-12-15T10:30:00+08:00（Obsidian 的日期属性认这种写法）
  public static func isoTime(_ ms: EpochMillis, _ tz: TimeZone) -> String {
    let f = ISO8601DateFormatter()
    f.timeZone = tz
    f.formatOptions = [.withInternetDateTime]
    return f.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000))
  }
}
