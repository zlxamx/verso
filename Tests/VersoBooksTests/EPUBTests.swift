import Foundation
import Testing
import VersoModels
@testable import VersoBooks

@Suite("EPUB 解析")
struct EPUBTests {
  @Test("EPUB 3：分组并进下面的章，小节留在章里，前言单独一章")
  func nav() throws {
    let kit = EPUBKit(
      files: [
        ("cover.xhtml", "<img src=\"c.png\"/>"),
        ("copy.xhtml", "<p>版权页文字</p>"),
        ("p1.xhtml", "<h1>第一部 涨潮</h1>"),
        ("c1.xhtml", "<h2>潮汐表</h2><p>一一一</p><h3 id=\"s2\">小节</h3><p>二二</p>"),
        ("c2.xhtml", "<h2>渡口</h2><p>三三</p>"),
        ("c2b.xhtml", "<p>跨到第二个文件</p>"),
        ("c3.xhtml", "<h2>盐</h2><p>四</p>"),
      ],
      nav: EPUBKit.li("copy.xhtml", "版权") + EPUBKit.li(
        nil, "第一部 涨潮", EPUBKit.li("c1.xhtml", "潮汐表", EPUBKit.li("c1.xhtml#s2", "小节")) + EPUBKit.li("c2.xhtml", "渡口"))
        + EPUBKit.li("c3.xhtml", "盐"))
    let (book, s) = try structure(kit)
    #expect(s.chapters.map(\.title) == ["版权", "潮汐表", "渡口", "盐"])
    #expect(s.toc.map(\.title) == ["版权", "第一部 涨潮", "潮汐表", "小节", "渡口", "盐"])
    #expect(s.toc.map(\.level) == [0, 0, 1, 2, 1, 0])
    #expect(s.toc.map(\.chapter) == [0, 1, 1, 1, 2, 3])
    #expect(s.toc.map(\.isPart) == [false, true, false, false, false, false])
    #expect(s.toc[3].anchor == "3:s2" && s.toc[2].anchor == nil)
    #expect(s.split == .toc)
    // 跨文件的一章两个文件都在；字数与内容一致
    let two = try s.html(2, book)
    #expect(two.contains("三三") && two.contains("跨到第二个文件") && !two.contains("四"))
    #expect(s.chapters[2].charCount == 2 + 2 + 7)
    #expect(try s.html(1, book).contains("data-verso-anchor=\"3:s2\""))
  }

