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
    // 先截断再处理首尾的点：截断后新的结尾可能正好是 .（换成 3 字节的全角点后再确认没超长）
    while s.utf8.count > maxNameBytes { s.removeLast() }
    s = s.trimmingCharacters(in: .whitespaces)
    if s.hasPrefix(".") { s = "．" + s.dropFirst() }
    while s.hasSuffix(".") || s.utf8.count > maxNameBytes {
      if s.hasSuffix(".") { s = s.dropLast() + "．" } else { s.removeLast() }
      s = s.trimmingCharacters(in: .whitespaces)
    }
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

  /// 正文里的 [[T]]：T 是已有卡片且文件名与标题不同 → [[文件名|T]]；悬空的按同样规则换文件名。代码里的不动。
  /// 围栏代码块按 CommonMark：开头最多 3 个空格，≥3 个 ` 或 ~（` 围栏的 info 里不能有 `）；只有同一种字符、不少于开头长度、
  /// 后面只有空白的行才收尾。其余的行按段落（空行分隔）交给 CardLinkSyntax，行内代码可以跨行
  public static func rewriteLinks(_ body: String, names: [String: String]) -> String {
    rewriteLinksOutsideCode(body) { t, _ in
      let name = names[CardLinkSyntax.key(t)] ?? baseName(t)
      return name == t ? "[[\(t)]]" : "[[\(name)|\(t.replacingOccurrences(of: "|", with: "｜"))]]"
    }
  }

  /// 围栏代码块、行内代码之外的每个 [[T]] 换成 transform(T 去首尾空白, 原文)（导出改写双链、连读按正文顺序取出链都用它）
  public static func rewriteLinksOutsideCode(_ body: String, _ transform: (String, Substring) -> String) -> String {
    var out: [String] = []
    var para: [String] = []
    var fence: (char: Character, count: Int)?
    func flushPara() {
      guard !para.isEmpty else { return }
      out.append(CardLinkSyntax.replacingLinks(in: para.joined(separator: "\n"), transform))
      para = []
    }
    // 按 UTF-16 的 \n 切（Swift 里 "\r\n" 是一个字符，split 切不开 CRLF 的正文），行尾留着 \r，拼回去不变
    for line in body.components(separatedBy: "\n") {
      if let f = fence {
        if let close = fenceRun(line), close.char == f.char, close.count >= f.count,
          close.rest.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\r" })
        {
          fence = nil
        }
        out.append(line)
        continue
      }
      if let open = fenceRun(line), !(open.char == "`" && open.rest.contains("`")) {
        flushPara()
        fence = (open.char, open.count)
        out.append(line)
        continue
      }
      if line.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\r" }) {
        flushPara()
        out.append(line)
        continue
      }
      para.append(line)
    }
    flushPara()
    return out.joined(separator: "\n")
  }

  /// 围栏行：最多 3 个空格缩进，然后 ≥3 个相同的 ` 或 ~；返回字符、个数和其后的文字
  static func fenceRun(_ line: String) -> (char: Character, count: Int, rest: Substring)? {
    let indent = line.prefix { $0 == " " }
    guard indent.count <= 3 else { return nil }
    let s = line.dropFirst(indent.count)
    guard let c = s.first, c == "`" || c == "~" else { return nil }
    let run = s.prefix { $0 == c }
    guard run.count >= 3 else { return nil }
    return (c, run.count, s.dropFirst(run.count))
  }

  /// 一张卡片的 Markdown：YAML frontmatter（标题、别名、标签、创建 / 更新时间、摘录数）+ 正文 + 「摘录」一节（原文、译文、想法、出处链接）
  /// - names：标题键（CardLinkSyntax.key）→ 文件名，改写双链用
  public static func render(_ d: CardDetail, fileName: String, names: [String: String], timeZone: TimeZone = .current) -> String {
    var lines = ["---", "title: \(yaml(d.card.title))"]
    if fileName != d.card.title { lines.append("aliases: [\(yaml(d.card.title))]") }
    // 正文里的 #标签（Obsidian 的 tags 属性不带 #；正文里的 #标签 原样保留）
    let tags = CardTagSyntax.tags(in: d.card.body)
    if !tags.isEmpty { lines.append("tags: [\(tags.map(yaml).joined(separator: ", "))]") }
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

  static func excerptLines(_ e: Excerpt, _ tz: TimeZone, source: String? = nil) -> [String] {
    var out: [String] = []
    let original = e.anchor.quoteText.trimmingCharacters(in: .whitespacesAndNewlines)
    let translated = (e.quoteTranslated ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    // 划在哪一侧哪一侧在前（划译文时译文是选中的那句，原文是整段）
    let sides = e.anchor.side == .translation ? [translated, original] : [original, translated]
    for text in sides where !text.isEmpty {
      if !out.isEmpty { out.append(">") }
      out += quote(text)
    }
    out.append("")
    let note = e.note.trimmingCharacters(in: .whitespacesAndNewlines)
    if !note.isEmpty {
      out.append(note)
      out.append("")
    }
    out.append("— " + (source ?? sourceLine(e, tz)))
    out.append("")
    return out
  }

  static func quote(_ s: String) -> [String] {
    s.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? ">" : "> \($0)" }
  }

  /// 折掉换行：标题里的换行会折断 [标题](链接) 和 Markdown 标题
  static func oneLine(_ s: String) -> String {
    s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
  }

  static func day(_ ms: EpochMillis, _ tz: TimeZone) -> String { String(isoTime(ms, tz).prefix(10)) }

  /// 出处：[文章标题](原文链接) · 订阅源 · 摘录日期；没有链接时只写标题。书里的摘录是 书名 · 作者 · 章名 · 日期
  static func sourceLine(_ e: Excerpt, _ tz: TimeZone) -> String {
    // 全是空白时当没有标题
    let names = e.sourceNames
    let folded = oneLine(names.title)
    let title = folded.isEmpty ? "未命名文章" : folded
    var parts: [String] = []
    if let u = e.sourceUrl, let url = URL(string: u), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
      let dest = u.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
      parts.append("[\(escapeLinkText(title))](\(dest))")
    } else {
      parts.append(title)
    }
    if !names.detail.isEmpty { parts.append(e.book == nil ? names.detail : oneLine(names.detail)) }
    parts.append(day(e.createdAt, tz))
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

  /// YAML 双引号字符串（换行、控制字符、U+2028 / U+2029 都转义）
  static func yaml(_ s: String) -> String {
    var out = "\""
    for u in s.unicodeScalars {
      switch u {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\n": out += "\\n"
      case "\r": out += "\\r"
      case "\t": out += "\\t"
      case _ where u.value < 0x20 || u.value == 0x7F || u.value == 0x2028 || u.value == 0x2029:
        out += String(format: "\\u%04X", u.value)
      default: out.unicodeScalars.append(u)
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
