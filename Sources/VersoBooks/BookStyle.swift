// 书自带的 CSS：只认排版上有意义的几样（对齐、缩进、楷体仿宋、字号、粗斜体、颜色、隐藏、图宽），算出每个元素的样子，
// 写成 data-verso-* 属性交给阅读页的 reader.css 画。CSS 原文不进网页；正文多数用的字体、字号、颜色当作「普通」，跟用户的设置走。

import Foundation

/// 一个元素算下来的样子
struct BookLook: Equatable, Sendable {
  enum Align: String, Sendable { case start, center, right }
  enum Font: String, Sendable { case text, kai, fang }
  // 会传给里面的元素
  var align = Align.start
  /// nil = 书里没写；单位 em
  var indent: Double?
  var font = Font.text
  /// 相对正文
  var size = 1.0
  var bold = false
  var italic = false
  /// 六位十六进制。只留有色彩的：黑、白、灰跟主题走
  var color: String?
  // 只管自己
  var hidden = false
  /// 整段往里缩
  var inset = false
  /// 图片、环绕块的宽度，占正文栏的百分之几
  var width: Int?
  enum Side: String, Sendable { case left, right, both }
  /// 图文环绕：靠哪边
  var float: Side?
  var clear: Side?
  /// 上、右、下、左
  var border = [Edge](repeating: Edge(), count: 4)
  /// 底色，六位十六进制；白色和透明不算
  var fill: String?

  struct Edge: Equatable, Sendable {
    var drawn = false
    /// 多少像素；没写是 1
    var width = 1.0
    var color: String?
    var shows: Bool { drawn && width > 0 }
  }
  var hasBox: Bool { fill != nil || border.contains(where: \.shows) }

  mutating func dropBox() {
    fill = nil
    border = [Edge](repeating: Edge(), count: 4)
  }
  /// 只管自己的几样不往里传
  mutating func dropOwn() {
    (hidden, inset, width, float, clear, fill) = (false, false, nil, nil, nil, nil)
    border = [Edge](repeating: Edge(), count: 4)
  }

