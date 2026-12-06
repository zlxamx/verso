// 全文抓取（fulltext.ts）、站点图标（siteicon.ts）、发现订阅源（discover.ts）。
// 网页解析都在 DOMWorker 里跑原版 TS（linkedom + Readability），这里只管网络和流程。

public import VersoDOM
public import VersoModels
public import VersoStorage
import Foundation

public let fullTextFailedMessage = "没能抓取到全文，可能需要登录或付费。可以在浏览器中打开原文。"

public struct FullTextService: Sendable {
  let http: any HTTPFetching
  let worker: DOMWorker

  public init(http: any HTTPFetching, worker: DOMWorker) {
    self.http = http
    self.worker = worker
  }

  /// extractArticleFullText：网址无效、HTTP 非 2xx、抽不到、比原内容短 → FULLTEXT_FAILED
  public func extract(articleUrl: String?, existingHtml: String) async throws(VersoError) -> (contentHtml: String, wordCount: Int) {
    guard let articleUrl, articleUrl.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil else {
      throw VersoError(.fulltextFailed, fullTextFailedMessage, detail: "article url is missing or invalid")
    }
    let res: HTTPResponse
    do {
      res = try await http.get(articleUrl, HTTPRequestOptions(accept: "text/html, application/xhtml+xml;q=0.9, */*;q=0.8"))
    } catch {
      if error.code == .cancelled { throw error }
      throw VersoError(.fulltextFailed, fullTextFailedMessage, detail: error.detail ?? error.message)
    }
    guard (200..<300).contains(res.status), !res.body.jsTrimmed.isEmpty else {
      throw VersoError(.fulltextFailed, fullTextFailedMessage, detail: "HTTP \(res.status)")
    }
    let r = try await worker.extractFullText(res.body, baseUrl: res.url.isEmpty ? articleUrl : res.url, existingHtml: existingHtml)
    guard r.ok, let html = r.contentHtml, let words = r.wordCount else {
      throw VersoError(.fulltextFailed, fullTextFailedMessage, detail: r.detail)
    }
    return (html, words)
  }

  /// coverAfterFullText：旧缩略图不在旧正文里（来自 media:thumbnail 等）就保留；否则换成全文第一张图
  public func coverAfterFullText(oldCover: String?, oldHtml: String, newHtml: String) async -> String? {
    if let oldCover, !oldHtml.contains(oldCover) { return oldCover }
    let first = newHtml.isEmpty ? nil : (try? await worker.extractFirstHtmlImage(newHtml, baseUrl: nil)) ?? nil
    return first ?? oldCover
  }
}

public struct SiteIconFinder: Sendable {
  let http: any HTTPFetching
  let worker: DOMWorker

  public init(http: any HTTPFetching, worker: DOMWorker) {
    self.http = http
    self.worker = worker
  }

  /// findSiteIcon：先看首页 <link rel=icon>，再试 /favicon.ico（Content-Type 必须是图片）；找不到返回 nil，不抛错
  public func find(siteUrl: String) async -> String? {
    if let res = try? await http.get(siteUrl, HTTPRequestOptions(accept: "text/html,*/*;q=0.8")), (200..<300).contains(res.status),
      let links = try? await worker.extractHtmlLinks(res.body, pageUrl: res.url.isEmpty ? siteUrl : res.url), let icon = links.iconUrl
    {
      return icon
    }
    guard let favicon = URLTools.resolveAbsoluteUrl("/favicon.ico", siteUrl),
      let res = try? await http.get(favicon, HTTPRequestOptions(accept: "image/*")),
      (200..<300).contains(res.status), (res.header("content-type") ?? "").hasPrefix("image/")
    else { return nil }
    return res.url.isEmpty ? favicon : res.url
  }
}

public struct FeedDiscoverer: Sendable {
  let http: any HTTPFetching
  let worker: DOMWorker
  let feeds: FeedRepository
  let clock: any VersoClock

  public init(http: any HTTPFetching, worker: DOMWorker, feeds: FeedRepository, clock: any VersoClock) {
    self.http = http
    self.worker = worker
    self.feeds = feeds
    self.clock = clock
  }

