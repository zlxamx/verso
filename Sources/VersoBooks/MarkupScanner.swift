// 宽松的 XML / HTML 扫描器：书里的 OPF、NCX、导航和正文都用它读。
// 不认 DTD，不展开自定义实体，也不取任何外部资源，所以没有外部实体、实体膨胀这类问题；
// 标签没配对、有未定义实体的书也能读。只负责切成记号，安全由输出时的白名单、阅读页的净化和 CSP 保证。

import Foundation

struct MarkupToken: Sendable {
  enum Kind: Sendable { case text, open, close }
  var kind: Kind
  /// 小写；带前缀的保留前缀（dc:title）
  var name = ""
  var attrs: [String: String] = [:]
  /// 文字：已把实体换成字符
  var text = ""
  /// <br/> 这种
  var selfClosing = false

  /// 去掉前缀的名字
  var local: String { name.split(separator: ":").last.map(String.init) ?? name }
}

enum MarkupScanner {
  /// 单个文件最多这么多记号
  static let maxTokens = 2_000_000

  static func scan(_ b: [UInt8]) -> [MarkupToken] {
    var out: [MarkupToken] = []
    var i = 0, textStart = 0
    let n = b.count
    // 见过没配对的声明：以后都只找下一个 >，免得每个都从头扫到尾
    var brokenDeclaration = false

    func flush(_ end: Int) {
      guard end > textStart else { return }
      out.append(MarkupToken(kind: .text, text: decode(b[textStart..<end])))
    }
    func find(_ pattern: StaticString, from: Int) -> Int? {
      let p = pattern.withUTF8Buffer { Array($0) }
      guard n >= p.count else { return nil }
      var k = from
      while k <= n - p.count {
        if b[k] == p[0], (1..<p.count).allSatisfy({ b[k + $0] == p[$0] }) { return k }
        k += 1
      }
      return nil
    }
    func starts(_ s: StaticString, at: Int) -> Bool {
      s.withUTF8Buffer { p in at + p.count <= n && (0..<p.count).allSatisfy { lower(b[at + $0]) == p[$0] } }
    }

    while i < n, out.count < maxTokens {
      guard b[i] == UInt8(ascii: "<"), i + 1 < n else {
        i += 1
        continue
      }
      let c = b[i + 1]
      if c == UInt8(ascii: "!") {
        flush(i)
        if starts("<!--", at: i) {
          i = find("-->", from: i + 4).map { $0 + 3 } ?? n
        } else if starts("<![cdata[", at: i) {
          let end = find("]]>", from: i + 9) ?? n
          if end > i + 9 { out.append(MarkupToken(kind: .text, text: String(decoding: b[(i + 9)..<end], as: UTF8.self))) }
          i = min(n, end + 3)
        } else {
          if !brokenDeclaration, let end = skipDeclaration(b, i) {
            i = end
          } else {
            brokenDeclaration = true
            while i < n, b[i] != UInt8(ascii: ">") { i += 1 }
            i = min(n, i + 1)
          }
        }
        textStart = i
      } else if c == UInt8(ascii: "?") {
        flush(i)
        i = find("?>", from: i + 2).map { $0 + 2 } ?? n
        textStart = i
      } else if c == UInt8(ascii: "/"), i + 2 < n, isNameStart(b[i + 2]) {
        flush(i)
        var j = i + 2
        while j < n, isName(b[j]) { j += 1 }
        out.append(MarkupToken(kind: .close, name: name(b[(i + 2)..<j])))
        while j < n, b[j] != UInt8(ascii: ">") { j += 1 }
        i = min(n, j + 1)
        textStart = i
      } else if isNameStart(c) {
        flush(i)
        let (token, next) = openTag(b, i)
        out.append(token)
        i = next
        // 脚本和样式里的 < 不是标签：脚本整段丢掉，样式当作一段文字
        if !token.selfClosing, token.local == "script" || token.local == "style" {
          var j = i
          let close: StaticString = token.local == "script" ? "</script" : "</style"
          while j < n, !starts(close, at: j) { j += 1 }
          if token.local == "style", j > i { out.append(MarkupToken(kind: .text, text: String(decoding: b[i..<j], as: UTF8.self))) }
          i = j
        }
        textStart = i
      } else {
        i += 1
      }
    }
    flush(min(i, n))
    return out
  }

  /// <!DOCTYPE … [ … ]>：连同里面的实体定义一起跳过；引号或括号没配对时为 nil
  private static func skipDeclaration(_ b: [UInt8], _ start: Int) -> Int? {
    var i = start, depth = 0
    var quote: UInt8?
    while i < b.count {
      let c = b[i]
      if let q = quote {
        if c == q { quote = nil }
      } else if c == UInt8(ascii: "\"") || c == UInt8(ascii: "'") {
        quote = c
      } else if c == UInt8(ascii: "[") {
        depth += 1
      } else if c == UInt8(ascii: "]") {
        depth -= 1
      } else if c == UInt8(ascii: ">"), depth <= 0 {
        return i + 1
      }
      i += 1
    }
    return nil
  }

