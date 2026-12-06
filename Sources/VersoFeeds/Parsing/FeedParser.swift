// 订阅源解析：src/main/services/feeds/parser.ts 的逐行移植（RSS 2.0 / RSS 1.0 / Atom / JSON Feed / 播客）。
// XML 部分在 RSSParserCompat（rss-parser 的复刻）之上取值；正文 HTML 处理（补路径、摘要、词数、首图）批量交给
// DOMWorker 里的原版 html.ts。每个字段都与 TS 版逐字节比对（Tests/Golden/parser）。

public import Foundation
public import VersoDOM
public import VersoModels
import CryptoKit

public struct ParsedAudio: Codable, Equatable, Sendable {
  public var url: String
  public var durationSec: Int?
  public var coverUrl: String?
  public init(url: String, durationSec: Int?, coverUrl: String?) {
    self.url = url
    self.durationSec = durationSec
    self.coverUrl = coverUrl
  }
}

public struct ParsedArticle: Codable, Equatable, Sendable {
  public var guid: String
  public var title: String
  public var url: String?
  public var author: String?
  public var snippet: String
  public var contentHtml: String
  public var wordCount: Int
  public var publishedAt: Int64
  public var hasPublishedDate: Bool
  public var imageUrl: String?
  public var audio: ParsedAudio?
}

public struct ParsedFeed: Codable, Equatable, Sendable {
  public var title: String
  public var siteUrl: String?
  public var iconUrl: String?
  public var lastUpdatedAt: Int64?
  public var items: [ParsedArticle]
}

public struct ParseFeedOptions: Sendable {
  /// 已入库的 guid：命中就跳过 HTML 处理
  public var knownGuids: Set<String>?
  /// 已入库但允许被更长 RSS 正文升级的 guid → 旧正文长度
  public var updatableGuidHtmlLengths: [String: Int]?
  /// 播客源（过半条目带音频）在 HTML 处理前先按发布时间截取最新 N 集
  public var maxPodcastItems: Int?
  public init(knownGuids: Set<String>? = nil, updatableGuidHtmlLengths: [String: Int]? = nil, maxPodcastItems: Int? = nil) {
    self.knownGuids = knownGuids
    self.updatableGuidHtmlLengths = updatableGuidHtmlLengths
    self.maxPodcastItems = maxPodcastItems
  }
}

public enum FeedParser {
  /// parseFeedContent
  public static func parse(
    body: String, feedUrl: String, contentType: String?, now: Int64, options: ParseFeedOptions = .init(),
    html: any ArticleHTMLProcessing, timeZone: TimeZone = .current
  ) async throws(VersoError) -> ParsedFeed {
    let trimmed = body.jsTrimmedStart
    guard !trimmed.isEmpty else { throw VersoError(.feedParse, "订阅源返回了空内容。") }
    let ct = (contentType ?? "").lowercased()
    let isJson = ct.contains("feed+json") || ct.contains("application/json") || trimmed.hasPrefix("{")
    let pre = isJson
      ? try parseJsonFeed(body, feedUrl: feedUrl, now: now, tz: timeZone)
      : try parseXmlFeed(body, feedUrl: feedUrl, now: now, tz: timeZone)
    return try await finish(pre, options: options, html: html)
  }

  // MARK: - 两种格式共用的后半段

  /// 预解析结果：HTML 处理之前的每条条目
  struct PreItem {
    var guid: String
    var title: String
    var url: String?
    var author: String?
    var baseUrl: String
    var publishedAt: Int64
    var hasPublishedDate: Bool
    var audio: ParsedAudio?
    var metaImageUrl: String?
    var rawHtml: String
    var snippetFallback: String?
  }

  struct PreFeed {
    var title: String
    var siteUrl: String?
    var iconUrl: String?
    var lastUpdatedAt: Int64?
    var items: [PreItem]
    var audioCount: Int
  }

