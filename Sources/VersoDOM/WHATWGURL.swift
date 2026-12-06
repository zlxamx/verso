// WHATWG URL Standard 的解析与序列化（纯 Swift），结果与 Node 的 `new URL(input, base)` 相同。
// 用途：TS 版存进库里的 feed_url、文章网址、正文里补全的链接都是 WHATWG 序列化结果，原生版必须逐字节一致
// （网址不同会让去重失效）。JavaScriptCore 没有 URL，DOMWorker 也用它给 dom-worker.js 提供 URL 垫片。
// 实现照着规范的「basic URL parser」状态机写，不支持 state override（setter 用不到）。
// 国际化域名：NFKC + 小写 + Punycode，是 UTS #46 的简化版（真实订阅源里几乎都是 ASCII 域名）。

import Foundation

public struct WHATWGURL: Sendable, Equatable, CustomStringConvertible {
  enum Host: Sendable, Equatable {
    case domain(String)
    case ipv4(UInt32)
    case ipv6([UInt16])
    case opaque(String)
    case empty
  }

  enum Path: Sendable, Equatable {
    case opaque(String)
    case list([String])
  }

  var scheme = ""
  var usernameValue = ""
  var passwordValue = ""
  var hostValue: Host?
  var portValue: Int?
  var pathValue: Path = .list([])
  var queryValue: String?
  var fragmentValue: String?

  /// nil 表示 `new URL(input, base)` 会抛错（base 本身解析失败也算）
  public init?(_ input: String, base: String? = nil) {
    if let base {
      guard let b = WHATWGURL(base) else { return nil }
      self.init(input, base: b)
    } else {
      guard let u = URLParser.parse(input, base: nil) else { return nil }
      self = u
    }
  }

  public init?(_ input: String, base: WHATWGURL) {
    guard let u = URLParser.parse(input, base: base) else { return nil }
    self = u
  }

  init() {}

  public static func canParse(_ input: String, base: String? = nil) -> Bool { WHATWGURL(input, base: base) != nil }

  public var isSpecial: Bool { URLParser.specialPorts.keys.contains(scheme) }

  public var description: String { href }

  public var href: String {
    var out = scheme + ":"
    if let h = hostValue {
      out += "//"
      if !usernameValue.isEmpty || !passwordValue.isEmpty {
        out += usernameValue
        if !passwordValue.isEmpty { out += ":" + passwordValue }
        out += "@"
      }
      out += Self.serialize(h)
      if let p = portValue { out += ":\(p)" }
    } else if case .list(let segs) = pathValue, segs.count > 1, segs[0].isEmpty {
      out += "/."
    }
    out += pathname
    if let q = queryValue { out += "?" + q }
    if let f = fragmentValue { out += "#" + f }
    return out
  }

  public var `protocol`: String { scheme + ":" }
  public var username: String { usernameValue }
  public var password: String { passwordValue }
  public var hostname: String { hostValue.map(Self.serialize) ?? "" }
  public var host: String {
    guard let h = hostValue else { return "" }
    return Self.serialize(h) + (portValue.map { ":\($0)" } ?? "")
  }
  public var port: String { portValue.map(String.init) ?? "" }
  public var pathname: String {
    switch pathValue {
    case .opaque(let s): s
    case .list(let segs): segs.map { "/" + $0 }.joined()
    }
  }
  public var search: String { (queryValue ?? "").isEmpty ? "" : "?" + queryValue! }
  public var hash: String { (fragmentValue ?? "").isEmpty ? "" : "#" + fragmentValue! }
  public var origin: String {
    guard isSpecial, scheme != "file", let h = hostValue else { return "null" }
    return scheme + "://" + Self.serialize(h) + (portValue.map { ":\($0)" } ?? "")
  }

