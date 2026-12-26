// EPUB 的包结构：container.xml → OPF（书名、作者、文件清单、阅读顺序）→ 目录（EPUB 3 的 nav，没有就用 EPUB 2 的 NCX）、封面、DRM。

import Foundation
import VersoModels

struct EPUBPackage: Sendable {
  struct SpineItem: Sendable {
    var path: String
    var linear: Bool
    var isNav: Bool
  }
  struct TocItem: Sendable {
    var level: Int
    var title: String
    /// 包里的路径和 #片段；目录里只有文字没有链接时为 nil
    var target: (path: String, fragment: String?)?
  }

  let zip: ZipArchive
  private(set) var title = ""
  private(set) var author = ""
  private(set) var language: String?
  /// 只有正文文件（XHTML），重复的只留第一次。书内链接用下标指文件，所以同一本书每次解析都必须一样
  private(set) var spine: [SpineItem] = []
  private(set) var toc: [TocItem] = []
  private(set) var coverPath: String?
  /// 路径 → 图片类型
  private(set) var imageTypes: [String: String] = [:]
  private(set) var warnings: [String] = []
  private let spineIndex: [String: Int]

  static func drm(_ detail: String) -> VersoError {
    VersoError(.validation, "有 DRM 保护，无法导入。请换成没有保护的文件。", detail: detail)
  }
  static func broken(_ detail: String) -> VersoError { VersoError(.validation, "不是有效的 EPUB 文件，可能已损坏。", detail: detail) }

  static let maxSpine = 10_000
  static let maxToc = 20_000

  private static let extensionTypes = [
    "jpg": "image/jpeg", "jpeg": "image/jpeg", "jpe": "image/jpeg", "png": "image/png", "gif": "image/gif", "webp": "image/webp",
    "svg": "image/svg+xml", "avif": "image/avif", "bmp": "image/bmp",
  ]

  init(_ data: Data) throws(VersoError) {
    let zip = try ZipArchive(data)
    self.zip = zip
    try Self.checkDRM(zip)
    guard let container = try zip.read("META-INF/container.xml", limit: 1 << 20) else { throw Self.broken("no container.xml") }
    let c = MarkupTree(container)
    let roots = c.all("rootfile").compactMap { c.nodes[$0].attrs["full-path"] }.compactMap(BookPath.normalize)
    guard let opfPath = roots.first(where: { zip.find($0) != nil }), let opfData = try zip.read(opfPath, limit: ZipArchive.Limit.text) else {
      throw Self.broken("no opf")
    }
    let opf = MarkupTree(opfData)

    // 文件清单
    struct Item { var path: String; var type: String; var properties: String }
    var items: [String: Item] = [:]
    for i in opf.all("item") {
      let a = opf.nodes[i].attrs
      guard let id = a["id"], let href = a["href"], let path = BookPath.resolve(href, from: opfPath)?.path else { continue }
      let real = zip.find(path)?.path ?? path
      let type = (a["media-type"] ?? "").lowercased()
      if items[id] == nil { items[id] = Item(path: real, type: type, properties: a["properties"] ?? "") }
      if Self.extensionTypes.values.contains(type) { imageTypes[real] = type }
    }
    for path in zip.entries.keys where imageTypes[path] == nil {
      if let t = Self.extensionTypes[(path as NSString).pathExtension.lowercased()] { imageTypes[path] = t }
    }

    // 阅读顺序
    var index: [String: Int] = [:]
    var missing = 0
    for i in opf.all("itemref") {
      let a = opf.nodes[i].attrs
      guard let item = a["idref"].flatMap({ items[$0] }) else {
        missing += 1
        continue
      }
      let ext = (item.path as NSString).pathExtension.lowercased()
      guard item.type.contains("html") || ["xhtml", "html", "htm"].contains(ext) else { continue }
      guard zip.find(item.path) != nil else {
        missing += 1
        continue
      }
      guard index[item.path] == nil, spine.count < Self.maxSpine else { continue }
      index[item.path] = spine.count
      let nav = item.properties.split(separator: " ").contains("nav")
      spine.append(SpineItem(path: item.path, linear: a["linear"]?.lowercased() != "no", isNav: nav))
    }
    spineIndex = index
    if missing > 0 { warnings.append("书里缺了 \(missing) 个正文文件。") }
    guard !spine.isEmpty else { throw Self.broken("empty spine") }

    // 书名、作者
    func meta(_ name: String) -> [Int] { opf.all(name).filter { !opf.text($0).isEmpty } }
    title = meta("title").first.map(opf.text) ?? ""
    language = meta("language").first.map(opf.text)
    var roles: [String: String] = [:]
    for i in opf.all("meta") where opf.nodes[i].attrs["property"] == "role" {
      if let r = opf.nodes[i].attrs["refines"] { roles[String(r.drop { $0 == "#" })] = opf.text(i) }
    }
    let creators = meta("creator").map { i in
      (name: opf.text(i), role: opf.nodes[i].attrs["opf:role"] ?? opf.nodes[i].attrs["id"].flatMap { roles[$0] })
    }
    let authors = creators.filter { $0.role == nil || $0.role == "aut" }
    var seen = Set<String>()
    author = (authors.isEmpty ? creators : authors).map(\.name).filter { seen.insert($0).inserted }.prefix(5).joined(separator: "、")

    // 目录
    if let nav = items.values.filter({ $0.properties.split(separator: " ").contains("nav") }).map(\.path).min(),
      let d = try? zip.read(nav, limit: ZipArchive.Limit.text)
    {
      toc = Self.readNav(MarkupTree(d), nav)
    }
    if toc.isEmpty {
      let declared = opf.first("spine").flatMap { opf.nodes[$0].attrs["toc"] }.flatMap { items[$0]?.path }
      let ncx = declared ?? items.values.filter { $0.type == "application/x-dtbncx+xml" }.map(\.path).min()
      if let ncx, let d = try? zip.read(ncx, limit: ZipArchive.Limit.text) { toc = Self.readNCX(MarkupTree(d), ncx) }
    }

    // 封面：清单里标明的 → 叫 cover 的图 → 封面页（guide 里标的，或者没有字的第一页）里的图
    let byName = opf.all("meta").first { opf.nodes[$0].attrs["name"]?.lowercased() == "cover" }.flatMap { opf.nodes[$0].attrs["content"] }
    var candidates = [
      items.values.filter { $0.properties.split(separator: " ").contains("cover-image") }.map(\.path).min(),
      byName.flatMap { items[$0]?.path ?? BookPath.resolve($0, from: opfPath)?.path },
    ].compactMap { $0 }
    candidates += ["cover", "cover-image", "cover.jpg", "coverimage"].compactMap { items[$0]?.path }
    let guide = opf.all("reference").first { opf.nodes[$0].attrs["type"]?.lowercased() == "cover" }
      .flatMap { opf.nodes[$0].attrs["href"] }.flatMap { BookPath.resolve($0, from: opfPath)?.path }
    coverPath = findCover(candidates, page: guide)
  }

