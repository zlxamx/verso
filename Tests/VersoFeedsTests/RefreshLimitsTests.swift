// S1-12 / S1-11 中 TS 测试没覆盖到的部分：always_full_text 自动抓全文最多 4 个同时进行、失败保留原内容；临时错误等 1 秒后重试。
import Foundation
import Testing
@testable import VersoFeeds
import VersoModels
import VersoStorage

@Suite("刷新限流（补充）")
struct RefreshLimitsTests {
  static func rss(_ n: Int) -> String {
    let items = (1...n).map { i in
      "<item><title>P\(i)</title><link>https://site.test/p/\(i)</link><guid>p-\(i)</guid><pubDate>Mon, 23 Nov 2026 10:0\(i % 10):00 GMT</pubDate><description><![CDATA[<p>short \(i)</p>]]></description></item>"
    }.joined()
    return #"<rss version="2.0"><channel><title>FT</title><link>https://site.test/</link><image><url>https://site.test/i.png</url></image>"#
      + items + "</channel></rss>"
  }

  @Test("S1-12：always_full_text 的新文章自动抓全文，最多 4 个同时进行；失败的保留原内容")
  func fullTextConcurrency() async throws {
    let server = MockServer()
    server.route("https://site.test/rss", MockResponse(Self.rss(9), headers: ["content-type": "application/rss+xml"]))
    let article = FeedsFixtures.read("sample-article.html")
    for i in 1...9 {
      server.route("https://site.test/p/\(i)") { _ in
        try await Task.sleep(for: .milliseconds(30))
        // 第 9 篇打不开（HTTP 404）：抓全文失败，保留原摘要
        return i == 9 ? MockResponse("gone", status: 404) : MockResponse(article)
      }
    }
    let env = try TestEnv(server)
    let feed = try await env.add("https://site.test/rss", alwaysFullText: true)
    #expect(feed.lastError == nil)
    #expect(server.maxInFlight(host: "site.test") <= 4)
    #expect(server.maxInFlight(host: "site.test") >= 2)
    let items = try await env.list(.feed(feed.id))
    #expect(items.count == 9)
    var full = 0
    for item in items {
      let a = try await env.kit.articles.get(item.id)
      if a.isFullText { full += 1 } else { #expect(a.contentHtml.contains("short 9")) }
    }
    #expect(full == 8)
  }

  @Test("S1-11：默认限额与 TS 版相同（全局 16、每域名 2、全文 4、重试等 1 秒）")
  func defaults() {
    let l = RefreshCoordinator.Limits()
    #expect(l.global == 16 && l.perHost == 2 && l.fullText == 4 && l.retryDelay == 1)
  }

  @Test("S1-11：临时错误后真的等了重试间隔再重试一次；非临时错误（404）不重试")
  func retryDelay() async throws {
    let server = MockServer()
    let calls = Counter()
    server.route("https://flaky.test/rss") { _ in
      if calls.next() == 1 { throw MockNetworkError() }
      return MockResponse(#"<rss version="2.0"><channel><title>F</title><item><title>a</title><guid>a</guid></item></channel></rss>"#)
    }
    server.route("https://gone.test/rss") { _ in
      _ = calls.next()
      return MockResponse("nope", status: 404)
    }
    var limits = RefreshCoordinator.Limits()
    limits.retryDelay = 0.05
    let env = try TestEnv(server, limits: limits)
    let start = ContinuousClock.now
    let feed = try await env.add("https://flaky.test/rss")
    #expect(ContinuousClock.now - start >= .milliseconds(45))
    #expect(feed.lastError == nil)
    #expect(server.requestCount("https://flaky.test/rss") == 2)
    let gone = try await env.add("https://gone.test/rss")
    #expect(gone.lastError?.code == .feedNotFound)
    #expect(server.requestCount("https://gone.test/rss") == 1)
  }
}

final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var n = 0
  func next() -> Int { lock.withLock { n += 1; return n } }
}