  @Test("EPUB 2：NCX 多级目录，一个文件里好几章，按锚点切开；标题前的空锚点也切得准")
  func ncx() throws {
    let body = "<div class=\"all\"><div id=\"a\"><h2><a id=\"t1\"/>第一章</h2><p>甲甲</p></div><h2><a id=\"t2\"></a>第二章</h2><p>乙<b>乙</b></p><p id=\"t3\">第三章</p><p>丙</p></div>"
    let (book, s) = try structure(
      EPUBKit(
        files: [("all.html", body)],
        ncx: EPUBKit.point("all.html#t1", "第一章") + EPUBKit.point("all.html#t2", "第二章") + EPUBKit.point("all.html#t3", "第三章")))
    #expect(s.chapters.map(\.title) == ["第一章", "第二章", "第三章"])
    let html = try (0..<3).map { try s.html($0, book) }
    #expect(html[0].contains("<h2>") && html[0].contains("甲甲") && !html[0].contains("第二章"))
    #expect(html[1].contains("第二章") && html[1].contains("乙<b>乙</b>") && !html[1].contains("第三章"))
    #expect(html[2].contains("第三章") && html[2].contains("丙"))
    // 每段都自己配好对
    for h in html { #expect(h.components(separatedBy: "<div").count == h.components(separatedBy: "</div>").count) }
    #expect(s.chapters.map(\.charCount) == [5, 5, 4])
  }

  @Test("同一个文件解析两次，章和位置完全一样")
  func stable() throws {
    let kit = EPUBKit(
      files: [("a.xhtml", "<h1>一</h1><p>x</p>"), ("b.xhtml", "<h1>二</h1><p>y</p>")], nav: EPUBKit.li("a.xhtml", "一") + EPUBKit.li("b.xhtml", "二"))
    let a = try structure(kit), b = try structure(kit)
    #expect(a.s.chapters.map(\.source) == b.s.chapters.map(\.source))
    #expect(try a.s.html(0, a.book) == b.s.html(0, b.book))
  }

  @Test("没有目录：按文件和标题分；书末注释不算正文")
  func noToc() throws {
    let (_, s) = try structure(
      EPUBKit(
        files: [("1.xhtml", "<h1>起</h1><p>一</p>"), ("2.xhtml", "<p>接着上一章</p>"), ("3.xhtml", "<h1>承</h1><p>二</p>"), ("n.xhtml", "<h1>注释</h1><p>注</p>")]))
    #expect(s.split == .files)
    #expect(s.chapters.map(\.title) == ["起", "承", "注释"])
    #expect(s.chapters.map(\.linear) == [true, true, false])
    #expect(s.toc.count == 2)
  }

  // MARK: - 目录里列着的书末注释

  /// 两章正文 + 一个列在目录里的文件；返回最后那个文件算不算正文
  private func lastIsLinear(_ title: String, _ body: String) throws -> Bool {
    let kit = EPUBKit(
      files: [("a.xhtml", "<h1>甲</h1><p>一二三</p>"), ("b.xhtml", "<h1>乙</h1><p>四五</p>"), ("n.xhtml", "<h1>\(title)</h1>" + body)],
      nav: EPUBKit.li("a.xhtml", "甲") + EPUBKit.li("b.xhtml", "乙") + EPUBKit.li("n.xhtml", title))
    let s = try structure(kit).s
    #expect(s.chapters.map(\.title) == ["甲", "乙", title] && s.toc.map(\.title) == ["甲", "乙", title], "都列在目录里")
    #expect(s.toc.map(\.chapter) == [0, 1, 2] && s.chapters[0].linear && s.chapters[1].linear)
    return s.chapters[2].linear
  }

  @Test("目录里列着的注释：各种写法都不算正文", arguments: [
    ("注释", "<p>[1] 大干：退潮。</p><p>[2] 见前。</p>"),
    ("注 释", "<p>①大干：退潮。</p><p>②见前。</p>"),
    ("尾注", "<p><a href=\"a.xhtml#r1\">1</a>大干：退潮。</p><p><a href=\"a.xhtml#r2\">2</a>见前。</p>"),
    ("Notes", "<ol><li id=\"n1\"><p>A dry spell.</p><p>And more about it.</p></li><li id=\"n2\">Ibid.</li></ol>"),
    ("Endnotes", "<section epub:type=\"endnotes\"><p>A dry spell.</p><p>Ibid.</p></section>"),
    ("NOTES", "<h2>Chapter One</h2><p>1. See Smith.</p><p>2. Ibid.</p><h2>Chapter Two</h2><p>1. See Jones.</p>"),
    ("全书注释", "<p>第一章</p><p>〔1〕大干：当地渔民的说法，指一年里潮水退得最低的几天。</p><p>第二章</p><p>〔2〕同上，多在春分和秋分前后。</p>"),
    ("脚注", "<p>[1]</p><p>大干：退潮。</p><p>[2]</p><p>见前。</p>"),
    ("注释", "<p>[1] 大干：退潮。<br/>[2] 见前。<br/>[3] 同上。</p>"),
  ]) func listedNotes(_ title: String, _ body: String) throws {
    #expect(try !lastIsLinear(title, body))
  }

  @Test("正文章不误判：名字里带「注」、名字就叫 Notes 但写的是正文、带少量脚注", arguments: [
    ("注释的艺术", "<p>[1] 甲。</p><p>[2] 乙。</p>"),
    ("关注", "<p>[1] 甲。</p><p>[2] 乙。</p>"),
    ("Notes from Underground", "<p>1. I am a sick man.</p><p>2. I am spiteful.</p>"),
    ("Notes", "<p>I kept a notebook that winter.</p><p>1980 was cold.</p><p>Nobody wrote back.</p>"),
    ("注释", "<p>他一生都在给别人的书作注。</p><p>3个人走进来。</p><p>他没有抬头，继续写。</p><p>夜里灯还亮着。</p><p>[1] 见前。</p>"),
    ("乙的注释本", "<p>正文正文。</p><p>[1] 见前。</p>"),
    ("第三章 注释", "<p>[1] 甲。</p>"),
  ]) func proseIsNotNotes(_ title: String, _ body: String) throws {
    #expect(try lastIsLinear(title, body))
  }

  @Test("注释下面按章分小节、后面还有别的章：注释排到最后，小节归它，不多出章；跳得到")
  func notesWithSections() throws {
    let kit = EPUBKit(
      files: [
        ("a.xhtml", "<h1>甲</h1><p>正文<a href=\"n1.xhtml#x1\">[1]</a></p>"), ("b.xhtml", "<h1>乙</h1><p>四五</p>"), ("n.xhtml", "<h1>注释</h1>"),
        ("n1.xhtml", "<h2>甲</h2><p><a id=\"x1\" href=\"a.xhtml\">[1]</a> 退潮。</p>"), ("n2.xhtml", "<h2>乙</h2><p>[1] 见前。</p>"),
        ("z.xhtml", "<h1>后记</h1><p>写完了。</p>"),
      ],
      nav: EPUBKit.li("a.xhtml", "甲") + EPUBKit.li("b.xhtml", "乙")
        + EPUBKit.li("n.xhtml", "注释", EPUBKit.li("n1.xhtml", "甲") + EPUBKit.li("n2.xhtml", "乙")) + EPUBKit.li("z.xhtml", "后记"))
    let (book, s) = try structure(kit)
    #expect(s.chapters.map(\.title) == ["甲", "乙", "后记", "注释"])
    #expect(s.chapters.map(\.linear) == [true, true, true, false])
    #expect(s.toc.map(\.title) == ["甲", "乙", "注释", "甲", "乙", "后记"])
    #expect(s.toc.map(\.chapter) == [0, 1, 3, 3, 3, 2])
    #expect(s.toc[4].anchor == "4:")
    #expect(try s.html(3, book).contains("退潮") && s.html(3, book).contains("见前") && !s.html(3, book).contains("写完了"))
    let sources = try s.chapters.map { try JSONDecoder().decode(EPUBSource.self, from: Data($0.source.utf8)) }
    #expect(try book.resolve(BookLink(file: 3, fragment: "x1"), in: sources)?.chapter == 3)
  }

  @Test("一章自己的注释小节还在那一章里；整本只有注释的书照样能读")
  func notesInsideChapter() throws {
    let a = try structure(
      EPUBKit(
        files: [("a.xhtml", "<h1>甲</h1><p>一二三</p><h2 id=\"n\">注释</h2><p>[1] 退潮。</p>"), ("b.xhtml", "<h1>乙</h1><p>四</p>")],
        nav: EPUBKit.li("a.xhtml", "甲", EPUBKit.li("a.xhtml#n", "注释")) + EPUBKit.li("b.xhtml", "乙"))).s
    #expect(a.chapters.map(\.title) == ["甲", "乙"] && a.chapters.allSatisfy(\.linear))
    let b = try structure(
      EPUBKit(
        files: [("a.xhtml", "<h1>注释</h1><p>[1] 一。</p>"), ("b.xhtml", "<h1>尾注</h1><p>[1] 二。</p>")],
        nav: EPUBKit.li("a.xhtml", "注释") + EPUBKit.li("b.xhtml", "尾注"))).s
    #expect(b.chapters.map(\.linear) == [true, true])
  }

  @Test("没有目录也没有标题的一整个大文件：按长度切，不丢字")
  func hugeSingleFile() throws {
    let body = (0..<1_000).map { "<p>第\($0)段\(text("字", 60))</p>" }.joined()
    let (book, s) = try structure(EPUBKit(files: [("a.xhtml", body)]))
    #expect(s.chapters.count > 3)
    #expect(s.chapters.reduce(0) { $0 + $1.charCount } == (0..<1_000).reduce(0) { $0 + 62 + String($1).count })
    let all = try s.chapters.indices.map { try s.html($0, book) }.joined()
    #expect(all.components(separatedBy: "<p>").count == 1_001)
  }

  @Test("书内链接：注释号、普通链接、回跳、外链；解析到章和位置；注释内容")
  func links() throws {
    let kit = EPUBKit(
      files: [
        ("a.xhtml", "<h1>甲</h1><p>正文<sup><a id=\"r1\" href=\"notes.xhtml#n1\">[1]</a></sup>和<a href=\"b.xhtml#k\">看第二章</a><a href=\"https://ok.test/x\">外链</a><a href=\"javascript:alert(1)\">坏</a><a href=\"nope.xhtml\">没有</a><a href=\"https://verso-book.invalid/0#r1\">冒充</a></p>"),
        ("b.xhtml", "<h1>乙</h1><p>开头</p><p id=\"k\">这里</p>"),
        ("notes.xhtml", "<h1>注释</h1><p><a id=\"n1\" href=\"a.xhtml#r1\">[1]</a> 大干：退潮。</p>"),
      ], nav: EPUBKit.li("a.xhtml", "甲") + EPUBKit.li("b.xhtml", "乙"), nonlinear: ["notes.xhtml"])
    let (book, s) = try structure(kit)
    let html = try s.html(0, book)
    #expect(html.contains("href=\"https://verso-book.invalid/2?note#n1\""))
    #expect(html.contains("href=\"https://verso-book.invalid/1#k\""))
    #expect(html.contains("href=\"https://ok.test/x\"") && !html.contains("javascript"))
    #expect(html.contains("<a>没有</a>") && html.contains("<a>冒充</a>"))
    let sources = try s.chapters.map { try JSONDecoder().decode(EPUBSource.self, from: Data($0.source.utf8)) }
    let to = try book.resolve(BookLink(file: 1, fragment: "k"), in: sources)
    #expect(to?.chapter == 1 && to?.anchor == "1:k")
    #expect(try book.resolve(BookLink(file: 1, fragment: nil), in: sources)?.anchor == nil)
    #expect(try book.resolve(BookLink(file: 2, fragment: "n1"), in: sources)?.chapter == 2)
    #expect(try book.resolve(BookLink(file: 99, fragment: "n1"), in: sources) == nil)
    let note = try #require(try book.footnote(BookLink(file: 2, fragment: "n1", isNote: true), bookId: 9))
    #expect(note.contains("大干") && note.hasPrefix("<p>"))
    // 注释里开头的号是回跳，不当注释
    #expect(try s.html(2, book).contains("https://verso-book.invalid/0#r1"))
    #expect(BookLink(url: BookLink(file: 3, fragment: "a#b?中", isNote: true).url) == BookLink(file: 3, fragment: "a#b?中", isNote: true))
  }

  @Test("图片只留书里有的；封面缩好；svg 包着的图也能取")
  func images() throws {
    let kit = EPUBKit(
      files: [("t/a.xhtml", "<h1>甲</h1><img src=\"../i/x%20y.png\" alt=\"图&quot;\"/><img src=\"http://evil.test/a.png\"/><img src=\"data:image/png;base64,AA\"/><img src=\"../../../etc/passwd.png\"/><svg><image xlink:href=\"../i/x%20y.png\"/></svg><img src=\"../content.opf\"/>")],
      extraManifest: "<item id=\"cv\" href=\"i/c.png\" media-type=\"image/png\" properties=\"cover-image\"/>",
      extra: [("OEBPS/i/x y.png", tinyPNG), ("OEBPS/i/c.png", tinyPNG)])
    let (book, s) = try structure(kit)
    let html = try s.html(0, book)
    #expect(html.components(separatedBy: "<img src=\"verso-reader://app/book/9/OEBPS/i/x%20y.png\"").count == 3)
    #expect(html.components(separatedBy: "<img").count == 3 && !html.contains("evil") && !html.contains("passwd"))
    #expect(s.warnings.contains("有 4 张图片不在书里，不会显示。"))
    #expect(book.package.coverPath == "OEBPS/i/c.png")
    #expect(BookParser.thumbnail(tinyPNG) != nil && BookParser.thumbnail(Data("x".utf8)) == nil)
    let u = BookImageURL.parse("verso-reader://app/book/9/OEBPS/i/x%20y.png")
    #expect(u?.bookId == 9 && u?.path == "OEBPS/i/x y.png")
  }

  // MARK: - 坏书和恶意的书

  func message(_ data: Data) -> String {
    do throws(VersoError) {
      var b = EPUBStructureBuilder(try EPUBBook(data))
      _ = try b.build()
      return "可以导入"
    } catch { return error.message }
  }
  static let encrypted = "<encryption><EncryptedData><EncryptionMethod Algorithm=\"%@\"/><CipherData><CipherReference URI=\"OEBPS/x\"/></CipherData></EncryptedData></encryption>"

  @Test("DRM 说清楚；只混淆字体的照常导入")
  func drm() {
    var kit = EPUBKit(files: [("a.xhtml", "<p>字</p>")])
    kit.extra = [("META-INF/encryption.xml", Data(String(format: Self.encrypted, "http://www.w3.org/2001/04/xmlenc#aes128-cbc").utf8))]
    #expect(message(kit.data()) == "有 DRM 保护，无法导入。请换成没有保护的文件。")
    kit.extra = [("META-INF/encryption.xml", Data(String(format: Self.encrypted, "http://www.idpf.org/2008/embedding").utf8))]
    #expect(message(kit.data()) == "可以导入")
    var z = ZipWriter()
    z.add("META-INF/container.xml", "x", .init(encrypted: true))
    #expect(message(z.finish()).contains("DRM"))
  }

  @Test("损坏、截断、空书、不是 EPUB")
  func broken() {
    let good = EPUBKit(files: [("a.xhtml", "<p>\(text("字", 500))</p>")]).data()
    #expect(message(Data("not a zip".utf8)).contains("已损坏"))
    #expect(message(good.prefix(good.count / 2)).contains("已损坏"))
    var z = ZipWriter()
    z.add("hello.txt", "hi")
    #expect(message(z.finish()) == "不是有效的 EPUB 文件，可能已损坏。")
    #expect(message(EPUBKit(files: [("a.xhtml", "<p> </p>"), ("b.xhtml", "")]).data()) == "这本书是空的，没有可以读的内容。")
    var bad = EPUBKit(files: []).zip()
    bad.add("OEBPS/a.xhtml", "x", .init(badCRC: true))
    #expect((try? ZipArchive(bad.finish()).read("OEBPS/a.xhtml", limit: 100)) == nil)
  }

  @Test("解压炸弹：谎报大小、超过上限、条目太多都停下")
  func bombs() throws {
    let big = Data(count: 4 << 20)
    var z = ZipWriter()
    z.add("lie", big, .init(claimedSize: 10))
    z.add("big", big)
    let zip = try ZipArchive(z.finish())
    #expect(throws: VersoError.self) { try zip.read("lie", limit: 100) }
    #expect(throws: VersoError.self) { try zip.read("big", limit: 1 << 20) }
    #expect(message(z.finish(claimedCount: 30_000)) == "文件里的条目太多，无法导入。")
    #expect(ZipArchive.inflate(Data([1, 2, 3]), limit: 10) == nil)
  }

  @Test("路径穿越的条目不进清单，也取不到")
  func traversal() throws {
    var z = ZipWriter()
    for n in ["../evil.png", "/etc/x.png", "a/../../b.png", "a\\b.png", "ok/a.png", "ok/./b.png"] { z.add(n, "x") }
    #expect(try Set(ZipArchive(z.finish()).entries.keys) == ["ok/a.png"])
    #expect(BookPath.resolve("../../x", from: "a/b.html") == nil)
    #expect(BookPath.resolve("%2e%2e/%2e%2e/x", from: "a/b.html") == nil)
    #expect(BookPath.resolve("//evil.test/x.png", from: "a/b.html") == nil)
    #expect(BookPath.resolve("../c.png", from: "a/b.html")?.path == "c.png")
  }

  @Test("外部实体、实体膨胀：DTD 整个跳过，不展开也不读文件")
  func entities() throws {
    let dtd = "<!DOCTYPE x [<!ENTITY a \"aaaaaaaaaa\"><!ENTITY b \"&a;&a;&a;\"><!ENTITY f SYSTEM \"file:///etc/passwd\">]>"
    let t = MarkupTree(Data("\(dtd)<x><title>&f;&b;&amp;&#20013;</title></x>".utf8))
    #expect(t.text(t.first("title")!) == "&f;&b;&中")
  }

  @Test("脚本、样式、事件属性、内嵌页都不写出去；假的内部属性也不行")
  func hostileMarkup() throws {
    let body = """
      <h1 class="x" style="c" onclick="p()" data-block-id="b0" data-verso-for="b1">标题</h1><script>if (a < b) { "</p>" }</script><style>p{}</style>
      <iframe src="https://evil.test"><p>里面</p></iframe><object data="x"><p>里面</p></object><form action="https://evil.test"><input/></form>
      <video poster="https://evil.test/p.png" src="x"/><p background="https://evil.test/b.png">正文&lt;script&gt;alert(1)&lt;/script&gt;</p><link rel="stylesheet" href="https://evil.test/s.css"/><base href="https://evil.test/"/>
      """
    let (book, s) = try structure(EPUBKit(files: [("a.xhtml", body)]))
    let html = try s.html(0, book)
    for bad in ["<script", "style", "onclick", "class", "data-block-id", "data-verso-for", "iframe", "object", "form", "input", "video", "evil", "里面", "<link", "<base"] {
      #expect(!html.contains(bad), "\(bad)")
    }
    #expect(html.contains("<h1>标题</h1>") && html.contains("&lt;script&gt;"))
  }

  @Test("整本都是图的书：一页也不丢")
  func pictures() throws {
    let kit = EPUBKit(
      files: [("1.xhtml", "<img src=\"p.png\"/>"), ("2.xhtml", "<img src=\"p.png\"/>")], nav: EPUBKit.li("1.xhtml", "一") + EPUBKit.li("2.xhtml", "二"),
      extra: [("OEBPS/p.png", tinyPNG)])
    #expect(try structure(kit).s.chapters.map(\.title) == ["一", "二"])
  }

  @Test("故意拖慢解析的文件：没配对的声明、没关的标签、几千章挤在一个文件里，都很快读完")
  func slowOnPurpose() throws {
    let body = text("<![>", 200_000) + text("<h1>", 50_000) + (0..<3_000).map { "<p id=\"c\($0)\">第\($0)</p>" }.joined()
    let kit = EPUBKit(files: [("a.xhtml", body)], nav: (0..<3_000).map { EPUBKit.li("a.xhtml#c\($0)", "第 \($0)") }.joined())
    let t0 = ContinuousClock.now
    let s = try structure(kit).s
    #expect(s.chapters.count >= 2_999)
    #expect(ContinuousClock.now - t0 < .seconds(20))
  }

  @Test("嵌套几万层、标签不配对：不崩溃，输出的层数有上限")
  func deepNesting() throws {
    let (book, s) = try structure(EPUBKit(files: [("a.xhtml", text("<div>", 30_000) + "字" + text("</i>", 100) + text("<p>", 2_000) + "尾")]))
    let html = try s.html(0, book)
    #expect(html.contains("字") && html.contains("尾"))
    #expect(html.components(separatedBy: "<div>").count <= 101)
    let deep = MarkupTree(Data((text("<a>", 50_000) + "x").utf8))
    #expect(deep.nodes.count == 50_001)
  }
}

@Suite("书自带的样式")
struct BookStyleTests {
  private func html(_ css: String, _ body: String) -> String {
    let m = BookMarkup(Data("<html><head><style>\(css)</style></head><body>\(body)</body></html>".utf8))
    let sheet = BookStyleSheet(m.sheets.compactMap { if case .text(let s) = $0 { s } else { nil } })
    return m.html(0..<m.tokens.count, .init(file: 0, path: "a.xhtml", image: { "verso-reader://app/book/1/" + $0 }, spine: { _ in nil }, style: sheet))
  }
  private let filler = "<p>" + String(repeating: "正文", count: 60) + "</p>"