  static func serialize(_ h: Host) -> String {
    switch h {
    case .domain(let s), .opaque(let s): return s
    case .empty: return ""
    case .ipv4(let v): return "\(v >> 24).\((v >> 16) & 0xFF).\((v >> 8) & 0xFF).\(v & 0xFF)"
    case .ipv6(let pieces):
      // 压缩第一段最长的连续 0（长度 ≥ 2）
      var bestStart = -1, bestLen = 1, i = 0
      while i < 8 {
        if pieces[i] == 0 {
          var j = i
          while j < 8, pieces[j] == 0 { j += 1 }
          if j - i > bestLen {
            bestStart = i
            bestLen = j - i
          }
          i = j
        } else {
          i += 1
        }
      }
      var out = "["
      var ignore0 = false
      var k = 0
      while k < 8 {
        if ignore0, pieces[k] == 0 {
          k += 1
          continue
        }
        ignore0 = false
        if k == bestStart {
          out += k == 0 ? "::" : ":"
          ignore0 = true
          k += 1
          continue
        }
        out += String(pieces[k], radix: 16)
        if k != 7 { out += ":" }
        k += 1
      }
      return out + "]"
    }
  }
}

// MARK: - 解析器

enum URLParser {
  static let specialPorts: [String: Int?] = ["ftp": 21, "file": nil, "http": 80, "https": 443, "ws": 80, "wss": 443]

  enum State {
    case schemeStart, scheme, noScheme, specialRelativeOrAuthority, pathOrAuthority, relative, relativeSlash
    case specialAuthoritySlashes, specialAuthorityIgnoreSlashes, authority, host, port
    case file, fileSlash, fileHost, pathStart, path, opaquePath, query, fragment
  }

  // 百分号编码集合（ASCII 部分；> 0x7E 的一律编码）
  static func inC0(_ c: UInt32) -> Bool { c < 0x20 || c > 0x7E }
  static func inFragment(_ c: UInt32) -> Bool { inC0(c) || c == 0x20 || c == 0x22 || c == 0x3C || c == 0x3E || c == 0x60 }
  static func inQuery(_ c: UInt32) -> Bool { inC0(c) || c == 0x20 || c == 0x22 || c == 0x23 || c == 0x3C || c == 0x3E }
  static func inSpecialQuery(_ c: UInt32) -> Bool { inQuery(c) || c == 0x27 }
  static func inPath(_ c: UInt32) -> Bool { inQuery(c) || c == 0x3F || c == 0x5E || c == 0x60 || c == 0x7B || c == 0x7D }
  static func inUserinfo(_ c: UInt32) -> Bool {
    inPath(c) || c == 0x2F || c == 0x3A || c == 0x3B || c == 0x3D || c == 0x40 || (0x5B...0x5E).contains(c) || c == 0x7C
  }

  static let hex: [Character] = Array("0123456789ABCDEF")

  static func encode(_ c: Unicode.Scalar, _ set: (UInt32) -> Bool, into out: inout String) {
    guard set(c.value) else {
      out.unicodeScalars.append(c)
      return
    }
    for b in String(c).utf8 {
      out.append("%")
      out.append(hex[Int(b >> 4)])
      out.append(hex[Int(b & 0xF)])
    }
  }

  static func encode(_ s: [Unicode.Scalar], _ set: (UInt32) -> Bool) -> String {
    var out = ""
    for c in s { encode(c, set, into: &out) }
    return out
  }

  static func isAlpha(_ c: Unicode.Scalar) -> Bool { (0x41...0x5A).contains(c.value) || (0x61...0x7A).contains(c.value) }
  static func isDigit(_ c: Unicode.Scalar) -> Bool { (0x30...0x39).contains(c.value) }

  static func isWindowsDriveLetter(_ s: [Unicode.Scalar], normalized: Bool = false) -> Bool {
    s.count == 2 && isAlpha(s[0]) && (s[1] == ":" || (!normalized && s[1] == "|"))
  }
  static func isWindowsDriveLetter(_ s: String, normalized: Bool = false) -> Bool { isWindowsDriveLetter(Array(s.unicodeScalars), normalized: normalized) }

