// OPMLCodec 单元测试（初稿出自 Gemini）。
import Foundation
import Testing
import VersoFeeds
import VersoModels

@Suite("OPMLCodec")
struct OPMLCodecTests {
  private func loadSampleOPML(filePath: StaticString = #filePath) throws -> String {
    var dir = "\(filePath)"
    for _ in 0..<4 {
      if let slash = dir.lastIndex(of: "/") {
        dir = slash == dir.startIndex ? "/" : String(dir[..<slash])
      }
    }
    let fixturePath = "\(dir)/tests/fixtures/feeds/sample.opml"
    return try String(contentsOfFile: fixturePath, encoding: .utf8)
  }

  @Test("解析 sample.opml 保持文档顺序与目录归属")
  func parsesSampleFixture() throws {
    let xml = try loadSampleOPML()
    let entries = try OPMLCodec.parse(xml)
    #expect(
      entries == [
        OPMLFeedEntry(
          folderName: "Tech",
          title: "Feed Alpha",
          feedUrl: "https://alpha.example.com/rss.xml",
          siteUrl: "https://alpha.example.com/"
        ),
        OPMLFeedEntry(
          folderName: "Tech",
          title: "Feed Beta",
          feedUrl: "https://beta.example.com/atom.xml",
          siteUrl: "https://beta.example.com/"
        ),
        OPMLFeedEntry(
          folderName: "AI",
          title: "Feed Gamma",
          feedUrl: "https://gamma.example.com/feed.json",
          siteUrl: "https://gamma.example.com/"
        ),
        OPMLFeedEntry(
          folderName: "Podcasts",
          title: "Feed Delta",
          feedUrl: "https://delta.example.com/podcast.xml",
          siteUrl: "https://delta.example.com/"
        ),
        OPMLFeedEntry(
          folderName: nil,
          title: "Top Level Feed",
          feedUrl: "https://top.example.com/feed",
          siteUrl: "https://top.example.com/"
        ),
      ]
    )
  }

  @Test("多层嵌套文件夹拍平为最外层目录")
  func flattensNestedFolders() throws {
    let xml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <opml version="2.0">
        <body>
          <outline text="Tech" title="Tech">
            <outline text="Swift">
              <outline text="Compiler">
                <outline title="Swift Blog" xmlUrl="https://swift.org/atom.xml" htmlUrl="https://swift.org/" />
              </outline>
            </outline>
            <outline title="Direct Tech" xmlUrl="https://tech.example.com/rss" />
          </outline>
        </body>
      </opml>
      """
    let entries = try OPMLCodec.parse(xml)
    #expect(
      entries == [
        OPMLFeedEntry(
          folderName: "Tech",
          title: "Swift Blog",
          feedUrl: "https://swift.org/atom.xml",
          siteUrl: "https://swift.org/"
        ),
        OPMLFeedEntry(
          folderName: "Tech",
          title: "Direct Tech",
          feedUrl: "https://tech.example.com/rss",
          siteUrl: nil
        ),
      ]
    )
  }

  @Test("属性名大小写不敏感且精确非空属性优先")
  func handlesCaseInsensitiveAttributes() throws {
    let xml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <opml version="2.0">
        <body>
          <outline TEXT="  Folder A  ">
            <outline TITLE="  Feed One  " XMLURL=" https://one.example.com/rss " HTMLURL="https://one.example.com/" />
            <outline title="   " TITLE="Fallback Case Title" xmlUrl="https://two.example.com/rss" />
          </outline>
        </body>
      </opml>
      """
    let entries = try OPMLCodec.parse(xml)
    #expect(
      entries == [
        OPMLFeedEntry(
          folderName: "Folder A",
          title: "Feed One",
          feedUrl: "https://one.example.com/rss",
          siteUrl: "https://one.example.com/"
        ),
        OPMLFeedEntry(
          folderName: "Folder A",
          title: "Fallback Case Title",
          feedUrl: "https://two.example.com/rss",
          siteUrl: nil
        ),
      ]
    )
  }

  @Test("标题按 title → text → xmlUrl 顺序回退，htmlUrl 相对 xmlUrl 解析")
  func titleFallbacksAndRelativeHtmlUrl() throws {
    let xml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <opml version="2.0">
        <body>
          <outline title="Preferred Title" text="Ignored Text" xmlUrl="https://a.example.com/sub/feed.xml" htmlUrl="/home" />
          <outline title="   " text="From Text" xmlUrl="https://b.example.com/dir/rss.xml" htmlUrl="../about" />
          <outline xmlUrl="https://c.example.com/feed.xml" />
        </body>
      </opml>
      """
    let entries = try OPMLCodec.parse(xml)
    #expect(
      entries == [
        OPMLFeedEntry(
          folderName: nil,
          title: "Preferred Title",
          feedUrl: "https://a.example.com/sub/feed.xml",
          siteUrl: "https://a.example.com/home"
        ),
        OPMLFeedEntry(
          folderName: nil,
          title: "From Text",
          feedUrl: "https://b.example.com/dir/rss.xml",
          siteUrl: "https://b.example.com/about"
        ),
        OPMLFeedEntry(
          folderName: nil,
          title: "https://c.example.com/feed.xml",
          feedUrl: "https://c.example.com/feed.xml",
          siteUrl: nil
        ),
      ]
    )
  }

  @Test("缺少 body 或空 body 返回空数组")
  func missingOrEmptyBodyReturnsEmpty() throws {
    let noBody =
      #"<?xml version="1.0" encoding="UTF-8"?><opml version="2.0"><head><title>x</title></head></opml>"#
    let emptyBody = #"<?xml version="1.0" encoding="UTF-8"?><opml version="2.0"><body /></opml>"#
    #expect(try OPMLCodec.parse(noBody).isEmpty)
    #expect(try OPMLCodec.parse(emptyBody).isEmpty)
  }

  @Test("非法 XML 抛出 VALIDATION 错误")
  func invalidXmlThrowsValidation() {
    let err = #expect(throws: VersoError.self) {
      try OPMLCodec.parse("<opml><body><outline></body></opml>")
    }
    #expect(err?.code == .validation)
    #expect(err?.message == "OPML 文件格式无效，无法解析。")
    #expect(err?.detail?.isEmpty == false)
  }

  @Test("根节点不是 opml 抛出 VALIDATION 错误")
  func nonOpmlRootThrowsValidation() {
    let err = #expect(throws: VersoError.self) {
      try OPMLCodec.parse(
        #"<?xml version="1.0" encoding="UTF-8"?><rss version="2.0"><channel /></rss>"#
      )
    }
    #expect(err?.code == .validation)
    #expect(err?.message == "不是有效的 OPML 文件。")
  }

  @Test("序列化输出完整 OPML：转义特殊字符、省略空目录、未分类排在目录之后")
  func serializesExactOpmlTree() throws {
    let folders = [
      OPMLFolderRow(id: 1, name: #"News & <Tech> "Daily" '25"#),
      OPMLFolderRow(id: 2, name: "Empty Folder"),
      OPMLFolderRow(id: 3, name: "Design"),
    ]
    let feeds = [
      OPMLFeedRow(
        folderId: nil,
        title: "Root <Feed>",
        feedUrl: "https://root.example.com/rss?a=1&b=2",
        siteUrl: nil
      ),
      OPMLFeedRow(
        folderId: 1,
        title: #"A & B "Quote" 'Single' <Tag>"#,
        feedUrl: "https://news.example.com/feed.xml?x=1&y=2",
        siteUrl: "https://news.example.com/?ref='home'"
      ),
      OPMLFeedRow(
        folderId: 3,
        title: "Design Weekly",
        feedUrl: "https://design.example.com/atom.xml",
        siteUrl: "https://design.example.com/"
      ),
    ]

    let xml = OPMLCodec.serialize(folders: folders, feeds: feeds, now: 1_764_000_000_000)
    let expected = """
      <?xml version="1.0" encoding="UTF-8"?>
      <opml version="2.0">
        <head>
          <title>Verso 订阅</title>
          <dateCreated>Mon, 24 Nov 2025 16:00:00 GMT</dateCreated>
        </head>
        <body>
          <outline text="News &amp; &lt;Tech&gt; &quot;Daily&quot; &apos;25" title="News &amp; &lt;Tech&gt; &quot;Daily&quot; &apos;25">
            <outline type="rss" text="A &amp; B &quot;Quote&quot; &apos;Single&apos; &lt;Tag&gt;" title="A &amp; B &quot;Quote&quot; &apos;Single&apos; &lt;Tag&gt;" xmlUrl="https://news.example.com/feed.xml?x=1&amp;y=2" htmlUrl="https://news.example.com/?ref=&apos;home&apos;" />
          </outline>
          <outline text="Design" title="Design">
            <outline type="rss" text="Design Weekly" title="Design Weekly" xmlUrl="https://design.example.com/atom.xml" htmlUrl="https://design.example.com/" />
          </outline>
          <outline type="rss" text="Root &lt;Feed&gt;" title="Root &lt;Feed&gt;" xmlUrl="https://root.example.com/rss?a=1&amp;b=2" />
        </body>
      </opml>

      """
    #expect(xml == expected)

    let reparsed = try OPMLCodec.parse(xml)
    #expect(
      reparsed == [
        OPMLFeedEntry(
          folderName: #"News & <Tech> "Daily" '25"#,
          title: #"A & B "Quote" 'Single' <Tag>"#,
          feedUrl: "https://news.example.com/feed.xml?x=1&y=2",
          // htmlUrl 经 WHATWG URL 规范化：查询串里的 ' 编码成 %27（与 Node 相同）
          siteUrl: "https://news.example.com/?ref=%27home%27"
        ),
        OPMLFeedEntry(
          folderName: "Design",
          title: "Design Weekly",
          feedUrl: "https://design.example.com/atom.xml",
          siteUrl: "https://design.example.com/"
        ),
        OPMLFeedEntry(
          folderName: nil,
          title: "Root <Feed>",
          feedUrl: "https://root.example.com/rss?a=1&b=2",
          siteUrl: nil
        ),
      ]
    )
  }

  struct ExportInput: Decodable {
    struct Folder: Decodable { var id: Int64; var name: String }
    struct Feed: Decodable { var folder_id: Int64?; var title: String; var feed_url: String; var site_url: String? }
    var folders: [Folder]
    var feeds: [Feed]
    var now: Int64
  }

  @Test("S1-18：导出与 TS 版 serializeOpmlXml 逐字节相同（Golden/opml/export.opml）；再导入与 TS 版解析结果相同")
  func exportMatchesGolden() throws {
    let dir = FeedsFixtures.golden.appending(path: "opml")
    let input = try JSONDecoder().decode(ExportInput.self, from: Data(contentsOf: dir.appending(path: "export-input.json")))
    let xml = OPMLCodec.serialize(
      folders: input.folders.map { OPMLFolderRow(id: $0.id, name: $0.name) },
      feeds: input.feeds.map { OPMLFeedRow(folderId: $0.folder_id, title: $0.title, feedUrl: $0.feed_url, siteUrl: $0.site_url) },
      now: input.now)
    #expect(xml == (try String(contentsOf: dir.appending(path: "export.opml"), encoding: .utf8)))

    struct Parsed: Decodable {
      struct E: Decodable { var folderName: String?; var title: String; var feedUrl: String; var siteUrl: String? }
      var output: [E]
    }
    for (file, source) in [("parse-export.json", xml), ("parse-sample.json", FeedsFixtures.read("sample.opml"))] {
      let expected = try JSONDecoder().decode(Parsed.self, from: Data(contentsOf: dir.appending(path: file))).output
      let got = try OPMLCodec.parse(source)
      #expect(got == expected.map { OPMLFeedEntry(folderName: $0.folderName, title: $0.title, feedUrl: $0.feedUrl, siteUrl: $0.siteUrl) }, "\(file)")
    }
  }
}
