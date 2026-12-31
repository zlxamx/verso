// 书里的一个正文文件（XHTML）：切成记号，去掉不要的部分，算好每处的字数和可以切开的位置；再按白名单写回 HTML。

import Foundation
import VersoModels

struct BookMarkup: Sendable {
  let tokens: [MarkupToken]
  /// 元素 id → 记号下标
  let ids: [String: Int]
  /// h1–h3 的记号下标
  let headings: [Int]
  /// 最外层块的记号下标（没有目录、没有标题时按长度切用）
  let blocks: [Int]
  /// 有 id 的元素和标题：从这里分章时，实际该从哪个记号切开（连着它外面那些还没有内容的壳一起）
  private let cuts: [Int: Int]
  /// counts[i] = 前 i 个记号的字数
  private let counts: [TextCount]
  private let images: [Int]
  let title: String
  /// html、body 的开标签：样式从它们往里传
  let roots: [MarkupToken]
  /// 这个文件用的样式，文中先后
  enum Sheet: Sendable { case link(String), text(String) }
  let sheets: [Sheet]

  /// 连内容一起丢掉
  private static let dropped: Set<String> = [
    "script", "style", "head", "template", "iframe", "frame", "frameset", "object", "embed", "applet", "noscript", "form", "button", "select",
    "textarea", "audio", "video", "canvas", "svg", "case", "dialog",
  ]
  static let void: Set<String> = ["br", "hr", "img", "wbr", "col", "input", "link", "meta", "area", "base", "source", "track", "param"]
  private static let blockTags: Set<String> = [
    "p", "h1", "h2", "h3", "h4", "h5", "h6", "div", "section", "article", "aside", "blockquote", "ul", "ol", "dl", "table", "figure", "pre", "li",
    "dd", "dt", "td", "th", "header", "footer", "main", "nav", "address", "hr",
  ]

