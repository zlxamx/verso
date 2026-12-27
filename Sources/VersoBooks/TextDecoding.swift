// 识别 TXT 和书里网页的编码：UTF-8 / UTF-16 / GB18030 / Big5。

import Foundation
import VersoModels

enum TextDecoding {
  static let gb18030 = encoding(.GB_18030_2000)
  static let big5 = encoding(.big5_HKSCS_1999)
  private static func encoding(_ e: CFStringEncodings) -> String.Encoding {
    String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(e.rawValue)))
  }

  enum Name: String, CaseIterable {
    case utf8 = "utf-8", utf16le = "utf-16le", utf16be = "utf-16be", gb18030, big5
    var encoding: String.Encoding {
      switch self {
      case .utf8: .utf8
      case .utf16le: .utf16LittleEndian
      case .utf16be: .utf16BigEndian
      case .gb18030: TextDecoding.gb18030
      case .big5: TextDecoding.big5
      }
    }
  }

  /// 中文里最常见的字和标点（简繁都有）：用错编码解出来的多半是生僻字，一比就知道
  private static let common = Set(
    "的一是不了在人有我他这個个们們来來时時大地为為子中你说說生国國年着就那和要她出也得里裡后後自以会會家可下而过過天去能对對小多然于於心学學么麼之都好看起发發当當没沒成只如事把还還用第样樣道想作种種开開，。、：；！？“”「」…　\n\r".unicodeScalars)

  static func detect(_ data: Data) -> Name {
    let head = [UInt8](data.prefix(4))
    if head.starts(with: [0xef, 0xbb, 0xbf]) { return .utf8 }
    if head.starts(with: [0xff, 0xfe]) { return .utf16le }
    if head.starts(with: [0xfe, 0xff]) { return .utf16be }
    // 0 字节只会出现在 UTF-16 里。没有 BOM 时两种字节序各解一遍，常见字多的那种才对：
    // 不能看 0 在单数还是双数位，全角空格（30 00）和「一」（4E 00）都会让它认反
    let sample = data.prefix(64 << 10)
    if sample.count(where: { $0 == 0 }) > sample.count / 200 {
      let bytes = [UInt8](sample)
      func familiar(_ high: Int) -> Int {
        let units = stride(from: 0, to: bytes.count - 1, by: 2).lazy.map { UInt16(bytes[$0 + high]) << 8 | UInt16(bytes[$0 + 1 - high]) }
        return String(decoding: Array(units), as: UTF16.self).unicodeScalars.count { (0x20..<0x7f).contains($0.value) || common.contains($0) }
      }
      return familiar(1) >= familiar(0) ? .utf16le : .utf16be
    }
    if String(data: data, encoding: .utf8) != nil { return .utf8 }
    func score(_ n: Name) -> Double {
      // 按行解，取样末尾切断的半个字只影响一行
      let text = lines(Data(sample), n).text
      let scalars = text.unicodeScalars.filter { $0.value > 127 }
      guard !scalars.isEmpty else { return 0 }
      let bad = scalars.count { $0.value == 0xfffd }
      return Double(scalars.count { common.contains($0) } - bad * 4) / Double(scalars.count)
    }
    let utf8Bad = lines(Data(sample), .utf8)
    // 大体是 UTF-8、只坏了几处的，仍按 UTF-8
    if utf8Bad.total > 20, utf8Bad.bad * 20 < utf8Bad.total { return .utf8 }
    return score(.big5) > score(.gb18030) ? .big5 : .gb18030
  }

  /// 换行统一成 \n，去掉 BOM。badLines = 有字认不出来的行数
  static func decode(_ data: Data, _ name: Name) -> (text: String, badLines: Int) {
    var text: String
    var bad = 0
    if name == .utf16le || name == .utf16be {
      text = String(data: data.count % 2 == 0 ? data : data.dropLast(), encoding: name.encoding) ?? ""
    } else if let whole = String(data: data, encoding: name.encoding) {
      text = whole
    } else {
      let r = lines(data, name)
      text = r.text
      bad = r.bad
    }
    if text.unicodeScalars.first?.value == 0xfeff { text.unicodeScalars.removeFirst() }
    // Swift 里 "\r\n" 是一个字符，按标量换
    if text.utf8.contains(0x0d) { text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") }
    return (text, bad)
  }

  /// 逐行解：0x0A 不会是这几种编码的后半个字节。解不出来的行把坏字节换成 �
  private static func lines(_ data: Data, _ name: Name) -> (text: String, bad: Int, total: Int) {
    var out = "", bad = 0, total = 0
    for line in data.split(separator: 0x0a, omittingEmptySubsequences: false) {
      if total > 0 { out += "\n" }
      total += 1
      if let s = String(data: Data(line), encoding: name.encoding) {
        out += s
      } else {
        bad += 1
        out += name == .utf8 ? String(decoding: line, as: UTF8.self) : lossy(Array(line), name)
      }
    }
    return (out, bad, total)
  }

  private static func lossy(_ bytes: [UInt8], _ name: Name) -> String {
    var out = "", i = 0
    while i < bytes.count {
      var hit = false
      for n in bytes[i] < 0x80 ? [1] : [2, 4] where i + n <= bytes.count {
        if let s = String(data: Data(bytes[i..<i + n]), encoding: name.encoding) {
          out += s
          i += n
          hit = true
          break
        }
      }
      if !hit {
        out += "\u{fffd}"
        i += 1
      }
    }
    return out
  }

  /// 书里的 XML / 网页：BOM、声明里的编码，都没有就是 UTF-8
  static func markup(_ data: Data) -> [UInt8] {
    let head = String(decoding: data.prefix(200), as: UTF8.self).lowercased()
    var name = Name.utf8
    if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) || data.prefix(2).contains(0) {
      name = detect(data)
    } else if head.contains("encoding=\"gb") || head.contains("encoding='gb") {
      name = .gb18030
    } else if head.contains("encoding=\"big5") || head.contains("encoding='big5") {
      name = .big5
    } else if String(data: data, encoding: .utf8) == nil {
      name = detect(data)
    }
    return Array(decode(data, name).text.utf8)
  }
}

/// 字数和词数
struct TextCount: Equatable, Sendable {
  /// 不算空白
  var chars = 0
  private var cjk = 0
  private var latin = 0
  /// 与文章相同：中文两个字算一词，其余按空白分词
  var words: Int { latin + Int((Double(cjk) / 2).rounded()) }

  static func + (a: TextCount, b: TextCount) -> TextCount {
    var c = a
    c.chars += b.chars
    c.cjk += b.cjk
    c.latin += b.latin
    return c
  }

  static func - (a: TextCount, b: TextCount) -> TextCount {
    var c = a
    c.chars -= b.chars
    c.cjk -= b.cjk
    c.latin -= b.latin
    return c
  }

  init() {}
  init(_ text: String) {
    var inWord = false
    for u in text.unicodeScalars {
      let v = u.value
      if v <= 32 || v == 0xa0 || v == 0x3000 || (0x2000...0x200b).contains(v) || u.properties.isWhitespace {
        inWord = false
        continue
      }
      chars += 1
      if (0x4e00...0x9fff).contains(v) || (0x3400...0x4dbf).contains(v) || (0xf900...0xfaff).contains(v) || v >= 0x20000 {
        cjk += 1
        inWord = false
      } else if !inWord {
        // 中文标点不单独算词
        if u.properties.isAlphabetic || u.properties.numericType != nil {
          latin += 1
          inWord = true
        }
      }
    }
  }
}