  private static func openTag(_ b: [UInt8], _ start: Int) -> (MarkupToken, Int) {
    let n = b.count
    var j = start + 1
    while j < n, isName(b[j]) { j += 1 }
    var t = MarkupToken(kind: .open, name: name(b[(start + 1)..<j]))
    while j < n {
      while j < n, isSpace(b[j]) { j += 1 }
      guard j < n else { break }
      if b[j] == UInt8(ascii: ">") { return (t, j + 1) }
      if b[j] == UInt8(ascii: "/") {
        if j + 1 < n, b[j + 1] == UInt8(ascii: ">") {
          t.selfClosing = true
          return (t, j + 2)
        }
        j += 1
        continue
      }
      let nameStart = j
      while j < n, !isSpace(b[j]), b[j] != UInt8(ascii: "="), b[j] != UInt8(ascii: ">"), b[j] != UInt8(ascii: "/") { j += 1 }
      if j == nameStart {
        j += 1
        continue
      }
      let key = name(b[nameStart..<j])
      while j < n, isSpace(b[j]) { j += 1 }
      var value = ""
      if j < n, b[j] == UInt8(ascii: "=") {
        j += 1
        while j < n, isSpace(b[j]) { j += 1 }
        if j < n, b[j] == UInt8(ascii: "\"") || b[j] == UInt8(ascii: "'") {
          let q = b[j]
          let s = j + 1
          j = s
          while j < n, b[j] != q { j += 1 }
          value = decode(b[s..<j])
          j += 1
        } else {
          let s = j
          while j < n, !isSpace(b[j]), b[j] != UInt8(ascii: ">") { j += 1 }
          value = decode(b[s..<j])
        }
      }
      if t.attrs[key] == nil { t.attrs[key] = value }
    }
    return (t, n)
  }

  private static func lower(_ c: UInt8) -> UInt8 { c >= 65 && c <= 90 ? c + 32 : c }
  private static func isSpace(_ c: UInt8) -> Bool { c == 32 || (c >= 9 && c <= 13) }
  private static func isNameStart(_ c: UInt8) -> Bool { (lower(c) >= 97 && lower(c) <= 122) || c == 95 || c >= 128 }
  private static func isName(_ c: UInt8) -> Bool { isNameStart(c) || (c >= 48 && c <= 58) || c == 45 || c == 46 }
  private static func name(_ b: ArraySlice<UInt8>) -> String { String(decoding: b.map(lower), as: UTF8.self) }

  // MARK: - 实体

  private static let named: [String: String] = [
    "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{a0}", "ensp": "\u{2002}", "emsp": "\u{2003}",
    "thinsp": "\u{2009}", "shy": "\u{ad}", "zwnj": "\u{200c}", "zwj": "\u{200d}", "ndash": "–", "mdash": "—", "hellip": "…", "lsquo": "‘",
    "rsquo": "’", "sbquo": "‚", "ldquo": "“", "rdquo": "”", "bdquo": "„", "laquo": "«", "raquo": "»", "lsaquo": "‹", "rsaquo": "›",
    "bull": "•", "middot": "·", "copy": "©", "reg": "®", "trade": "™", "deg": "°", "plusmn": "±", "times": "×", "divide": "÷",
    "frac12": "½", "frac14": "¼", "frac34": "¾", "sect": "§", "para": "¶", "dagger": "†", "Dagger": "‡", "prime": "′", "Prime": "″",
    "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "iexcl": "¡", "iquest": "¿", "sup1": "¹", "sup2": "²", "sup3": "³", "ordf": "ª",
    "ordm": "º", "larr": "←", "uarr": "↑", "rarr": "→", "darr": "↓", "harr": "↔", "infin": "∞", "ne": "≠", "le": "≤", "ge": "≥",
    "asymp": "≈", "equiv": "≡", "minus": "−", "radic": "√", "sum": "∑", "part": "∂", "permil": "‰", "micro": "µ", "szlig": "ß",
    "agrave": "à", "aacute": "á", "acirc": "â", "atilde": "ã", "auml": "ä", "aring": "å", "aelig": "æ", "ccedil": "ç", "egrave": "è",
    "eacute": "é", "ecirc": "ê", "euml": "ë", "igrave": "ì", "iacute": "í", "icirc": "î", "iuml": "ï", "ntilde": "ñ", "ograve": "ò",
    "oacute": "ó", "ocirc": "ô", "otilde": "õ", "ouml": "ö", "oslash": "ø", "ugrave": "ù", "uacute": "ú", "ucirc": "û", "uuml": "ü",
    "yacute": "ý", "yuml": "ÿ", "Agrave": "À", "Aacute": "Á", "Acirc": "Â", "Atilde": "Ã", "Auml": "Ä", "Aring": "Å", "AElig": "Æ",
    "Ccedil": "Ç", "Egrave": "È", "Eacute": "É", "Ecirc": "Ê", "Euml": "Ë", "Iacute": "Í", "Icirc": "Î", "Iuml": "Ï", "Ntilde": "Ñ",
    "Oacute": "Ó", "Ocirc": "Ô", "Otilde": "Õ", "Ouml": "Ö", "Oslash": "Ø", "Uacute": "Ú", "Ucirc": "Û", "Uuml": "Ü", "oelig": "œ",
    "OElig": "Œ", "scaron": "š", "Scaron": "Š", "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "theta": "θ",
    "lambda": "λ", "mu": "μ", "pi": "π", "rho": "ρ", "sigma": "σ", "tau": "τ", "phi": "φ", "omega": "ω", "Delta": "Δ", "Sigma": "Σ",
    "Omega": "Ω",
  ]