  init(_ data: Data) {
    let raw = MarkupScanner.scan(TextDecoding.markup(data))
    var title = "", inTitle = false
    var roots: [MarkupToken] = [], sheets: [Sheet] = []
    var kept: [MarkupToken] = []
    // 丢掉的子树：名字和还没关上的层数
    var skip: (name: String, depth: Int)?
    let hasBody = raw.contains { $0.kind == .open && $0.local == "body" }
    var inBody = !hasBody
    var inStyle = false
    for t in raw {
      let name = t.local
      if t.kind == .open, name == "title" { inTitle = !t.selfClosing } else if t.kind == .close, name == "title" { inTitle = false }
      if inTitle, t.kind == .text { title += t.text }
      if t.kind == .open, name == "html" || name == "body", roots.count < 2 {
        var root = t
        root.name = name
        roots.append(root)
      }
      if t.kind == .open, name == "link", t.attrs["rel"]?.lowercased().contains("stylesheet") == true, let href = t.attrs["href"] { sheets.append(.link(href)) }
      if t.kind == .open, name == "style" { inStyle = true } else if inStyle {
        if t.kind == .text { sheets.append(.text(t.text)) }
        inStyle = false
      }
      if name == "body", t.kind != .text {
        // 不靠 </body> 收尾：有的书后面还有内容
        inBody = true
        inTitle = false
        skip = nil
        if t.kind == .open, let id = t.attrs["id"] {
          kept.append(MarkupToken(kind: .open, name: "a", attrs: ["id": id]))
          kept.append(MarkupToken(kind: .close, name: "a"))
        }
        continue
      }
      guard inBody, !inTitle, name != "title", name != "html" else { continue }
      if let s = skip {
        if name == s.name, !t.selfClosing {
          let depth = s.depth + (t.kind == .open ? 1 : t.kind == .close ? -1 : 0)
          skip = depth == 0 ? nil : (s.name, depth)
        }
        // 封面和插图常写成 <svg><image xlink:href="…"/></svg>
        if s.name == "svg", t.kind == .open, name == "image", let src = t.attrs["xlink:href"] ?? t.attrs["href"] {
          kept.append(MarkupToken(kind: .open, name: "img", attrs: ["src": src], selfClosing: true))
        }
        continue
      }
      if t.kind == .open, Self.dropped.contains(name) {
        // embed、frame 没有内容，常不写结尾
        if !t.selfClosing, name != "embed", name != "frame" { skip = (name, 1) }
        continue
      }
      var t = t
      t.name = name
      kept.append(t)
    }

    var ids: [String: Int] = [:], headings: [Int] = [], blocks: [Int] = [], cuts: [Int: Int] = [:]
    var counts: [TextCount] = [TextCount()], images = [0]
    counts.reserveCapacity(kept.count + 1)
    images.reserveCapacity(kept.count + 1)
    // 开着的元素和它里面有没有内容；有内容的一定在外层，没有的都在顶上
    var stack: [(at: Int, name: String, filled: Bool)] = []
    func fill() {
      var k = stack.count - 1
      while k >= 0, !stack[k].filled {
        stack[k].filled = true
        k -= 1
      }
    }
    for (i, t) in kept.enumerated() {
      var c = counts[i], im = images[i]
      switch t.kind {
      case .text:
        let add = TextCount(t.text)
        if add.chars > 0 {
          c = c + add
          fill()
        }
      case .open:
        if t.name == "p", stack.last?.name == "p" { stack.removeLast() }
        let id = Self.id(t)
        let heading = ["h1", "h2", "h3"].contains(t.name)
        if id != nil || heading {
          var k = stack.count
          while k > 0, !stack[k - 1].filled { k -= 1 }
          cuts[i] = k < stack.count ? stack[k].at : i
        }
        if let id, ids[id] == nil { ids[id] = i }
        if heading { headings.append(i) }
        if Self.blockTags.contains(t.name), !stack.contains(where: { $0.name != "div" && $0.name != "section" && $0.name != "article" }) {
          blocks.append(i)
        }
        if t.name == "img" {
          im += 1
          fill()
        }
        // 层数有上限：故意套几万层的文件不拖慢上面几处往回找
        if !t.selfClosing, !Self.void.contains(t.name), stack.count < 256 { stack.append((i, t.name, false)) }
      case .close:
        if let k = stack.lastIndex(where: { $0.name == t.name }) { stack.removeSubrange(k...) }
      }
      counts.append(c)
      images.append(im)
    }
    tokens = kept
    self.ids = ids
    self.headings = headings
    self.blocks = blocks
    self.cuts = cuts
    self.counts = counts
    self.images = images
    self.roots = roots
    self.sheets = sheets
    self.title = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  static func isBlock(_ name: String) -> Bool { blockTags.contains(name) }

  static func id(_ t: MarkupToken) -> String? {
    let id = t.attrs["id"] ?? t.attrs["xml:id"] ?? (t.name == "a" ? t.attrs["name"] : nil)
    return id?.isEmpty == true ? nil : id
  }

  func cut(_ token: Int) -> Int { cuts[token] ?? token }

  func count(_ r: Range<Int>) -> TextCount { counts[r.upperBound] - counts[r.lowerBound] }
  func hasContent(_ r: Range<Int>) -> Bool {
    counts[r.upperBound].chars > counts[r.lowerBound].chars || images[r.upperBound] > images[r.lowerBound]
  }

  /// 元素从开始到结束的记号范围（含两端）
  func element(_ open: Int) -> Range<Int> {
    let t = tokens[open]
    if t.selfClosing || Self.void.contains(t.name) { return open..<open + 1 }
    var depth = 0
    for i in open..<tokens.count where tokens[i].name == t.name && !tokens[i].selfClosing {
      if tokens[i].kind == .open { depth += 1 } else if tokens[i].kind == .close { depth -= 1 }
      if depth == 0 { return open..<i + 1 }
    }
    return open..<tokens.count
  }

  /// 标题的文字。标题没关上的书也只看后面一小段
  func heading(_ open: Int) -> String {
    let end = tokens[open...].prefix(60).firstIndex { $0.kind == .close && $0.name == tokens[open].name } ?? min(tokens.count, open + 2)
    return text(open..<end)
  }

  /// 范围里开头的文字，最多 limit 个字符，空白折叠
  func text(_ r: Range<Int>, limit: Int = 200) -> String {
    var out = ""
    for t in tokens[r] {
      if t.kind == .text { out += t.text } else if Self.blockTags.contains(t.name) || t.name == "br" { out += " " }
      if out.count > limit * 2 { break }
    }
    return String(out.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(limit))
  }

  /// 注释所在的那一块：目标是行内元素（回跳用的 <a id>）时，往外找到段落或列表项
  func noteBlock(_ target: Int) -> Range<Int> {
    let inline: Set<String> = ["a", "span", "sup", "sub", "em", "i", "b", "strong", "small", "img", "br", "dt"]
    var open = target
    if inline.contains(tokens[target].name) {
      var stack: [Int] = []
      for (i, t) in tokens[..<target].enumerated() {
        if t.kind == .open, !t.selfClosing, !Self.void.contains(t.name) {
          stack.append(i)
        } else if t.kind == .close, let k = stack.suffix(256).lastIndex(where: { tokens[$0].name == t.name }) {
          stack.removeSubrange(k...)
        }
      }
      if let block = stack.last(where: { Self.blockTags.contains(tokens[$0].name) }) { open = block }
    }
    var r = element(open)
    // 只有「[1]」、内容在下一段的写法：带上下一块
    if count(r).chars <= 4, let next = tokens[r.upperBound...].firstIndex(where: { $0.kind == .open && Self.blockTags.contains($0.name) }) {
      r = r.lowerBound..<element(next).upperBound
    }
    return r
  }

  // MARK: - 像不像注释

  /// 一段范围里有几段、几个字是注释（不算标题）
  struct NoteShare: Sendable {
    var paragraphs = 0, notes = 0, chars = 0, noteChars = 0
    static func + (a: Self, b: Self) -> Self {
      Self(paragraphs: a.paragraphs + b.paragraphs, notes: a.notes + b.notes, chars: a.chars + b.chars, noteChars: a.noteChars + b.noteChars)
    }
    /// 多数是注释。按段数或字数都行：有的注释一条好几段，有的夹着一行行章名
    var mostlyNotes: Bool { notes > 0 && (notes * 5 >= paragraphs * 3 || noteChars * 5 >= chars * 3) }
  }

  /// 注释的样子：以 [1]、1.、① 这样的号开头；号在链接或上标里；编号列表里能被链接指到的项；或者书里标明了
  func noteShare(_ r: Range<Int>) -> NoteShare {
    var out = NoteShare()
    var headings = 0, lists: [(ordered: Bool, note: Bool)] = []
    // 书里标明是注释的元素：同名的层数归零时出来
    var marked: (name: String, depth: Int)?
    var text = "", chars = 0, linked = false, led = false, inMark = 0, pending = false

    func flush() {
      defer { (text, chars, linked, led) = ("", 0, false, false) }
      guard chars > 0, headings == 0 else { return }
      let start = text.trimmingCharacters(in: .whitespacesAndNewlines)
      // 号单独一段、内容在下一段
      if start.count <= 6, chars <= 6, Self.noteMark(start, led: true) == start.count {
        pending = true
        return
      }
      let item = lists.last.map { $0.ordered && ($0.note || linked) } ?? false
      out.paragraphs += 1
      out.chars += chars
      if pending || marked != nil || item || Self.noteMark(start, led: led) != nil {
        out.notes += 1
        out.noteChars += chars
      }
      pending = false
    }

    for t in tokens[r] {
      if t.kind == .text {
        let n = TextCount(t.text).chars
        if n > 0, chars == 0 { led = inMark > 0 }
        chars += n
        if text.count < 24 { text += t.text }
        continue
      }
      let block = Self.blockTags.contains(t.name)
      if block || t.name == "br" { flush() }
      let step = t.selfClosing || Self.void.contains(t.name) ? 0 : t.kind == .open ? 1 : -1
      if let m = marked, m.name == t.name { marked = m.depth + step <= 0 ? nil : (m.name, m.depth + step) }
      if t.kind == .open, step == 1, marked == nil {
        let type = (t.attrs["epub:type"] ?? "") + " " + (t.attrs["role"] ?? "")
        if block, type.contains("footnote") || type.contains("endnote") || type.contains("rearnote") { marked = (t.name, 1) }
      }
      switch t.name {
      case "h1", "h2", "h3", "h4", "h5", "h6": headings = max(0, headings + step)
      case "ol", "ul":
        if step == 1 { lists.append((t.name == "ol", false)) } else if step == -1 { _ = lists.popLast() }
      case "li": if step == 1, !lists.isEmpty { lists[lists.count - 1].note = Self.id(t) != nil }
      case "a", "sup":
        inMark = max(0, inMark + step)
        if t.kind == .open, t.name == "a", t.attrs["href"]?.contains("#") == true { linked = true }
      default: break
      }
    }
    flush()
    return out
  }

  /// 开头的注释号有几个字符；不是注释号时为 nil。led = 号在链接或上标里，后面不用再有标点
  private static func noteMark(_ s: String, led: Bool) -> Int? {
    let mark = /[\[(（【〔［]?(注|註)?\s?([0-9]{1,4}|[*＊†‡]{1,3})(?<end>[\])）】〕］.．、:：]|\s|$)?|[\[(（【〔［]?[①-⑳㉑-㉟㊱-㊿][\])）】〕］]?|[\[(（【〔［](注|註)[\])）】〕］]/
    guard let m = s.prefixMatch(of: mark) else { return nil }
    // 只有数字的可能是正文：「3个人」「1980 was …」
    let core = m.output.0.filter { !$0.isWhitespace }
    let digits = core.allSatisfy { $0.isNumber && $0.isASCII }
    let plain = digits ? core.count == 4 || core.count == m.output.0.count && core.count < s.count : false
    return plain && !led ? nil : m.output.0.count
  }

  // MARK: - 写回 HTML

  struct Context {
    /// 这个文件是 spine 里的第几个
    var file: Int
    var path: String
    /// 包里的路径 → 图片地址；不是书里的图片返回 nil
    var image: (String) -> String?
    /// 包里的路径 → spine 序号
    var spine: (String) -> Int?
    /// 书自带的样式；nil = 不看
    var style: BookStyleSheet?
  }

  private static let allowed: Set<String> = [
    "p", "h1", "h2", "h3", "h4", "h5", "h6", "div", "section", "article", "aside", "header", "footer", "main", "nav", "figure", "figcaption",
    "blockquote", "pre", "code", "em", "strong", "b", "i", "u", "s", "del", "ins", "sub", "sup", "small", "mark", "br", "hr", "wbr", "ul", "ol",
    "li", "dl", "dt", "dd", "table", "thead", "tbody", "tfoot", "tr", "td", "th", "caption", "a", "img", "ruby", "rt", "rp", "rb", "cite", "q",
    "abbr", "dfn", "kbd", "samp", "var", "time", "address",
    // 公式
    "math", "mrow", "mi", "mo", "mn", "ms", "mtext", "mspace", "msup", "msub", "msubsup", "mfrac", "msqrt", "mroot", "mover", "munder",
    "munderover", "mtable", "mtr", "mtd", "mfenced", "mstyle", "mpadded", "mphantom", "menclose", "mmultiscripts", "mprescripts",
  ]
  private static let implicitEnd: Set<String> = ["p", "li", "dt", "dd", "tr", "td", "th"]
  /// 输出最多套这么多层，免得后面的 DOM 解析递归到栈溢出
  private static let maxDepth = 100

  /// 写出 [range] 这一段，外面还开着的元素补上，结尾关好
  func html(_ range: Range<Int>, _ ctx: Context) -> String {
    let looks = ctx.style.map(looks)
    let writer = LookWriter(usual: looks?.usual ?? BookLook())
    var out = ""
    // out 里开着的元素；name 为空 = 没写出去（不认识的标签、太深）
    var stack: [Written] = []
    var depth = 0
    var i = 0
    var started = range.lowerBound == 0
    while i < range.upperBound {
      let t = tokens[i]
      if !started, i == range.lowerBound {
        started = true
        // 上一章留下来还开着的壳
        for e in stack where !e.name.isEmpty { out += "<\(e.name)\(e.style)>" }
      }
      switch t.kind {
      case .text:
        if started { out += MarkupScanner.escape(t.text) }
      case .open:
        if Self.implicitEnd.contains(t.name), let last = stack.last, last.source == t.name { close(&out, &stack, &depth, started) }
        let isVoid = Self.void.contains(t.name)
        if isVoid {
          if started { out += voidTag(t, i, ctx, looks?.of[i]) }
          break
        }
        let outer = stack.last?.look ?? writer.usual
        var look = looks?.of[i] ?? outer
        // 整章套在一个有底色或边框的壳里的：不画，免得满屏都是
        if look.hasBox, count(element(i)).chars * 10 > count(0..<tokens.count).chars * 6, count(element(i)).chars > 800 { look.dropBox() }
        let style = looks == nil || !Self.allowed.contains(t.name) && t.name != "span" && t.name != "font" && t.name != "center" ? "" : writer.attrs(t.name, look, outer: outer)
        let written = depth < Self.maxDepth ? tag(t, i, ctx, style) : nil
        if started, let written { out += written.open }
        if t.selfClosing {
          if started, let written { out += "</\(written.name)>" }
        } else {
          stack.append(Written(source: t.name, name: written?.name ?? "", style: style, look: written == nil ? outer : look))
          if written != nil { depth += 1 }
        }
      case .close:
        if stack.suffix(256).contains(where: { $0.source == t.name }) {
          while let last = stack.last {
            close(&out, &stack, &depth, started)
            if last.source == t.name { break }
          }
        }
      }
      i += 1
    }
    while !stack.isEmpty { close(&out, &stack, &depth, started) }
    return out
  }

  private struct Written {
    var source: String
    var name: String
    var style: String
    var look: BookLook
  }

  private func close(_ out: inout String, _ stack: inout [Written], _ depth: inout Int, _ started: Bool) {
    let e = stack.removeLast()
    guard !e.name.isEmpty else { return }
    depth -= 1
    if started { out += "</\(e.name)>" }
  }

  private func anchor(_ t: MarkupToken, _ ctx: Context) -> String {
    Self.id(t).map { " data-verso-anchor=\"\(MarkupScanner.escape(BookLink.anchor(file: ctx.file, $0), attribute: true))\"" } ?? ""
  }

  private func voidTag(_ t: MarkupToken, _ at: Int, _ ctx: Context, _ look: BookLook?) -> String {
    let hidden = look?.hidden == true ? " data-verso-hidden=\"\"" : ""
    switch t.name {
    case "br", "hr", "wbr": return "<\(t.name)\(anchor(t, ctx))\(hidden)>"
    case "img":
      guard let src = t.attrs["src"], let (path, _) = BookPath.resolve(src, from: ctx.path), let url = ctx.image(path) else { return "" }
      var out = "<img src=\"\(MarkupScanner.escape(url, attribute: true))\"\(anchor(t, ctx))"
      for k in ["alt", "title"] { if let v = t.attrs[k], !v.isEmpty { out += " \(k)=\"\(MarkupScanner.escape(v, attribute: true))\"" } }
      let float = look?.width ?? 0 <= 60 ? look?.float : nil
      let inline = float == nil ? inlineImage(at) : 0
      if let float { out += " data-verso-float=\"\(float.rawValue)\"" }
      if inline > 0 { out += " data-verso-inline=\"\(inline)\"" }
      // 微信读书、多看的书：注释写在一个小图标的 alt 里
      if t.attrs["class"]?.lowercased().contains("footnote") == true, (t.attrs["alt"] ?? "").count > 4 { out += " data-verso-note=\"\"" }
      let width = look?.width ?? t.attrs["width"].flatMap { $0.hasSuffix("%") ? Int($0.dropLast()) : nil }.flatMap { (5...100).contains($0) ? $0 : nil }
      if inline == 0, let width { out += " data-verso-width=\"\(width)\"" }
      return out + hidden + ">"
    default: return ""
    }
  }

  /// nil = 这个标签不写，里面的内容照写
  private func tag(_ t: MarkupToken, _ at: Int, _ ctx: Context, _ style: String) -> (name: String, open: String)? {
    let id = anchor(t, ctx) + style
    guard Self.allowed.contains(t.name) else { return id.isEmpty ? nil : ("span", "<span\(id)>") }
    var attrs = id
    if t.name == "a", let href = t.attrs["href"], let url = link(href, t, at, ctx) {
      attrs += " href=\"\(MarkupScanner.escape(url, attribute: true))\""
    }
    let numbers: [String] = t.name == "td" || t.name == "th" ? ["colspan", "rowspan"] : t.name == "ol" ? ["start"] : t.name == "li" ? ["value"] : []
    for k in numbers { if let v = t.attrs[k].flatMap({ Int($0) }), (0...10_000).contains(v) { attrs += " \(k)=\"\(v)\"" } }
    if let lang = t.attrs["xml:lang"] ?? t.attrs["lang"], lang.count < 36, lang.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }), !lang.isEmpty {
      attrs += " lang=\"\(lang)\""
    }
    return (t.name, "<\(t.name)\(attrs)>")
  }

  private func link(_ href: String, _ t: MarkupToken, _ at: Int, _ ctx: Context) -> String? {
    if let (path, fragment) = BookPath.resolve(href, from: ctx.path) {
      guard let file = ctx.spine(path) else { return nil }
      return BookLink(file: file, fragment: fragment, isNote: fragment != nil && isNoteRef(t, at)).url
    }
    let lower = href.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    // 书里自己写的 verso-book.invalid 不能冒充书内链接
    guard lower.hasPrefix("http://") || lower.hasPrefix("https://"), BookLink(url: lower) == nil else { return nil }
    return href.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// 注释号：书里标明的，或者长得像（[1]、①、*），并且不在一段的开头（开头的是注释里的回跳链接）
  private func isNoteRef(_ t: MarkupToken, _ at: Int) -> Bool {
    let type = (t.attrs["epub:type"] ?? "") + " " + (t.attrs["role"] ?? "")
    if type.contains("noteref") { return true }
    if type.contains("backlink") { return false }
    var k = at - 1
    var leads = true
    while k >= 0, k > at - 50, leads {
      let p = tokens[k]
      if p.kind == .text { leads = !p.text.contains { !$0.isWhitespace } } else if Self.blockTags.contains(p.name) { break }
      k -= 1
    }
    guard !leads else { return false }
    let cls = (t.attrs["class"] ?? "").lowercased()
    if cls.contains("footnote") || cls.contains("noteref") { return true }
    let end = tokens[at..<min(tokens.count, at + 12)].firstIndex { $0.kind == .close && $0.name == "a" } ?? at
    let inner = text(at..<end, limit: 12)
    return inner.wholeMatch(of: /[\[(（【〔]?(注|註)?\s?([0-9]{1,4}|[①-⑳㉑-㉟㊱-㊿]|[*＊†‡]{1,3})[\])）】〕]?/) != nil
  }
}
