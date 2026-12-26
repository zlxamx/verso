// 测试用的书全部现造：一个最小的 ZIP 写入器 + EPUB 拼装。

import Compression
import Foundation
import GRDB
import VersoModels
@testable import VersoBooks
@testable import VersoStorage

struct ZipWriter {
  struct Options {
    var deflate = true
    var encrypted = false
    /// 文件头里谎报的大小
    var claimedSize: Int?
    var badCRC = false
  }
  private var body = Data()
  private var central = Data()
  private var count = 0

  mutating func add(_ name: String, _ data: Data, _ o: Options = .init()) {
    let packed = o.deflate && !data.isEmpty ? Self.deflate(data) : data
    let method: UInt16 = o.deflate && !data.isEmpty ? 8 : 0
    let crc = CRC32.of(data) ^ (o.badCRC ? 1 : 0)
    let offset = body.count, n = Data(name.utf8)
    var common = Data()
    common.le16(20); common.le16((o.encrypted ? 1 : 0) | 0x800); common.le16(method); common.le32(0); common.le32(Int(crc))
    common.le32(packed.count); common.le32(o.claimedSize ?? data.count); common.le16(n.count); common.le16(0)
    body.le32(0x0403_4b50); body.append(common); body.append(n); body.append(packed)
    central.le32(0x0201_4b50); central.le16(20); central.append(common)
    central.le16(0); central.le16(0); central.le16(0); central.le32(0); central.le32(offset); central.append(n)
    count += 1
  }
  mutating func add(_ name: String, _ text: String, _ o: Options = .init()) { add(name, Data(text.utf8), o) }

  func finish(claimedCount: Int? = nil) -> Data {
    var out = body
    let c = claimedCount ?? count
    out.append(central)
    out.le32(0x0605_4b50); out.le16(0); out.le16(0); out.le16(c); out.le16(c); out.le32(central.count); out.le32(body.count); out.le16(0)
    return out
  }

  private static func deflate(_ d: Data) -> Data {
    var out = Data(count: d.count + 1024)
    let n = out.withUnsafeMutableBytes { dst in
      d.withUnsafeBytes {
        compression_encode_buffer(
          dst.bindMemory(to: UInt8.self).baseAddress!, d.count + 1024, $0.bindMemory(to: UInt8.self).baseAddress!, d.count, nil, COMPRESSION_ZLIB)
      }
    }
    return out.prefix(n)
  }
}

extension Data {
  fileprivate mutating func le16(_ v: Int) { append(contentsOf: [UInt8(v & 0xff), UInt8(v >> 8 & 0xff)]) }
  fileprivate mutating func le16(_ v: UInt16) { le16(Int(v)) }
  fileprivate mutating func le32(_ v: Int) { le16(v & 0xffff); le16(v >> 16 & 0xffff) }
}

/// 一本 EPUB 的配料
struct EPUBKit {
  var title = "潮汐表"
  var author = "林舟"
  /// (文件名, body 里的内容)
  var files: [(name: String, body: String)] = []
  /// EPUB 3 目录：<li>… 的内容
  var nav: String?
  /// EPUB 2 目录：<navPoint>… 的内容
  var ncx: String?
  /// linear="no" 的文件
  var nonlinear: Set<String> = []
  var extraManifest = ""
  var extraMetadata = ""
  var extra: [(name: String, data: Data)] = []

  static func page(_ body: String) -> String {
    "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<!DOCTYPE html PUBLIC \"-//W3C//DTD XHTML 1.1//EN\" \"http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd\">\n<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\"><head><title>t</title><style>p{color:red}</style></head><body>\(body)</body></html>"
  }

