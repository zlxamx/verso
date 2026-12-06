// rss-parser@3.13.0 lib/parser.js + utils.js + fields.js 的移植（只移植 parseString 用到的部分）。
// 产出与 rss-parser 相同形状的 feed / item 字典，parser.ts 的逻辑（FeedParser.swift）在它上面取值。
// JS 里会抛 TypeError 的地方（如 Atom 的 <link> 没有属性、发布时间解析不了）同样抛错，整份订阅源解析失败。

import Foundation

struct RSSCompatError: Error, CustomStringConvertible {
  var description: String
}

typealias JSDict = [String: JV]

struct RSSFeedOutput {
  var feed: JSDict
  var items: [JSDict]
}

enum RSSParserCompat {
  // fields.js + app 的 customFields（[from, to, keepArray]）
  static let feedFields: [(String, String, Bool)] = [
    ("author", "creator", false), ("dc:publisher", "publisher", false), ("dc:creator", "creator", false), ("dc:source", "source", false),
    ("dc:title", "title", false), ("dc:type", "type", false), ("title", "title", false), ("description", "description", false),
    ("author", "author", false), ("pubDate", "pubDate", false), ("webMaster", "webMaster", false), ("managingEditor", "managingEditor", false),
    ("generator", "generator", false), ("link", "link", false), ("language", "language", false), ("copyright", "copyright", false),
    ("lastBuildDate", "lastBuildDate", false), ("docs", "docs", false), ("generator", "generator", false), ("ttl", "ttl", false),
    ("rating", "rating", false), ("skipHours", "skipHours", false), ("skipDays", "skipDays", false),
  ]
  static let customFeedFields: [(String, String, Bool)] = [
    ("icon", "atomIcon", false), ("logo", "atomLogo", false), ("itunes:image", "rawFeedItunesImage", false),
  ]
  static let itemFields: [(String, String, Bool)] = [
    ("author", "creator", false), ("dc:creator", "creator", false), ("dc:date", "date", false), ("dc:language", "language", false),
    ("dc:rights", "rights", false), ("dc:source", "source", false), ("dc:title", "title", false), ("title", "title", false),
    ("link", "link", false), ("pubDate", "pubDate", false), ("author", "author", false), ("summary", "summary", false),
    ("content:encoded", "content:encoded", false), ("enclosure", "enclosure", false), ("dc:creator", "dc:creator", false),
    ("dc:date", "dc:date", false), ("comments", "comments", false),
  ]
  static let customItemFields: [(String, String, Bool)] = [
    ("content:encoded", "contentEncoded", false), ("dc:creator", "dcCreator", false), ("enclosure", "enclosures", true),
    ("media:content", "mediaContents", true), ("media:thumbnail", "mediaThumbnails", true), ("link", "atomLinks", true),
    ("itunes:duration", "rawItunesDuration", false), ("itunes:image", "rawItunesImage", false),
  ]
  static let podcastItemFields: [(String, String, Bool)] = ["author", "subtitle", "summary", "explicit", "duration", "image", "episode", "image", "season", "keywords", "episodeType"]
    .map { ("itunes:\($0)", $0, false) }

  /// Parser.parseString
  static func parse(_ xml: String, timeZone: TimeZone) throws -> RSSFeedOutput {
    guard let (rootName, root) = try XMLObjectTree.parse(xml) else { throw RSSCompatError(description: "Unable to parse XML.") }
    if rootName == "feed", root.truthy { return try buildAtomFeed(root, timeZone) }
    if rootName == "rss", let v = root.object?.attr("version"), !v.isEmpty, v.hasPrefix("2") { return try buildRSS2(root, timeZone) }
    if rootName == "rdf:RDF", root.truthy { return try buildRSS1(root, timeZone) }
    if rootName == "rss", let v = root.object?.attr("version"), !v.isEmpty, v.range(of: #"0\.9"#, options: .regularExpression) != nil {
      return try buildRSS0_9(root, timeZone)
    }
    throw RSSCompatError(description: "Feed not recognized as RSS 1 or 2.")
  }

