// srcset 拆分（src/shared/srcset.ts）与点开图片时选原图（src/renderer/src/lib/originalImage.ts）。初稿出自 Gemini，Claude 审查。

public struct SrcsetCandidate: Equatable, Sendable {
  public var url: String
  public var descriptor: String

  public init(url: String, descriptor: String) {
    self.url = url
    self.descriptor = descriptor
  }
}

public enum SrcsetParser {
  /// 按 HTML 规范拆 srcset：地址读到空白为止（允许地址内含逗号），逗号仅在描述符后作分隔符。
  public static func parse(_ srcset: String) -> [SrcsetCandidate] {
    var candidates: [SrcsetCandidate] = []
    let scalars = srcset.unicodeScalars
    var i = scalars.startIndex

    while i < scalars.endIndex {
      while i < scalars.endIndex && (scalars[i] == "," || isJSWhitespace(scalars[i])) {
        scalars.formIndex(after: &i)
      }
      if i >= scalars.endIndex { break }

      var end = i
      while end < scalars.endIndex && !isJSWhitespace(scalars[end]) {
        scalars.formIndex(after: &end)
      }
      var urlScalars = scalars[i..<end]
      i = end

      var descriptor = ""
      if urlScalars.last == "," {
        while urlScalars.last == "," {
          urlScalars = urlScalars.dropLast()
        }
      } else if let comma = scalars[i...].firstIndex(of: ",") {
        descriptor = String(jsTrim(scalars[i..<comma]))
        i = scalars.index(after: comma)
      } else {
        descriptor = String(jsTrim(scalars[i..<scalars.endIndex]))
        i = scalars.endIndex
      }

      if !urlScalars.isEmpty {
        candidates.append(SrcsetCandidate(url: String(urlScalars), descriptor: descriptor))
      }
    }

    return candidates
  }

  /// 合法的 srcset 最多只有一个不带描述符的候选，多于一个说明被按逗号切坏过。
  public static func isBroken(_ srcset: String) -> Bool {
    var bareCount = 0
    for candidate in parse(srcset) where candidate.descriptor.isEmpty {
      bareCount += 1
      if bareCount > 1 { return true }
    }
    return false
  }

  /// == pickOriginalImage(img) of originalImage.ts, with the DOM inputs passed explicitly:
  /// shown = currentSrc || src attr; linkHref = closest <a>'s href; srcset = img srcset attr
  public static func pickOriginalImage(
    src: String?,
    currentSrc: String? = nil,
    srcset: String?,
    linkHref: String?
  ) -> (src: String, fallback: String)? {
    let shown: String? = if let currentSrc, !currentSrc.isEmpty { currentSrc } else { src }
    let linkCandidate: String? = isImageLink(linkHref) ? linkHref : nil
    let chosenSrc: String? = linkCandidate ?? largestSrcsetCandidate(srcset) ?? shown
    guard let chosenSrc, !chosenSrc.isEmpty else { return nil }
    let fallback: String = if let shown, !shown.isEmpty { shown } else { chosenSrc }
    return (src: chosenSrc, fallback: fallback)
  }

  /// 图片外层链接是否直接指向图片文件。
  public static func isWrappedByImageLink(linkHref: String?) -> Bool {
    isImageLink(linkHref)
  }

  // MARK: - Helpers

  private static func isImageLink(_ href: String?) -> Bool {
    guard let href, !href.isEmpty, let url = WHATWGURL(href) else { return false }
    guard url.protocol == "http:" || url.protocol == "https:" else { return false }
    return hasImageExtension(url.pathname)
  }

