// 移植初稿出自 Gemini，Claude 审查修改。
import Foundation
import Testing
@testable import VersoFeeds
import VersoModels

private func buildRssWithCount(_ count: Int, baseTimeMs: Int64) -> String {
  let df = DateFormatter()
  df.locale = Locale(identifier: "en_US_POSIX")
  df.timeZone = TimeZone(secondsFromGMT: 0)
  df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"

  var items = ""
  for i in 1...count {
    let ts = baseTimeMs - Int64(i) * 60_000
    let pubDate = df.string(from: Date(timeIntervalSince1970: Double(ts) / 1000.0))
    items += """
      <item>
        <title>Article \(i)</title>
        <link>https://bulk.example.com/p/\(i)</link>
        <guid>bulk-\(i)</guid>
        <pubDate>\(pubDate)</pubDate>
        <description><![CDATA[<p>Body of article \(i).</p>]]></description>
      </item>
      """
  }
  return
    #"<?xml version="1.0" encoding="UTF-8"?><rss version="2.0"><channel><title>Bulk Feed</title><link>https://bulk.example.com/</link>"#
    + items + "</channel></rss>"
}

@Suite("文章已读、星标与撤销")
struct ArticleServiceTests {
  @Test("已读、星标、markAllRead 与 10 秒内/过期 undo（AC-M1-09 / AC-M1-10）")
  func readStarMarkAllReadAndUndoTTL() async throws {
    let rss5 = buildRssWithCount(5, baseTimeMs: 1_795_600_800_000) // 2026-11-25T10:00:00Z
    let env = try TestEnv()
    env.server.route(
      "https://five.example.com/rss.xml",
      MockResponse(rss5, headers: ["content-type": "application/rss+xml"], url: "https://five.example.com/rss.xml")
    )

    let feed = try await env.add("https://five.example.com/rss.xml", title: "Five Feed")
    let list = try await env.list(.all, unreadOnly: false)
    try #require(list.count == 5)
    let id0 = list[0].id
    let id1 = list[1].id

    // articles.get 本身不改变已读状态
    let got = try await env.kit.articles.get(id0)
    #expect(got.item.isRead == false)

    // 先手动把第一篇标已读、第二篇加星
    try await env.kit.articles.markRead([id0], true)
    try await env.kit.articles.star(id1, true)
    #expect((try await env.list(.unread)).count == 4)
    #expect((try await env.list(.starred)).map(\.id) == [id1])

    // 全部标为已读（只影响原本未读的 4 篇）
    let (count, undoToken) = try await env.kit.articles.markAllRead(.feed(feed.id))
    #expect(count == 4)
    #expect((try await env.list(.unread)).isEmpty)

    // 5 秒后撤销：原本那 4 篇恢复未读，但第一篇保持已读
    env.clock.advance(5_000)
    try await env.kit.articles.undo(undoToken)
    #expect((try await env.list(.unread)).count == 4)
    #expect((try await env.kit.articles.get(id0)).item.isRead == true)
    #expect((try await env.kit.articles.get(id1)).item.isRead == false)

    // 再次全部标已读，超过 10 秒后撤销无效
    let secondMark = try await env.kit.articles.markAllRead(.all)
    #expect(secondMark.count == 4)
    env.clock.advance(10_001)
    try await env.kit.articles.undo(secondMark.undoToken)
    #expect((try await env.list(.unread)).isEmpty)
  }

  @Test("S1-15：token 只能用一次；未知 token 静默忽略")
  func undoTokenSingleUseAndUnknownTokenIgnored() async throws {
    #expect(LiveArticleService.undoTTL == 10_000)

    let rss5 = buildRssWithCount(5, baseTimeMs: 1_795_600_800_000)
    let env = try TestEnv()
    env.server.route(
      "https://five.example.com/rss.xml",
      MockResponse(rss5, headers: ["content-type": "application/rss+xml"], url: "https://five.example.com/rss.xml")
    )

    _ = try await env.add("https://five.example.com/rss.xml", title: "Five Feed")
    let allIds = (try await env.list(.all)).map(\.id)
    try #require(allIds.count == 5)

    let (count, token) = try await env.kit.articles.markAllRead(.all)
    #expect(count == 5)
    #expect((try await env.list(.unread)).isEmpty)

    // 未知 token 静默忽略，不抛错且不恢复未读
    try await env.kit.articles.undo("unknown-undo-token")
    try await env.kit.articles.undo("")
    #expect((try await env.list(.unread)).isEmpty)

    // 第一次使用有效 token：恢复 5 篇未读
    env.clock.advance(1_000)
    try await env.kit.articles.undo(token)
    #expect((try await env.list(.unread)).count == 5)

    // 重新标为已读后，在有效期内再次使用同一个 token：只能用一次，不再恢复
    try await env.kit.articles.markRead(allIds, true)
    #expect((try await env.list(.unread)).isEmpty)
    env.clock.advance(1_000)
    try await env.kit.articles.undo(token)
    #expect((try await env.list(.unread)).isEmpty)
  }
}
