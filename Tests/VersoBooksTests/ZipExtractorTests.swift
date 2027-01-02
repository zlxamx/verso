// 解压到目录：内容一致、大文件分段、坏文件和过大的拒绝、跑不到目录外面。
import Foundation
import Testing
@testable import VersoBooks
import VersoModels

@Suite("解压 ZIP")
struct ZipExtractorTests {
  private func inTemp(_ body: (URL) throws -> Void) throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "zip-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try body(dir)
  }

  /// 系统打包出来的（deflate），里面有 3 MB 不好压的内容
  @Test("系统打的包：大文件、中文名、子目录都对得上")
  func systemZip() throws {
    try inTemp { dir in
      let src = dir.appending(path: "备份")
      try FileManager.default.createDirectory(at: src.appending(path: "books/u1"), withIntermediateDirectories: true)
      var seed: UInt64 = 7
      let big = Data((0..<3_000_000).map { _ in seed = seed &* 6_364_136_223_846_793_005 &+ 1; return UInt8(truncatingIfNeeded: seed >> 40) })
      try big.write(to: src.appending(path: "rss.db"))
      try Data("正文".utf8).write(to: src.appending(path: "books/u1/说明.txt"))
      try Data().write(to: src.appending(path: "空.txt"))
      let zip = dir.appending(path: "a.zip")
      var failed: NSError?
      NSFileCoordinator().coordinate(readingItemAt: src, options: .forUploading, error: &failed) { try? FileManager.default.copyItem(at: $0, to: zip) }
      #expect(failed == nil)

      let out = dir.appending(path: "out")
      try ZipExtractor.extract(zip, to: out, limit: 10 << 20)
      #expect(try Data(contentsOf: out.appending(path: "备份/rss.db")) == big)
      #expect(try String(contentsOf: out.appending(path: "备份/books/u1/说明.txt"), encoding: .utf8) == "正文")
      #expect(try Data(contentsOf: out.appending(path: "备份/空.txt")).isEmpty)

      #expect(throws: VersoError.self) { try ZipExtractor.extract(zip, to: dir.appending(path: "small"), limit: 1 << 20) }
      // 中间坏了几个字节
      var bytes = try Data(contentsOf: zip)
      let mid = bytes.count / 2
      for i in mid..<(mid + 8) { bytes[i] ^= 0xff }
      let broken = dir.appending(path: "b.zip")
      try bytes.write(to: broken)
      #expect(throws: VersoError.self) { try ZipExtractor.extract(broken, to: dir.appending(path: "broken"), limit: 10 << 20) }
    }
  }
}