  /// Matches `/\.(?:jpe?g|png|webp|avif|gif)$/i` against pathname.
  private static func hasImageExtension(_ pathname: String) -> Bool {
    let utf8 = Array(pathname.utf8)
    guard utf8.count >= 4 else { return false }
    let tailCount = min(utf8.count, 5)
    var lowerTail: [UInt8] = []
    lowerTail.reserveCapacity(tailCount)
    for b in utf8[(utf8.count - tailCount)..<utf8.count] {
      lowerTail.append((b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b)
    }
    let tail = String(decoding: lowerTail, as: UTF8.self)
    return tail.hasSuffix(".jpg")
      || tail.hasSuffix(".jpeg")
      || tail.hasSuffix(".png")
      || tail.hasSuffix(".webp")
      || tail.hasSuffix(".avif")
      || tail.hasSuffix(".gif")
  }

  /// Mirrors `largestSrcsetCandidate` in originalImage.ts (comma-split + parseFloat).
  private static func largestSrcsetCandidate(_ srcset: String?) -> String? {
    guard let srcset, !srcset.isEmpty else { return nil }
    var best: String?
    var bestSize: Double = -1
    let scalars = srcset.unicodeScalars
    var partStart = scalars.startIndex

    while true {
      let commaIdx = scalars[partStart...].firstIndex(of: ",")
      let partEnd = commaIdx ?? scalars.endIndex
      let trimmed = jsTrim(scalars[partStart..<partEnd])

      if !trimmed.isEmpty {
        var urlEnd = trimmed.startIndex
        while urlEnd < trimmed.endIndex && !isJSWhitespace(trimmed[urlEnd]) {
          trimmed.formIndex(after: &urlEnd)
        }
        let urlScalars = trimmed[trimmed.startIndex..<urlEnd]
        if !urlScalars.isEmpty {
          let size: Double
          if urlEnd == trimmed.endIndex {
            size = 1.0
          } else {
            var descStart = urlEnd
            while descStart < trimmed.endIndex && isJSWhitespace(trimmed[descStart]) {
              trimmed.formIndex(after: &descStart)
            }
            var descEnd = descStart
            while descEnd < trimmed.endIndex && !isJSWhitespace(trimmed[descEnd]) {
              trimmed.formIndex(after: &descEnd)
            }
            size = jsParseFloat(trimmed[descStart..<descEnd])
          }
          if size.isFinite && size > bestSize {
            best = String(urlScalars)
            bestSize = size
          }
        }
      }

      guard let commaIdx else { break }
      partStart = scalars.index(after: commaIdx)
    }

    return best
  }

  /// ECMAScript `\s` whitespace set.
  @inline(__always)
  private static func isJSWhitespace(_ u: UnicodeScalar) -> Bool {
    switch u.value {
    case 0x0009...0x000D,
      0x0020,
      0x00A0,
      0x1680,
      0x2000...0x200A,
      0x2028,
      0x2029,
      0x202F,
      0x205F,
      0x3000,
      0xFEFF:
      return true
    default:
      return false
    }
  }

  private static func jsTrim(
    _ scalars: Substring.UnicodeScalarView
  ) -> Substring.UnicodeScalarView {
    var start = scalars.startIndex
    var end = scalars.endIndex
    while start < end && isJSWhitespace(scalars[start]) {
      scalars.formIndex(after: &start)
    }
    while end > start {
      let prev = scalars.index(before: end)
      if isJSWhitespace(scalars[prev]) {
        end = prev
      } else {
        break
      }
    }
    return scalars[start..<end]
  }

  /// ECMAScript `Number.parseFloat` semantics: longest leading StrDecimalLiteral after JS whitespace.
  private static func jsParseFloat(_ input: Substring.UnicodeScalarView) -> Double {
    var idx = input.startIndex
    let end = input.endIndex
    while idx < end && isJSWhitespace(input[idx]) {
      input.formIndex(after: &idx)
    }
    guard idx < end else { return .nan }

    let prefixStart = idx
    var isNegative = false
    if input[idx] == "+" || input[idx] == "-" {
      isNegative = (input[idx] == "-")
      input.formIndex(after: &idx)
    }

    if input[idx...].starts(with: "Infinity".unicodeScalars) {
      return isNegative ? -.infinity : .infinity
    }

    let intStart = idx
    while idx < end && input[idx] >= "0" && input[idx] <= "9" {
      input.formIndex(after: &idx)
    }
    let hasIntDigits = idx > intStart

    var hasFracDigits = false
    if idx < end && input[idx] == "." {
      input.formIndex(after: &idx)
      let fracStart = idx
      while idx < end && input[idx] >= "0" && input[idx] <= "9" {
        input.formIndex(after: &idx)
      }
      hasFracDigits = idx > fracStart
    }

    guard hasIntDigits || hasFracDigits else { return .nan }
    var validEnd = idx

    if idx < end && (input[idx] == "e" || input[idx] == "E") {
      var expIdx = input.index(after: idx)
      if expIdx < end && (input[expIdx] == "+" || input[expIdx] == "-") {
        input.formIndex(after: &expIdx)
      }
      let expDigitsStart = expIdx
      while expIdx < end && input[expIdx] >= "0" && input[expIdx] <= "9" {
        input.formIndex(after: &expIdx)
      }
      if expIdx > expDigitsStart {
        validEnd = expIdx
      }
    }

    // Normalize leading '+' / leading '.' / trailing '.' so Swift Double.init always succeeds.
    var normalized = ""
    normalized.reserveCapacity(input.distance(from: prefixStart, to: validEnd) + 2)
    if isNegative {
      normalized.append("-")
    }
    var numIdx = prefixStart
    if input[numIdx] == "+" || input[numIdx] == "-" {
      input.formIndex(after: &numIdx)
    }
    if input[numIdx] == "." {
      normalized.append("0")
    }
    var prevWasDot = false
    while numIdx < validEnd {
      let sc = input[numIdx]
      if prevWasDot && (sc == "e" || sc == "E") {
        normalized.append("0")
      }
      normalized.unicodeScalars.append(sc)
      prevWasDot = (sc == ".")
      input.formIndex(after: &numIdx)
    }
    if prevWasDot {
      normalized.append("0")
    }
    return Double(normalized) ?? .nan
  }
}
