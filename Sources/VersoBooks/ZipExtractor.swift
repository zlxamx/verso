// 把一个 ZIP 解压到目录里（手机端从备份恢复用）。边解边写，不把整个文件放进内存；
// 条目名的检查在 ZipArchive：绝对路径、带 .. 的已经去掉。解压出来多大以实际为准。

import Compression
public import Foundation
public import VersoModels

public enum ZipExtractor {
  /// limit：全部解压出来最多多少字节。出错时 dir 里可能留下一半，由调用方清掉
  public static func extract(_ zip: URL, to dir: URL, limit: Int) throws(VersoError) {
    let data: Data
    do { data = try Data(contentsOf: zip, options: .mappedIfSafe) } catch {
      throw VersoError(.validation, "读不到这个文件。", detail: "\(error)")
    }
    let archive = try ZipArchive(data)
    var left = limit
    for e in archive.entries.values.sorted(by: { $0.path < $1.path }) {
      let out = dir.appending(path: e.path)
      do {
        try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: out)
        let file = try FileHandle(forWritingTo: out)
        defer { try? file.close() }
        left -= try write(archive.body(e), e, to: file, limit: left)
      } catch let error as VersoError { throw error } catch {
        throw VersoError(.internal, "没能解开这份文件，可能是空间不够。", detail: "\(e.path): \(error)")
      }
    }
  }

  private static func write(_ input: Data, _ e: ZipArchive.Entry, to file: FileHandle, limit: Int) throws -> Int {
    let bad = VersoError(.validation, ZipArchive.damaged, detail: "zip: \(e.path)")
    guard e.size <= limit else { throw VersoError(.validation, "这个文件解开后太大。", detail: "zip: \(e.path) \(e.size)") }
    var crc = CRC32.start, total = 0
    func put(_ chunk: Data) throws {
      total += chunk.count
      guard total <= e.size else { throw bad }
      crc = CRC32.update(crc, chunk)
      try file.write(contentsOf: chunk)
    }
    switch e.method {
    case 0:
      var at = 0
      while at < input.count {
        let n = min(1 << 20, input.count - at)
        try put(input.slice(at, n))
        at += n
      }
    case 8:
      var at = 0
      let filter = try InputFilter(.decompress, using: .zlib, bufferCapacity: 1 << 18) { (n: Int) -> Data? in
        guard at < input.count else { return nil }
        let take = min(n, input.count - at)
        defer { at += take }
        return input.slice(at, take)
      }
      do {
        while let chunk = try filter.readData(ofLength: 1 << 18), !chunk.isEmpty { try put(chunk) }
      } catch is FilterError { throw bad }
    default: throw VersoError(.validation, "这个文件的压缩方式不支持。", detail: "zip: method \(e.method)")
    }
    guard total == e.size, CRC32.finish(crc) == e.crc else { throw bad }
    return total
  }
}
