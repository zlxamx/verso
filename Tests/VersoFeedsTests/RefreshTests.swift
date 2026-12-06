// 移植初稿出自 Gemini，Claude 审查修改。
import Foundation
import GRDB
import Testing
@testable import VersoFeeds
import VersoModels
import VersoStorage

private final class LockedBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: Value

  init(_ value: Value) {
    self.storage = value
  }

  var value: Value {
    get { lock.withLock { storage } }
    set { lock.withLock { storage = newValue } }
  }

  func withValue<R>(_ body: (inout Value) -> R) -> R {
    lock.withLock { body(&storage) }
  }
}

private final class Flag: @unchecked Sendable {
  private let lock = NSLock()
  private var storage = false

  var on: Bool {
    get { lock.withLock { storage } }
    set { lock.withLock { storage = newValue } }
  }
}

private func rfc1123String(epochMillis: Int64) -> String {
  let df = DateFormatter()
  df.locale = Locale(identifier: "en_US_POSIX")
  df.timeZone = TimeZone(secondsFromGMT: 0)
  df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
  return df.string(from: Date(timeIntervalSince1970: Double(epochMillis) / 1000.0))
}

@Suite("订阅源解析与刷新")
struct RefreshTests {
  @Test("正确解析 RSS 2.0（正文优先级、相对路径补全、三级 guid 回退、词数估算）")
  func parseRss20() async throws {
    let rssXml = FeedsFixtures.read("sample-rss.xml")
    let env = try TestEnv()
    env.server.route(
      "https://tech.example.com/rss.xml",
      MockResponse(rssXml, headers: ["content-type": "application/rss+xml"], url: "https://tech.example.com/rss.xml")
    )

    let feed = try await env.add("https://tech.example.com/rss.xml", title: "Minimal Tech RSS")
    #expect(feed.unread == 3)
    #expect(feed.siteUrl == "https://tech.example.com/")
    #expect(feed.iconUrl == "https://tech.example.com/logo.png")
    #expect(feed.lastError == nil)

    let items = try await env.list(.feed(feed.id), unreadOnly: false)
    try #require(items.count == 3)

    let first = try await env.kit.articles.get(items[0].id)
    #expect(first.item.title == "First RSS Post")
    #expect(first.author == "Alice Tester")
    #expect(first.contentHtml.contains("Full encoded body"))
    #expect(!first.contentHtml.contains("Short description"))
    #expect(first.contentHtml.contains(#"href="https://tech.example.com/docs/guide""#))
    #expect(first.contentHtml.contains(#"src="https://tech.example.com/images/pic.png""#))

    let second = try await env.kit.articles.get(items[1].id)
    #expect(second.item.title == "Link Fallback Guid Post")
    #expect(second.wordCount == 8)

    let third = try await env.kit.articles.get(items[2].id)
    #expect(third.item.title == "Hash Fallback Guid Post")
    #expect(third.url == nil)
    #expect(third.item.snippet.count <= 200)
  }

  @Test("超过 200 字符的正文生成 snippet 时自动截断到最多 200 字符")
  func truncateLongSnippet() async throws {
    let longBody = String(repeating: "a", count: 350)
    let longSnippetRss = """
      <?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0"><channel><title>Long Snippet</title><link>https://snip.example.com/</link>
      <item><title>Long</title><guid>snip-1</guid><description><![CDATA[<p>\(longBody)</p>]]></description></item>
      </channel></rss>
      """

    let env = try TestEnv()
    env.server.route(
      "https://snip.example.com/rss.xml",
      MockResponse(longSnippetRss, url: "https://snip.example.com/rss.xml")
    )

    let feed = try await env.add("https://snip.example.com/rss.xml", title: "Long Snippet")
    let items = try await env.list(.feed(feed.id), unreadOnly: false)
    let first = try #require(items.first)
    #expect(first.snippet.count == 200)
  }