  fileprivate mutating func apply(_ d: BookStyleSheet.Declaration, parentSize: Double) {
    let v = d.value
    switch d.name {
    case "text-align":
      switch v {
      case "center", "-webkit-center": align = .center
      case "right", "end": align = .right
      case "left", "start", "justify": align = .start
      default: break
      }
    case "text-indent": if let n = Self.em(v) { indent = n }
    case "font-family": if v != "inherit" { font = Self.font(v) }
    case "font-size": if let n = Self.size(v, parentSize) { size = n }
    case "font-weight":
      if v == "bold" || v == "bolder" || (Int(v) ?? 0) >= 600 { bold = true } else if v == "normal" || v == "lighter" || Int(v) != nil { bold = false }
    case "font-style": if v == "normal" { italic = false } else if v == "italic" || v == "oblique" { italic = true }
    case "color": if let c = Self.color(v) { color = c.isEmpty ? nil : c }
    case "display": hidden = v == "none"
    case "margin-left": if let n = Self.em(v) { inset = n >= 1 }
    case "margin":
      let parts = v.split(separator: " ").map(String.init)
      if let left = parts.count == 4 ? parts[3] : parts.count >= 2 ? parts[1] : nil, parts.count == 4, let n = Self.em(left) { inset = n >= 1 } else { inset = false }
    case "width": width = v.hasSuffix("%") ? Double(v.dropLast()).flatMap { (5...100).contains($0) ? Int($0) : nil } : nil
    case "float": float = v == "left" ? .left : v == "right" ? .right : nil
    case "clear": clear = v == "none" ? nil : Side(rawValue: v)
    case "background", "background-color":
      // 一串里认得出的那个颜色；只有图片的不算
      let colors = v.replacing(/url\([^)]*\)/, with: "").replacing(/\s*,\s*/, with: ",").split(separator: " ").compactMap { Self.rgb(String($0)) }
      fill = colors.first.flatMap { c in c.allSatisfy { $0 >= 250 } ? nil : Self.hex(c) }
    default: if d.name.hasPrefix("border") { applyBorder(d.name, v) }
    }
  }

  private mutating func applyBorder(_ name: String, _ v: String) {
    let parts = name.split(separator: "-").dropFirst().map(String.init)
    let sides = ["top", "right", "bottom", "left"]
    let at = parts.first.flatMap(sides.firstIndex)
    let what = at == nil ? parts.first : parts.dropFirst().first
    let words = v.replacing(/\s*,\s*/, with: ",").split(separator: " ").map(String.init)
    let styles: Set<String> = ["solid", "dashed", "dotted", "double", "groove", "ridge", "inset", "outset"]
    func pixels(_ w: String) -> Double { w == "thick" ? 4 : Self.em(w).map { $0 * 16 } ?? 1 }
    for k in at.map({ [$0] }) ?? Array(0..<4) {
      // 分开写四边的：上、右、下、左，少写的跟对边
      let word = words.isEmpty ? "" : words.count == 1 || at != nil ? words[0] : words[words.count == 4 ? k : words.count == 3 ? [0, 1, 2, 1][k] : k % 2]
      switch what {
      case nil:
        border[k] = Edge(drawn: words.contains(where: styles.contains))
        for w in words {
          if w.first?.isNumber == true || w.first == "." { border[k].width = pixels(w) } else if let c = Self.rgb(w) { border[k].color = Self.hex(c) }
        }
      case "style": border[k].drawn = styles.contains(word)
      case "width": border[k].width = pixels(word)
      case "color": border[k].color = Self.rgb(word).map(Self.hex)
      default: break
      }
    }
  }

  /// 换成 em；百分比当作有就行
  private static func em(_ v: String) -> Double? {
    for (unit, k) in [("rem", 1.0), ("em", 1.0), ("px", 1 / 16.0), ("pt", 1 / 12.0), ("%", 0.2)] where v.hasSuffix(unit) {
      return Double(v.dropLast(unit.count).trimmingCharacters(in: .whitespaces)).map { $0 * k }
    }
    return Double(v) == 0 ? 0 : nil
  }

  private static func size(_ v: String, _ parent: Double) -> Double? {
    let words: [String: Double] = ["xx-small": 0.6, "x-small": 0.75, "small": 0.85, "medium": 1, "large": 1.2, "x-large": 1.5, "xx-large": 2, "smaller": parent * 0.85, "larger": parent * 1.2]
    if let n = words[v] { return n }
    let n: Double? =
      v.hasSuffix("%") ? Double(v.dropLast()).map { $0 / 100 * parent }
      : v.hasSuffix("em") && !v.hasSuffix("rem") ? em(v).map { $0 * parent } : em(v)
    return n.flatMap { $0 > 0.2 && $0 < 8 ? $0 : nil }
  }

  /// 只看第一个认得的名字：后面的是备用
  private static func font(_ v: String) -> Font {
    for name in v.split(separator: ",") {
      let n = name.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")).lowercased()
      if n.contains("楷") || n.contains("kai") || n == "kt" { return .kai }
      if n.contains("仿宋") || n.contains("fangsong") || n == "fs" { return .fang }
      if ["宋", "黑", "song", "hei", "serif", "明", "圆"].contains(where: n.contains) || n == "zw" || n == "ht" { return .text }
    }
    return .text
  }

  private static func hex(_ c: [Int]) -> String { c.map { String(format: "%02x", $0) }.joined() }

  /// 边框、底色用：黑白灰也要。认不出来、透明是 nil
  private static func rgb(_ v: String) -> [Int]? {
    if v.hasPrefix("rgba"), let a = v.split(whereSeparator: { !$0.isNumber && $0 != "." }).dropFirst(3).first.flatMap({ Double($0) }), a < 0.05 { return nil }
    let words: [String: String] = [
      "black": "000000", "white": "ffffff", "gray": "808080", "grey": "808080", "silver": "c0c0c0", "lightgray": "d3d3d3", "lightgrey": "d3d3d3",
      "darkgray": "a9a9a9", "whitesmoke": "f5f5f5", "red": "c0392b", "blue": "2457a6", "green": "2e7d32", "brown": "8b4a2b", "maroon": "800000",
      "navy": "1f3a6d", "orange": "c8670a", "purple": "6b2f8a", "yellow": "ffff00", "beige": "f5f5dc", "lightblue": "add8e6", "pink": "ffc0cb",
    ]
    return components(words[v].map { "#" + $0 } ?? v)
  }

  private static func components(_ v: String) -> [Int]? {
    if v.hasPrefix("#") {
      var h = String(v.dropFirst())
      if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
      guard h.count == 6, let n = Int(h, radix: 16) else { return nil }
      return [n >> 16, n >> 8 & 255, n & 255]
    }
    guard v.hasPrefix("rgb") else { return nil }
    let out = v.split { !$0.isNumber && $0 != "." }.prefix(3).compactMap { Double($0).map { Int(min(255, max(0, $0))) } }
    return out.count == 3 ? out : nil
  }

  /// 认不出来是 nil，黑白灰是空串
  private static func color(_ v: String) -> String? {
    var rgb: [Int] = []
    if v.hasPrefix("#") || v.hasPrefix("rgb") {
      guard let c = components(v) else { return nil }
      rgb = c
    } else {
      let words = ["black": "", "white": "", "gray": "", "grey": "", "inherit": nil, "red": "c0392b", "blue": "2457a6", "green": "2e7d32", "brown": "8b4a2b", "maroon": "800000", "navy": "1f3a6d", "orange": "c8670a", "purple": "6b2f8a"] as [String: String?]
      return words[v] ?? nil
    }
    guard rgb.max()! - rgb.min()! > 48 else { return "" }
    return rgb.map { String(format: "%02x", $0) }.joined()
  }
}

