// xml2js@0.5.0（默认选项）对象模型的复刻：TS 版用 rss-parser → xml2js → sax（strict）解析 XML，
// 字段取值规则（纯文本元素变字符串、空白文本丢弃、子元素一律数组、文本与属性的 _ / $ 键）都依赖这个对象模型。
// 底层用 Foundation 的 XMLParser（libxml2），并在解析前做两处输入处理来贴近 sax：
// 1. sax 用的是 HTML 实体表：XML 正文里的 &nbsp; 等能解码 → 先换成数字字符引用（SaxEntities）。
// 2. sax 不做行尾规范化：\r 会保留 → 先换成占位字符，解析完再换回来。

import Foundation

/// JS 值：xml2js 产出的字符串 / 对象 / 数组
indirect enum JV {
  case s(String)
  case o(XObject)
  case a([JV])

  var string: String? { if case .s(let v) = self { v } else { nil } }
  var object: XObject? { if case .o(let v) = self { v } else { nil } }
  var array: [JV]? { if case .a(let v) = self { v } else { nil } }

  /// JS 真值：空字符串为假，对象和数组为真
  var truthy: Bool {
    switch self {
    case .s(let v): !v.isEmpty
    case .o, .a: true
    }
  }

  /// `value[key]`：只有对象有子键（字符串、数组按 undefined 处理）
  subscript(key: String) -> [JV]? { object?.children[key] }
}

/// xml2js 的元素对象：可选的 `_`（直接文本）、`$`（属性）、按首次出现顺序排列的子元素数组
final class XObject {
  var text: String?
  var attrs: [(String, String)]?
  var keys: [String] = []
  var children: [String: [JV]] = [:]

  func attr(_ name: String) -> String? { attrs?.first { $0.0 == name }?.1 }

  func append(_ name: String, _ v: JV) {
    if children[name] == nil {
      keys.append(name)
      children[name] = [v]
    } else {
      children[name]!.append(v)
    }
  }

  var isEmpty: Bool { text == nil && attrs == nil && keys.isEmpty }
}

enum XMLObjectTree {
  static let crPlaceholder = Unicode.Scalar(UInt32(0xFDD0))!  // 非字符码位，正常内容里不会出现

  struct ParseError: Error, CustomStringConvertible {
    var description: String
  }

  /// 返回 `{ rootName: value }`；空白输入返回 nil（xml2js 回调 null，rss-parser 报 "Unable to parse XML."）
  static func parse(_ body: String) throws -> (String, JV)? {
    var s = body
    if s.unicodeScalars.first == "\u{FEFF}" { s.unicodeScalars.removeFirst() }
    if s.jsTrimmed.isEmpty { return nil }
    let prepared = prepare(s)
    let parser = XMLParser(data: Data(prepared.utf8))
    parser.shouldProcessNamespaces = false
    parser.shouldReportNamespacePrefixes = true
    parser.shouldResolveExternalEntities = false
    let builder = Builder()
    parser.delegate = builder
    guard parser.parse(), builder.error == nil, let root = builder.result else {
      throw ParseError(description: builder.error ?? parser.parserError.map { "\($0)" } ?? "Unable to parse XML.")
    }
    return root
  }