  @Test("正确解析 Atom 1.0 与 JSON Feed 1.1")
  func parseAtomAndJsonFeed() async throws {
    let atomXml = FeedsFixtures.read("sample-atom.xml")
    let jsonFeed = FeedsFixtures.read("sample-jsonfeed.json")

    let env = try TestEnv()
    env.server.route(
      "https://atom.example.com/atom.xml",
      MockResponse(atomXml, headers: ["content-type": "application/atom+xml"], url: "https://atom.example.com/atom.xml")
    )
    env.server.route(
      "https://json.example.com/feed.json",
      MockResponse(jsonFeed, headers: ["content-type": "application/feed+json"], url: "https://json.example.com/feed.json")
    )

    let atomFeed = try await env.add("https://atom.example.com/atom.xml", title: "Minimal Atom Journal")
    let atomItems = try await env.list(.feed(atomFeed.id), unreadOnly: false)
    try #require(atomItems.count == 2)

    let atom1 = try await env.kit.articles.get(atomItems[0].id)
    #expect(atom1.author == "Bob Writer")
    #expect(atom1.url == "https://atom.example.com/articles/atom-1")
    #expect(atom1.contentHtml.contains(#"href="https://atom.example.com/articles/sub/ref.html""#))
    #expect(atom1.contentHtml.contains(#"src="https://atom.example.com/assets/hero.jpg""#))

    let atom2 = try await env.kit.articles.get(atomItems[1].id)
    #expect(atom2.contentHtml.contains("Only a summary is provided"))

    let jFeed = try await env.add("https://json.example.com/feed.json", title: "Minimal JSON Feed")
    #expect(jFeed.iconUrl == "https://json.example.com/favicon-512.png")
    let jItems = try await env.list(.feed(jFeed.id), unreadOnly: false)
    try #require(jItems.count == 2)

    let j1 = try await env.kit.articles.get(jItems[0].id)
    #expect(j1.author == "Carol Dev")
    #expect(j1.contentHtml.contains(#"href="https://json.example.com/about""#))
    #expect(j1.contentHtml.contains(#"src="https://json.example.com/posts/img/chart.png""#))

    let j2 = try await env.kit.articles.get(jItems[1].id)
    #expect(
      j2.item.audio == AudioInfo(
        url: "https://json.example.com/media/ep2.mp3",
        durationSec: 185,
        coverUrl: "https://json.example.com/favicon-512.png"
      )
    )
  }

  @Test("正确解析播客的第一个 audio/* enclosure、三种时长格式及封面回退")
  func parsePodcastEnclosuresAndDuration() async throws {
    let podXml = FeedsFixtures.read("sample-podcast.xml")
    let env = try TestEnv()
    env.server.route(
      "https://pod.example.com/podcast.xml",
      MockResponse(podXml, headers: ["content-type": "application/rss+xml"], url: "https://pod.example.com/podcast.xml")
    )

    let feed = try await env.add("https://pod.example.com/podcast.xml", title: "Minimal Podcast Show")
    let items = try await env.list(.feed(feed.id), unreadOnly: false)
    try #require(items.count == 3)

    #expect(
      items[0].audio == AudioInfo(
        url: "https://pod.example.com/ep1.mp3",
        durationSec: 3930,
        coverUrl: "https://pod.example.com/ep1-cover.jpg"
      )
    )
    #expect(
      items[1].audio == AudioInfo(
        url: "https://pod.example.com/audio/ep2.m4a",
        durationSec: 2535,
        coverUrl: "https://pod.example.com/channel-cover.jpg"
      )
    )
    #expect(
      items[2].audio == AudioInfo(
        url: "https://pod.example.com/ep3.ogg",
        durationSec: 360,
        coverUrl: "https://pod.example.com/channel-cover.jpg"
      )
    )
  }

  @Test("连续刷新两次不重复入库，且保留已读、星标和译文字段（AC-M1-03）")
  func refreshDeduplicatesAndPreservesState() async throws {
    let rssXml = FeedsFixtures.read("sample-rss.xml")
    let env = try TestEnv()
    env.server.route(
      "https://tech.example.com/rss.xml",
      MockResponse(rssXml, headers: ["content-type": "application/rss+xml"], url: "https://tech.example.com/rss.xml")
    )

    let feed = try await env.add("https://tech.example.com/rss.xml", title: "Minimal Tech RSS")
    let initialItems = try await env.list(.feed(feed.id), unreadOnly: false)
    let firstId = try #require(initialItems.first?.id)

    try await env.kit.articles.markRead([firstId], true)
    try await env.kit.articles.star(firstId, true)
    try await env.db.writer.write { db in
      try db.execute(
        sql: "UPDATE articles SET title_zh = '第一篇中文标题', translation_state = 'done' WHERE id = ?",
        arguments: [firstId]
      )
    }

    env.clock.advance(60_000)
    let doneBefore = env.events.doneCount
    let summary = await env.kit.feeds.refresh(.feeds([feed.id]))
    await env.events.wait { $0.doneCount > doneBefore }

    #expect(summary == RefreshSummary(added: 0, failed: []))
    #expect(env.events.doneCount == doneBefore + 1)

    let afterItems = try await env.list(.feed(feed.id), unreadOnly: false)
    #expect(afterItems.count == 3)
    let firstAfter = try #require(afterItems.first { $0.id == firstId })
    #expect(firstAfter.isRead == true)
    #expect(firstAfter.isStarred == true)
    #expect(firstAfter.titleZh == "第一篇中文标题")
    #expect(firstAfter.translationState == .done)
  }

  @Test("刷新时发送 ETag / Last-Modified，收到 304 不解析、不写文章，仅更新 last_fetched_at（AC-M1-04）")
  func refreshConditional304() async throws {
    let rssXml = FeedsFixtures.read("sample-rss.xml")
    let callCount = LockedBox(0)
    let env = try TestEnv()

    env.server.route("https://cache.example.com/rss.xml") { _ in
      let n = callCount.withValue { count -> Int in
        count += 1
        return count
      }
      if n == 1 {
        return MockResponse(
          rssXml,
          headers: [
            "content-type": "application/rss+xml",
            "etag": #""v1-etag""#,
            "last-modified": "Mon, 23 Nov 2026 10:00:00 GMT",
          ],
          url: "https://cache.example.com/rss.xml"
        )
      }
      return MockResponse("", status: 304, url: "https://cache.example.com/rss.xml")
    }

    let feed = try await env.add("https://cache.example.com/rss.xml", title: "Cached RSS")
    #expect(feed.lastFetchedAt == env.clock.now())

    env.clock.advance(120_000)
    let doneBefore = env.events.doneCount
    let summary = await env.kit.feeds.refresh(.feeds([feed.id]))
    await env.events.wait { $0.doneCount > doneBefore }

    #expect(summary == RefreshSummary(added: 0, failed: []))
    #expect(env.events.doneCount == doneBefore + 1)
    #expect(env.server.header("If-None-Match", ofLastRequestTo: "https://cache.example.com/rss.xml") == #""v1-etag""#)
    #expect(
      env.server.header("If-Modified-Since", ofLastRequestTo: "https://cache.example.com/rss.xml")
        == "Mon, 23 Nov 2026 10:00:00 GMT"
    )

    let tree = try await env.kit.feeds.tree()
    let listed = try #require(tree.feeds.first { $0.id == feed.id })
    #expect(listed.lastFetchedAt == env.clock.now())
    #expect(listed.lastError == nil)
  }

  @Test("坏源刷新失败写入 last_error，不影响其他源正常更新，恢复后清空 last_error（AC-M1-05）")
  func badFeedIsolationAndRecovery() async throws {
    let rssXml = FeedsFixtures.read("sample-rss.xml")
    let badFeedBroken = LockedBox(true)
    let env = try TestEnv()

    env.server.route(
      "https://good.example.com/rss.xml",
      MockResponse(rssXml, headers: ["content-type": "application/rss+xml"], url: "https://good.example.com/rss.xml")
    )
    env.server.route("https://bad.example.com/nope.xml") { _ in
      if badFeedBroken.value {
        return MockResponse("Not Found", status: 404, url: "https://bad.example.com/nope.xml")
      }
      return MockResponse(rssXml, headers: ["content-type": "application/rss+xml"], url: "https://bad.example.com/nope.xml")
    }

    let goodFeed = try await env.add("https://good.example.com/rss.xml", title: "Good Feed")
    let badFeed = try await env.add("https://bad.example.com/nope.xml", title: "Bad Feed")

    #expect(goodFeed.lastError == nil)
    #expect(badFeed.lastError?.code == .feedNotFound)

    let doneBefore = env.events.doneCount
    let progBefore = env.events.progress.count
    let done = await env.kit.feeds.refresh(.all)
    await env.events.wait { $0.doneCount > doneBefore && $0.progress.count >= progBefore + 2 }

    try #require(done.failed.count == 1)
    #expect(done.failed[0].feedId == badFeed.id)
    #expect(done.failed[0].error.code == .feedNotFound)

    let progressEvents = env.events.progress.dropFirst(progBefore).map { [$0.0, $0.1] }
    #expect(progressEvents == [[1, 2], [2, 2]])

    badFeedBroken.value = false
    let doneBefore2 = env.events.doneCount
    let done2 = await env.kit.feeds.refresh(.feeds([badFeed.id]))
    await env.events.wait { $0.doneCount > doneBefore2 }

    #expect(done2.failed.isEmpty)
    #expect(done2.added == 3)
    let badFeedAfter = try #require((try await env.kit.feeds.tree()).feeds.first { $0.id == badFeed.id })
    #expect(badFeedAfter.lastError == nil)
  }

  @Test("刷新遇到临时断网会重试一次，重试成功就不标红")
  func transientNetworkFailureRetriesOnce() async throws {
    let rssXml = FeedsFixtures.read("sample-rss.xml")
    let state = LockedBox((calls: 0, failNext: false))
    let env = try TestEnv()

    env.server.route("https://flaky.example.com/rss.xml") { _ in
      let shouldFail = state.withValue { s -> Bool in
        s.calls += 1
        if s.failNext {
          s.failNext = false
          return true
        }
        return false
      }
      if shouldFail {
        throw MockNetworkError()
      }
      return MockResponse(rssXml, headers: ["content-type": "application/rss+xml"], url: "https://flaky.example.com/rss.xml")
    }

    let feed = try await env.add("https://flaky.example.com/rss.xml", title: "Flaky")

    state.value = (calls: 0, failNext: true)
    let doneBefore = env.events.doneCount
    let done = await env.kit.feeds.refresh(.feeds([feed.id]))
    await env.events.wait { $0.doneCount > doneBefore }

    #expect(done.failed.isEmpty)
    #expect(state.value.calls == 2)
    let after = try #require((try await env.kit.feeds.tree()).feeds.first { $0.id == feed.id })
    #expect(after.lastError == nil)
  }

  @Test("一次刷新一组订阅源，只推送一轮进度和一次完成")
  func batchRefreshEmitsSingleCycle() async throws {
    let rssXml = FeedsFixtures.read("sample-rss.xml")
    let env = try TestEnv()
    env.server.route(
      "https://a.example.com/rss.xml",
      MockResponse(rssXml, headers: ["content-type": "application/rss+xml"], url: "https://a.example.com/rss.xml")
    )
    env.server.route(
      "https://b.example.com/rss.xml",
      MockResponse(rssXml, headers: ["content-type": "application/rss+xml"], url: "https://b.example.com/rss.xml")
    )

    let a = try await env.add("https://a.example.com/rss.xml", title: "A")
    let b = try await env.add("https://b.example.com/rss.xml", title: "B")

    let doneBefore = env.events.doneCount
    let progBefore = env.events.progress.count
    let summary = await env.kit.feeds.refresh(.feeds([a.id, b.id]))
    await env.events.wait { $0.doneCount > doneBefore && $0.progress.count >= progBefore + 2 }

    #expect(summary.failed.isEmpty)
    #expect(env.events.doneCount - doneBefore == 1)
    let lastProgress = try #require(env.events.progress.dropFirst(progBefore).last)
    #expect(lastProgress.0 == 2 && lastProgress.1 == 2)
  }

  @Test("重复订阅同一个 feed_url 抛出 DUPLICATE（AC-M1-06）")
  func duplicateFeedThrowsDuplicate() async throws {
    let rssXml = FeedsFixtures.read("sample-rss.xml")
    let env = try TestEnv()
    env.server.route(
      "https://dup.example.com/rss.xml",
      MockResponse(rssXml, headers: ["content-type": "application/rss+xml"], url: "https://dup.example.com/rss.xml")
    )

    _ = try await env.add("https://dup.example.com/rss.xml", title: "Dup Feed")

    let err = try #require(
      await #expect(throws: VersoError.self) {
        try await env.add("https://dup.example.com/rss.xml", title: "Dup Feed Again")
      }
    )
    #expect(err.code == .duplicate)
    #expect(err.message.contains("已经订阅"))
  }

  @Test("全量刷新立即返回且并发受控（总并发上限与单域名限流）")
  func concurrencyLimitsGlobalAndPerHost() async throws {
    let rssXml = FeedsFixtures.read("sample-rss.xml")
    let env = try TestEnv()
    let flag = Flag()

    for i in 1...18 {
      let url = "https://pool\(i).example.com/rss.xml"
      env.server.route(url) { _ in
        if flag.on {
          try await Task.sleep(for: .milliseconds(20))
        }
        return MockResponse(rssXml, headers: ["content-type": "application/rss+xml"], url: url)
      }
    }
    for i in 1...4 {
      let url = "https://shared.example.com/rss-\(i).xml"
      env.server.route(url) { _ in
        if flag.on {
          try await Task.sleep(for: .milliseconds(20))
        }
        return MockResponse(rssXml, headers: ["content-type": "application/rss+xml"], url: url)
      }
    }

    for i in 1...18 {
      _ = try await env.add("https://pool\(i).example.com/rss.xml", title: "Pool Feed \(i)")
    }
    for i in 1...4 {
      _ = try await env.add("https://shared.example.com/rss-\(i).xml", title: "Shared Host Feed \(i)")
    }

    flag.on = true
    let doneBefore = env.events.doneCount
    let summary = await env.kit.feeds.refresh(.all)
    await env.events.wait { $0.doneCount > doneBefore }

    #expect(summary.failed.isEmpty)
    #expect(env.server.maxInFlightSnapshot <= 16)
    #expect(env.server.maxInFlightSnapshot >= 4)
    #expect(env.server.maxInFlight(host: "shared.example.com") <= 2)
  }

  @Test("同一个源上一轮没结束时再次刷新会被忽略，只发一次请求")
  func inFlightFeedSkippedOnConcurrentRefresh() async throws {
    let env = try TestEnv()
    let (gate, gateContinuation) = AsyncStream<Void>.makeStream()

    env.server.route("https://t.test/rss") { _ in
      for await _ in gate { break }
      return MockResponse(
        #"<rss version="2.0"><channel><title>T</title><item><title>A</title><guid>a</guid></item></channel></rss>"#,
        headers: ["content-type": "application/rss+xml"]
      )
    }

    try await env.db.writer.write { db in
      try db.execute(sql: "INSERT INTO feeds (id, title, feed_url, created_at) VALUES (1, 'T', 'https://t.test/rss', 0)")
    }

    let t1 = Task { await env.kit.feeds.refresh(.all) }
    for _ in 0..<200 where env.server.requestCount("https://t.test/rss") == 0 {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(env.server.requestCount("https://t.test/rss") == 1)

    let second = await env.kit.feeds.refresh(.all)
    #expect(second.added == 0)
    #expect(second.failed.isEmpty)

    gateContinuation.finish()
    let first = await t1.value
    #expect(first.added == 1)
    #expect(first.failed.isEmpty)

    await env.events.wait { $0.doneCount >= 1 }
    try await Task.sleep(for: .milliseconds(20))
    #expect(env.server.requestCount("https://t.test/rss") == 1)
    #expect(env.events.doneCount == 1)
  }

  @Test("入库时只取最新 50 集；已有的旧节目被清理，星标的保留")
  func podcastKeepsLatest50AndStarred() async throws {
    let baseMs: Int64 = 1_767_225_600_000 // 2026-01-01T00:00:00Z
    let itemsXml = (0..<120).map { i -> String in
      let pubDate = rfc1123String(epochMillis: baseMs + Int64(i) * 86_400_000)
      return #"<item><title>Ep \#(i)</title><guid>ep-\#(i)</guid><pubDate>\#(pubDate)</pubDate><enclosure url="https://a.test/\#(i).mp3" type="audio/mpeg" length="1"/></item>"#
    }.joined()
    let xml = #"<rss version="2.0"><channel><title>Pod</title>\#(itemsXml)</channel></rss>"#

    let env = try TestEnv()
    env.server.route("https://p.test/rss", MockResponse(xml, headers: ["content-type": "application/rss+xml"]))

    try await env.db.writer.write { db in
      try db.execute(sql: "INSERT INTO feeds (id, title, feed_url, created_at) VALUES (1, 'Pod', 'https://p.test/rss', 0)")
      try db.execute(
        sql: """
          INSERT INTO articles (feed_id, guid, title, published_at, fetched_at, is_starred, audio_url)
          VALUES (1, 'old-a', 'Old A', 1, 0, 1, 'x'), (1, 'old-b', 'Old B', 1, 0, 0, 'x')
          """
      )
    }

    _ = await env.kit.feeds.refresh(.feeds([1]))

    let guids = try await env.db.writer.read { db in
      try String.fetchAll(db, sql: "SELECT guid FROM articles WHERE feed_id = 1 ORDER BY published_at DESC")
    }
    #expect(guids.count == 51)
    #expect(guids.first == "ep-119")
    #expect(guids.contains("old-a"))
    #expect(!guids.contains("old-b"))
  }

  @Test("源没变化（304）时也会把超出 50 集的旧节目清掉")
  func podcastCleanupRunsOn304() async throws {
    let env = try TestEnv()
    env.server.route("https://p.test/rss", MockResponse("", status: 304))

    try await env.db.writer.write { db in
      try db.execute(
        sql: "INSERT INTO feeds (id, title, feed_url, etag, created_at) VALUES (1, 'Pod', 'https://p.test/rss', 'x', 0)"
      )
      for i in 0..<80 {
        try db.execute(
          sql: "INSERT INTO articles (feed_id, guid, title, published_at, fetched_at, audio_url) VALUES (1, ?, 't', ?, 0, 'a')",
          arguments: ["g\(i)", i]
        )
      }
    }

    _ = await env.kit.feeds.refresh(.feeds([1]))

    let count = try await env.db.writer.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM articles")
    }
    #expect(count == 50)
  }

  @Test("入库后非播客文章返回 imageUrl，播客文章 imageUrl 为 null 且封面仍在 audio.coverUrl")
  func nonPodcastReturnsImageUrlWhilePodcastUsesAudioCover() async throws {
    let xml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
        <channel>
          <title>Mixed Feed</title>
          <link>https://mix.example.com/</link>
          <item>
            <title>Article with Image</title>
            <guid>m-1</guid>
            <pubDate>Tue, 24 Nov 2026 10:00:00 GMT</pubDate>
            <enclosure url="/cover.jpg" type="image/jpeg" length="100" />
          </item>
          <item>
            <title>Podcast Episode</title>
            <guid>m-2</guid>
            <pubDate>Mon, 23 Nov 2026 10:00:00 GMT</pubDate>
            <enclosure url="/ep.mp3" type="audio/mpeg" length="100" />
            <itunes:image href="https://mix.example.com/pod-cover.jpg" />
          </item>
        </channel>
      </rss>
      """

    let env = try TestEnv()
    env.server.route(
      "https://mix.example.com/rss.xml",
      MockResponse(xml, headers: ["content-type": "application/rss+xml"], url: "https://mix.example.com/rss.xml")
    )

    let feed = try await env.add("https://mix.example.com/rss.xml", title: "Mixed Feed")
    let items = try await env.list(.feed(feed.id), unreadOnly: false)
    let art = try #require(items.first { $0.title == "Article with Image" })
    let pod = try #require(items.first { $0.title == "Podcast Episode" })

    #expect(art.imageUrl == "https://mix.example.com/cover.jpg")
    #expect(art.audio == nil)
    #expect(pod.imageUrl == nil)
    #expect(pod.audio?.coverUrl == "https://mix.example.com/pod-cover.jpg")
  }

  @Test("从首页 <link rel=icon>（不带引号）取图标")
  func fetchSiteIconFromUnquotedLinkRelIcon() async throws {
    let noIconRss = """
      <?xml version="1.0"?><rss version="2.0"><channel><title>No Icon</title><link>https://a.test/</link>
      <item><title>a</title><guid>a</guid></item></channel></rss>
      """
    let env = try TestEnv()
    env.server.route("https://a.test/rss", MockResponse(noIconRss, headers: ["content-type": "application/rss+xml"]))
    env.server.route(
      "https://a.test/",
      MockResponse("<html><head><link rel=icon href=/favicon.png></head></html>", headers: ["content-type": "text/html"])
    )

    let feed = try await env.add("https://a.test/rss", title: "A")
    #expect(feed.iconUrl == "https://a.test/favicon.png")
  }

  @Test("首页没声明时退回 /favicon.ico，不是图片则不写")
  func fallbackToFaviconIcoOnlyWhenImage() async throws {
    func noIconRss(_ site: String) -> String {
      """
      <?xml version="1.0"?><rss version="2.0"><channel><title>No Icon</title><link>\(site)</link>
      <item><title>a</title><guid>a</guid></item></channel></rss>
      """
    }

    let env = try TestEnv()
    env.server.route(
      "https://b.test/rss",
      MockResponse(noIconRss("https://b.test/blog/"), headers: ["content-type": "application/rss+xml"])
    )
    env.server.route("https://b.test/blog/", MockResponse("<html></html>", headers: ["content-type": "text/html"]))
    env.server.route("https://b.test/favicon.ico", MockResponse("x", headers: ["content-type": "image/x-icon"]))
    env.server.route(
      "https://c.test/rss",
      MockResponse(noIconRss("https://c.test/"), headers: ["content-type": "application/rss+xml"])
    )
    env.server.route("https://c.test/favicon.ico", MockResponse("<html>404</html>", headers: ["content-type": "text/html"]))

    let b = try await env.add("https://b.test/rss", title: "B")
    #expect(b.iconUrl == "https://b.test/favicon.ico")

    let c = try await env.add("https://c.test/rss", title: "C")
    #expect(c.iconUrl == nil)
  }

  @Test("S1-11：临时错误 1 秒后重试一次（默认 retryDelay 为 1 秒）")
  func defaultLimitsRetryDelayAndConcurrency() async throws {
    let limits = RefreshCoordinator.Limits()
    #expect(limits.retryDelay == 1)
    #expect(limits.global == 16)
    #expect(limits.perHost == 2)
    #expect(limits.fullText == 4)
  }

  @Test("S1-10：坏源的 last_error 与 TS 版 JSON 相同")
  func badFeedLastErrorJsonMatchesTypeScript() async throws {
    let env = try TestEnv()
    env.server.route(
      "https://bad.example.com/nope.xml",
      MockResponse("Not Found", status: 404, url: "https://bad.example.com/nope.xml")
    )

    let feed = try await env.add("https://bad.example.com/nope.xml", title: "Bad Feed")
    let id = feed.id

    let raw = try await env.db.writer.read {
      try String.fetchOne($0, sql: "SELECT last_error FROM feeds WHERE id = ?", arguments: [id])
    }
    #expect(
      raw
        == #"{"code":"FEED_NOT_FOUND","message":"无法访问该订阅源（HTTP 404），请检查地址。","detail":"404 https://bad.example.com/nope.xml"}"#
    )
  }
}