struct BookStyleSheet: Sendable {
  struct Declaration: Sendable { var name: String; var value: String; var important = false }
  fileprivate struct Compound: Sendable {
    var tag: String?
    var id: String?
    var classes: [String] = []
    /// 和前一个的关系：直接套着（>）还是隔几层都行
    var child = false
  }
  fileprivate struct Rule: Sendable {
    var selector: [Compound]
    var weight: Int
    var declarations: [Declaration]
  }
  struct Element: Sendable {
    var tag: String
    var id: String?
    var classes: [String]
    init(_ t: MarkupToken) {
      tag = t.name
      id = t.attrs["id"]
      classes = t.attrs["class"]?.split(maxSplits: 16, whereSeparator: \.isWhitespace).prefix(16).map(String.init) ?? []
    }
  }

  private var rules: [Rule] = []
  /// 选择器最后一节的 class、标签 → 规则下标
  private var byKey: [String: [Int]] = [:]

  private static let known: Set<String> = [
    "text-align", "text-indent", "font-family", "font-size", "font-weight", "font-style", "color", "display", "margin", "margin-left", "width", "float", "clear",
    "background", "background-color",
  ]
  /// 一本书的 CSS 再多也只认这么多条
  private static let maxRules = 20_000
  /// 同一个 class 或标签的规则、一条规则里的声明、一个元素用上的规则也有上限：书的内容不可信，免得打开时卡住
  private static let maxPerKey = 500, maxDeclarations = 40, maxHits = 50

  init(_ sheets: [String]) { for s in sheets { add(s) } }

