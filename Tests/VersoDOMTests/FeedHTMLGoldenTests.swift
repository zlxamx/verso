// S1-08：入库 HTML 处理（html.ts 在 JavaScriptCore 里跑）、发现页链接、全文抽取首图，与 TS 版基准逐字节相同；
// WHATWGURL 与 Node 的 new URL 逐字段相同（DOMWorker 的 URL 垫片也用它）。
import Foundation
import Testing
import VersoDOM
import VersoModels

private func golden<T: Decodable>(_ type: T.Type, _ path: String) throws -> T {
  try JSONDecoder().decode(T.self, from: Data(contentsOf: Paths.golden.appending(path: path)))
}

struct URLFields: Decodable, Equatable {
  var href, `protocol`, username, password, host, hostname, port, pathname, search, hash, origin: String
}

@Suite("WHATWG URL")
struct WHATWGURLTests {
  struct Case: Decodable { var input: String; var base: String?; var output: URLFields? }

  @Test("与 Node new URL(input, base) 逐字段相同（Golden/url/whatwg.json）", arguments: try! golden([Case].self, "url/whatwg.json"))
  func matchesNode(_ c: Case) {
    let u = WHATWGURL(c.input, base: c.base)
    let got = u.map {
      URLFields(
        href: $0.href, protocol: $0.protocol, username: $0.username, password: $0.password, host: $0.host, hostname: $0.hostname,
        port: $0.port, pathname: $0.pathname, search: $0.search, hash: $0.hash, origin: $0.origin)
    }
    #expect(got == c.output, "input=\(c.input) base=\(c.base ?? "-")")
  }

  @Test("JavaScriptCore 里的 URL 垫片：new URL 与 Swift 结果相同，非法网址抛 TypeError")
  func shimInWorker() async throws {
    // html.ts 的 resolveAttrUrl 走 new URL(trimmed, baseUrl)；这里借 processArticles 间接验证
    let out = try await sharedWorker.processArticles([
      HTMLProcessInput(rawHtml: #"<a href="../a b">x</a><img src="//cdn.x.com/i.png">"#, baseUrl: "https://Ex.com/p/q/", snippetFallback: nil, needImage: true)
    ])
    #expect(out[0].contentHtml == #"<a href="https://ex.com/p/a%20b">x</a><img src="https://cdn.x.com/i.png">"#)
    #expect(out[0].firstImageUrl == "https://cdn.x.com/i.png")
  }
}

@Suite("入库 HTML 处理")
struct FeedHTMLGoldenTests {
  struct Case: Decodable {
    var input: HTMLProcessInput
    var output: HTMLProcessOutput
  }

  static let names: [String] = Paths.files("html").filter { !$0.hasPrefix("_") }

  @Test("S1-08：processArticleHtml 与 TS 版逐字节相同（Golden/html/*.json）", arguments: names)
  func process(_ name: String) async throws {
    let c = try golden(Case.self, "html/\(name)")
    let out = try await sharedWorker.processArticles([c.input])
    #expect(out == [c.output])
  }

  @Test("批量处理：一次调用多篇，顺序与输入相同")
  func batch() async throws {
    let cases = try Self.names.map { try golden(Case.self, "html/\($0)") }
    let out = try await sharedWorker.processArticles(cases.map(\.input))
    #expect(out == cases.map(\.output))
    #expect(try await sharedWorker.processArticles([]) == [])
  }

  struct PlainCase: Decodable { var input: String; var output: String }

  @Test("htmlToPlainText 与 TS 版相同")
  func plainText() async throws {
    for c in try golden([PlainCase].self, "html/_html-to-plain-text.json") {
      #expect(try await sharedWorker.htmlToPlainText(c.input) == c.output)
    }
  }

  struct LinksCase: Decodable {
    struct In: Decodable { var html: String; var pageUrl: String }
    var input: In
    var output: HTMLLinks
  }

  @Test("extractHtmlLinks（发现订阅源、站点图标）与 TS 版相同")
  func links() async throws {
    for c in try golden([LinksCase].self, "html/_extract-html-links.json") {
      #expect(try await sharedWorker.extractHtmlLinks(c.input.html, pageUrl: c.input.pageUrl) == c.output)
    }
  }
}
