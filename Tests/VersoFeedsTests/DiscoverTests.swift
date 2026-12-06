// 移植初稿出自 Gemini，Claude 审查修改。
import Foundation
import Testing
@testable import VersoFeeds
import VersoModels

private final class UrlRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var urls: [String] = []

  func record(_ url: String) {
    lock.withLock { urls.append(url) }
  }

  var snapshot: [String] {
    lock.withLock { urls }
  }
}

@Suite("订阅源发现")
struct DiscoverTests {
  @Test("站点首页自动补 https:// 并从 <link rel=alternate> 发现多个订阅源")
  func discoverFromSiteAlternateLinks() async throws {
    let siteHtml = FeedsFixtures.read("sample-site.html")
    let rssXml = FeedsFixtures.read("sample-rss.xml")
    let jsonFeed = FeedsFixtures.read("sample-jsonfeed.json")

    let env = try TestEnv()
    env.server.route(
      "https://example.com/",
      MockResponse(siteHtml, headers: ["content-type": "text/html"], url: "https://example.com/")
    )
    env.server.route(
      "https://example.com/rss.xml",
      MockResponse(rssXml, headers: ["content-type": "application/rss+xml"], url: "https://example.com/rss.xml")
    )
    env.server.route(
      "https://example.com/feed.json",
      MockResponse(jsonFeed, headers: ["content-type": "application/feed+json"], url: "https://example.com/feed.json")
    )

    let candidates = try await env.kit.feeds.discover("example.com")
    try #require(candidates.count == 2)

    let rssCandidate = candidates[0]
    let jsonCandidate = candidates[1]
    #expect(rssCandidate.feedUrl == "https://example.com/rss.xml")
    #expect(rssCandidate.title == "Minimal Tech RSS")
    #expect(rssCandidate.itemCount == 3)
    #expect(rssCandidate.summaryOnly == true)
    #expect(rssCandidate.alreadySubscribedFeedId == nil)

    #expect(jsonCandidate.feedUrl == "https://example.com/feed.json")
    #expect(jsonCandidate.title == "Minimal JSON Feed")
    #expect(jsonCandidate.itemCount == 2)

    let added = try await env.add("https://example.com/rss.xml", title: "Minimal Tech RSS")
    let candidatesAfter = try await env.kit.feeds.discover("example.com")
    #expect(candidatesAfter.first?.alreadySubscribedFeedId == added.id)
  }

  @Test("直接填写 RSS 地址时立即识别，并根据平均词数判断 summaryOnly")
  func discoverDirectFeedAndDetectLongForm() async throws {
    let longWords = (0..<100).map { "word\($0)" }.joined(separator: " ")
    let longRss = """
      <?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0"><channel><title>Long Form Blog</title><link>https://long.example.com/</link>
      <item><title>Deep Dive</title><guid>long-1</guid><description><![CDATA[<p>\(longWords)</p>]]></description></item>
      </channel></rss>
      """

    let env = try TestEnv()
    env.server.route(
      "https://long.example.com/feed.xml",
      MockResponse(longRss, headers: ["content-type": "application/rss+xml"], url: "https://long.example.com/feed.xml")
    )

    let candidates = try await env.kit.feeds.discover("https://long.example.com/feed.xml")
    try #require(candidates.count == 1)
    #expect(candidates[0].title == "Long Form Blog")
    #expect(candidates[0].summaryOnly == false)
  }

  @Test("HTML 没有 <link rel=alternate> 时依次按常见路径兜底发现订阅源")
  func discoverFallbackCommonPaths() async throws {
    let atomXml = FeedsFixtures.read("sample-atom.xml")
    let recorder = UrlRecorder()
    let env = try TestEnv()

    let homepage = "https://fallback.example.com/"
    env.server.route(homepage) { _ in
      recorder.record(homepage)
      return MockResponse(
        "<html><body><h1>Plain Page</h1></body></html>",
        headers: ["content-type": "text/html"],
        url: homepage
      )
    }

    for miss in [
      "https://fallback.example.com/feed",
      "https://fallback.example.com/rss",
      "https://fallback.example.com/feed.xml",
      "https://fallback.example.com/rss.xml",
    ] {
      env.server.route(miss) { _ in
        recorder.record(miss)
        return MockResponse("Not Found", status: 404, url: miss)
      }
    }

    let atomUrl = "https://fallback.example.com/atom.xml"
    env.server.route(atomUrl) { _ in
      recorder.record(atomUrl)
      return MockResponse(atomXml, headers: ["content-type": "application/atom+xml"], url: atomUrl)
    }

    let candidates = try await env.kit.feeds.discover("https://fallback.example.com/")
    try #require(candidates.count == 1)
    #expect(candidates[0].feedUrl == "https://fallback.example.com/atom.xml")
    #expect(
      recorder.snapshot == [
        "https://fallback.example.com/",
        "https://fallback.example.com/feed",
        "https://fallback.example.com/rss",
        "https://fallback.example.com/feed.xml",
        "https://fallback.example.com/rss.xml",
        "https://fallback.example.com/atom.xml",
      ]
    )
    #expect(env.server.requests.count == 6)
  }

  @Test("网址格式错误返回 VALIDATION，找不到订阅源返回 FEED_NOT_FOUND")
  func invalidUrlAndFeedNotFoundErrors() async throws {
    let env = try TestEnv()
    env.server.route(
      "https://nofeed.example.com/",
      MockResponse(
        "<html><body>No feed here</body></html>",
        headers: ["content-type": "text/html"],
        url: "https://nofeed.example.com/"
      )
    )

    for badInput in ["   ", "ftp://example.com/rss.xml", "not-a-domain"] {
      let err = try #require(
        await #expect(throws: VersoError.self) {
          try await env.kit.feeds.discover(badInput)
        }
      )
      #expect(err.code == .validation)
    }

    let notFound = try #require(
      await #expect(throws: VersoError.self) {
        try await env.kit.feeds.discover("https://nofeed.example.com/")
      }
    )
    #expect(notFound.code == .feedNotFound)
  }

  @Test("发现时首页请求超过 30 秒返回 TIMEOUT，网络异常返回 NETWORK")
  func timeoutAndNetworkErrors() async throws {
    let timeoutEnv = try TestEnv()
    timeoutEnv.server.route("https://slow.example.com/feed.xml") { _ in
      throw URLError(.timedOut)
    }
    let timeoutErr = try #require(
      await #expect(throws: VersoError.self) {
        try await timeoutEnv.kit.feeds.discover("https://slow.example.com/feed.xml")
      }
    )
    #expect(timeoutErr.code == .timeout)

    let netEnv = try TestEnv()
    netEnv.server.route("https://down.example.com/feed.xml") { _ in
      throw MockNetworkError()
    }
    let netErr = try #require(
      await #expect(throws: VersoError.self) {
        try await netEnv.kit.feeds.discover("https://down.example.com/feed.xml")
      }
    )
    #expect(netErr.code == .network)
  }
}
