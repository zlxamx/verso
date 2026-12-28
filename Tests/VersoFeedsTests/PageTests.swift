// 存下单个网页：一般网页、公众号三种写法、取不到时的提示、去重、不刷新不导出、删除。
import Foundation
import Testing
import VersoDOM
@testable import VersoFeeds
import VersoModels
import VersoStorage

@Suite("存下的网页")
struct PageTests {
  private static let article = """
    <html><head><title>Slow Reading | Example</title><meta property="og:site_name" content="Example">
    <meta property="article:published_time" content="2024-03-05T12:00:00Z"></head><body><nav>Home About</nav><article><h1>Slow Reading</h1>
    \(String(repeating: "<p>Reading slowly is a way of paying attention, and attention is the rarest thing we have to give.</p>", count: 8))
    <img src="/a.jpg"></article></body></html>
    """
  private static func weChat(_ body: String, script: String = "") -> String {
    #"<html><head><meta property="og:title" content="标题" /><meta name="author" content="作者"></head><body><h1 id="activity-name">标题</h1><a id="js_name"> 某公众号 </a>"#
      + body + #"<script>var ct = "1795442640"; nick_name: '某公众号', \#(script)</script></body></html>"#
  }
  private func save(_ html: String, url: String = "https://mp.weixin.qq.com/s/abc", final: String? = nil, status: Int = 200) async throws -> (TestEnv, Article) {
    let env = try TestEnv()
    env.server.route(url, MockResponse(html, status: status, headers: ["content-type": "text/html; charset=UTF-8"], url: final ?? url))
    let r = try await env.kit.pages.save(url)
    return (env, try await env.kit.articles.get(r.articleId))
  }
  private func failure(_ html: String, final: String? = nil, status: Int = 200) async -> String {
    do {
      _ = try await save(html, final: final, status: status)
      return "没有报错"
    } catch let e as VersoError { return e.message } catch { return "\(error)" }
  }

  @Test("一般网页：正文、站名、日期、补全图片地址；不再自动抓全文")
  func web() async throws {
    let (env, a) = try await save(Self.article, url: "https://example.com/slow")
    #expect(a.item.title.hasPrefix("Slow Reading"))
    #expect(a.author == "Example · 2024-03-05")
    #expect(a.contentHtml.contains("https://example.com/a.jpg") && !a.contentHtml.contains("Home About"))
    #expect(a.isFullText && a.wordCount > 100 && !a.item.isRead)
    #expect(env.server.header("User-Agent", ofLastRequestTo: "https://example.com/slow")?.contains("Safari") == true)
    #expect(try await env.kit.feeds.tree().feeds.map(\.title) == ["存下的网页"])
  }