  static func startsWithWindowsDriveLetter(_ s: ArraySlice<Unicode.Scalar>) -> Bool {
    guard s.count >= 2 else { return false }
    let a = Array(s.prefix(3))
    guard isWindowsDriveLetter(Array(a.prefix(2))) else { return false }
    return a.count == 2 || ["/", "\\", "?", "#"].contains(a[2])
  }

  static func isSingleDot(_ s: String) -> Bool { s == "." || s.lowercased() == "%2e" }
  static func isDoubleDot(_ s: String) -> Bool {
    switch s.lowercased() {
    case "..", ".%2e", "%2e.", "%2e%2e": true
    default: false
    }
  }

  static func shorten(_ url: inout WHATWGURL) {
    guard case .list(var segs) = url.pathValue else { return }
    if url.scheme == "file", segs.count == 1, isWindowsDriveLetter(segs[0], normalized: true) { return }
    if !segs.isEmpty { segs.removeLast() }
    url.pathValue = .list(segs)
  }

  static func appendSegment(_ url: inout WHATWGURL, _ seg: String) {
    if case .list(var segs) = url.pathValue {
      segs.append(seg)
      url.pathValue = .list(segs)
    }
  }

  static func parse(_ raw: String, base: WHATWGURL?) -> WHATWGURL? {
    // 去掉首尾的 C0 控制字符和空格，去掉所有 Tab / 换行
    var scalars = Array(raw.unicodeScalars)
    while let f = scalars.first, f.value <= 0x20 { scalars.removeFirst() }
    while let l = scalars.last, l.value <= 0x20 { scalars.removeLast() }
    let input = scalars.filter { $0 != "\t" && $0 != "\n" && $0 != "\r" }

    var url = WHATWGURL()
    var state = State.schemeStart
    var buffer: [Unicode.Scalar] = []
    var atSignSeen = false, insideBrackets = false, passwordTokenSeen = false
    var pointer = 0
    let eof = Unicode.Scalar(0)!  // 用 nil 判断 EOF；这里只是占位

    func remaining(_ p: Int) -> ArraySlice<Unicode.Scalar> { p + 1 < input.count ? input[(p + 1)...] : [] }

    while true {
      let isEOF = pointer >= input.count
      let c: Unicode.Scalar = isEOF ? eof : input[pointer]
      let special = url.isSpecial

      switch state {
      case .schemeStart:
        if !isEOF, isAlpha(c) {
          buffer.append(Unicode.Scalar(UInt8(c.value | 0x20)))
          state = .scheme
        } else {
          state = .noScheme
          pointer -= 1
        }

      case .scheme:
        if !isEOF, isAlpha(c) || isDigit(c) || c == "+" || c == "-" || c == "." {
          buffer.append(isAlpha(c) ? Unicode.Scalar(UInt8(c.value | 0x20)) : c)
        } else if !isEOF, c == ":" {
          url.scheme = String(String.UnicodeScalarView(buffer))
          buffer = []
          if url.scheme == "file" {
            state = .file
          } else if url.isSpecial, let base, base.scheme == url.scheme {
            state = .specialRelativeOrAuthority
          } else if url.isSpecial {
            state = .specialAuthoritySlashes
          } else if remaining(pointer).first == "/" {
            state = .pathOrAuthority
            pointer += 1
          } else {
            url.pathValue = .opaque("")
            state = .opaquePath
          }
        } else {
          buffer = []
          state = .noScheme
          pointer = -1
        }

      case .noScheme:
        guard let base else { return nil }
        if case .opaque = base.pathValue {
          guard !isEOF, c == "#" else { return nil }
          url.scheme = base.scheme
          url.pathValue = base.pathValue
          url.queryValue = base.queryValue
          url.fragmentValue = ""
          state = .fragment
        } else if base.scheme != "file" {
          state = .relative
          pointer -= 1
        } else {
          state = .file
          pointer -= 1
        }

      case .specialRelativeOrAuthority:
        if !isEOF, c == "/", remaining(pointer).first == "/" {
          state = .specialAuthorityIgnoreSlashes
          pointer += 1
        } else {
          state = .relative
          pointer -= 1
        }

      case .pathOrAuthority:
        if !isEOF, c == "/" {
          state = .authority
        } else {
          state = .path
          pointer -= 1
        }

      case .relative:
        guard let base else { return nil }
        url.scheme = base.scheme
        if !isEOF, c == "/" || (url.isSpecial && c == "\\") {
          state = .relativeSlash
        } else {
          url.usernameValue = base.usernameValue
          url.passwordValue = base.passwordValue
          url.hostValue = base.hostValue
          url.portValue = base.portValue
          url.pathValue = base.pathValue
          url.queryValue = base.queryValue
          if !isEOF, c == "?" {
            url.queryValue = ""
            state = .query
          } else if !isEOF, c == "#" {
            url.fragmentValue = ""
            state = .fragment
          } else if !isEOF {
            url.queryValue = nil
            shorten(&url)
            state = .path
            pointer -= 1
          }
        }

      case .relativeSlash:
        if url.isSpecial, !isEOF, c == "/" || c == "\\" {
          state = .specialAuthorityIgnoreSlashes
        } else if !isEOF, c == "/" {
          state = .authority
        } else {
          guard let base else { return nil }
          url.usernameValue = base.usernameValue
          url.passwordValue = base.passwordValue
          url.hostValue = base.hostValue
          url.portValue = base.portValue
          state = .path
          pointer -= 1
        }

      case .specialAuthoritySlashes:
        if !isEOF, c == "/", remaining(pointer).first == "/" {
          state = .specialAuthorityIgnoreSlashes
          pointer += 1
        } else {
          state = .specialAuthorityIgnoreSlashes
          pointer -= 1
        }

      case .specialAuthorityIgnoreSlashes:
        if isEOF || (c != "/" && c != "\\") {
          state = .authority
          pointer -= 1
        }

      case .authority:
        if !isEOF, c == "@" {
          if atSignSeen { buffer = Array("%40".unicodeScalars) + buffer }
          atSignSeen = true
          for cp in buffer {
            if cp == ":", !passwordTokenSeen {
              passwordTokenSeen = true
              continue
            }
            if passwordTokenSeen {
              encode(cp, inUserinfo, into: &url.passwordValue)
            } else {
              encode(cp, inUserinfo, into: &url.usernameValue)
            }
          }
          buffer = []
        } else if isEOF || c == "/" || c == "?" || c == "#" || (special && c == "\\") {
          if atSignSeen, buffer.isEmpty { return nil }
          pointer -= buffer.count + 1
          buffer = []
          state = .host
        } else {
          buffer.append(c)
        }

      case .host:
        if !isEOF, c == ":", !insideBrackets {
          if buffer.isEmpty { return nil }
          guard let h = parseHost(buffer, notSpecial: !special) else { return nil }
          url.hostValue = h
          buffer = []
          state = .port
        } else if isEOF || c == "/" || c == "?" || c == "#" || (special && c == "\\") {
          pointer -= 1
          if special, buffer.isEmpty { return nil }
          guard let h = parseHost(buffer, notSpecial: !special) else { return nil }
          url.hostValue = h
          buffer = []
          state = .pathStart
        } else {
          if c == "[" { insideBrackets = true }
          if c == "]" { insideBrackets = false }
          buffer.append(c)
        }

      case .port:
        if !isEOF, isDigit(c) {
          buffer.append(c)
        } else if isEOF || c == "/" || c == "?" || c == "#" || (special && c == "\\") {
          if !buffer.isEmpty {
            let digits = String(String.UnicodeScalarView(buffer.drop(while: { $0 == "0" })))
            guard digits.count <= 5, let p = digits.isEmpty ? 0 : Int(digits), p <= 65535 else { return nil }
            url.portValue = (specialPorts[url.scheme] ?? nil) == p ? nil : p
            buffer = []
          }
          state = .pathStart
          pointer -= 1
        } else {
          return nil
        }

      case .file:
        url.scheme = "file"
        url.hostValue = .empty
        if !isEOF, c == "/" || c == "\\" {
          state = .fileSlash
        } else if let base, base.scheme == "file" {
          url.hostValue = base.hostValue
          url.pathValue = base.pathValue
          url.queryValue = base.queryValue
          if !isEOF, c == "?" {
            url.queryValue = ""
            state = .query
          } else if !isEOF, c == "#" {
            url.fragmentValue = ""
            state = .fragment
          } else if !isEOF {
            url.queryValue = nil
            if !startsWithWindowsDriveLetter(input[pointer...]) {
              shorten(&url)
            } else {
              url.pathValue = .list([])
            }
            state = .path
            pointer -= 1
          }
        } else {
          state = .path
          pointer -= 1
        }

      case .fileSlash:
        if !isEOF, c == "/" || c == "\\" {
          state = .fileHost
        } else {
          if let base, base.scheme == "file" {
            url.hostValue = base.hostValue
            if !startsWithWindowsDriveLetter(isEOF ? [] : input[pointer...]), case .list(let bp) = base.pathValue, let first = bp.first,
              isWindowsDriveLetter(first, normalized: true)
            {
              appendSegment(&url, first)
            }
          }
          state = .path
          pointer -= 1
        }

      case .fileHost:
        if isEOF || c == "/" || c == "\\" || c == "?" || c == "#" {
          pointer -= 1
          if isWindowsDriveLetter(buffer) {
            state = .path
          } else if buffer.isEmpty {
            url.hostValue = .empty
            state = .pathStart
          } else {
            guard var h = parseHost(buffer, notSpecial: false) else { return nil }
            if h == .domain("localhost") { h = .empty }
            url.hostValue = h
            buffer = []
            state = .pathStart
          }
        } else {
          buffer.append(c)
        }

      case .pathStart:
        if special {
          state = .path
          if isEOF || (c != "/" && c != "\\") { pointer -= 1 }
        } else if !isEOF, c == "?" {
          url.queryValue = ""
          state = .query
        } else if !isEOF, c == "#" {
          url.fragmentValue = ""
          state = .fragment
        } else if !isEOF {
          state = .path
          if c != "/" { pointer -= 1 }
        }

      case .path:
        if isEOF || c == "/" || (special && c == "\\") || c == "?" || c == "#" {
          let seg = String(String.UnicodeScalarView(buffer))
          let slash = !isEOF && (c == "/" || (special && c == "\\"))
          if isDoubleDot(seg) {
            shorten(&url)
            if !slash { appendSegment(&url, "") }
          } else if isSingleDot(seg), !slash {
            appendSegment(&url, "")
          } else if !isSingleDot(seg) {
            var s = seg
            if url.scheme == "file", case .list(let segs) = url.pathValue, segs.isEmpty, isWindowsDriveLetter(buffer) {
              s = String(String.UnicodeScalarView([buffer[0], ":"]))
            }
            appendSegment(&url, s)
          }
          buffer = []
          if !isEOF, c == "?" {
            url.queryValue = ""
            state = .query
          } else if !isEOF, c == "#" {
            url.fragmentValue = ""
            state = .fragment
          }
        } else {
          // 路径段在遇到分隔符时整体判断 "." / ".."，这里先按路径编码集存进 buffer
          var enc = ""
          encode(c, inPath, into: &enc)
          buffer += enc.unicodeScalars
        }

      case .opaquePath:
        if !isEOF, c == "?" {
          url.queryValue = ""
          state = .query
        } else if !isEOF, c == "#" {
          url.fragmentValue = ""
          state = .fragment
        } else if !isEOF {
          if case .opaque(var s) = url.pathValue {
            encode(c, inC0, into: &s)
            url.pathValue = .opaque(s)
          }
        }

      case .query:
        if isEOF || c == "#" {
          url.queryValue = (url.queryValue ?? "") + encode(buffer, special ? inSpecialQuery : inQuery)
          buffer = []
          if !isEOF {
            url.fragmentValue = ""
            state = .fragment
          }
        } else {
          buffer.append(c)
        }

      case .fragment:
        if !isEOF {
          var f = url.fragmentValue ?? ""
          encode(c, inFragment, into: &f)
          url.fragmentValue = f
        }
      }

      if pointer >= input.count { break }
      pointer += 1
    }
    return url
  }

