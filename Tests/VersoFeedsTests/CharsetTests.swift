// 非 UTF-8 的订阅源和网页：按响应头 / <meta> / XML 声明里的编码解码，不能变乱码、不能用乱码覆盖正文。
import Foundation
import Testing
@testable import VersoFeeds

@Suite("网页编码")
struct CharsetTests {
  static let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))

  private func get(_ data: Data, contentType: String) async throws -> String {
    let server = MockServer()
    var r = MockResponse(headers: ["content-type": contentType])
    r.data = data
    server.route("https://cn.example.com/", r)
    return try await server.client().get("https://cn.example.com/", .init()).body
  }

  @Test("响应头、meta、XML 声明里写的 GBK / GB2312 都能认出来")
  func gbkDeclaredAnywhere() async throws {
    let header = try #require("<p>中文网页，镕字不在 GB2312 里</p>".data(using: Self.gbk))
    #expect(try await get(header, contentType: "text/html; charset=GB2312") == "<p>中文网页，镕字不在 GB2312 里</p>")
    for meta in [#"<meta charset="gbk">"#, #"<meta http-equiv="Content-Type" content="text/html; charset=gb2312">"#, #"<?xml version="1.0" encoding="GBK"?>"#] {
      let text = meta + "<p>中文网页</p>"
      #expect(try await get(try #require(text.data(using: Self.gbk)), contentType: "text/html") == text)
    }
  }

  @Test("Big5、Shift_JIS、ISO-8859-1（按 windows-1252）")
  func otherEncodings() async throws {
    #expect(try await get(Data([0xA4, 0xA4, 0xA4, 0xE5]), contentType: "text/html; charset=big5") == "中文")
    #expect(try await get(Data([0x93, 0xFA, 0x96, 0x7B]), contentType: "text/html; charset=\"Shift_JIS\"") == "日本")
    #expect(try await get(Data([0x93, 0x63, 0x61, 0x66, 0xE9, 0x94]), contentType: "text/html; charset=iso-8859-1") == "“café”")
  }

  @Test("本身是合法 UTF-8 时不理会写错的声明；没有声明的坏字节仍换成 U+FFFD；UTF-16 看 BOM")
  func utf8Wins() async throws {
    #expect(try await get(Data("中文".utf8), contentType: "text/html; charset=gbk") == "中文")
    #expect(try await get(Data([0xEF, 0xBB, 0xBF]) + Data("中文".utf8), contentType: "text/html") == "中文")
    #expect(try await get(Data([0x61, 0xFF, 0x62]), contentType: "text/html") == "a\u{FFFD}b")
    #expect(try await get(Data([0xFF, 0xFE, 0x2D, 0x4E, 0x87, 0x65]), contentType: "text/html") == "中文")
  }

  @Test("GBK 页面里夹一个坏字节，其余文字照常")
  func lossyGBK() async throws {
    let part = try #require("中文网页".data(using: Self.gbk))
    let body = try await get(part + Data([0xFF]) + part, contentType: "text/html; charset=gbk")
    #expect(body.hasPrefix("中文网页") && body.hasSuffix("中文网页"))
  }

  @Test("GBK 源的标题正常；抓全文后正文是中文，不会用乱码覆盖")
  func feedAndFullText() async throws {
    let env = try TestEnv()
    let rss = #"<?xml version="1.0" encoding="GB2312"?><rss version="2.0"><channel><title>中文周刊</title><link>https://cn.example.com/</link><item><title>第一篇文章</title><link>https://cn.example.com/1</link><guid>1</guid><description>摘要。</description></item></channel></rss>"#
    let para = String(repeating: "这是正文里的一段话，用来确认抓取全文以后仍然是正常的中文。", count: 12)
    let page = "<html><head><meta charset=\"gbk\"><title>第一篇文章</title></head><body><article><h1>第一篇文章</h1><p>\(para)</p><p>\(para)</p><p>\(para)</p></article></body></html>"
    var feedResp = MockResponse(headers: ["content-type": "text/xml"])
    feedResp.data = rss.data(using: Self.gbk)
    var pageResp = MockResponse(headers: ["content-type": "text/html"])
    pageResp.data = page.data(using: Self.gbk)
    env.server.route("https://cn.example.com/rss.xml", feedResp)
    env.server.route("https://cn.example.com/1", pageResp)
    #expect(try await env.kit.feeds.discover("https://cn.example.com/rss.xml").first?.title == "中文周刊")
    let feed = try await env.add("https://cn.example.com/rss.xml", alwaysFullText: false)
    let item = try #require(try await env.list(.feed(feed.id), unreadOnly: false).first)
    #expect(item.title == "第一篇文章")
    let full = try await env.kit.articles.fetchFullText(item.id)
    #expect(full.contentHtml.contains("仍然是正常的中文") && !full.contentHtml.contains("\u{FFFD}"))
  }
}
