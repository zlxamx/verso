// 移植初稿出自 Gemini，Claude 审查修改。
import GRDB
import Testing
import VersoDOM
@testable import VersoFeeds
import VersoModels
import VersoStorage

@Suite("全文抓取与缩略图处理")
struct FullTextTests {
  private static let summaryRss = """
    <?xml version="1.0" encoding="UTF-8"?>
    <rss version="2.0"><channel><title>Summary Feed</title><link>https://summary.example.com/</link>
      <item>
        <title>Open Article</title>
        <link>https://summary.example.com/posts/open</link>
        <guid>open-1</guid>
        <pubDate>Tue, 24 Nov 2026 10:00:00 GMT</pubDate>
        <description><![CDATA[<p>Short teaser summary of open article.</p>]]></description>
      </item>
      <item>
        <title>Paywalled Article</title>
        <link>https://summary.example.com/posts/paywall</link>
        <guid>paywall-1</guid>
        <pubDate>Mon, 23 Nov 2026 10:00:00 GMT</pubDate>
        <description><![CDATA[<p>This summary describes the key findings of the research paper in enough detail to exceed a tiny paywall notice.</p>]]></description>
      </item>
    </channel></rss>
    """

  private static let fullHtmlSample =
    #"<p>正文</p><img src="https://ex.com/images/a.avif"><img src="https://ex.com/images/b.avif">"#

  private func mountSummaryRoutes(_ server: MockServer) {
    let fullHtml = FeedsFixtures.read("sample-article.html")
    let paywallHtml = FeedsFixtures.read("sample-paywall.html")

    server.route(
      "https://summary.example.com/rss.xml",
      MockResponse(Self.summaryRss, headers: ["content-type": "application/rss+xml"], url: "https://summary.example.com/rss.xml")
    )
    server.route(
      "https://summary.example.com/posts/open",
      MockResponse(fullHtml, headers: ["content-type": "text/html"], url: "https://summary.example.com/posts/open")
    )
    server.route(
      "https://summary.example.com/posts/paywall",
      MockResponse(paywallHtml, headers: ["content-type": "text/html"], url: "https://summary.example.com/posts/paywall")
    )
  }