  // MARK: 主机

  static let forbiddenHost: Set<UInt32> = [0x00, 0x09, 0x0A, 0x0D, 0x20, 0x23, 0x2F, 0x3A, 0x3C, 0x3E, 0x3F, 0x40, 0x5B, 0x5C, 0x5D, 0x5E, 0x7C]
  static func isForbiddenDomain(_ c: UInt32) -> Bool { forbiddenHost.contains(c) || c <= 0x1F || c == 0x25 || c == 0x7F }

  static func parseHost(_ input: [Unicode.Scalar], notSpecial: Bool) -> WHATWGURL.Host? {
    if input.first == "[" {
      guard input.last == "]", input.count >= 2 else { return nil }
      return parseIPv6(Array(input[1..<(input.count - 1)])).map { .ipv6($0) }
    }
    if notSpecial {
      if input.contains(where: { forbiddenHost.contains($0.value) }) { return nil }
      return .opaque(encode(input, inC0))
    }
    let domain = percentDecodeUTF8(input)
    guard let ascii = domainToASCII(domain) else { return nil }
    if ascii.unicodeScalars.contains(where: { isForbiddenDomain($0.value) }) { return nil }
    if endsInNumber(ascii) { return parseIPv4(ascii).map { .ipv4($0) } }
    return .domain(ascii)
  }