  func zip() -> ZipWriter {
    var z = ZipWriter()
    z.add("mimetype", "application/epub+zip", .init(deflate: false))
    z.add("META-INF/container.xml", "<?xml version=\"1.0\"?><container><rootfiles><rootfile full-path=\"OEBPS/content.opf\"/></rootfiles></container>")
    let items = files.enumerated().map { "<item id=\"f\($0)\" href=\"\($1.name)\" media-type=\"application/xhtml+xml\"/>" }.joined()
    let refs = files.enumerated().map { "<itemref idref=\"f\($0)\"\(nonlinear.contains($1.name) ? " linear=\"no\"" : "")/>" }.joined()
    z.add(
      "OEBPS/content.opf",
      "<?xml version=\"1.0\"?><package version=\"3.0\"><metadata xmlns:dc=\"d\"><dc:title>\(title)</dc:title><dc:creator>\(author)</dc:creator>\(extraMetadata)</metadata><manifest>\(items)\(nav == nil ? "" : "<item id=\"nav\" href=\"nav.xhtml\" properties=\"nav\" media-type=\"application/xhtml+xml\"/>")\(ncx == nil ? "" : "<item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\"/>")\(extraManifest)</manifest><spine\(ncx == nil ? "" : " toc=\"ncx\"")>\(refs)</spine></package>")
    if let nav { z.add("OEBPS/nav.xhtml", Self.page("<nav epub:type=\"landmarks\"><ol><li><a href=\"x\">x</a></li></ol></nav><nav epub:type=\"toc\"><ol>\(nav)</ol></nav>")) }
    if let ncx {
      z.add("OEBPS/toc.ncx", "<?xml version=\"1.0\"?><!DOCTYPE ncx PUBLIC \"-//NISO//DTD ncx 2005-1//EN\" \"http://www.daisy.org/z3986/2005/ncx-2005-1.dtd\"><ncx><navMap>\(ncx)</navMap></ncx>")
    }
    for f in files { z.add("OEBPS/" + f.name, Self.page(f.body)) }
    for e in extra { z.add(e.name, e.data) }
    return z
  }
  func data() -> Data { zip().finish() }

  static func li(_ href: String?, _ title: String, _ children: String = "") -> String {
    "<li>\(href.map { "<a href=\"\($0)\">\(title)</a>" } ?? "<span>\(title)</span>")\(children.isEmpty ? "" : "<ol>\(children)</ol>")</li>"
  }
  static func point(_ src: String, _ title: String, _ children: String = "") -> String {
    "<navPoint><navLabel><text>\(title)</text></navLabel><content src=\"\(src)\"/>\(children)</navPoint>"
  }
}

func text(_ s: String, _ n: Int) -> String { String(repeating: s, count: n) }

/// 1×1 的 PNG
let tinyPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

/// 临时目录 + 库 + 服务；废纸篓换成目录里的 trash/
final class Library: Sendable {
  let dir: URL
  let db: LibraryDatabase
  let books: LiveBookService
  let notes: LiveNoteService
  let positions: LiveReadingProgressService
  var booksDir: URL { dir.appending(path: "books") }
  var trashDir: URL { dir.appending(path: "trash") }

  init(trashFails: Bool = false) throws {
    dir = FileManager.default.temporaryDirectory.appending(path: "verso-books-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir.appending(path: "trash"), withIntermediateDirectories: true)
    db = try LibraryDatabase.open(path: dir.appending(path: "rss.db").path)
    let trash = dir.appending(path: "trash")
    books = LiveBookService(db, booksDir: dir.appending(path: "books")) { url in
      if trashFails { throw CocoaError(.fileWriteNoPermission) }
      try FileManager.default.moveItem(at: url, to: trash.appending(path: url.lastPathComponent))
    }
    notes = LiveNoteService(db)
    positions = LiveReadingProgressService(db)
  }
  deinit { try? FileManager.default.removeItem(at: dir) }

  func file(_ name: String, _ data: Data) throws -> URL {
    let url = dir.appending(path: name)
    try data.write(to: url)
    return url
  }
  func preview(_ urls: URL...) async -> [BookImportItem] {
    var out: [BookImportItem] = []
    for await i in books.previewImport(urls) { out.append(i) }
    return out
  }
  func add(_ name: String, _ data: Data, keepBoth: Bool = false) async throws -> Book {
    let item = await preview(try file(name, data))[0]
    guard case .added(let b) = try await books.importBook(item, keepBoth: keepBoth) else { throw VersoError.internal("没有加进去") }
    return b
  }
  func count(_ table: String) throws -> Int { try db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(table)") ?? 0 } }
}

func structure(_ kit: EPUBKit) throws -> (book: EPUBBook, s: BookStructure) {
  let book = try EPUBBook(kit.data())
  var b = EPUBStructureBuilder(book)
  return (book, try b.build())
}
extension BookStructure {
  func html(_ i: Int, _ book: EPUBBook) throws -> String {
    try book.html(try JSONDecoder().decode(EPUBSource.self, from: Data(chapters[i].source.utf8)), bookId: 9)
  }
}