  static func finish(_ pre: PreFeed, options: ParseFeedOptions, html: any ArticleHTMLProcessing) async throws(VersoError) -> ParsedFeed {
    var candidates = pre.items
    if let n = options.maxPodcastItems, n > 0, Double(pre.audioCount) > Double(pre.items.count) / 2 {
      // JS 的 Array.prototype.sort 是稳定排序
      candidates = Array(
        candidates.enumerated().sorted { a, b in a.element.publishedAt != b.element.publishedAt ? a.element.publishedAt > b.element.publishedAt : a.offset < b.offset }
          .map(\.element).prefix(n))
    }
    if let known = options.knownGuids {
      let updatable = options.updatableGuidHtmlLengths
      candidates = candidates.filter { item in
        if !known.contains(item.guid) { return true }
        guard let oldLen = updatable?[item.guid] else { return false }
        let newLen = item.rawHtml.count
        if oldLen == 0 { return newLen > 0 }
        return newLen >= oldLen + 50 && Double(newLen) >= Double(oldLen) * 1.2
      }
    }
    let outputs = try await html.processArticles(
      candidates.map { HTMLProcessInput(rawHtml: $0.rawHtml, baseUrl: $0.baseUrl, snippetFallback: $0.snippetFallback, needImage: $0.metaImageUrl == nil) })
    let items = zip(candidates, outputs).map { p, out in
      ParsedArticle(
        guid: p.guid, title: p.title, url: p.url, author: p.author, snippet: out.snippet, contentHtml: out.contentHtml, wordCount: out.wordCount,
        publishedAt: p.publishedAt, hasPublishedDate: p.hasPublishedDate, imageUrl: p.metaImageUrl ?? out.firstImageUrl, audio: p.audio)
    }
    return ParsedFeed(title: pre.title, siteUrl: pre.siteUrl, iconUrl: pre.iconUrl, lastUpdatedAt: pre.lastUpdatedAt, items: items)
  }

  // MARK: - 工具（parser.ts 顶部的小函数）

  static func nonEmptyString(_ v: JV?) -> String? {
    guard let s = v?.string else { return nil }
    let t = s.jsTrimmed
    return t.isEmpty ? nil : t
  }

  static func nonEmptyString(_ s: String?) -> String? {
    guard let s else { return nil }
    let t = s.jsTrimmed
    return t.isEmpty ? nil : t
  }

  /// extractTextValue：字符串 → 去空白；带 _ 的对象 → _
  static func extractTextValue(_ v: JV?) -> String? {
    switch v {
    case .s(let s): nonEmptyString(s)
    case .o(let o): nonEmptyString(o.text)
    default: nil
    }
  }

  /// extractItunesImageHref：字符串，或对象的 $.href ?? href ?? _
  static func extractItunesImageHref(_ v: JV?) -> String? {
    switch v {
    case .s(let s): return nonEmptyString(s)
    case .o(let o): return nonEmptyString(o.attr("href")) ?? nonEmptyString(o.children["href"]?.first) ?? nonEmptyString(o.text)
    default: return nil
    }
  }

  /// parseDurationSeconds：秒、mm:ss、hh:mm:ss
  public static func parseDurationSeconds(_ raw: String?) -> Int? {
    guard let raw else { return nil }
    let t = raw.jsTrimmed
    guard !t.isEmpty else { return nil }
    if t.range(of: #"^[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil {
      guard let secs = Double(t), secs.isFinite, secs >= 0 else { return nil }
      return jsRound(secs)
    }
    let parts = t.components(separatedBy: ":")
    guard parts.count == 2 || parts.count == 3 else { return nil }
    let nums = parts.map(jsNumber)
    guard nums.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
    return nums.count == 2 ? jsRound(nums[0] * 60 + nums[1]) : jsRound(nums[0] * 3600 + nums[1] * 60 + nums[2])
  }

  public static func parseDurationSeconds(_ raw: Double) -> Int? {
    guard raw.isFinite, raw >= 0 else { return nil }
    return jsRound(raw)
  }

  /// Math.round
  static func jsRound(_ x: Double) -> Int { Int((x + 0.5).rounded(.down)) }

