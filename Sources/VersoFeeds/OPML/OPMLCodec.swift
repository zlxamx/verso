// OPML 解析与导出（src/main/services/feeds/opml.ts 的 parseOpmlXml / serializeOpmlXml）。初稿出自 Gemini，Claude 审查修改。
import Foundation
public import VersoModels

public struct OPMLFeedEntry: Equatable, Sendable {
  public var folderName: String?
  public var title: String
  public var feedUrl: String
  public var siteUrl: String?

  public init(
    folderName: String? = nil,
    title: String,
    feedUrl: String,
    siteUrl: String? = nil
  ) {
    self.folderName = folderName
    self.title = title
    self.feedUrl = feedUrl
    self.siteUrl = siteUrl
  }
}

public struct OPMLFolderRow: Equatable, Sendable {
  public var id: Int64
  public var name: String

  public init(id: Int64, name: String) {
    self.id = id
    self.name = name
  }
}

public struct OPMLFeedRow: Equatable, Sendable {
  public var folderId: Int64?
  public var title: String
  public var feedUrl: String
  public var siteUrl: String?

  public init(
    folderId: Int64?,
    title: String,
    feedUrl: String,
    siteUrl: String? = nil
  ) {
    self.folderId = folderId
    self.title = title
    self.feedUrl = feedUrl
    self.siteUrl = siteUrl
  }
}

public enum OPMLCodec {
  public static func parse(_ xml: String) throws(VersoError) -> [OPMLFeedEntry] {
    let delegate = OPMLSAXDelegate()
    let parser = XMLParser(data: Data(xml.utf8))
    parser.shouldProcessNamespaces = false
    parser.shouldReportNamespacePrefixes = false
    parser.shouldResolveExternalEntities = false
    parser.delegate = delegate

    let succeeded = parser.parse()
    if !succeeded || delegate.parseError != nil || parser.parserError != nil {
      let detail =
        (delegate.parseError ?? parser.parserError)?.localizedDescription
        ?? "XML error at line \(parser.lineNumber), column \(parser.columnNumber)"
      throw VersoError(.validation, "OPML 文件格式无效，无法解析。", detail: detail)
    }

    guard let rootName = delegate.rootName else {
      throw VersoError(.validation, "OPML 文件格式无效，无法解析。", detail: nil)
    }
    guard rootName == "opml" else {
      throw VersoError(.validation, "不是有效的 OPML 文件。", detail: nil)
    }
    guard delegate.bodyCount == 1 else {
      return []
    }

    var entries: [OPMLFeedEntry] = []
    collectOutlines(delegate.topOutlines, currentFolder: nil, into: &entries)
    return entries
  }

