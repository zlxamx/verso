// 只读的 ZIP（EPUB 的外壳）。从不解压到磁盘：条目名只当字典的键，路径穿越无从发生；
// 解压出来多大以实际为准，不信文件头里写的，超过上限就停。

import Compression
import Foundation
import VersoModels

struct ZipArchive: Sendable {
  struct Entry: Sendable {
    var path: String
    var method: UInt16
    var encrypted: Bool
    var crc: UInt32
    var compressedSize: Int
    var size: Int
    var offset: Int
  }

  enum Limit {
    static let entries = 20_000
    /// 单个文本文件
    static let text = 16 << 20
    static let image = 40 << 20
  }

  private let data: Data
  private(set) var entries: [String: Entry] = [:]
  /// 小写路径 → 真正的路径：不少书的引用大小写和包里的对不上
  private var folded: [String: String] = [:]

  static let damaged = "文件已损坏，可能没有下载完整。"

  init(_ data: Data) throws(VersoError) {
    self.data = data
    guard let end = Self.findEnd(data) else { throw VersoError(.validation, Self.damaged, detail: "zip: no end record") }
    let count = Int(data.u16(end + 10)), start = Int(data.u32(end + 16))
    guard count != 0xffff, start != 0xffff_ffff else { throw VersoError(.validation, "文件太大，无法导入。", detail: "zip64") }
    guard count <= Limit.entries else { throw VersoError(.validation, "文件里的条目太多，无法导入。", detail: "zip: \(count) entries") }
    var at = start
    for _ in 0..<count {
      guard at >= 0, at + 46 <= data.count, data.u32(at) == 0x0201_4b50 else {
        throw VersoError(.validation, Self.damaged, detail: "zip: bad central directory at \(at)")
      }
      let nameLength = Int(data.u16(at + 28))
      let next = at + 46 + nameLength + Int(data.u16(at + 30)) + Int(data.u16(at + 32))
      guard next <= data.count else { throw VersoError(.validation, Self.damaged, detail: "zip: truncated central directory") }
      let raw = data.slice(at + 46, nameLength)
      let name = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: TextDecoding.gb18030) ?? ""
      // 目录、绝对路径、带 .. 的一律不要
      if !name.hasSuffix("/"), let path = BookPath.normalize(name), path == name, entries[path] == nil {
        entries[path] = Entry(
          path: path, method: data.u16(at + 10), encrypted: data.u16(at + 8) & 1 != 0, crc: data.u32(at + 16),
          compressedSize: Int(data.u32(at + 20)), size: Int(data.u32(at + 24)), offset: Int(data.u32(at + 42)))
        if folded[path.lowercased()] == nil { folded[path.lowercased()] = path }
      }
      at = next
    }
  }

  func find(_ path: String) -> Entry? { entries[path] ?? folded[path.lowercased()].flatMap { entries[$0] } }

  func read(_ path: String, limit: Int) throws(VersoError) -> Data? {
    guard let e = find(path) else { return nil }
    return try read(e, limit: limit)
  }

  func read(_ e: Entry, limit: Int) throws(VersoError) -> Data {
    let bad = VersoError(.validation, Self.damaged, detail: "zip: \(e.path)")
    let input = try body(e)
    guard e.size <= limit else { throw VersoError(.validation, "书里有个文件太大，无法导入。", detail: "zip: \(e.path) \(e.size)") }
    let out: Data
    switch e.method {
    case 0: out = input
    case 8:
      guard let inflated = Self.inflate(input, limit: e.size) else { throw bad }
      out = inflated
    default: throw VersoError(.validation, "这个文件的压缩方式不支持。", detail: "zip: method \(e.method)")
    }
    guard out.count == e.size, CRC32.of(out) == e.crc else { throw bad }
    return out
  }

  /// 一个条目在包里的那一段，还没解压
  func body(_ e: Entry) throws(VersoError) -> Data {
    let bad = VersoError(.validation, Self.damaged, detail: "zip: \(e.path)")
    guard !e.encrypted else { throw EPUBPackage.drm("zip encrypted entry") }
    guard e.offset + 30 <= data.count, data.u32(e.offset) == 0x0403_4b50 else { throw bad }
    let body = e.offset + 30 + Int(data.u16(e.offset + 26)) + Int(data.u16(e.offset + 28))
    guard body + e.compressedSize <= data.count else { throw bad }
    return data.slice(body, e.compressedSize)
  }

  /// 最多解出 limit 字节；多出来或出错都返回 nil
  static func inflate(_ input: Data, limit: Int) -> Data? {
    guard limit > 0 else { return Data() }
    guard !input.isEmpty else { return nil }
    var out = Data(count: limit + 1)
    let n = out.withUnsafeMutableBytes { dst in
      input.withUnsafeBytes { src in
        compression_decode_buffer(
          dst.bindMemory(to: UInt8.self).baseAddress!, limit + 1, src.bindMemory(to: UInt8.self).baseAddress!, input.count, nil,
          COMPRESSION_ZLIB)
      }
    }
    guard n > 0, n <= limit else { return nil }
    return out.prefix(n)
  }

  private static func findEnd(_ d: Data) -> Int? {
    guard d.count >= 22 else { return nil }
    var i = d.count - 22
    let stop = max(0, i - 65_535)
    while i >= stop {
      if d.u32(i) == 0x0605_4b50 { return i }
      i -= 1
    }
    return nil
  }
}