  static let accept = "application/rss+xml, application/atom+xml, application/feed+json, application/xml, text/xml, text/html;q=0.9, */*;q=0.8"
  static let fallbackPaths = ["/feed", "/rss", "/feed.xml", "/rss.xml", "/atom.xml", "/index.xml"]
  static let summaryOnlyWordThreshold = 80.0

  /// discoverFeeds：直连解析 → <link rel=alternate> → 6 个常见路径兜底
  public func discover(_ raw: String) async throws(VersoError) -> [DiscoverCandidate] {
    let normalized = try URLTools.normalizeHttpUrl(raw)
    // 有些站点首页很重（Nature 首页实测 12 秒以上），发现时首个请求放宽到 30 秒
    let initial = try await http.get(normalized, HTTPRequestOptions(accept: Self.accept, timeout: 30))
    if initial.status == 404 || initial.status == 410 {
      throw VersoError(.feedNotFound, "没有在这个网址找到订阅源。", detail: "HTTP \(initial.status) \(normalized)")
    }
    guard (200..<300).contains(initial.status) else {
      throw VersoError(.network, "请求失败（HTTP \(initial.status)），请稍后重试。", detail: "HTTP \(initial.status) \(normalized)")
    }
    let pageUrl = initial.url.isEmpty ? normalized : initial.url

    // 1. 直接当订阅源解析
    if let parsed = try? await FeedParser.parse(
      body: initial.body, feedUrl: pageUrl, contentType: initial.header("content-type"), now: clock.now(), html: worker)
    {
      return [try candidate(pageUrl, parsed, nil, nil)]
    }

    // 2. HTML 里的 <link rel="alternate">
    let links = try await worker.extractHtmlLinks(initial.body, pageUrl: pageUrl)
    var candidates: [DiscoverCandidate] = []
    var seen = Set<String>()
    for url in links.feedUrls {
      if let (finalUrl, parsed) = await tryFeed(url), !seen.contains(finalUrl) {
        seen.insert(finalUrl)
        candidates.append(try candidate(finalUrl, parsed, pageUrl, links.iconUrl))
      }
    }
    if !candidates.isEmpty { return candidates }

    // 3. 常见路径兜底（找到一个就停）
    if let origin = WHATWGURL(pageUrl)?.origin {
      for path in Self.fallbackPaths {
        guard let probe = WHATWGURL(path, base: origin)?.href, probe != pageUrl, !seen.contains(probe) else { continue }
        if let (finalUrl, parsed) = await tryFeed(probe), !seen.contains(finalUrl) {
          seen.insert(finalUrl)
          candidates.append(try candidate(finalUrl, parsed, pageUrl, links.iconUrl))
          break
        }
      }
    }
    guard !candidates.isEmpty else { throw VersoError(.feedNotFound, "没有在这个网址找到订阅源。") }
    return candidates
  }

  func tryFeed(_ url: String) async -> (String, ParsedFeed)? {
    guard let res = try? await http.get(url, HTTPRequestOptions(accept: Self.accept)), (200..<300).contains(res.status) else { return nil }
    let finalUrl = res.url.isEmpty ? url : res.url
    guard let parsed = try? await FeedParser.parse(
      body: res.body, feedUrl: finalUrl, contentType: res.header("content-type"), now: clock.now(), html: worker)
    else { return nil }
    return (finalUrl, parsed)
  }

  func candidate(_ feedUrl: String, _ parsed: ParsedFeed, _ siteUrl: String?, _ iconUrl: String?) throws(VersoError) -> DiscoverCandidate {
    let count = parsed.items.count
    let words = parsed.items.reduce(0) { $0 + $1.wordCount }
    return DiscoverCandidate(
      feedUrl: feedUrl, title: parsed.title, siteUrl: parsed.siteUrl ?? siteUrl, iconUrl: parsed.iconUrl ?? iconUrl, itemCount: count,
      lastUpdatedAt: parsed.lastUpdatedAt,
      summaryOnly: count > 0 ? Double(words) / Double(count) < Self.summaryOnlyWordThreshold : false,
      alreadySubscribedFeedId: try feeds.id(forFeedUrl: feedUrl))
  }
}