  public static func serialize(
    folders: [OPMLFolderRow],
    feeds: [OPMLFeedRow],
    now: Int64
  ) -> String {
    var lines: [String] = [
      #"<?xml version="1.0" encoding="UTF-8"?>"#,
      #"<opml version="2.0">"#,
      "  <head>",
      "    <title>Verso 订阅</title>",
      "    <dateCreated>\(JSDate.utcString(now))</dateCreated>",
      "  </head>",
      "  <body>",
    ]

    var feedsByFolder: [Int64?: [OPMLFeedRow]] = [:]
    for feed in feeds {
      feedsByFolder[feed.folderId, default: []].append(feed)
    }

    for folder in folders {
      guard let children = feedsByFolder[folder.id], !children.isEmpty else { continue }
      let folderName = escapeXmlAttr(folder.name)
      lines.append(#"    <outline text="\#(folderName)" title="\#(folderName)">"#)
      for feed in children {
        lines.append(formatFeedOutline(feed, indent: "      "))
      }
      lines.append("    </outline>")
    }

    if let rootFeeds = feedsByFolder[nil] {
      for feed in rootFeeds {
        lines.append(formatFeedOutline(feed, indent: "    "))
      }
    }

    // 与 TS 版相同：末尾带一个换行（lines.push('  </body>', '</opml>', '')）
    lines.append("  </body>")
    lines.append("</opml>")
    lines.append("")
    return lines.joined(separator: "\n")
  }

  // MARK: - Private

  private static func formatFeedOutline(_ feed: OPMLFeedRow, indent: String) -> String {
    let titleAttr = escapeXmlAttr(feed.title)
    let xmlUrlAttr = escapeXmlAttr(feed.feedUrl)
    let htmlPart: String =
      if let siteUrl = feed.siteUrl, !siteUrl.isEmpty {
        #" htmlUrl="\#(escapeXmlAttr(siteUrl))""#
      } else {
        ""
      }
    return
      #"\#(indent)<outline type="rss" text="\#(titleAttr)" title="\#(titleAttr)" xmlUrl="\#(xmlUrlAttr)"\#(htmlPart) />"#
  }

  private static func escapeXmlAttr(_ value: String) -> String {
    var out = ""
    out.reserveCapacity(value.utf8.count)
    for ch in value {
      switch ch {
      case "&": out.append("&amp;")
      case "<": out.append("&lt;")
      case ">": out.append("&gt;")
      case "\"": out.append("&quot;")
      case "'": out.append("&apos;")
      default: out.append(ch)
      }
    }
    return out
  }

  private static func getAttr(_ node: OutlineNode, _ targetName: String) -> String? {
    if let direct = node.attributes[targetName] {
      let trimmed = jsTrim(direct)
      if !trimmed.isEmpty { return trimmed }
    }
    let lower = targetName.lowercased()
    for (key, val) in node.attributes where key.lowercased() == lower {
      let trimmed = jsTrim(val)
      if !trimmed.isEmpty { return trimmed }
    }
    return nil
  }

  private static func collectOutlines(
    _ nodes: [OutlineNode],
    currentFolder: String?,
    into out: inout [OPMLFeedEntry]
  ) {
    for node in nodes {
      let xmlUrl = getAttr(node, "xmlUrl")
      let label = getAttr(node, "title") ?? getAttr(node, "text")

      if let xmlUrl {
        let htmlUrl = getAttr(node, "htmlUrl")
        out.append(
          OPMLFeedEntry(
            folderName: currentFolder,
            title: label ?? xmlUrl,
            feedUrl: xmlUrl,
            siteUrl: URLTools.resolveAbsoluteUrl(htmlUrl, xmlUrl)
          )
        )
        if !node.children.isEmpty {
          collectOutlines(node.children, currentFolder: currentFolder, into: &out)
        }
        continue
      }

      if !node.children.isEmpty {
        // 仅保留一层文件夹结构
        let folderForChildren = currentFolder ?? label
        collectOutlines(node.children, currentFolder: folderForChildren, into: &out)
      }
    }
  }

  private static func jsTrim(_ s: String) -> String {
    let scalars = s.unicodeScalars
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
    return String(scalars[start..<end])
  }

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
}

private struct OutlineNode {
  var attributes: [String: String]
  var children: [OutlineNode] = []
}

private final class OPMLSAXDelegate: NSObject, XMLParserDelegate {
  private enum Frame {
    case rootOpml
    case otherRoot
    case body
    case outline(OutlineNode)
    case ignored
  }

  var rootName: String?
  var bodyCount = 0
  var topOutlines: [OutlineNode] = []
  var parseError: (any Error)?
  private var stack: [Frame] = []

  func parser(
    _ parser: XMLParser,
    didStartElement elementName: String,
    namespaceURI: String?,
    qualifiedName qName: String?,
    attributes attributeDict: [String: String] = [:]
  ) {
    if stack.isEmpty {
      rootName = elementName
      stack.append(elementName == "opml" ? .rootOpml : .otherRoot)
      return
    }

    switch stack[stack.count - 1] {
    case .rootOpml:
      if elementName == "body" {
        bodyCount += 1
        stack.append(.body)
      } else {
        stack.append(.ignored)
      }
    case .body, .outline:
      if elementName == "outline" {
        stack.append(.outline(OutlineNode(attributes: attributeDict)))
      } else {
        stack.append(.ignored)
      }
    case .otherRoot, .ignored:
      stack.append(.ignored)
    }
  }

  func parser(
    _ parser: XMLParser,
    didEndElement elementName: String,
    namespaceURI: String?,
    qualifiedName qName: String?
  ) {
    guard let popped = stack.popLast() else { return }
    guard case .outline(let finished) = popped, let parent = stack.last else { return }

    switch parent {
    case .body:
      if bodyCount == 1 {
        topOutlines.append(finished)
      }
    case .outline(var parentOutline):
      parentOutline.children.append(finished)
      stack[stack.count - 1] = .outline(parentOutline)
    case .rootOpml, .otherRoot, .ignored:
      break
    }
  }

  func parser(_ parser: XMLParser, parseErrorOccurred parseError: any Error) {
    if self.parseError == nil {
      self.parseError = parseError
    }
  }

  func parser(_ parser: XMLParser, validationErrorOccurred validationError: any Error) {
    if self.parseError == nil {
      self.parseError = validationError
    }
  }
}
