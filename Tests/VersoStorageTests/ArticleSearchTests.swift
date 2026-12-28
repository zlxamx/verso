import Foundation
import GRDB
import Testing
import VersoModels
@testable import VersoStorage

@Suite("文章搜索")
struct ArticleSearchTests {
  /// 每项：标题、作者、正文；越往后越旧
  private func library(_ items: [(title: String, author: String?, html: String)]) throws -> (LibraryDatabase, Int64) {
    let db = try LibraryDatabase.inMemory()
    let feed = try FeedRepository(db).insert(folderId: nil, title: "源", feedUrl: "https://a.example.com/rss", alwaysFullText: false, now: 0)
    let new = items.enumerated().map { i, a in
      NewArticle(
        guid: "\(i)", title: a.title, url: nil, author: a.author, snippet: "摘要\(i)", contentHtml: a.html, wordCount: 1,
        publishedAt: 1_000_000 - EpochMillis(i), audioUrl: nil, audioDuration: nil, coverUrl: nil)
    }
    _ = try ArticleRepository(db).storeRefresh(feedId: feed, siteUrl: nil, iconUrl: nil, etag: nil, lastModified: nil, now: 1, items: new)
    return (db, feed)
  }
  private func search(_ db: LibraryDatabase, _ q: String, _ scope: VersoModels.Scope = .all) throws -> [ArticleListItem] {
    try ArticleRepository(db).list(ListQuery(scope: scope, unreadOnly: false, search: q)).items
  }

  @Test("标题、作者、正文都能搜到，不分大小写；标签名、属性、脚本不算")
  func fields() throws {
    let (db, _) = try library([
      ("Rust 入门", nil, "<p>hello</p>"),
      ("B", "Ada Lovelace", "<p>x</p>"),
      ("C", nil, #"<div class="secret"><img alt="secret" src="https://x/secret.png"><script>var secret=1</script><p>所有<b>权</b>模型 OWNERSHIP</p></div>"#),
    ])
    #expect(try search(db, "rust").map(\.title) == ["Rust 入门"])
    #expect(try search(db, "lovelace").map(\.title) == ["B"])
    #expect(try search(db, "所有权模型").map(\.title) == ["C"])
    #expect(try search(db, "ownership").map(\.title) == ["C"])
    for word in ["secret", "div", "class", "png"] { #expect(try search(db, word).isEmpty, "\(word)") }
  }

  @Test("几个词都要有，可以分在标题和正文；相邻两段的字不连起来")
  func several() throws {
    let (db, _) = try library([("Swift 并发", nil, "<p>actor 隔离</p>"), ("Swift", nil, "<p>开</p><p>始</p>")])
    #expect(try search(db, " swift  actor ").map(\.title) == ["Swift 并发"])
    #expect(try search(db, "swift").count == 2)
    #expect(try search(db, "开始").isEmpty)
  }

  @Test("实体、弯引号、通配符按字面比")
  func literal() throws {
    let (db, _) = try library([("A", nil, "<p>AT&amp;T don’t &#8220;go&#x201D; 100%</p>"), ("B", nil, "<p>1000</p>")])
    #expect(try search(db, "at&t").map(\.title) == ["A"])
    #expect(try search(db, "don't").map(\.title) == ["A"])
    #expect(try search(db, "“go”").map(\.title) == ["A"])
    #expect(try search(db, "100%").map(\.title) == ["A"])
    #expect(try search(db, "_").isEmpty)
  }

  @Test("译文和译文标题能搜到；摘要换成命中的那一句，标题里有就不换")
  func translation() throws {
    let (db, _) = try library([("Winter", nil, "<p>" + String(repeating: "word ", count: 50) + "Needle here</p>")])
    let id = try #require(try search(db, "winter").first).id
    try db.writer.write {
      try $0.execute(sql: "UPDATE articles SET title_zh = '冬天' WHERE id = ?", arguments: [id])
      try $0.execute(sql: "INSERT INTO translations VALUES (?, 'h', '慢下来的<em>季节</em>', 'm', 1)", arguments: [id])
    }
    #expect(try search(db, "冬天").first?.snippet == "摘要0")
    #expect(try search(db, "季节").first?.snippet == "慢下来的季节")
    let hit = try #require(try search(db, "needle").first).snippet
    #expect(hit.hasPrefix("…") && hit.prefix(20).contains("Needle"))
  }

  @Test("和范围、分页一起用；空白等于不搜")
  func paging() throws {
    let (db, feed) = try library((0..<7).map { ("T\($0)", nil, $0 % 2 == 0 ? "<p>命中</p>" : "<p>别的</p>") })
    let repo = ArticleRepository(db)
    let p1 = try repo.list(ListQuery(scope: .feed(feed), unreadOnly: false, limit: 3, search: "命中"))
    let p2 = try repo.list(ListQuery(scope: .feed(feed), unreadOnly: false, cursor: p1.nextCursor, limit: 3, search: "命中"))
    #expect((p1.items + p2.items).map(\.title) == ["T0", "T2", "T4", "T6"])
    #expect(p2.nextCursor == nil)
    #expect(try search(db, "命中", .starred).isEmpty)
    #expect(try search(db, "  ").count == 7)
  }

  @Test("没写完的标签、注释、实体不会出错")
  func broken() {
    for html in ["<", "<a", "<a href=\"x", "<!--", "&", "&#;", "&#x;", "&#99999999;", "</", "<script>x"] {
      _ = ArticleSearch.bytes(html, html: true)
    }
    #expect(String(decoding: ArticleSearch.bytes("1 < 2 & 3", html: true), as: UTF8.self) == "1 < 2 & 3")
  }
}
