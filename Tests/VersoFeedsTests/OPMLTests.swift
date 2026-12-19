// 移植初稿出自 Gemini，Claude 审查修改。
import Foundation
import Testing
@testable import VersoFeeds
import VersoModels

private struct NormalizedFeedEntry: Equatable, Sendable {
  var title: String
  var feedUrl: String
  var folder: String?
}

private struct NormalizedTreeSnapshot: Equatable, Sendable {
  var folders: [String]
  var feeds: [NormalizedFeedEntry]
}

@Suite("OPML 导入与导出")
struct OPMLTests {
  private func mountSampleOpmlRoutes(_ server: MockServer) {
    let rssXml = FeedsFixtures.read("sample-rss.xml")
    for url in [
      "https://alpha.example.com/rss.xml",
      "https://beta.example.com/atom.xml",
      "https://gamma.example.com/feed.json",
      "https://delta.example.com/podcast.xml",
      "https://top.example.com/feed",
    ] {
      server.route(url, MockResponse(rssXml, url: url))
    }
  }

  private func normalizeTree(_ env: TestEnv) async throws -> NormalizedTreeSnapshot {
    let tree = try await env.kit.feeds.tree()
    let folderNameById = Dictionary(uniqueKeysWithValues: tree.folders.map { ($0.id, $0.name) })
    let folders = tree.folders.map(\.name).sorted()
    let feeds = tree.feeds
      .map { f in
        NormalizedFeedEntry(
          title: f.title,
          feedUrl: f.feedUrl,
          folder: f.folderId.flatMap { folderNameById[$0] }
        )
      }
      .sorted { $0.feedUrl < $1.feedUrl }
    return NormalizedTreeSnapshot(folders: folders, feeds: feeds)
  }

  @Test("导入包含文件夹的 OPML、跳过已订阅源、推送进度，并在完成后触发全量刷新")
  func importOpmlSkipsExistingEmitsProgressAndRefreshes() async throws {
    let env = try TestEnv()
    mountSampleOpmlRoutes(env.server)

    _ = try await env.add("https://alpha.example.com/rss.xml", title: "Feed Alpha")

    let doneBefore = env.events.doneCount
    let summary = try await env.kit.opml.importXML(FeedsFixtures.read("sample.opml"))
    #expect(summary == OPMLImportResult(feeds: 4, folders: 3, skipped: 1))

    await env.events.wait { $0.opmlProgress.count >= 5 && $0.doneCount > doneBefore }

    let progress = env.events.opmlProgress.map { [$0.0, $0.1] }
    #expect(progress == [[1, 5], [2, 5], [3, 5], [4, 5], [5, 5]])

    let tree = try await env.kit.feeds.tree()
    #expect(tree.folders.map(\.name) == ["Tech", "AI", "Podcasts"])
    #expect(tree.feeds.count == 5)
    #expect(tree.feeds.allSatisfy { $0.lastError == nil })
    // 导入的源默认打开「总是抓取全文」（alpha 是事先以关闭状态添加的，不动）；导入这一轮不去抓历史文章的网页
    #expect(tree.feeds.filter { !$0.alwaysFullText }.map(\.title) == ["Feed Alpha"])
    var urls: [String] = []
    for item in try await env.list(.all) {
      if let url = try await env.kit.articles.get(item.id).url { urls.append(url) }
    }
    #expect(!urls.isEmpty)
    #expect(urls.allSatisfy { env.server.requestCount($0) == 0 })
  }

  @Test("OPML 导入支持取消对话框返回全 0，也支持 opml.cancel() 中途停止")
  func importZeroOutlinesAndMidwayCancellation() async throws {
    let emptyOpml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <opml version="2.0"><head><title>Empty</title></head><body></body></opml>
      """
    let emptyEnv = try TestEnv()
    let emptyResult = try await emptyEnv.kit.opml.importXML(emptyOpml)
    #expect(emptyResult == OPMLImportResult(feeds: 0, folders: 0, skipped: 0))

    let env = try TestEnv()
    let rssXml = FeedsFixtures.read("sample-rss.xml")
    let total = 200
    var outlines = ""
    for i in 1...total {
      let url = "https://cancel\(i).example.com/rss.xml"
      env.server.route(url) { _ in
        try await Task.sleep(for: .milliseconds(1))
        return MockResponse(rssXml, url: url)
      }
      outlines += #"<outline type="rss" text="Feed \#(i)" title="Feed \#(i)" xmlUrl="\#(url)" />"# + "\n"
    }
    let largeOpml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <opml version="2.0"><head><title>Cancel Test</title></head><body>\(outlines)</body></opml>
      """

    let stream = env.bus.stream()
    let importTask = Task {
      try await env.kit.opml.importXML(largeOpml)
    }

    for await event in stream {
      if case .opmlProgress(let done, _) = event, done >= 1 {
        importTask.cancel()
        break
      }
    }

    let err = try #require(
      await #expect(throws: VersoError.self) {
        try await importTask.value
      }
    )
    #expect(err.code == .cancelled)

    let tree = try await env.kit.feeds.tree()
    #expect(tree.feeds.count >= 1)
    #expect(tree.feeds.count < total)

    if !env.server.requests.isEmpty {
      await env.events.wait { $0.doneCount >= 1 }
    }
  }

  @Test("导出 OPML 后重新导入新库，文件夹与订阅源结构完全一致（AC-M3-02）")
  func exportAndReimportPreservesTreeStructure() async throws {
    let exportURL = FileManager.default.temporaryDirectory.appending(path: "verso-opml-\(UUID().uuidString).opml")
    defer { try? FileManager.default.removeItem(at: exportURL) }

    let srcEnv = try TestEnv()
    mountSampleOpmlRoutes(srcEnv.server)
    _ = try await srcEnv.kit.opml.importXML(FeedsFixtures.read("sample.opml"))
    await srcEnv.events.wait { $0.doneCount >= 1 }

    let exportedXml = try srcEnv.kit.opml.exportXML()
    #expect(!exportedXml.isEmpty)
    try await srcEnv.kit.opml.exportFile(to: exportURL)

    let dstEnv = try TestEnv()
    mountSampleOpmlRoutes(dstEnv.server)
    let reimported = try await dstEnv.kit.opml.importFile(exportURL)
    await dstEnv.events.wait { $0.doneCount >= 1 }

    #expect(reimported == OPMLImportResult(feeds: 5, folders: 3, skipped: 0))
    #expect(try await normalizeTree(dstEnv) == normalizeTree(srcEnv))
  }
}