  @Test("公众号图文：换上真图片，去掉排版属性、脚本和藏起来的字")
  func weChatArticle() async throws {
    let (_, a) = try await save(Self.weChat(
      #"<div id="js_content" style="visibility: hidden;"><section style="color:red"><span leaf="">第一段</span></section><p style="display: none">藏着的</p><img data-src="https://mmbiz.qpic.cn/1/640?a=1&amp;b=2" src="data:x"><script>x</script></div>"#))
    #expect(a.item.title == "标题" && a.author?.hasPrefix("某公众号 · 作者 · 2026-1") == true)
    #expect(a.contentHtml.contains("第一段") && a.contentHtml.contains(#"src="https://mmbiz.qpic.cn/1/640?a=1"#))
    for s in ["藏着的", "style", "leaf", "script"] { #expect(!a.contentHtml.contains(s), "\(s)") }
    #expect(a.item.imageUrl?.hasPrefix("https://mmbiz.qpic.cn/1/640") == true)
  }

  @Test("公众号短文字和图片消息：正文在脚本数据里；水印图不算")
  func weChatOthers() async throws {
    let script = #"""
      content_noencode: '第一行\x0a\x0a第\x3cb\x3e二\x3c/b\x3e行 it\x27s', picture_page_info_list: [ {
        cdn_url: 'https://mmbiz.qpic.cn/p1?x=1\x26amp;y=2',
        width: '10' * 1, watermark_info: {
          cdn_url: 'https://mmbiz.qpic.cn/mark',
          is_uploader: true, } } ],
      """#
    let (_, a) = try await save(Self.weChat("", script: script))
    #expect(a.contentHtml.contains("<p>第一行</p><p>第<b>二</b>行 it's</p>"))
    #expect(a.contentHtml.contains("p1?x=1") && !a.contentHtml.contains("mark"))
  }

  @Test("没有标题的短文字：标题按完整字符截断，不切开 emoji")
  func longTitle() async throws {
    let line = String(repeating: "字", count: 59) + "😀后面还有"
    let html = Self.weChat("", script: "content_noencode: '\(line)\\x0a第二行',").replacingOccurrences(of: #"content="标题""#, with: #"content="\#(line)""#)
    let (_, a) = try await save(html)
    #expect(a.item.title == String(repeating: "字", count: 59) + "😀…")
  }

  @Test("公众号抓全文：比原来的短就算失败，不覆盖")
  func shorterFullText() async throws {
    let (env, a) = try await save(Self.weChat(#"<div id="js_content"><p>原来很完整的正文</p></div>"#))
    let url = "https://mp.weixin.qq.com/s/abc"
    for body in ["<p>试读</p>", #"<img data-src="https://mmbiz.qpic.cn/1">"#] {
      env.server.route(url, MockResponse(Self.weChat(#"<div id="js_content">\#(body)</div>"#), headers: ["content-type": "text/html"], url: url))
      await #expect(throws: VersoError.self) { try await env.kit.articles.fetchFullText(a.id) }
    }
    #expect(try await env.kit.articles.get(a.id).contentHtml.contains("原来很完整的正文"))
  }

  @Test("取不到时说清楚原因，也不留下空的源")
  func failures() async throws {
    #expect(await failure("<html><body>环境异常</body></html>", final: "https://mp.weixin.qq.com/mp/wappoc_appmsgcaptcha?x=1").contains("验证"))
    #expect(await failure("<html><body>该内容已被发布者删除</body></html>").contains("删除"))
    #expect(await failure(Self.weChat(#"<div id="js_content">试读</div><div>剩余内容需付费后阅读</div>"#)).contains("付费"))
    #expect(await failure("<html><body></body></html>").contains("没有在这个网页里找到正文"))
    #expect(await failure("", status: 403).contains("验证"))
    #expect(await failure("", status: 404).contains("不存在"))
    let env = try TestEnv()
    _ = try? await env.kit.pages.save("https://gone.example.com/")
    #expect(try await env.kit.feeds.tree().feeds.isEmpty)
  }

  @Test("同一个网页只存一次：不看 # 和跟踪参数")
  func duplicates() async throws {
    let (env, a) = try await save(Self.article, url: "https://example.com/slow?id=1")
    let again = try await env.kit.pages.save("https://example.com/slow?id=1&utm_source=x#top")
    #expect(!again.isNew && again.articleId == a.id)
    #expect(LivePageService.key("https://mp.weixin.qq.com/s?__biz=A==&mid=1&idx=2&sn=x&source=41") == LivePageService.key("https://mp.weixin.qq.com/s?__biz=A==&mid=1&idx=2&chksm=9"))
    #expect(LivePageService.key("https://mp.weixin.qq.com/s/abc?from=x") == "https://mp.weixin.qq.com/s/abc")
    #expect(LivePageService.key("https://e.com/?q=a%2Bb") == "https://e.com/?q=a%2Bb")
  }

  @Test("不联网刷新、不导出 OPML；删除一篇")
  func separate() async throws {
    let (env, a) = try await save(Self.article, url: "https://example.com/slow")
    let s = await env.kit.feeds.refresh(.all)
    #expect(s.failed.isEmpty && s.added == 0)
    #expect(await env.kit.feeds.refresh(.feeds([a.item.feedId])).failed.isEmpty)
    #expect(try !env.kit.opml.exportXML().contains("verso://"))
    try await env.kit.pages.delete(a.id)
    #expect(try await env.kit.articles.list(ListQuery(scope: .all, unreadOnly: false)).items.isEmpty)
  }

  @Test("订阅里的公众号文章抓全文也能用")
  func fullTextOfWeChat() async throws {
    let (env, a) = try await save(Self.weChat(#"<div id="js_content"><p>原来的</p></div>"#))
    env.server.route("https://mp.weixin.qq.com/s/abc", MockResponse(Self.weChat(#"<div id="js_content"><p>改过的正文</p></div>"#), headers: ["content-type": "text/html"], url: "https://mp.weixin.qq.com/s/abc"))
    #expect(try await env.kit.articles.fetchFullText(a.id).contentHtml.contains("改过的正文"))
  }
}