  /// JS Number(string)
  static func jsNumber(_ s: String) -> Double {
    let t = s.jsTrimmed
    if t.isEmpty { return 0 }
    switch t {
    case "Infinity", "+Infinity": return .infinity
    case "-Infinity": return -.infinity
    default: break
    }
    for (prefix, radix) in [("0x", 16), ("0X", 16), ("0o", 8), ("0O", 8), ("0b", 2), ("0B", 2)] where t.hasPrefix(prefix) {
      let digits = t.dropFirst(2)
      guard !digits.isEmpty, let v = UInt64(digits, radix: radix) else { return .nan }
      return Double(v)
    }
    guard t.range(of: #"^[+-]?(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][+-]?[0-9]+)?$"#, options: .regularExpression) != nil else { return .nan }
    return Double(t) ?? .nan
  }

  static func parseTimestamp(_ raw: String?, _ tz: TimeZone) -> Int64? {
    guard let raw else { return nil }
    let t = raw.jsTrimmed
    guard !t.isEmpty else { return nil }
    return JSDate.parse(t, timeZone: tz)
  }

  static func computeFallbackGuid(_ title: String, _ rawDate: String) -> String {
    SHA256.hash(data: Data("\(title)\u{0}\(rawDate)".utf8)).map { String(format: "%02x", $0) }.joined()
  }

  static func looksLikeHtmlDocument(_ body: String) -> Bool {
    let head = String(decoding: Array(body.jsTrimmedStart.utf16.prefix(512)), as: UTF16.self).lowercased()
    return head.hasPrefix("<!doctype html") || head.hasPrefix("<html")
  }

  /// isTinyDimension：1 像素以下（含 "1px"）
  static func isTinyDimension(_ raw: String?) -> Bool {
    guard let raw else { return false }
    let t = raw.jsTrimmed.lowercased()
    guard !t.isEmpty, let r = t.range(of: #"^([0-9]+(?:\.[0-9]+)?)(?:px)?$"#, options: .regularExpression) else { return false }
    let num = t[r].hasSuffix("px") ? String(t[r].dropLast(2)) : String(t[r])
    return (Double(num) ?? 2) <= 1
  }

  /// isAcceptableImageUrl：http(s) 且路径不以 .gif 结尾
  static func isAcceptableImageUrl(_ url: String?) -> Bool {
    guard let url, let u = WHATWGURL(url), u.protocol == "http:" || u.protocol == "https:" else { return false }
    return !u.pathname.lowercased().hasSuffix(".gif")
  }

  /// plainTextToHtml：转义后按空行分段，段内换行变 <br>
  public static func plainTextToHtml(_ text: String) -> String {
    let escaped = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    let paragraphs = escaped.replacingOccurrences(of: #"\n{2,}"#, with: "\u{0}", options: .regularExpression)
      .components(separatedBy: "\u{0}").map(\.jsTrimmed).filter { !$0.isEmpty }
    return paragraphs.map { "<p>" + $0.replacingOccurrences(of: "\n", with: "<br>") + "</p>" }.joined()
  }

  // MARK: - XML

  static func xmlFailure(_ detail: String) -> VersoError { VersoError(.feedParse, "无法解析该订阅源的 XML 格式。", detail: detail) }

  static func parseXmlFeed(_ body: String, feedUrl: String, now: Int64, tz: TimeZone) throws(VersoError) -> PreFeed {
    if looksLikeHtmlDocument(body) { throw VersoError(.feedParse, "返回内容是网页而不是订阅源。") }
    let parsed: RSSFeedOutput
    do { parsed = try RSSParserCompat.parse(body, timeZone: tz) } catch { throw xmlFailure("\(error)") }
    let f = parsed.feed

    let title = nonEmptyString(f["title"]) ?? feedUrl
    let siteUrl = URLTools.resolveAbsoluteUrl(nonEmptyString(f["link"]), feedUrl)
    let feedBase = siteUrl ?? feedUrl
    let channelCover =
      URLTools.resolveAbsoluteUrl(nonEmptyString(f["itunes.image"]), feedBase)
      ?? URLTools.resolveAbsoluteUrl(extractItunesImageHref(f["rawFeedItunesImage"]), feedBase)
      ?? URLTools.resolveAbsoluteUrl(nonEmptyString(f["image.url"]), feedBase)
      ?? URLTools.resolveAbsoluteUrl(nonEmptyString(f["atomIcon"]), feedBase)
      ?? URLTools.resolveAbsoluteUrl(nonEmptyString(f["atomLogo"]), feedBase)

    var items: [PreItem] = []
    var latest: Int64?
    var audioCount = 0
    for item in parsed.items {
      let articleTitle = nonEmptyString(item["title"]) ?? "(无标题)"
      let articleUrl = URLTools.resolveAbsoluteUrl(nonEmptyString(item["link"]), feedBase)
      let rawDate = nonEmptyString(item["isoDate"]) ?? nonEmptyString(item["pubDate"]) ?? nonEmptyString(item["date"]) ?? ""
      let ts = parseTimestamp(rawDate, tz)
      if let ts, latest == nil || ts > latest! { latest = ts }
      let guid = nonEmptyString(item["guid"]) ?? nonEmptyString(item["id"]) ?? articleUrl ?? nonEmptyString(item["link"])
        ?? computeFallbackGuid(articleTitle, rawDate)
      let baseUrl = articleUrl ?? feedBase
      let audio = firstAudioEnclosure(item, baseUrl, channelCover)
      if audio != nil { audioCount += 1 }

      var author = nonEmptyString(item["creator"]) ?? nonEmptyString(item["dcCreator"])
      if author == nil, case .s(let s)? = item["author"] {
        author = nonEmptyString(s)
      } else if author == nil, case .o(let o)? = item["author"], let names = o.children["name"] {
        author = nonEmptyString(names.first)
      }
      // 正文优先级：content:encoded > content > summary/description
      let rawHtml = nonEmptyString(item["contentEncoded"]) ?? nonEmptyString(item["content:encoded"]) ?? nonEmptyString(item["content"])
        ?? nonEmptyString(item["summary"]) ?? ""
      items.append(
        PreItem(
          guid: guid, title: articleTitle, url: articleUrl, author: author, baseUrl: baseUrl, publishedAt: ts ?? now,
          hasPublishedDate: ts != nil, audio: audio, metaImageUrl: xmlMetaImage(item, baseUrl), rawHtml: rawHtml,
          snippetFallback: nonEmptyString(item["summary"])))
    }
    return PreFeed(title: title, siteUrl: siteUrl, iconUrl: channelCover, lastUpdatedAt: latest, items: items, audioCount: audioCount)
  }

  /// node.$ ?? node（字符串节点没有属性，取值都是 undefined）
  static func attrs(_ node: JV) -> (String) -> String? {
    switch node {
    case .o(let o):
      if o.attrs != nil { return { o.attr($0) } }
      // 没有 $ 时 JS 直接读子键：子元素是数组，nonEmptyString 得到 null
      return { _ in nil }
    default: return { _ in nil }
    }
  }

  /// extractXmlItemMetaImageUrl：media:content / media:thumbnail → image/* enclosure → atom enclosure 链接
  static func xmlMetaImage(_ item: JSDict, _ baseUrl: String) -> String? {
    for node in item["mediaContents"]?.array ?? [] {
      let a = attrs(node)
      let medium = nonEmptyString(a("medium"))?.lowercased()
      let type = nonEmptyString(a("type"))?.lowercased()
      if let medium, medium != "image" { continue }
      if let type, !type.hasPrefix("image/") { continue }
      if type == "image/gif" { continue }
      if isTinyDimension(a("width")) || isTinyDimension(a("height")) { continue }
      let r = URLTools.resolveAbsoluteUrl(nonEmptyString(a("url")), baseUrl)
      if isAcceptableImageUrl(r) { return r }
    }
    for node in item["mediaThumbnails"]?.array ?? [] {
      let a = attrs(node)
      if isTinyDimension(a("width")) || isTinyDimension(a("height")) { continue }
      let r = URLTools.resolveAbsoluteUrl(nonEmptyString(a("url")), baseUrl)
      if isAcceptableImageUrl(r) { return r }
    }
    for enc in item["enclosures"]?.array ?? [] {
      let a = attrs(enc)
      guard let type = nonEmptyString(a("type"))?.lowercased(), type.hasPrefix("image/"), type != "image/gif" else { continue }
      let r = URLTools.resolveAbsoluteUrl(nonEmptyString(a("url")), baseUrl)
      if isAcceptableImageUrl(r) { return r }
    }
    if let enc = item["enclosure"]?.object {
      if let type = nonEmptyString(enc.attr("type"))?.lowercased(), type.hasPrefix("image/"), type != "image/gif" {
        let r = URLTools.resolveAbsoluteUrl(nonEmptyString(enc.attr("url")), baseUrl)
        if isAcceptableImageUrl(r) { return r }
      }
    }
    for link in item["atomLinks"]?.array ?? [] {
      let o = link.object
      let rel = nonEmptyString(o?.attr("rel"))?.lowercased()
      let type = nonEmptyString(o?.attr("type"))?.lowercased()
      guard rel == "enclosure", let type, type.hasPrefix("image/"), type != "image/gif" else { continue }
      let r = URLTools.resolveAbsoluteUrl(nonEmptyString(o?.attr("href")), baseUrl)
      if isAcceptableImageUrl(r) { return r }
    }
    return nil
  }

  /// extractFirstAudioEnclosure：第一个 audio/* 附件；时长取 itunes:duration；封面取单集 itunes:image，没有就用频道封面
  static func firstAudioEnclosure(_ item: JSDict, _ baseUrl: String, _ channelCover: String?) -> ParsedAudio? {
    var audioUrl: String?
    for enc in item["enclosures"]?.array ?? [] {
      let a = attrs(enc)
      let type = nonEmptyString(a("type"))?.lowercased()
      if let url = URLTools.resolveAbsoluteUrl(nonEmptyString(a("url")), baseUrl), let type, type.hasPrefix("audio/") {
        audioUrl = url
        break
      }
    }
    if audioUrl == nil, let enc = item["enclosure"]?.object {
      let type = nonEmptyString(enc.attr("type"))?.lowercased()
      if let url = URLTools.resolveAbsoluteUrl(nonEmptyString(enc.attr("url")), baseUrl), let type, type.hasPrefix("audio/") { audioUrl = url }
    }
    if audioUrl == nil {
      for link in item["atomLinks"]?.array ?? [] {
        let o = link.object
        let rel = nonEmptyString(o?.attr("rel"))?.lowercased()
        let type = nonEmptyString(o?.attr("type"))?.lowercased()
        if let href = URLTools.resolveAbsoluteUrl(nonEmptyString(o?.attr("href")), baseUrl), rel == "enclosure", let type, type.hasPrefix("audio/") {
          audioUrl = href
          break
        }
      }
    }
    guard let audioUrl else { return nil }
    let rawDuration = nonEmptyString(item["itunes.duration"]) ?? extractTextValue(item["rawItunesDuration"])
    let itemImage = URLTools.resolveAbsoluteUrl(nonEmptyString(item["itunes.image"]), baseUrl)
      ?? URLTools.resolveAbsoluteUrl(extractItunesImageHref(item["rawItunesImage"]), baseUrl)
    return ParsedAudio(url: audioUrl, durationSec: parseDurationSeconds(rawDuration), coverUrl: itemImage ?? channelCover)
  }

  // MARK: - JSON Feed

  static func jsonString(_ v: Any?) -> String? {
    guard let s = v as? String else { return nil }
    let t = s.jsTrimmed
    return t.isEmpty ? nil : t
  }

  /// typeof x === 'number'（排除布尔）
  static func jsonNumber(_ v: Any?) -> Double? {
    guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
    return n.doubleValue
  }

  static func parseJsonFeed(_ body: String, feedUrl: String, now: Int64, tz: TimeZone) throws(VersoError) -> PreFeed {
    let raw: Any
    do { raw = try JSONSerialization.jsonObject(with: Data(body.utf8), options: [.fragmentsAllowed]) } catch {
      throw VersoError(.feedParse, "订阅源 JSON 格式无效，无法解析。", detail: "\(error)")
    }
    guard let doc = raw as? [String: Any] else { throw VersoError(.feedParse, "不是有效的 JSON Feed 格式。") }
    let version = jsonString(doc["version"])
    guard let entries = doc["items"] as? [Any], version?.contains("jsonfeed.org") == true || jsonString(doc["title"]) != nil else {
      throw VersoError(.feedParse, "不是有效的 JSON Feed 格式。")
    }
    let title = jsonString(doc["title"]) ?? feedUrl
    let siteUrl = URLTools.resolveAbsoluteUrl(jsonString(doc["home_page_url"]), feedUrl)
    let iconUrl = URLTools.resolveAbsoluteUrl(jsonString(doc["icon"]), siteUrl ?? feedUrl)
      ?? URLTools.resolveAbsoluteUrl(jsonString(doc["favicon"]), siteUrl ?? feedUrl)

    var items: [PreItem] = []
    var latest: Int64?
    var audioCount = 0
    for entry in entries {
      guard let item = entry as? [String: Any] else { continue }
      let articleTitle = jsonString(item["title"]) ?? "(无标题)"
      let articleUrl = URLTools.resolveAbsoluteUrl(jsonString(item["url"]) ?? jsonString(item["external_url"]), siteUrl ?? feedUrl)
      let rawDate = jsonString(item["date_published"]) ?? jsonString(item["date_modified"]) ?? ""
      let ts = parseTimestamp(rawDate, tz)
      if let ts, latest == nil || ts > latest! { latest = ts }
      let guid = jsonString(item["id"]) ?? articleUrl ?? computeFallbackGuid(articleTitle, rawDate)
      let baseUrl = articleUrl ?? siteUrl ?? feedUrl
      let attachments = item["attachments"] as? [Any]

      var audio: ParsedAudio?
      for att in attachments ?? [] {
        let a = att as? [String: Any]
        let mime = jsonString(a?["mime_type"])?.lowercased()
        if let url = URLTools.resolveAbsoluteUrl(jsonString(a?["url"]), baseUrl), let mime, mime.hasPrefix("audio/") {
          let dur = jsonNumber(a?["duration_in_seconds"]).flatMap(parseDurationSeconds)
          let cover = URLTools.resolveAbsoluteUrl(jsonString(item["image"]), baseUrl)
            ?? URLTools.resolveAbsoluteUrl(jsonString(item["banner_image"]), baseUrl) ?? iconUrl
          audio = ParsedAudio(url: url, durationSec: dur, coverUrl: cover)
          audioCount += 1
          break
        }
      }

      var author: String?
      for a in item["authors"] as? [Any] ?? [] {
        if let name = jsonString((a as? [String: Any])?["name"]) {
          author = name
          break
        }
      }
      if author == nil { author = jsonString((item["author"] as? [String: Any])?["name"]) }

      var meta: String?
      for c in [jsonString(item["image"]), jsonString(item["banner_image"])] {
        let r = URLTools.resolveAbsoluteUrl(c, baseUrl)
        if isAcceptableImageUrl(r) {
          meta = r
          break
        }
      }
      if meta == nil {
        for att in attachments ?? [] {
          let a = att as? [String: Any]
          guard let mime = jsonString(a?["mime_type"])?.lowercased(), mime.hasPrefix("image/"), mime != "image/gif" else { continue }
          let r = URLTools.resolveAbsoluteUrl(jsonString(a?["url"]), baseUrl)
          if isAcceptableImageUrl(r) {
            meta = r
            break
          }
        }
      }

      let summary = jsonString(item["summary"])
      let rawHtml = jsonString(item["content_html"]) ?? jsonString(item["content_text"]).map(plainTextToHtml) ?? summary.map(plainTextToHtml) ?? ""
      items.append(
        PreItem(
          guid: guid, title: articleTitle, url: articleUrl, author: author, baseUrl: baseUrl, publishedAt: ts ?? now,
          hasPublishedDate: ts != nil, audio: audio, metaImageUrl: meta, rawHtml: rawHtml, snippetFallback: summary))
    }
    return PreFeed(title: title, siteUrl: siteUrl, iconUrl: iconUrl, lastUpdatedAt: latest, items: items, audioCount: audioCount)
  }
}

extension String {
  /// String.prototype.trimStart
  var jsTrimmedStart: String {
    let scalars = unicodeScalars
    guard let start = scalars.firstIndex(where: { !XMLObjectTree.isJSWhitespaceOnly(String($0)) }) else { return "" }
    return String(scalars[start...])
  }
}