  @Test("手动抓取全文：成功时补全相对路径并更新正文与词数，付费墙或短内容返回 FULLTEXT_FAILED")
  func manualFetchFullTextAndPaywallFailure() async throws {
    let env = try TestEnv()
    mountSummaryRoutes(env.server)

    let feed = try await env.add("https://summary.example.com/rss.xml", title: "Summary Feed", alwaysFullText: false)
    let items = try await env.list(.feed(feed.id), unreadOnly: false)
    let openItem = try #require(items.first { $0.title == "Open Article" })
    let paywallItem = try #require(items.first { $0.title == "Paywalled Article" })

    let fetched = try await env.kit.articles.fetchFullText(openItem.id)
    #expect(fetched.isFullText == true)
    #expect(fetched.wordCount > 50)
    #expect(fetched.contentHtml.contains(#"href="https://summary.example.com/reference/spec""#))
    #expect(fetched.contentHtml.contains(#"src="https://summary.example.com/media/diagram.png""#))

    let beforePaywall = try await env.kit.articles.get(paywallItem.id)
    let err = try #require(
      await #expect(throws: VersoError.self) {
        try await env.kit.articles.fetchFullText(paywallItem.id)
      }
    )
    #expect(err.code == .fulltextFailed)
    #expect(err.message == fullTextFailedMessage)

    let afterPaywall = try await env.kit.articles.get(paywallItem.id)
    #expect(afterPaywall.isFullText == false)
    #expect(afterPaywall.contentHtml == beforePaywall.contentHtml)
  }

  @Test("always_full_text 源在添加与刷新时自动抓全文，单篇失败保留原内容不报错")
  func alwaysFullTextAutoFetchIgnoresPerItemFailure() async throws {
    let env = try TestEnv()
    mountSummaryRoutes(env.server)

    let feed = try await env.add("https://summary.example.com/rss.xml", title: "Summary Feed", alwaysFullText: true)
    #expect(feed.lastError == nil)

    let items = try await env.list(.feed(feed.id), unreadOnly: false)
    let openId = try #require(items.first { $0.title == "Open Article" }?.id)
    let paywallId = try #require(items.first { $0.title == "Paywalled Article" }?.id)

    let openArt = try await env.kit.articles.get(openId)
    let paywallArt = try await env.kit.articles.get(paywallId)

    #expect(openArt.isFullText == true)
    #expect(openArt.wordCount > 50)

    #expect(paywallArt.isFullText == false)
    #expect(paywallArt.contentHtml.contains("key findings of the research paper"))
  }

  @Test("S1-19：已翻译的文章抓全文后状态降为 partial；失败时原内容不变")
  func translatedArticleDegradesToPartialOnFullTextSuccess() async throws {
    let env = try TestEnv()
    mountSummaryRoutes(env.server)

    let feed = try await env.add("https://summary.example.com/rss.xml", title: "Summary Feed", alwaysFullText: false)
    let items = try await env.list(.feed(feed.id), unreadOnly: false)
    let openItem = try #require(items.first { $0.title == "Open Article" })
    let paywallItem = try #require(items.first { $0.title == "Paywalled Article" })

    try await env.db.writer.write { db in
      try db.execute(
        sql: "UPDATE articles SET translation_state = 'done' WHERE id IN (?, ?)",
        arguments: [openItem.id, paywallItem.id]
      )
    }

    let fetched = try await env.kit.articles.fetchFullText(openItem.id)
    #expect(fetched.isFullText == true)
    #expect(fetched.item.translationState == .partial)

    let beforePaywall = try await env.kit.articles.get(paywallItem.id)
    let err = try #require(
      await #expect(throws: VersoError.self) {
        try await env.kit.articles.fetchFullText(paywallItem.id)
      }
    )
    #expect(err.code == .fulltextFailed)
    #expect(err.message == fullTextFailedMessage)

    let afterPaywall = try await env.kit.articles.get(paywallItem.id)
    #expect(afterPaywall.contentHtml == beforePaywall.contentHtml)
    #expect(afterPaywall.item.translationState == .done)
  }

  @Test("旧缩略图取自旧正文（可能补错了地址）时，换成全文里的第一张图")
  func coverReplacesOldBodyImageWithFirstFullTextImage() async throws {
    let service = FullTextService(http: MockServer().client(), worker: testWorker)
    let oldHtml = #"<img src="https://ex.com/post/images/a.avif">"#
    let cover = await service.coverAfterFullText(
      oldCover: "https://ex.com/post/images/a.avif",
      oldHtml: oldHtml,
      newHtml: Self.fullHtmlSample
    )
    #expect(cover == "https://ex.com/images/a.avif")
  }

  @Test("旧缩略图来自 media:thumbnail 等标签（不在旧正文里）时保留")
  func coverPreservesExternalMediaThumbnail() async throws {
    let service = FullTextService(http: MockServer().client(), worker: testWorker)
    let cover = await service.coverAfterFullText(
      oldCover: "https://cdn.ex.com/thumb.jpg",
      oldHtml: "<p>摘要</p>",
      newHtml: Self.fullHtmlSample
    )
    #expect(cover == "https://cdn.ex.com/thumb.jpg")
  }

  @Test("原来没有缩略图时用全文里的第一张图")
  func coverUsesFirstFullTextImageWhenOldCoverNil() async throws {
    let service = FullTextService(http: MockServer().client(), worker: testWorker)
    let cover = await service.coverAfterFullText(
      oldCover: nil,
      oldHtml: "<p>摘要</p>",
      newHtml: Self.fullHtmlSample
    )
    #expect(cover == "https://ex.com/images/a.avif")
  }

  @Test("全文里没有图时保留旧缩略图")
  func coverKeepsOldCoverWhenFullTextHasNoImages() async throws {
    let service = FullTextService(http: MockServer().client(), worker: testWorker)
    let oldHtml = #"<img src="https://ex.com/x.jpg">"#
    let cover = await service.coverAfterFullText(
      oldCover: "https://ex.com/x.jpg",
      oldHtml: oldHtml,
      newHtml: "<p>纯文字</p>"
    )
    #expect(cover == "https://ex.com/x.jpg")
  }
}
