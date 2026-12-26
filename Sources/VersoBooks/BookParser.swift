// 一个文件 → 解析好、可以入库的书。只读文件，不写任何东西。

public import Foundation
public import VersoModels
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import VersoStorage

/// 解析结果
public struct ParsedBook: Sendable {
  public var preview: BookPreview
  public var language: String?
  public var fileHash: String
  /// TXT 的编码
  public var encoding: String?
  /// 缩小过的封面（JPEG）
  public var cover: Data?
  var structure: BookStructure

  /// 目录的文字版，命令行自查用
  public var outline: [(level: Int, title: String, chapter: Int, chars: Int, isPart: Bool)] {
    structure.toc.map { t in
      let sub = t.anchor != nil
      return (t.level, t.title, t.chapter, t.isPart || sub ? 0 : structure.chapters[t.chapter].charCount, t.isPart)
    }
  }
  /// 书末注释等附属内容的标题和字数
  public var extras: [(title: String, chars: Int)] { structure.chapters.filter { !$0.linear }.map { ($0.title, $0.charCount) } }
}

public enum BookParser {
  /// 分章规则改了就加一；已导入的书按各自存下的位置取正文，不受影响
  static let version = 1
  static let sizeLimit = 800 << 20

  public static func parse(_ url: URL) throws(VersoError) -> ParsedBook {
    let format = try format(of: url)
    let data = try read(url)
    guard !data.isEmpty else { throw VersoError(.validation, "文件是空的。") }
    let hash = hash(data)
    let name = url.lastPathComponent
    switch format {
    case .epub:
      let book = try EPUBBook(data)
      var builder = EPUBStructureBuilder(book)
      let s = try builder.build()
      let p = book.package
      let fallback = (name as NSString).deletingPathExtension
      let cover = p.coverPath.flatMap { try? p.zip.read($0, limit: ZipArchive.Limit.image) }.flatMap(thumbnail)
      return ParsedBook(
        preview: preview(.epub, p.title.isEmpty ? fallback : p.title, p.author, s), language: p.language, fileHash: hash, encoding: nil,
        cover: cover, structure: s)
    case .txt:
      guard data.count <= TextBook.sizeLimit else { throw VersoError(.validation, "文件太大，无法导入。", detail: "txt \(data.count)") }
      let encoding = TextDecoding.detect(data)
      let (text, bad) = TextDecoding.decode(data, encoding)
      // 改了扩展名的二进制文件
      let odd = text.unicodeScalars.prefix(4_000).count { $0.value < 9 || $0.value == 0xfffd }
      guard odd < 200 else { throw VersoError(.validation, "这不是文本文件，或者编码认不出来。", detail: "\(encoding.rawValue), odd \(odd)") }
      let book = TextBook(text)
      var s = try book.build()
      if bad > 0 { s.warnings.append("有 \(bad) 行里有认不出来的字。") }
      let meta = TextBook.metadata(fileName: name, lines: book.lines)
      return ParsedBook(
        preview: preview(.txt, meta.title, meta.author, s), language: nil, fileHash: hash, encoding: encoding.rawValue, cover: nil, structure: s)
    }
  }

  private static func preview(_ format: BookFormat, _ title: String, _ author: String, _ s: BookStructure) -> BookPreview {
    let main = s.chapters.filter(\.linear)
    return BookPreview(
      format: format, title: String(title.prefix(300)), author: String(author.prefix(300)), chapterCount: main.count,
      charCount: main.reduce(0) { $0 + $1.charCount }, split: s.split, warnings: s.warnings)
  }

  static func format(of url: URL) throws(VersoError) -> BookFormat {
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { throw VersoError(.validation, "文件已经不在原来的位置了。") }
    let ext = url.pathExtension.lowercased()
    if isDir.boolValue {
      throw VersoError(.validation, ext == "epub" ? "这是文件夹形式的 EPUB，请先导出成单个文件。" : "这是一个文件夹，请选择里面的书。")
    }
    switch ext {
    case "epub": return .epub
    case "txt", "text": return .txt
    default: throw VersoError(.validation, "只支持 EPUB 和 TXT。", detail: ext)
    }
  }

  static func read(_ url: URL) throws(VersoError) -> Data {
    do {
      let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      guard size <= sizeLimit else { throw VersoError(.validation, "文件太大，无法导入。", detail: "\(size)") }
      return try Data(contentsOf: url, options: .mappedIfSafe)
    } catch let e as VersoError {
      throw e
    } catch {
      throw VersoError(.validation, "读不了这个文件。", detail: "\(error)")
    }
  }

  static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

  /// 封面缩到书架够用的大小；不是图片时为 nil
  static func thumbnail(_ data: Data) -> Data? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0,
      w <= 20_000, h <= 20_000, w * h <= 120_000_000,
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 900,
        ] as CFDictionary)
    else { return nil }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    return CGImageDestinationFinalize(dest) ? out as Data : nil
  }
}