  @Test("对齐、缩进、楷体、字号带过来；CSS 原文、class、style 不带")
  func basics() {
    let out = html(
      "@font-face{font-family:x;src:url(a.ttf)} /* 注 */ p{text-indent:2em} .c, .r{text-indent:0;text-align:center} .r{text-align:right} .kt{font-family:\"楷体\",serif;margin:1em 0 1em 2em} .n{font-size:.8em}",
      filler + "<p class=\"c\">图注</p><p class=\"r\">署名</p><p class=\"kt\">引文</p><p class=\"n\" style=\"color:#9D6F2F\">小字</p>")
    #expect(out.contains("<p data-verso-indent=\"1\">正文"))
    #expect(out.contains("<p data-verso-align=\"center\" data-verso-indent=\"0\">图注"))
    #expect(out.contains("<p data-verso-align=\"right\" data-verso-indent=\"0\">署名"))
    #expect(out.contains("<p data-verso-indent=\"1\" data-verso-inset=\"\" data-verso-font=\"kai\">引文"))
    #expect(out.contains("data-verso-size=\"80\" data-verso-color=\"9d6f2f\">小字"))
    #expect(!out.contains("class=") && !out.contains("style=") && !out.contains("url("))
  }

  @Test("正文多数用的字体、字号、颜色当作普通，不会整本变小变色")
  func usual() {
    let out = html("body{font-family:楷体;font-size:0.8em;color:#335577} .big{font-size:1.5em}", filler + "<p class=\"big\">大</p>")
    #expect(out.contains("<p>正文") && out.contains("<p data-verso-size=\"150\">大"))
  }

