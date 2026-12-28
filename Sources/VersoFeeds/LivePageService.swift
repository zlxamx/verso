// 存下单个网页：粘贴一个链接，抓正文存成一篇文章，放在专用的「存下的网页」源里（feed_url = SavedPages.feedUrl）。
// 这个源不联网刷新、不导出 OPML；文章和订阅的一样能翻译、划线、搜索。

public import Foundation
import VersoDOM
public import VersoModels
import VersoStorage

public struct LivePageService: Sendable {
  let http: any HTTPFetching
  let worker: DOMWorker
  let feeds: FeedRepository
  let articles: ArticleRepository
  let clock: any VersoClock

  /// 按读网页的方式请求：公众号等网站对不像浏览器的请求只给验证页。只用在用户自己粘贴的这一个链接上
  static let userAgent =
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

  init(db: LibraryDatabase, http: any HTTPFetching, worker: DOMWorker, clock: any VersoClock) {
    self.http = http
    self.worker = worker
    self.feeds = FeedRepository(db)
    self.articles = ArticleRepository(db)
    self.clock = clock
  }

  /// 存过的直接返回那一篇（isNew = false），不重新抓
  public func save(_ raw: String) async throws(VersoError) -> (articleId: Int64, title: String, isNew: Bool) {
    let url = try URLTools.normalizeHttpUrl(raw)
    let key = Self.key(url)
    if let feedId = try feeds.id(forFeedUrl: SavedPages.feedUrl), let old = try articles.find(feedId: feedId, guid: key) {
      return (old.id, old.title, false)
    }
    let page = try await fetch(url)
    let now = clock.now()
    let feedId = try feeds.ensureSavedPages(now: now)
    let id = try articles.insertPage(
      feedId: feedId,
      NewArticle(
        guid: key, title: page.title.isEmpty ? URLTools.hostOf(url) : page.title, url: url, author: Self.byline(page), snippet: page.html.snippet,
        contentHtml: page.html.contentHtml, wordCount: page.html.wordCount, publishedAt: now, audioUrl: nil, audioDuration: nil,
        coverUrl: page.html.firstImageUrl), now: now)
    return (id, page.title, true)
  }

  public func delete(_ articleId: Int64) async throws(VersoError) { try articles.delete(articleId) }

  // MARK: - 抓取

  struct Page {
    var title: String
    var site: String
    var author: String
    var publishedAt: EpochMillis
    var html: HTMLProcessOutput
  }

  func fetch(_ url: String) async throws(VersoError) -> Page {
    let res = try await http.get(
      url, HTTPRequestOptions(accept: "text/html, application/xhtml+xml;q=0.9, */*;q=0.8", timeout: 30, userAgent: Self.userAgent))
    let final = res.url.isEmpty ? url : res.url
    let type = res.header("content-type")?.lowercased() ?? "text/html"
    switch res.status {
    case 200..<300: break
    case 401, 403, 429: throw Self.failure(.blocked, "HTTP \(res.status) \(url)")
    case 404, 410: throw Self.failure(.deleted, "HTTP \(res.status) \(url)")
    default: throw VersoError(.network, "请求失败（HTTP \(res.status)），请稍后重试。", detail: "\(res.status) \(url)")
    }
    guard type.contains("html") || type.contains("text/plain") else { throw VersoError(.fulltextFailed, "这个链接不是网页，存不了。", detail: "\(type) \(url)") }
    let p = try await worker.extractPage(res.body, url: final)
    guard p.status == .ok else { throw Self.failure(p.status, "\(p.status.rawValue) \(final)") }
    let out = try await worker.processArticles([HTMLProcessInput(rawHtml: p.contentHtml, baseUrl: final, snippetFallback: nil, needImage: true)])
    guard let html = out.first, !html.plainText.isEmpty || html.contentHtml.contains("<img") else { throw Self.failure(.empty, final) }
    return Page(title: p.title, site: p.site, author: p.author, publishedAt: EpochMillis(p.publishedAt), html: html)
  }

  private static func failure(_ s: PageContent.Status, _ detail: String) -> VersoError {
    let text =
      switch s {
      case .blocked: "这个网站要先验证才给看，请在浏览器里打开。"
      case .deleted: "这个网页已经删除或不存在。"
      case .private: "这个网页没有公开，存不了。"
      case .paid: "这篇要付费才能看全文，没有存。"
      case .ok, .empty: "没有在这个网页里找到正文。"
      }
    return VersoError(.fulltextFailed, text, detail: detail)
  }

  /// 「公众号 · 作者 · 2026-11-20」。列表按存下的时间排，原来的日期写在这里
  static func byline(_ p: Page) -> String? {
    var parts: [String] = []
    for s in [p.site, p.author] where !s.isEmpty && !parts.contains(s) { parts.append(s) }
    if p.publishedAt > 0 {
      let d = Calendar.current.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(p.publishedAt) / 1000))
      parts.append(String(format: "%04d-%02d-%02d", d.year!, d.month!, d.day!))
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// 认不认得出是同一个网页：去掉 #、跟踪参数；公众号的长链接只看文章编号
  static func key(_ url: String) -> String {
    guard var c = URLComponents(string: url) else { return url }
    c.fragment = nil
    let items = c.queryItems ?? []
    if c.host == "mp.weixin.qq.com" {
      c.queryItems = c.path == "/s" ? items.filter { ["__biz", "mid", "idx"].contains($0.name) } : nil
    } else if c.query != nil {
      let kept = items.filter { !$0.name.hasPrefix("utm_") && !["fbclid", "gclid"].contains($0.name) }
      if kept.count != items.count { c.queryItems = kept.isEmpty ? nil : kept }
    }
    return c.string ?? url
  }
}