  // MARK: utils.js

  static func copyFromXML(_ xml: JV?, _ dest: inout JSDict, _ fields: [(String, String, Bool)]) {
    for (from, to, keepArray) in fields {
      if let arr = xml?[from] { dest[to] = keepArray ? .a(arr) : arr[0] }
      if case .o(let o) = dest[to], let t = o.text { dest[to] = .s(t) }
    }
  }

  /// getLink：链接值不是带属性的对象时（JS 里 links[i].$.rel 读 undefined 的属性）抛 TypeError
  static func getLink(_ links: [JV], _ rel: String, _ fallbackIdx: Int) throws -> String? {
    for link in links {
      guard let attrs = link.object?.attrs else { throw RSSCompatError(description: "TypeError: Cannot read properties of undefined (reading 'rel')") }
      if attrs.first(where: { $0.0 == "rel" })?.1 == rel { return attrs.first { $0.0 == "href" }?.1 }
    }
    if fallbackIdx < links.count, links[fallbackIdx].truthy {
      guard let attrs = links[fallbackIdx].object?.attrs else {
        throw RSSCompatError(description: "TypeError: Cannot read properties of undefined (reading 'href')")
      }
      return attrs.first { $0.0 == "href" }?.1
    }
    return nil
  }

  static func getContent(_ content: JV) -> JV {
    switch content {
    case .o(let o):
      if let t = o.text { return .s(t) }
      return .s(XMLBuilderLite.render(rootName: "div", o))
    default: return content
    }
  }

  // MARK: parser.js

  static func buildAtomFeed(_ root: JV, _ tz: TimeZone) throws -> RSSFeedOutput {
    var feed: JSDict = [:]
    copyFromXML(root, &feed, customFeedFields)
    if let links = root["link"] {
      if let l = try getLink(links, "alternate", 0) { feed["link"] = .s(l) }
      if let l = try getLink(links, "self", 1) { feed["feedUrl"] = .s(l) }
    }
    if let titles = root["title"] {
      var title = titles[0]
      if case .o(let o) = title, let t = o.text, !t.isEmpty { title = .s(t) }
      if title.truthy { feed["title"] = title }
    }
    let entries = root["entry"] ?? []
    var items: [JSDict] = []
    for e in entries { items.append(try parseItemAtom(e, tz)) }
    return RSSFeedOutput(feed: feed, items: items)
  }

  static func parseItemAtom(_ entry: JV, _ tz: TimeZone) throws -> JSDict {
    var item: JSDict = [:]
    copyFromXML(entry, &item, customItemFields)
    if let titles = entry["title"] {
      var title = titles[0]
      if case .o(let o) = title, let t = o.text, !t.isEmpty { title = .s(t) }
      if title.truthy { item["title"] = title }
    }
    if let links = entry["link"], !links.isEmpty {
      item["link"] = try getLink(links, "alternate", 0).map(JV.s)
    }
    // new Date(x).toISOString()：x 解析不了会抛 RangeError（这里不被捕获，整份解析失败）
    func iso(_ s: String) throws -> String {
      guard let ms = JSDate.parse(s, timeZone: tz), let iso = JSDate.isoString(ms) else {
        throw RSSCompatError(description: "RangeError: Invalid time value")
      }
      return iso
    }
    if let p = entry["published"], let s = p[0].string, !s.isEmpty { item["pubDate"] = .s(try iso(s)) }
    if item["pubDate"] == nil, let u = entry["updated"], let s = u[0].string, !s.isEmpty { item["pubDate"] = .s(try iso(s)) }
    if let authors = entry["author"], let names = authors[0]["name"], !names.isEmpty { item["author"] = names[0] }
    if let content = entry["content"], !content.isEmpty { item["content"] = getContent(content[0]) }
    if let summary = entry["summary"], !summary.isEmpty { item["summary"] = getContent(summary[0]) }
    if let ids = entry["id"] { item["id"] = ids[0] }
    setISODate(&item, tz)
    return item
  }