  @Test("粗体、斜体写在 span 上也认；隐藏的藏起来；套着的选择器和先后都对")
  func cascade() {
    let out = html(
      ".b{font-weight:bold} .no{display:none} div.q p{text-align:center} div > p.x{text-align:right} p.x{text-align:left} h2{font-size:3em;text-align:center}",
      filler + "<h2>题</h2><p>一<span class=\"b\">二</span><span>三</span></p><p class=\"no\">藏</p><div class=\"q\"><p>中</p></div><div><p class=\"x\">右</p></div>")
    #expect(out.contains("<h2 data-verso-align=\"center\">题"))
    #expect(out.contains("<p>一<span data-verso-bold=\"1\">二</span>三</p>"))
    #expect(out.contains("<p data-verso-hidden=\"\">藏"))
    #expect(out.contains("<p data-verso-align=\"center\">中") && out.contains("<p data-verso-align=\"right\">右"))
  }

  @Test("字里的小图留在行内，单独的图不动；图标里的注释标出来")
  func images() {
    let out = html("", "<p>庾<img src=\"a.png\"/>见王室多难</p><p><img src=\"b.png\" width=\"40%\"/></p><p>句末<img class=\"qqreader-footnote\" alt=\"这是一条注释\" src=\"n.png\"/></p><p><img src=\"c.png\"/><br/>图注</p>")
    #expect(out.contains("a.png\" data-verso-inline=\"2\">") && out.contains("b.png\" data-verso-width=\"40\">"))
    #expect(out.contains("data-verso-inline=\"1\" data-verso-note=\"\"") && out.contains("c.png\"><br>"))
  }

