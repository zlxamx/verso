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

  @Test("FullTextPolicy：自动识别短摘要与截断尾巴，跳过全文和播客；开启 alwaysFullText 时放行已有长文")
  func fullTextPolicySummaryAndAlwaysFullText() {
    func makeArticle(
      wordCount: Int, contentHtml: String, isFullText: Bool = false, url: String? = "https://ex.com/p/1",
      audio: AudioInfo? = nil
    ) -> Article {
      Article(
        item: ArticleListItem(
          id: 1, feedId: 1, title: "T", titleZh: nil, snippet: "", publishedAt: 0,
          isRead: false, isStarred: false, translationState: .none, imageUrl: nil, audio: audio),
        url: url, author: nil, contentHtml: contentHtml, isFullText: isFullText, wordCount: wordCount)
    }

    // 短摘要（< 100 词）→ 触发自动抓全文
    let shortArt = makeArticle(wordCount: 30, contentHtml: "<p>Short teaser.</p>")
    #expect(FullTextPolicy.looksLikeSummary(article: shortArt) == true)
    #expect(FullTextPolicy.shouldAutoFetchOnOpen(article: shortArt, feedAlwaysFullText: false) == true)

    // 中等长度但带 WordPress / Read more / 阅读全文 截断尾巴 → 触发自动抓全文
    let wpTruncated = makeArticle(wordCount: 180, contentHtml: "<p>Longer excerpt with details [...]</p>")
    #expect(FullTextPolicy.looksLikeSummary(article: wpTruncated) == true)
    #expect(FullTextPolicy.shouldAutoFetchOnOpen(article: wpTruncated, feedAlwaysFullText: false) == true)

    let zhTruncated = makeArticle(wordCount: 150, contentHtml: "<p>这是一段较长的中文导语，点击<a href=\"https://ex.com/p/1\">阅读全文 →</a></p>")
    #expect(FullTextPolicy.looksLikeSummary(article: zhTruncated) == true)

    // 正常全文（无截断尾巴）→ 默认不抓；开启 alwaysFullText 后抓
    let fullRss = makeArticle(wordCount: 240, contentHtml: "<p>Complete article body with conclusion.</p>")
    #expect(FullTextPolicy.looksLikeSummary(article: fullRss) == false)
    #expect(FullTextPolicy.shouldAutoFetchOnOpen(article: fullRss, feedAlwaysFullText: false) == false)
    #expect(FullTextPolicy.shouldAutoFetchOnOpen(article: fullRss, feedAlwaysFullText: true) == true)

    // 很长的文章即使末尾偶然出现 Read more 也不误判
    let veryLong = makeArticle(wordCount: 500, contentHtml: "<p>Very long essay. Read more</p>")
    #expect(FullTextPolicy.looksLikeSummary(article: veryLong) == false)

    // 已经抓过全文、播客、或无有效网址 → 都不自动抓
    #expect(FullTextPolicy.shouldAutoFetchOnOpen(article: makeArticle(wordCount: 20, contentHtml: "<p>x</p>", isFullText: true), feedAlwaysFullText: true) == false)
    #expect(FullTextPolicy.shouldAutoFetchOnOpen(article: makeArticle(wordCount: 20, contentHtml: "<p>x</p>", url: nil), feedAlwaysFullText: true) == false)
    #expect(FullTextPolicy.shouldAutoFetchOnOpen(
      article: makeArticle(wordCount: 20, contentHtml: "<p>shownotes</p>", audio: AudioInfo(url: "https://ex.com/a.mp3", durationSec: 60, coverUrl: nil)),
      feedAlwaysFullText: true) == false)
  }

  @Test("网站未发新文章但更新 RSS 补全全文时，刷新能更新未翻译的已有文章且保留已读/星标，不覆盖已译或已抓全文文章")
  func refreshUpgradesExistingArticleWhenRssAddsFullText() async throws {
    let summaryXml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/">
        <channel><title>Upgrade Feed</title><link>https://up.example.com/</link>
          <item>
            <title>Post A</title>
            <link>https://up.example.com/a</link>
            <guid>post-a</guid>
            <pubDate>Tue, 24 Nov 2026 10:00:00 GMT</pubDate>
            <description><![CDATA[<p>Short summary of post A.</p>]]></description>
          </item>
          <item>
            <title>Post B</title>
            <link>https://up.example.com/b</link>
            <guid>post-b</guid>
            <pubDate>Mon, 23 Nov 2026 10:00:00 GMT</pubDate>
            <description><![CDATA[<p>Short summary of post B.</p>]]></description>
          </item>
        </channel>
      </rss>
      """
    let longParagraph = Array(repeating: "detailed full text paragraph content", count: 20).joined(separator: " ")
    let fullXml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/">
        <channel><title>Upgrade Feed</title><link>https://up.example.com/</link>
          <item>
            <title>Post A</title>
            <link>https://up.example.com/a</link>
            <guid>post-a</guid>
            <pubDate>Tue, 24 Nov 2026 10:00:00 GMT</pubDate>
            <description><![CDATA[<p>Short summary of post A.</p>]]></description>
            <content:encoded><![CDATA[<p>\(longParagraph)</p><img src="/hero.jpg" />]]></content:encoded>
          </item>
          <item>
            <title>Post B</title>
            <link>https://up.example.com/b</link>
            <guid>post-b</guid>
            <pubDate>Mon, 23 Nov 2026 10:00:00 GMT</pubDate>
            <description><![CDATA[<p>Short summary of post B.</p>]]></description>
            <content:encoded><![CDATA[<p>\(longParagraph)</p>]]></content:encoded>
          </item>
        </channel>
      </rss>
      """

    let env = try TestEnv()
    env.server.route(
      "https://up.example.com/rss.xml",
      MockResponse(summaryXml, headers: ["content-type": "application/rss+xml"], url: "https://up.example.com/rss.xml")
    )

    let feed = try await env.add("https://up.example.com/rss.xml", title: "Upgrade Feed", alwaysFullText: false)
    let items = try await env.list(.feed(feed.id), unreadOnly: false)
    let postA = try #require(items.first { $0.title == "Post A" })
    let postB = try #require(items.first { $0.title == "Post B" })

    // Post A 标已读+星标（未翻译）；Post B 标为已翻译（不应被覆盖）
    try await env.kit.articles.markRead([postA.id], true)
    try await env.kit.articles.star(postA.id, true)
    try await env.db.writer.write { db in
      try db.execute(sql: "UPDATE articles SET translation_state = 'done' WHERE id = ?", arguments: [postB.id])
    }

    env.server.route(
      "https://up.example.com/rss.xml",
      MockResponse(fullXml, headers: ["content-type": "application/rss+xml"], url: "https://up.example.com/rss.xml")
    )
    let summary = await env.kit.feeds.refresh(.feeds([feed.id]))
    #expect(summary.added == 0)
    #expect(summary.failed.isEmpty)

    let aAfter = try await env.kit.articles.get(postA.id)
    #expect(aAfter.contentHtml.contains("detailed full text paragraph content"))
    #expect(aAfter.wordCount >= 80)
    #expect(aAfter.item.isRead == true)
    #expect(aAfter.item.isStarred == true)
    #expect(aAfter.item.imageUrl == "https://up.example.com/hero.jpg")

    let bAfter = try await env.kit.articles.get(postB.id)
    #expect(!bAfter.contentHtml.contains("detailed full text paragraph content"))
    #expect(bAfter.item.translationState == .done)

    // 再切回短摘要刷新时，不降级覆盖 Post A
    env.server.route(
      "https://up.example.com/rss.xml",
      MockResponse(summaryXml, headers: ["content-type": "application/rss+xml"], url: "https://up.example.com/rss.xml")
    )
    _ = await env.kit.feeds.refresh(.feeds([feed.id]))
    let aAfterDowngrade = try await env.kit.articles.get(postA.id)
    #expect(aAfterDowngrade.contentHtml.contains("detailed full text paragraph content"))
  }
}