  static func buildRSS0_9(_ root: JV, _ tz: TimeZone) throws -> RSSFeedOutput {
    guard let channel = root["channel"]?.first else { throw RSSCompatError(description: "TypeError: channel missing") }
    return buildRSS(channel, channel["item"] ?? [], tz)
  }

  static func buildRSS1(_ root: JV, _ tz: TimeZone) throws -> RSSFeedOutput {
    guard let channel = root["channel"]?.first else { throw RSSCompatError(description: "TypeError: channel missing") }
    return buildRSS(channel, root["item"] ?? [], tz)
  }

  static func buildRSS2(_ root: JV, _ tz: TimeZone) throws -> RSSFeedOutput {
    guard let channel = root["channel"]?.first else { throw RSSCompatError(description: "TypeError: channel missing") }
    var out = buildRSS(channel, channel["item"] ?? [], tz)
    if let ns = root.object?.attr("xmlns:itunes"), !ns.isEmpty { decorateItunes(&out, channel) }
    return out
  }

  static func buildRSS(_ channel: JV, _ items: [JV], _ tz: TimeZone) -> RSSFeedOutput {
    var feed: JSDict = [:]
    if let image = channel["image"]?.first, image.truthy, let urls = image["url"], urls[0].truthy {
      feed["image.url"] = urls[0]
    }
    copyFromXML(channel, &feed, feedFields + customFeedFields)
    let parsedItems = items.map { parseItemRss($0, tz) }
    return RSSFeedOutput(feed: feed, items: parsedItems)
  }

  static func parseItemRss(_ xmlItem: JV, _ tz: TimeZone) -> JSDict {
    var item: JSDict = [:]
    copyFromXML(xmlItem, &item, itemFields + customItemFields)
    if let enc = xmlItem["enclosure"] {
      // item.enclosure = xmlItem.enclosure[0].$（属性字典；没有属性时为 undefined）
      if let attrs = enc[0].object?.attrs {
        let o = XObject()
        o.attrs = attrs
        item["enclosure"] = .o(o)
      } else {
        item["enclosure"] = nil
      }
    }
    if let desc = xmlItem["description"] { item["content"] = getContent(desc[0]) }
    if let guids = xmlItem["guid"] {
      var g = guids[0]
      if case .o(let o) = g, let t = o.text, !t.isEmpty { g = .s(t) }
      item["guid"] = g
    }
    setISODate(&item, tz)
    return item
  }

  /// decorateItunes：只取 parser.ts 用到的 feed.itunes.image 与每条的 itunes.duration / itunes.image
  static func decorateItunes(_ out: inout RSSFeedOutput, _ channel: JV) {
    if let img = channel["itunes:image"]?.first, let href = img.object?.attr("href"), !href.isEmpty {
      out.feed["itunes.image"] = .s(href)
    }
    out.feed["itunes"] = .s("")
    let xmlItems = channel["item"] ?? []
    for (index, xmlItem) in xmlItems.enumerated() where index < out.items.count {
      var itunes: JSDict = [:]
      copyFromXML(xmlItem, &itunes, podcastItemFields)
      if let image = xmlItem["itunes:image"]?.first, let href = image.object?.attr("href"), !href.isEmpty {
        itunes["image"] = .s(href)
      }
      out.items[index]["itunes"] = .s("")
      for (k, v) in itunes { out.items[index]["itunes.\(k)"] = v }
    }
  }

  /// setISODate：pubDate || date；解析失败（或值不是字符串，trim 抛 TypeError）都被捕获，不设 isoDate
  static func setISODate(_ item: inout JSDict, _ tz: TimeZone) {
    let date: JV? = (item["pubDate"]?.truthy == true) ? item["pubDate"] : item["date"]
    guard let date, date.truthy, let s = date.string else { return }
    if let ms = JSDate.parse(s.jsTrimmed, timeZone: tz), let iso = JSDate.isoString(ms) { item["isoDate"] = .s(iso) }
  }
}