  /// 输入处理：XML 声明里的编码改成 UTF-8（正文已经按 UTF-8 解码）；HTML 命名实体 → 数字引用；\r → 占位字符
  static func prepare(_ s: String) -> String {
    var src = Array(s.unicodeScalars)
    // XML 声明
    if src.starts(with: Array("<?xml".unicodeScalars)), let end = firstIndex(of: "?>", in: src, from: 0) {
      let decl = String(String.UnicodeScalarView(src[0..<end]))
      let fixed = decl.replacingOccurrences(of: #"encoding\s*=\s*(["'])[^"']*\1"#, with: #"encoding="UTF-8""#, options: .regularExpression)
      src = Array(fixed.unicodeScalars) + src[end...]
    }
    var out: [Unicode.Scalar] = []
    out.reserveCapacity(src.count)
    var i = 0
    let n = src.count
    func starts(_ lit: String, at p: Int) -> Bool {
      let l = Array(lit.unicodeScalars)
      return p + l.count <= n && Array(src[p..<(p + l.count)]) == l
    }
    while i < n {
      let c = src[i]
      if c == "<", starts("<![CDATA[", at: i) {
        let end = firstIndex(of: "]]>", in: src, from: i) ?? n
        let stop = min(end + 3, n)
        for k in i..<stop { out.append(src[k] == "\r" ? crPlaceholder : src[k]) }
        i = stop
      } else if c == "<", starts("<!--", at: i) {
        let end = firstIndex(of: "-->", in: src, from: i + 4) ?? n
        let stop = min(end + 3, n)
        out += src[i..<stop]
        i = stop
      } else if c == "&" {
        // 实体引用：&name; → 数字引用（XML 自带的 5 个保持原样）
        var j = i + 1
        while j < n, j - i <= 40, src[j] != ";", src[j] != "&", src[j] != "<", !isSpace(src[j]) { j += 1 }
        if j < n, src[j] == ";", j > i + 1 {
          let name = String(String.UnicodeScalarView(src[(i + 1)..<j]))
          if let rep = entityReplacement(name) {
            out += rep.unicodeScalars
            i = j + 1
            continue
          }
        }
        out.append(c)
        i += 1
      } else {
        out.append(c == "\r" ? crPlaceholder : c)
        i += 1
      }
    }
    return String(String.UnicodeScalarView(out))
  }

  static func isSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" || c == "\n" || c == "\r" }

  static func firstIndex(of lit: String, in s: [Unicode.Scalar], from: Int) -> Int? {
    let l = Array(lit.unicodeScalars)
    guard l.count <= s.count else { return nil }
    var i = from
    while i + l.count <= s.count {
      if s[i] == l[0], Array(s[i..<(i + l.count)]) == l { return i }
      i += 1
    }
    return nil
  }

  static let xmlEntities: Set<String> = ["amp", "lt", "gt", "quot", "apos"]

  /// sax parseEntity 的规则：先原样查表，再查小写；数字引用大小写不敏感（&#X41; 在 libxml2 里非法，统一成小写 x）
  static func entityReplacement(_ name: String) -> String? {
    if xmlEntities.contains(name) { return nil }
    if let cp = SaxEntities.table[name] ?? SaxEntities.table[name.lowercased()] { return "&#\(cp);" }
    if name.hasPrefix("#X") { return "&#x" + name.dropFirst(2) + ";" }
    return nil
  }

  static func restoreCR(_ s: String) -> String {
    guard s.unicodeScalars.contains(crPlaceholder) else { return s }
    return String(String.UnicodeScalarView(s.unicodeScalars.map { $0 == crPlaceholder ? "\r" : $0 }))
  }

  /// 判断 JS 正则 /^\s*$/
  static func isJSWhitespaceOnly(_ s: String) -> Bool {
    s.unicodeScalars.allSatisfy { c in
      switch c.value {
      case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
      default: false
      }
    }
  }

  final class Builder: NSObject, XMLParserDelegate {
    struct Frame {
      var name: String
      var obj = XObject()
      var text = ""
      var cdata = false
    }
    var stack: [Frame] = []
    var result: (String, JV)?
    var error: String?
    var pendingPrefixes: [(String, String)] = []

    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
      pendingPrefixes.append((prefix.isEmpty ? "xmlns" : "xmlns:\(prefix)", namespaceURI))
    }

    func parser(
      _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
      attributes attributeDict: [String: String] = [:]
    ) {
      let f = Frame(name: elementName)
      // 命名空间声明（xmlns / xmlns:x）也是属性（rss-parser 靠 rss.$['xmlns:itunes'] 判断播客）
      var attrs = pendingPrefixes
      pendingPrefixes = []
      for (k, v) in attributeDict.sorted(by: { $0.key < $1.key }) where !attrs.contains(where: { $0.0 == k }) {
        attrs.append((k, XMLObjectTree.restoreCR(v)))
      }
      if !attrs.isEmpty { f.obj.attrs = attrs }
      stack.append(f)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
      guard !stack.isEmpty else { return }
      stack[stack.count - 1].text += string
    }

    func parser(_ parser: XMLParser, foundIgnorableWhitespace whitespaceString: String) {
      self.parser(parser, foundCharacters: whitespaceString)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
      guard !stack.isEmpty else { return }
      stack[stack.count - 1].text += String(decoding: CDATABlock, as: UTF8.self)
      stack[stack.count - 1].cdata = true
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
      guard let f = stack.popLast() else { return }
      let text = XMLObjectTree.restoreCR(f.text)
      var emptyStr = ""
      var value: JV
      if XMLObjectTree.isJSWhitespaceOnly(text), !f.cdata {
        emptyStr = text
        value = .o(f.obj)
      } else {
        f.obj.text = text
        value = f.obj.attrs == nil && f.obj.keys.isEmpty ? .s(text) : .o(f.obj)
      }
      if case .o(let o) = value, o.isEmpty { value = .s(emptyStr) }
      if stack.isEmpty {
        result = (f.name, value)
      } else {
        stack[stack.count - 1].obj.append(f.name, value)
      }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: any Error) {
      if error == nil { error = "\(parseError)" }
    }
  }
}

/// xml2js Builder（rss-parser getContent 对非文本内容用它重建 XML）：根元素名 div、无声明、不缩进
enum XMLBuilderLite {
  static func render(rootName: String, _ obj: XObject) -> String {
    var out = ""
    element(rootName, obj, &out)
    return out
  }

  static func element(_ name: String, _ obj: XObject, _ out: inout String) {
    out += "<" + name
    for (k, v) in obj.attrs ?? [] { out += " \(k)=\"\(escapeAttr(v))\"" }
    var inner = ""
    if let t = obj.text { inner += escapeText(t) }
    for key in obj.keys {
      for child in obj.children[key] ?? [] {
        switch child {
        case .s(let s): inner += s.isEmpty ? "<\(key)/>" : "<\(key)>\(escapeText(s))</\(key)>"
        case .o(let o): element(key, o, &inner)
        case .a: break
        }
      }
    }
    out += inner.isEmpty ? "/>" : ">" + inner + "</\(name)>"
  }

  static func escapeText(_ s: String) -> String {
    var o = ""
    for c in s.unicodeScalars {
      switch c {
      case "&": o += "&amp;"
      case "<": o += "&lt;"
      case ">": o += "&gt;"
      case "\r": o += "&#xD;"
      default: o.unicodeScalars.append(c)
      }
    }
    return o
  }

  static func escapeAttr(_ s: String) -> String {
    var o = ""
    for c in s.unicodeScalars {
      switch c {
      case "&": o += "&amp;"
      case "<": o += "&lt;"
      case "\"": o += "&quot;"
      case "\t": o += "&#x9;"
      case "\n": o += "&#xA;"
      case "\r": o += "&#xD;"
      default: o.unicodeScalars.append(c)
      }
    }
    return o
  }
}