  /// 认不出来的实体原样留着
  static func decode(_ b: ArraySlice<UInt8>) -> String {
    guard b.contains(UInt8(ascii: "&")) else { return String(decoding: b, as: UTF8.self) }
    var out: [UInt8] = []
    out.reserveCapacity(b.count)
    var i = b.startIndex
    while i < b.endIndex {
      if b[i] == UInt8(ascii: "&"), let end = b[i..<min(b.endIndex, i + 12)].firstIndex(of: UInt8(ascii: ";")) {
        let body = String(decoding: b[(i + 1)..<end], as: UTF8.self)
        var hit: String?
        if body.hasPrefix("#x") || body.hasPrefix("#X") {
          hit = UInt32(body.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
        } else if body.hasPrefix("#") {
          hit = UInt32(body.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
        } else {
          hit = named[body]
        }
        if let hit {
          out.append(contentsOf: hit.utf8)
          i = end + 1
          continue
        }
      }
      out.append(b[i])
      i += 1
    }
    return String(decoding: out, as: UTF8.self)
  }

  static func escape(_ s: String, attribute: Bool = false) -> String {
    var out = ""
    out.reserveCapacity(s.utf8.count)
    for u in s.unicodeScalars {
      switch u {
      case "&": out += "&amp;"
      case "<": out += "&lt;"
      case ">": out += "&gt;"
      case "\"" where attribute: out += "&quot;"
      // XML 里不允许的控制字符：网页里也没用
      case "\u{0}"..."\u{8}", "\u{b}", "\u{e}"..."\u{1f}": break
      default: out.unicodeScalars.append(u)
      }
    }
    return out
  }
}

/// 读 OPF、NCX、导航用的小树。节点平铺在数组里：嵌套再深也不递归
struct MarkupTree: Sendable {
  struct Node: Sendable {
    var name: String
    var local: String
    var attrs: [String: String]
    var children: [Int] = []
    var text = ""
  }
  /// nodes[0] 是虚拟的根
  private(set) var nodes = [Node(name: "", local: "", attrs: [:])]

  init(_ data: Data) {
    var stack = [0]
    for t in MarkupScanner.scan(TextDecoding.markup(data)) {
      switch t.kind {
      case .text: nodes[stack[stack.count - 1]].text += t.text
      case .open:
        nodes.append(Node(name: t.name, local: t.local, attrs: t.attrs))
        nodes[stack[stack.count - 1]].children.append(nodes.count - 1)
        if !t.selfClosing { stack.append(nodes.count - 1) }
      case .close:
        // 往上找配对的；太深就不找，免得故意不配对的文件拖慢
        if let k = stack.suffix(64).lastIndex(where: { nodes[$0].name == t.name }), k > 0 { stack.removeSubrange(k...) }
      }
    }
  }

  /// 全树里第一个 / 所有叫这个名字的（文中先后）
  func all(_ local: String) -> [Int] { nodes.indices.filter { nodes[$0].local == local } }
  func first(_ local: String) -> Int? { nodes.firstIndex { $0.local == local } }
  func children(_ i: Int, _ local: String) -> [Int] { nodes[i].children.filter { nodes[$0].local == local } }

  /// 一个节点下的全部文字，空白折叠
  func text(_ i: Int) -> String {
    var out = "", stack = [i]
    while let k = stack.popLast() {
      out += nodes[k].text + " "
      stack.append(contentsOf: nodes[k].children.reversed())
    }
    return out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}