  @Test("图文环绕：块和图都认，太宽的不环绕，环绕的图不当字里的小图")
  func floats() {
    let out = html(
      ".l{float:left;width:40%;margin:0 1em 0 2em} .r{float:right} .big{float:left;width:90%} .cap{float:left} .c{clear:both}",
      filler + "<div class=\"l\"><img src=\"a.png\"/><p>图注</p></div><p><img class=\"r\" src=\"b.png\"/>正文</p><div class=\"big\">宽</div><p class=\"c\"><span class=\"cap\">首</span>字</p>")
    #expect(out.contains("<div data-verso-float=\"left\" data-verso-width=\"40\"><img"))
    #expect(out.contains("b.png\" data-verso-float=\"right\">正文"))
    #expect(out.contains("<div>宽") && out.contains("<p data-verso-clear=\"both\">首字"))
  }

  @Test("边框和底色：几种写法都认，白底、零宽不算，不往里传；整章的壳不画")
  func boxes() {
    let out = html(
      ".a{border:1px solid #FFD109;background:#eee url(x.png)} .b{border-top:.2em solid gray;border-bottom:0} .z{border:0;background:#fff} .n{border:currentColor none medium} .d{background-color:navy} .w{border-style:solid;border-width:0 0 0 3px;border-color:rgb(1,2,3)} .all{background:#fee}",
      filler + "<div class=\"a\"><p>框</p></div><p class=\"b\">线</p><p class=\"z\">白</p><p class=\"n\">无</p><h2 class=\"d\">深</h2><p class=\"w\">左</p>")
    #expect(out.contains("<div data-verso-fill=\"eeeeee\" data-verso-border=\"trbl\" data-verso-line=\"ffd109\"><p>框"))
    #expect(out.contains("<p data-verso-border=\"t\" data-verso-thick=\"\" data-verso-line=\"808080\">线") && out.contains("<p>白") && out.contains("<p>无"))
    #expect(out.contains("<h2 data-verso-fill=\"1f3a6d\" data-verso-deep=\"\">深") && out.contains("<p data-verso-border=\"l\" data-verso-thick=\"\" data-verso-line=\"010203\">左"))
    let long = "<p>" + String(repeating: "正文", count: 500) + "</p>"
    #expect(!html(".all{background:#fee}", "<div class=\"all\">" + long + "</div>").contains("fill"))
  }