extension Data {
  func u16(_ i: Int) -> UInt16 { UInt16(self[startIndex + i]) | UInt16(self[startIndex + i + 1]) << 8 }
  func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
  func slice(_ from: Int, _ count: Int) -> Data { self[startIndex + from..<startIndex + from + count] }
}

enum CRC32 {
  private static let table: [UInt32] = (0..<256).map { i in
    (0..<8).reduce(UInt32(i)) { c, _ in c & 1 != 0 ? 0xedb8_8320 ^ (c >> 1) : c >> 1 }
  }
  static func of(_ data: Data) -> UInt32 { finish(update(start, data)) }

  /// 分段算：start → update 若干次 → finish
  static let start: UInt32 = 0xffff_ffff
  static func finish(_ c: UInt32) -> UInt32 { c ^ 0xffff_ffff }
  static func update(_ crc: UInt32, _ data: Data) -> UInt32 {
    var c = crc
    table.withUnsafeBufferPointer { t in
      data.withUnsafeBytes { for b in $0 { c = t[Int((c ^ UInt32(b)) & 0xff)] ^ (c >> 8) } }
    }
    return c
  }
}

enum BookPath {
  /// 去掉 . 和空段，算掉 ..；跑到包外面去、带反斜杠或控制字符的返回 nil
  static func normalize(_ path: String) -> String? {
    guard !path.isEmpty, !path.contains("\\"), !path.hasPrefix("/"), !path.unicodeScalars.contains(where: { $0.value < 32 }) else { return nil }
    var out: [Substring] = []
    for part in path.split(separator: "/") {
      if part == "." { continue }
      if part == ".." {
        guard out.popLast() != nil else { return nil }
      } else {
        out.append(part)
      }
    }
    return out.isEmpty ? nil : out.joined(separator: "/")
  }

  /// 把 base 文件里写的相对引用换成包里的路径。带协议的（http:、data:、file: …）、// 开头的返回 nil。
  /// href 只有 #片段 时 path 就是 base 自己
  static func resolve(_ href: String, from base: String) -> (path: String, fragment: String?)? {
    let href = href.trimmingCharacters(in: .whitespacesAndNewlines)
    let parts = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
    let file = parts.first.map(String.init) ?? ""
    let fragment = parts.count > 1 ? (String(parts[1]).removingPercentEncoding ?? String(parts[1])) : nil
    let frag = fragment?.isEmpty == true ? nil : fragment
    if file.isEmpty { return parts.count > 1 ? (base, frag) : nil }
    if file.hasPrefix("//") { return nil }
    if let colon = file.firstIndex(of: ":"), !file[..<colon].contains("/") { return nil }
    let decoded = file.split(separator: "?", maxSplits: 1).first.map(String.init).map { $0.removingPercentEncoding ?? $0 } ?? ""
    let dir = decoded.hasPrefix("/") ? "" : base.split(separator: "/").dropLast().joined(separator: "/")
    let joined = decoded.hasPrefix("/") ? String(decoded.dropFirst()) : dir.isEmpty ? decoded : dir + "/" + decoded
    return normalize(joined).map { ($0, frag) }
  }
}