  private mutating func add(_ css: String) {
    let b = Array(css.utf8)
    var i = 0, start = 0
    func string(_ r: Range<Int>) -> String { String(decoding: b[r], as: UTF8.self) }
    var clean: [UInt8] = []
    clean.reserveCapacity(b.count)
    while i < b.count {
      if b[i] == UInt8(ascii: "/"), i + 1 < b.count, b[i + 1] == UInt8(ascii: "*") {
        i += 2
        while i < b.count, !(b[i] == UInt8(ascii: "*") && i + 1 < b.count && b[i + 1] == UInt8(ascii: "/")) { i += 1 }
        i += 2
      } else {
        clean.append(b[i])
        i += 1
      }
    }
    i = 0
    func text(_ lo: Int, _ hi: Int) -> String { String(decoding: clean[lo..<hi], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    while i < clean.count, rules.count < Self.maxRules {
      if clean[i] == UInt8(ascii: ";") {
        // @charset、@import
        start = i + 1
      } else if clean[i] == UInt8(ascii: "{") {
        let head = text(start, i)
        var depth = 1, j = i + 1
        while j < clean.count, depth > 0 {
          if clean[j] == UInt8(ascii: "{") { depth += 1 } else if clean[j] == UInt8(ascii: "}") { depth -= 1 }
          j += 1
        }
        // @media、@font-face 这些整段跳过
        if !head.hasPrefix("@") {
          let list = Self.declarations(text(i + 1, max(i + 1, j - 1)))
          if !list.isEmpty { for s in head.split(separator: ",") where rules.count < Self.maxRules { add(rule: String(s), list) } }
        }
        i = j
        start = j
        continue
      }
      i += 1
    }
  }

  static func declarations(_ s: String) -> [Declaration] {
    let all: [Declaration] = s.split(separator: ";").compactMap { part in
      let kv = part.split(separator: ":", maxSplits: 1)
      guard kv.count == 2 else { return nil }
      let name = kv[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard known.contains(name) || name.hasPrefix("border") else { return nil }
      let raw = kv[1].lowercased(), plain = raw.replacing(/!\s*important/, with: "")
      return Declaration(name: name, value: plain.split(whereSeparator: \.isWhitespace).joined(separator: " "), important: plain != raw)
    }
    return Array(all.suffix(maxDeclarations))
  }

  private mutating func add(rule text: String, _ d: [Declaration]) {
    // 属性、伪类、相邻选择器不认
    guard !text.contains(where: { "[:+~*".contains($0) }) else { return }
    var selector: [Compound] = [], child = false
    for part in text.replacing(">", with: " > ").split(whereSeparator: \.isWhitespace) {
      if part == ">" {
        child = true
        continue
      }
      var c = Compound(child: child), kind: Character = " ", word = ""
      func flush() {
        guard !word.isEmpty else { return }
        switch kind {
        case ".": c.classes.append(word)
        case "#": c.id = word
        default: c.tag = word.lowercased()
        }
        word = ""
      }
      for ch in part {
        if ch == "." || ch == "#" {
          flush()
          kind = ch
        } else {
          word.append(ch)
        }
      }
      flush()
      child = false
      selector.append(c)
    }
    guard let last = selector.last, selector.count <= 8 else { return }
    let weight = selector.reduce(0) { $0 + ($1.id == nil ? 0 : 10_000) + $1.classes.count * 100 + ($1.tag == nil ? 0 : 1) }
    let key = last.classes.first.map { "." + $0 } ?? last.id.map { "#" + $0 } ?? last.tag ?? ""
    guard byKey[key, default: []].count < Self.maxPerKey else { return }
    byKey[key, default: []].append(rules.count)
    rules.append(Rule(selector: selector, weight: weight, declarations: d))
  }

  /// path：从最外层到这个元素
  func look(_ path: [Element], inline: String?, parent: BookLook) -> BookLook {
    var out = parent
    out.dropOwn()
    guard let e = path.last else { return out }
    // 浏览器自带的
    switch e.tag {
    case "h1", "h2", "h3", "h4", "h5", "h6", "b", "strong", "th": out.bold = true
    case "i", "em", "cite", "dfn", "var", "address": out.italic = true
    case "center": out.align = .center
    default: break
    }
    var hits: [Int] = []
    for k in [e.tag] + e.classes.map({ "." + $0 }) + (e.id.map { ["#" + $0] } ?? []) {
      for r in byKey[k] ?? [] where Self.matches(rules[r].selector, path) { hits.append(r) }
    }
    hits.sort { (rules[$0].weight, $0) < (rules[$1].weight, $1) }
    let own = inline.map(Self.declarations) ?? []
    // 写了 !important 的最后算
    for important in [false, true] {
      for r in hits.suffix(Self.maxHits) { for d in rules[r].declarations where d.important == important { out.apply(d, parentSize: parent.size) } }
      for d in own where d.important == important { out.apply(d, parentSize: parent.size) }
    }
    return out
  }

  private static func matches(_ s: [Compound], _ path: [Element]) -> Bool {
    func one(_ c: Compound, _ e: Element) -> Bool {
      (c.tag == nil || c.tag == e.tag) && (c.id == nil || c.id == e.id) && c.classes.allSatisfy(e.classes.contains)
    }
    guard let last = s.last, let e = path.last, one(last, e) else { return false }
    var k = s.count - 2, at = path.count - 2, direct = last.child
    while k >= 0 {
      guard at >= 0 else { return false }
      if one(s[k], path[at]) {
        direct = s[k].child
        k -= 1
      } else if direct {
        return false
      }
      at -= 1
    }
    return true
  }
}

// MARK: - 一个文件里每个元素的样子

extension BookMarkup {
  /// 和 tokens 一一对应；只有开标签的有意义
  struct Looks: Sendable {
    var of: [Int: BookLook] = [:]
    /// 正文多数是这个样子
    var usual = BookLook()
  }

  private static let implicit: Set<String> = ["p", "li", "dt", "dd", "tr", "td", "th"]

  func looks(_ sheet: BookStyleSheet) -> Looks {
    var out = Looks()
    var path = roots.map(BookStyleSheet.Element.init)
    var base = BookLook()
    for (i, r) in roots.enumerated() { base = sheet.look(Array(path[...i]), inline: r.attrs["style"], parent: base) }
    var stack: [BookLook] = []
    var fonts: [BookLook.Font: Int] = [:], sizes: [Int: Int] = [:], colors: [String: Int] = [:]
    func pop() {
      stack.removeLast()
      path.removeLast()
    }
    for (i, t) in tokens.enumerated() {
      switch t.kind {
      case .text:
        let look = stack.last ?? base
        let n = TextCount(t.text).chars
        guard n > 0, !path.contains(where: { $0.tag.count == 2 && $0.tag.hasPrefix("h") && $0.tag != "hr" }) else { continue }
        fonts[look.font, default: 0] += n
        sizes[Int((look.size * 100).rounded()), default: 0] += n
        colors[look.color ?? "", default: 0] += n
      case .open:
        if Self.implicit.contains(t.name), path.last?.tag == t.name, !stack.isEmpty { pop() }
        path.append(.init(t))
        let look = sheet.look(path, inline: t.attrs["style"], parent: stack.last ?? base)
        out.of[i] = look
        // 太深的不再往下传，免得故意套很多层的文件拖慢
        if t.selfClosing || Self.void.contains(t.name) || stack.count >= 128 { path.removeLast() } else { stack.append(look) }
      case .close:
        guard let k = path.lastIndex(where: { $0.tag == t.name }), k >= roots.count else { continue }
        while path.count > k { pop() }
      }
    }
    func most<K: Comparable>(_ d: [K: Int]) -> K? { d.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key }
    out.usual.font = fonts.max { $0.value < $1.value }?.key ?? .text
    out.usual.size = most(sizes).map { Double($0) / 100 } ?? 1
    out.usual.color = most(colors).flatMap { $0.isEmpty ? nil : $0 }
    return out
  }

  /// 图片夹在字里（生僻字、注释号）：2 = 两边都是字，1 = 只有一边，0 = 单独一块
  func inlineImage(_ at: Int) -> Int {
    func touches(_ step: Int) -> Bool {
      var k = at + step
      while tokens.indices.contains(k), abs(k - at) < 12 {
        let t = tokens[k]
        if t.kind == .text { if TextCount(t.text).chars > 0 { return true } } else if t.name == "br" || t.name == "img" || Self.isBlock(t.name) { return false }
        k += step
      }
      return false
    }
    return (touches(-1) ? 1 : 0) + (touches(1) ? 1 : 0)
  }
}

/// 写 HTML 时：比外面已经写出去的多了什么，才写成属性
struct LookWriter {
  let usual: BookLook
  static let sizes = [75, 80, 85, 90, 100, 110, 120, 130, 140, 150, 175, 200]

  private func size(_ s: Double) -> Int {
    let k = s / usual.size * 100
    return Self.sizes.min { abs(Double($0) - k) < abs(Double($1) - k) } ?? 100
  }
  private func font(_ f: BookLook.Font) -> BookLook.Font { f == usual.font ? .text : f }
  private func color(_ c: String?) -> String? { c == usual.color ? nil : c }

  /// 边框和底色。表格的线由阅读页画，单元格只要底色
  private func box(_ tag: String, _ look: BookLook, _ put: (String, String) -> Void) {
    guard !["table", "hr"].contains(tag) else { return }
    if let f = look.fill {
      put("fill", f)
      let c = [0, 2, 4].map { k in Int(f.dropFirst(k).prefix(2), radix: 16) ?? 0 }
      // 深底多半配白字：阅读页会把底色调淡，字仍用正文的颜色
      if c[0] * 299 + c[1] * 587 + c[2] * 114 < 150_000 { put("deep", "") }
    }
    guard tag != "td", tag != "th" else { return }
    let sides = zip("trbl", look.border).filter(\.1.shows)
    guard !sides.isEmpty else { return }
    put("border", String(sides.map(\.0)))
    if sides.contains(where: { $0.1.width >= 2 }) { put("thick", "") }
    if let c = sides.lazy.compactMap(\.1.color).first, c != "ffffff" { put("line", c) }
  }

  /// outer：外面写出去的元素的样子
  func attrs(_ tag: String, _ look: BookLook, outer: BookLook) -> String {
    var out = ""
    func put(_ name: String, _ value: String) { out += " data-verso-\(name)=\"\(value)\"" }
    if look.hidden { put("hidden", "") }
    let heading = tag.count == 2 && tag.hasPrefix("h") && tag != "hr"
    if BookMarkup.isBlock(tag) {
      if look.align != outer.align { put("align", look.align.rawValue) }
      if tag == "p" || tag == "div", let n = look.indent { put("indent", n > 0 ? "1" : "0") }
      if look.inset, look.float == nil, tag == "p" || tag == "div" { put("inset", "") }
      if let f = look.float, !heading, !["td", "th", "li", "hr"].contains(tag), look.width ?? 0 <= 60 {
        put("float", f.rawValue)
        if let w = look.width { put("width", "\(w)") }
      }
      if let c = look.clear { put("clear", c.rawValue) }
      box(tag, look, put)
    }
    if font(look.font) != font(outer.font) { put("font", font(look.font).rawValue) }
    // 上标有自己的大小；标题的大小、粗细统一由阅读页定
    if !heading, tag != "sup", tag != "sub", size(look.size) != size(outer.size) { put("size", "\(size(look.size))") }
    let bold = outer.bold || heading || ["b", "strong", "th"].contains(tag)
    if !heading, look.bold != bold { put("bold", look.bold ? "1" : "0") }
    let italic = outer.italic || ["i", "em", "cite", "dfn", "var", "address"].contains(tag)
    if look.italic != italic { put("italic", look.italic ? "1" : "0") }
    if tag != "a", let c = color(look.color), c != color(outer.color) { put("color", c) }
    return out
  }
}
