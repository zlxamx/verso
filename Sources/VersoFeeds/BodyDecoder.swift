// 响应体解码：合法 UTF-8 直接用；否则按 BOM → 响应头 charset → XML 声明 / <meta> 里的编码（中文老站多是 GBK / GB2312）。

import Foundation

enum BodyDecoder {
  static func decode(_ data: Data, contentType: String?) -> String {
    if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let s = String(data: data, encoding: .utf16) { return s }
    // 声明写错、内容其实是 UTF-8 的站很常见；其他编码的正文几乎不可能恰好是合法 UTF-8
    if let s = String(data: data, encoding: .utf8) { return s }
    let name = contentType.flatMap { match($0, #"charset\s*=\s*["']?([^\s"';]+)"#) } ?? sniff(data)
    if let name, let encoding = encoding(named: name) {
      // allowLossy：夹一两个坏字节时其余文字照常
      var out: NSString?
      let used = NSString.stringEncoding(
        for: data,
        encodingOptions: [.suggestedEncodingsKey: [encoding.rawValue], .useOnlySuggestedEncodingsKey: true, .allowLossyKey: true],
        convertedString: &out, usedLossyConversion: nil)
      if used != 0, let out { return out as String }
    }
    return String(decoding: data, as: UTF8.self)
  }

  /// 开头 4 KB 里的 `<?xml … encoding="…"?>` 或 `<meta … charset=…>`
  private static func sniff(_ data: Data) -> String? {
    guard let head = String(data: data.prefix(4096), encoding: .isoLatin1) else { return nil }
    return match(head, #"^\s*<\?xml[^>]*?encoding\s*=\s*["']([^"']+)"#) ?? match(head, #"<meta[^>]*?charset\s*=\s*["']?([^\s"'/>;]+)"#)
  }

  private static func match(_ s: String, _ pattern: String) -> String? {
    guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
      let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range(at: 1), in: s)
    else { return nil }
    return String(s[r])
  }

  /// 按浏览器的规则：GB2312 / GBK 用超集 GB18030，ISO-8859-1 用 windows-1252，Shift_JIS / EUC-KR 用微软扩展
  private static func encoding(named name: String) -> String.Encoding? {
    let cf: CFStringEncoding
    switch name.lowercased() {
    case "utf-8", "utf8": return nil
    case "gb2312", "gbk", "gb18030", "x-gbk", "gb_2312-80", "cp936": cf = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
    case "iso-8859-1", "latin1", "us-ascii", "ascii": return .windowsCP1252
    case "shift_jis", "shift-jis", "sjis", "x-sjis": cf = CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)
    case "euc-kr", "ks_c_5601-1987": cf = CFStringEncoding(CFStringEncodings.dosKorean.rawValue)
    default: cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
    }
    guard cf != kCFStringEncodingInvalidId else { return nil }
    return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
  }
}