  private func findCover(_ candidates: [String], page guide: String?) -> String? {
    for c in candidates { if let path = imagePath(c) { return path } }
    for (page, anyText) in [(guide, true), (spine.first?.path, false)] {
      guard let page, spineIndex(page) != nil, let d = try? zip.read(page, limit: ZipArchive.Limit.text) else { continue }
      let m = BookMarkup(d)
      guard anyText || m.count(0..<m.tokens.count).chars < 20 else { continue }
      for t in m.tokens where t.kind == .open && t.name == "img" {
        if let src = t.attrs["src"], let r = BookPath.resolve(src, from: page), let path = imagePath(r.path) { return path }
      }
    }
    return nil
  }

  func spineIndex(_ path: String) -> Int? { spineIndex[zip.find(path)?.path ?? path] }

  /// 是书里的图片时返回真正的路径
  func imagePath(_ path: String) -> String? { zip.find(path).flatMap { imageTypes[$0.path] == nil ? nil : $0.path } }

  /// 加密的只有字体、并且是两种公开的混淆算法时，正文不受影响，不算 DRM
  private static func checkDRM(_ zip: ZipArchive) throws(VersoError) {
    guard let d = try zip.read("META-INF/encryption.xml", limit: 4 << 20) else { return }
    let x = MarkupTree(d)
    let obfuscation: Set<String> = ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#rc"]
    for i in x.all("encrypteddata") {
      let method = x.children(i, "encryptionmethod").first.flatMap { x.nodes[$0].attrs["algorithm"] } ?? ""
      if !obfuscation.contains(method.lowercased()) { throw drm("encryption: \(method)") }
    }
  }

  // MARK: - 目录

  private static func readNav(_ x: MarkupTree, _ path: String) -> [TocItem] {
    let navs = x.all("nav")
    guard let nav = navs.first(where: { (x.nodes[$0].attrs["epub:type"] ?? "").split(separator: " ").contains("toc") }) ?? navs.first,
      let ol = x.children(nav, "ol").first ?? x.nodes[nav].children.lazy.compactMap({ x.children($0, "ol").first }).first
    else { return [] }
    return walk(x.children(ol, "li")) { li in
      let label = x.nodes[li].children.first { ["a", "span"].contains(x.nodes[$0].local) }
      // 链接有时包在 span 里
      let link = label.flatMap { l in x.nodes[l].local == "a" ? l : x.children(l, "a").first }
      let title = label.map(x.text) ?? ""
      let target = link.flatMap { x.nodes[$0].attrs["href"] }.flatMap { BookPath.resolve($0, from: path) }
      return (title, target, x.children(li, "ol").flatMap { x.children($0, "li") })
    }
  }

  private static func readNCX(_ x: MarkupTree, _ path: String) -> [TocItem] {
    guard let map = x.first("navmap") else { return [] }
    return walk(x.children(map, "navpoint")) { p in
      let title = x.children(p, "navlabel").first.map(x.text) ?? ""
      let target = x.children(p, "content").first.flatMap { x.nodes[$0].attrs["src"] }.flatMap { BookPath.resolve($0, from: path) }
      return (title, target, x.children(p, "navpoint"))
    }
  }

  /// 先序遍历，不递归
  private static func walk(
    _ roots: [Int], _ read: (Int) -> (title: String, target: (path: String, fragment: String?)?, children: [Int])
  ) -> [TocItem] {
    var out: [TocItem] = []
    var stack = roots.reversed().map { ($0, 0) }
    while let (i, level) = stack.popLast(), out.count < maxToc {
      let n = read(i)
      out.append(TocItem(level: level, title: String(n.title.prefix(200)), target: n.target))
      stack.append(contentsOf: n.children.reversed().map { ($0, min(level + 1, 8)) })
    }
    return out
  }
}