  static func percentDecodeUTF8(_ input: [Unicode.Scalar]) -> String {
    var bytes: [UInt8] = []
    let utf8 = Array(String(String.UnicodeScalarView(input)).utf8)
    var i = 0
    func hexVal(_ b: UInt8) -> UInt8? {
      switch b {
      case 0x30...0x39: b - 0x30
      case 0x41...0x46: b - 0x37
      case 0x61...0x66: b - 0x57
      default: nil
      }
    }
    while i < utf8.count {
      if utf8[i] == 0x25, i + 2 < utf8.count, let h = hexVal(utf8[i + 1]), let l = hexVal(utf8[i + 2]) {
        bytes.append(h << 4 | l)
        i += 3
      } else {
        bytes.append(utf8[i])
        i += 1
      }
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  /// UTS #46 ToASCII 的简化版（CheckHyphens=false、UseSTD3ASCIIRules=false、VerifyDnsLength=false）
  static func domainToASCII(_ domain: String) -> String? {
    if domain.unicodeScalars.allSatisfy({ $0.isASCII }) {
      let lower = String(String.UnicodeScalarView(domain.unicodeScalars.map { (0x41...0x5A).contains($0.value) ? Unicode.Scalar($0.value | 0x20)! : $0 }))
      // 已经是 Punycode 的标签要能解开
      for label in lower.split(separator: ".", omittingEmptySubsequences: false) where label.hasPrefix("xn--") {
        guard Punycode.decode(String(label.dropFirst(4))) != nil else { return nil }
      }
      return lower.isEmpty ? nil : lower
    }
    if domain.unicodeScalars.contains("\u{FFFD}") { return nil }
    var mapped = domain.precomposedStringWithCompatibilityMapping.lowercased().precomposedStringWithCanonicalMapping
    for dot in ["\u{3002}", "\u{FF0E}", "\u{FF61}"] { mapped = mapped.replacingOccurrences(of: dot, with: ".") }
    var labels: [String] = []
    for label in mapped.split(separator: ".", omittingEmptySubsequences: false) {
      if label.unicodeScalars.allSatisfy({ $0.isASCII }) {
        labels.append(String(label))
      } else {
        guard let enc = Punycode.encode(String(label)) else { return nil }
        labels.append("xn--" + enc)
      }
    }
    let out = labels.joined(separator: ".")
    return out.isEmpty ? nil : out
  }

  static func endsInNumber(_ s: String) -> Bool {
    var parts = s.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    if parts.last == "" {
      if parts.count == 1 { return false }
      parts.removeLast()
    }
    guard let last = parts.last, !last.isEmpty else { return false }
    if last.unicodeScalars.allSatisfy(isDigit) { return true }
    return parseIPv4Number(last) != nil
  }

  static func parseIPv4Number(_ input: String) -> UInt64? {
    guard !input.isEmpty else { return nil }
    var s = Substring(input)
    var radix = 10
    if s.count >= 2, s.hasPrefix("0x") || s.hasPrefix("0X") {
      s = s.dropFirst(2)
      radix = 16
    } else if s.count >= 2, s.hasPrefix("0") {
      s = s.dropFirst()
      radix = 8
    }
    if s.isEmpty { return 0 }
    var v: UInt64 = 0
    for ch in s {
      guard let d = ch.hexDigitValue, d < radix else { return nil }
      v = v &* UInt64(radix) &+ UInt64(d)
      if v > UInt64(UInt32.max) * 256 { v = UInt64(UInt32.max) * 256 }  // 防溢出：超过上限的数反正会被判失败
    }
    return v
  }

  static func parseIPv4(_ s: String) -> UInt32? {
    var parts = s.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    if parts.last == "", parts.count > 1 { parts.removeLast() }
    guard parts.count <= 4 else { return nil }
    var nums: [UInt64] = []
    for p in parts {
      guard let n = parseIPv4Number(p) else { return nil }
      nums.append(n)
    }
    for n in nums.dropLast() where n > 255 { return nil }
    let limit = UInt64(1) << (8 * UInt64(5 - nums.count))
    guard let last = nums.last, last < limit else { return nil }
    var v = last
    for (i, n) in nums.dropLast().enumerated() { v += n << (8 * UInt64(3 - i)) }
    return UInt32(v)
  }

  static func parseIPv6(_ input: [Unicode.Scalar]) -> [UInt16]? {
    var address = [UInt16](repeating: 0, count: 8)
    var pieceIndex = 0
    var compress: Int?
    var p = 0
    func at(_ i: Int) -> Unicode.Scalar? { i < input.count ? input[i] : nil }
    if at(p) == ":" {
      guard at(p + 1) == ":" else { return nil }
      p += 2
      pieceIndex += 1
      compress = pieceIndex
    }
    while at(p) != nil {
      guard pieceIndex < 8 else { return nil }
      if at(p) == ":" {
        guard compress == nil else { return nil }
        p += 1
        pieceIndex += 1
        compress = pieceIndex
        continue
      }
      var value: UInt32 = 0
      var length = 0
      while length < 4, let c = at(p), let d = Character(c).hexDigitValue {
        value = value * 16 + UInt32(d)
        p += 1
        length += 1
      }
      if at(p) == "." {
        guard length > 0 else { return nil }
        p -= length
        guard pieceIndex <= 6 else { return nil }
        var numbersSeen = 0
        while let c = at(p) {
          var ipv4Piece: Int?
          if numbersSeen > 0 {
            guard c == ".", numbersSeen < 4 else { return nil }
            p += 1
          }
          guard let d0 = at(p), isDigit(d0) else { return nil }
          while let d = at(p), isDigit(d) {
            let n = Int(d.value - 0x30)
            if ipv4Piece == nil {
              ipv4Piece = n
            } else if ipv4Piece == 0 {
              return nil
            } else {
              ipv4Piece = ipv4Piece! * 10 + n
            }
            guard ipv4Piece! <= 255 else { return nil }
            p += 1
          }
          address[pieceIndex] = address[pieceIndex] * 0x100 + UInt16(ipv4Piece!)
          numbersSeen += 1
          if numbersSeen == 2 || numbersSeen == 4 { pieceIndex += 1 }
        }
        guard numbersSeen == 4 else { return nil }
        break
      } else if at(p) == ":" {
        p += 1
        guard at(p) != nil else { return nil }
      } else if at(p) != nil {
        return nil
      }
      address[pieceIndex] = UInt16(value)
      pieceIndex += 1
    }
    if let c = compress {
      var swaps = pieceIndex - c
      pieceIndex = 7
      while pieceIndex != 0, swaps > 0 {
        address.swapAt(pieceIndex, c + swaps - 1)
        pieceIndex -= 1
        swaps -= 1
      }
    } else if pieceIndex != 8 {
      return nil
    }
    return address
  }
}

// MARK: - Punycode（RFC 3492）

enum Punycode {
  static let base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700, initialBias = 72, initialN = 128

  static func adapt(_ delta: Int, _ numPoints: Int, _ first: Bool) -> Int {
    var d = first ? delta / damp : delta / 2
    d += d / numPoints
    var k = 0
    while d > ((base - tMin) * tMax) / 2 {
      d /= base - tMin
      k += base
    }
    return k + (base - tMin + 1) * d / (d + skew)
  }

  static func digit(_ d: Int) -> Character { Character(Unicode.Scalar(UInt8(d < 26 ? d + 97 : d + 22))) }

  static func encode(_ input: String) -> String? {
    let cps = input.unicodeScalars.map { Int($0.value) }
    var out = String(input.unicodeScalars.filter(\.isASCII).map(Character.init))
    let b = out.count
    var h = b
    if b > 0 { out.append("-") }
    var n = initialN, delta = 0, bias = initialBias
    while h < cps.count {
      guard let m = cps.filter({ $0 >= n }).min() else { return nil }
      delta += (m - n) * (h + 1)
      n = m
      for c in cps {
        if c < n { delta += 1 }
        if c == n {
          var q = delta
          var k = base
          while true {
            let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
            if q < t { break }
            out.append(digit(t + (q - t) % (base - t)))
            q = (q - t) / (base - t)
            k += base
          }
          out.append(digit(q))
          bias = adapt(delta, h + 1, h == b)
          delta = 0
          h += 1
        }
      }
      delta += 1
      n += 1
    }
    return out
  }

  static func decode(_ input: String) -> String? {
    var output: [Int] = []
    let chars = Array(input.unicodeScalars)
    var start = 0
    if let dash = chars.lastIndex(of: "-") {
      for c in chars[..<dash] {
        guard c.isASCII else { return nil }
        output.append(Int(c.value))
      }
      start = dash + 1
    }
    var n = initialN, i = 0, bias = initialBias
    var p = start
    while p < chars.count {
      let oldi = i
      var w = 1
      var k = base
      while true {
        guard p < chars.count else { return nil }
        let c = chars[p].value
        p += 1
        let d: Int
        switch c {
        case 0x30...0x39: d = Int(c) - 22
        case 0x41...0x5A: d = Int(c) - 65
        case 0x61...0x7A: d = Int(c) - 97
        default: return nil
        }
        i += d * w
        let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
        if d < t { break }
        w *= base - t
        k += base
        if i > Int(UInt32.max) || w > Int(UInt32.max) { return nil }
      }
      bias = adapt(i - oldi, output.count + 1, oldi == 0)
      n += i / (output.count + 1)
      i %= output.count + 1
      guard n <= 0x10FFFF else { return nil }
      output.insert(n, at: i)
      i += 1
    }
    let scalars = output.compactMap(Unicode.Scalar.init)
    guard scalars.count == output.count else { return nil }
    return String(String.UnicodeScalarView(scalars))
  }
}
