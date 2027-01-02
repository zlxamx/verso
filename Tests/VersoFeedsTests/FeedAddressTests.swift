// 换订阅地址：链接相同的旧文章认得出来，抓不到就不改。
import Foundation
import GRDB
import Testing
@testable import VersoFeeds
import VersoModels
@testable import VersoStorage

private let oldURL = "http://feeds.example.com/blog"
private let newURL = "https://www.example.com/atom.xml"

/// (guid, 链接)
private func rss(_ items: [(String, String)]) -> MockResponse {
  let body = items.map { "<item><title>\($0.1)</title><link>\($0.1)</link><guid isPermaLink=\"false\">\($0.0)</guid><description>正文 \($0.1)</description></item>" }
  return MockResponse(
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?><rss version=\"2.0\"><channel><title>T</title><link>https://www.example.com/</link>\(body.joined())</channel></rss>",
    headers: ["content-type": "application/rss+xml", "etag": "\"e\(items.count)\""])
}

@Suite("换订阅地址")
struct FeedAddressTests {
  private func setUp(_ items: [(String, String)]) async throws -> (TestEnv, Feed) {
    let server = MockServer()
    server.route(oldURL, rss(items))
    let env = try TestEnv(server)
    return (env, try await env.add(oldURL, title: "Blog"))
  }

  @Test("链接相同的旧文章不重复：已读、星标、划线、阅读位置留在原来那一行；新文章照常入库；之后刷新也不重复")
  func keepsState() async throws {
    let (env, feed) = try await setUp([("old-1", "http://www.example.com/1.html"), ("old-2", "http://example.com/2/?utm_source=rss"), ("old-3", "http://example.com/3")])
    let before = try await env.list(.feed(feed.id))
    let one = try #require(before.first { $0.title.hasSuffix("1.html") }), two = try #require(before.first { $0.title.contains("/2/") })
    try await env.kit.articles.markRead([one.id], true)
    try await env.kit.articles.star(two.id, true)
    try await env.db.writer.write { db in
      try db.execute(
        sql: "INSERT INTO excerpts (article_id, source_title, quote_text, created_at, updated_at) VALUES (?, 't', '划线', 1, 1)", arguments: [one.id])
      try db.execute(
        sql: "INSERT INTO article_progress (article_id, percent, block_hash, block_offset, updated_at) VALUES (?, 40, 'h', 0, 1)", arguments: [two.id])
    }
    env.server.route(newURL, rss([("new-1", "https://example.com/1.html"), ("new-2", "https://www.example.com/2"), ("new-4", "https://example.com/4")]))

    let updated = try await env.kit.feeds.update(feed.id, FeedPatch(title: "改名", feedUrl: " \(newURL) "))
    #expect(updated.id == feed.id && updated.feedUrl == newURL && updated.title == "改名" && updated.lastError == nil)
    // 旧地址的 etag 不能带给新地址
    #expect(env.server.header("If-None-Match", ofLastRequestTo: newURL) == nil)
    let after = try await env.list(.feed(feed.id))
    #expect(after.count == 4)
    #expect(Set(before.map(\.id)).isSubset(of: after.map(\.id)))
    #expect(after.first { $0.id == one.id }?.isRead == true)
    #expect(after.first { $0.id == two.id }?.isStarred == true)
    let kept = try await env.db.writer.read { db in
      try [
        Int64.fetchOne(db, sql: "SELECT article_id FROM excerpts"), Int64.fetchOne(db, sql: "SELECT article_id FROM article_progress"),
      ]
    }
    #expect(kept == [one.id, two.id])

    #expect(await env.kit.feeds.refresh(.feeds([feed.id])) == RefreshSummary(added: 0, failed: []))
    #expect(env.server.header("If-None-Match", ofLastRequestTo: newURL) == "\"e3\"")

    // 换回去也一样
    _ = try await env.kit.feeds.update(feed.id, FeedPatch(feedUrl: oldURL))
    #expect(try await env.list(.feed(feed.id)).count == 4)
  }

  @Test("几篇文章共用一个链接时分不清，不认")
  func ambiguousLinks() async throws {
    let (env, feed) = try await setUp([("a", "https://example.com/"), ("b", "https://example.com/")])
    env.server.route(newURL, rss([("c", "https://example.com/")]))
    _ = try await env.kit.feeds.update(feed.id, FeedPatch(feedUrl: newURL))
    let guids = try await env.db.writer.read { try String.fetchAll($0, sql: "SELECT guid FROM articles ORDER BY guid") }
    #expect(guids == ["a", "b", "c"])
  }

  @Test("新地址抓不到、是网页、已订阅、格式不对：报错，地址、名称和文章都不变")
  func failureChangesNothing() async throws {
    let (env, feed) = try await setUp([("old-1", "http://example.com/1")])
    let other = "https://other.example.com/rss"
    env.server.route(other, rss([("x", "https://other.example.com/x")]))
    _ = try await env.add(other)
    env.server.route(newURL, MockResponse("<!DOCTYPE html><html><body>hi</body></html>", headers: ["content-type": "text/html"]))
    for (url, code) in [(newURL, ErrorCode.feedParse), ("https://example.com/404", .feedNotFound), (other, .duplicate), ("ftp://example.com/a", .validation)] {
      let error = await #expect(throws: VersoError.self) { try await env.kit.feeds.update(feed.id, FeedPatch(title: "改名", feedUrl: url)) }
      #expect(error?.code == code)
    }
    let tree = try await env.kit.feeds.tree()
    let now = try #require(tree.feeds.first { $0.id == feed.id })
    #expect(now.feedUrl == oldURL && now.title == "Blog" && now.lastError == nil)
    #expect(try await env.list(.feed(feed.id)).count == 1)
  }

  @Test("正在刷新时不换地址")
  func refusesWhileRefreshing() async throws {
    let (env, feed) = try await setUp([("old-1", "http://example.com/1")])
    env.server.route(newURL, rss([("new-1", "http://example.com/1")]))
    env.server.route(oldURL) { _ in
      try await Task.sleep(for: .milliseconds(400))
      return rss([("old-1", "http://example.com/1")])
    }
    async let refreshing = env.kit.feeds.refresh(.feeds([feed.id]))
    for _ in 0..<200 where env.server.requestCount(oldURL) < 2 { try await Task.sleep(for: .milliseconds(5)) }
    await #expect(throws: VersoError.self) { try await env.kit.feeds.update(feed.id, FeedPatch(feedUrl: newURL)) }
    #expect(await refreshing.failed.isEmpty)
    _ = try await env.kit.feeds.update(feed.id, FeedPatch(feedUrl: newURL))
    #expect(try await env.list(.feed(feed.id)).count == 1)
  }

  @Test("比较链接：不计协议、www.、末尾斜杠、utm_；其余参数和 # 后面的要一致")
  func linkKeys() {
    let key = ArticleRepository.linkKey
    #expect(key("http://www.Example.com/a/") == key("https://example.com/a?utm_source=x&utm_medium=y"))
    #expect(key("https://example.com/?p=1&utm_source=x") == key("https://example.com/?p=1"))
    #expect(key("https://example.com/?p=1") != key("https://example.com/?p=2"))
    #expect(key("https://example.com/log#v1") != key("https://example.com/log#v2"))
    #expect(key("https://example.com/中文") != nil)
    #expect(key(nil) == nil && key("") == nil && key("tag:example.com,2026:1") == nil)
  }
}