  @Test("!important 盖过更具体的；inherit 不改字体；带空格的 rgb() 不影响边框")
  func details() {
    let out = html(
      ".c{text-align:center ! important} div.q p{text-align:right} .k{font-family:KaiTi} .k span{font-family:inherit;font-weight:bold} .l{border-left:4px solid rgb(200, 0, 0)}",
      filler + "<div class=\"q\"><p class=\"c\" style=\"text-align:left\">中</p></div><p class=\"k\">楷<span>体</span></p><p class=\"l\">线</p>")
    #expect(out.contains("<p data-verso-align=\"center\">中"))
    #expect(out.contains("<p data-verso-font=\"kai\">楷<span data-verso-bold=\"1\">体"))
    #expect(out.contains("data-verso-border=\"l\" data-verso-thick=\"\" data-verso-line=\"c80000\">线"))
  }

  @Test("一条规则写上百万个选择器、一段写上万个 class，也很快打开")
  func hostile() {
    let start = ContinuousClock.now
    let out = html(
      String(repeating: "p,", count: 900_000) + "p{" + String(repeating: "color:red;", count: 5_000) + "}",
      String(repeating: "<p>字</p>", count: 500) + "<p class=\"" + String(repeating: "a ", count: 20_000) + "\">完</p>")
    #expect(out.contains("完") && ContinuousClock.now - start < .seconds(15))
  }

  @Test("乱写的 CSS 不会出错，也不会把别的东西带进来")
  func broken() {
    let out = html("p{color:red;} } {{ .a{ text-align:center; } @media x { p { display:none } } p::before{content:'x'} .a", filler + "<p style=\"text-indent:expression(alert(1));font-size:9999em\">x</p>")
    #expect(!out.contains("expression") && !out.contains("hidden") && !out.contains("9999"))
  }
}
