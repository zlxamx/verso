// tests/settings.test.ts「每个接口都有处理函数」的原生对应：契约 §2 的每个服务协议都有实现（编译期保证），装配后能调用。
import Foundation
import Testing
@testable import VersoFeeds
import VersoModels
import VersoStorage

@Suite("服务契约")
struct ServiceContractTests {
  @Test("每个接口都有处理函数：FeedService / FolderService / ArticleService / CountsService / OPMLService / SettingsService 都有实现并可调用")
  func everyServiceImplemented() async throws {
    let env = try TestEnv()
    let feeds: any FeedService = env.kit.feeds
    let folders: any FolderService = env.kit.folders
    let articles: any ArticleService = env.kit.articles
    let counts: any CountsService = env.kit.counts
    let opml: any OPMLService = env.kit.opml
    let settings: any SettingsService = LiveSettingsService(env.db, secrets: InMemorySecretStore())
    #expect(try await feeds.tree() == FeedTree(folders: [], feeds: []))
    #expect(try await folders.create("A").name == "A")
    #expect(try await articles.list(ListQuery(scope: .all, unreadOnly: false)).items.isEmpty)
    #expect(try await counts.get().unread == 0)
    #expect(try await settings.get().1 == ApiKeyStatus(configured: false, masked: nil))
    let url = FileManager.default.temporaryDirectory.appending(path: "verso-\(UUID().uuidString).opml")
    defer { try? FileManager.default.removeItem(at: url) }
    try await opml.exportFile(to: url)
    #expect(try String(contentsOf: url, encoding: .utf8).contains("<opml version=\"2.0\">"))
    #expect(await feeds.refresh(.all) == RefreshSummary(added: 0, failed: []))
  }
}

@Suite("订阅源修改")
struct FeedUpdateTests {
  @Test("更新订阅源（标题、文件夹、总是抓全文）并删除订阅源；移出文件夹用 .some(nil)；非法输入 → VALIDATION")
  func updateAndRemove() async throws {
    let server = MockServer()
    server.route("https://c.example.com/rss.xml", MockResponse(FeedsFixtures.read("sample-rss.xml"), headers: ["content-type": "application/rss+xml"]))
    let env = try TestEnv(server)
    let folder = try await env.kit.folders.create("Daily News")
    let feed = try await env.add("https://c.example.com/rss.xml", title: "Feed C")
    let updated = try await env.kit.feeds.update(feed.id, FeedPatch(title: " Renamed C ", folderId: .some(folder.id), alwaysFullText: true))
    #expect(updated.title == "Renamed C" && updated.folderId == folder.id && updated.alwaysFullText)
    // 只改一项时其他项不变
    let moved = try await env.kit.feeds.update(feed.id, FeedPatch(folderId: .some(nil)))
    #expect(moved.folderId == nil && moved.title == "Renamed C" && moved.alwaysFullText)
    await #expect(throws: VersoError(.validation, "订阅名称不能为空。")) { try await env.kit.feeds.update(feed.id, FeedPatch(title: "  ")) }
    await #expect(throws: VersoError(.validation, "所选文件夹不存在。", detail: "folderId=999")) {
      try await env.kit.feeds.update(feed.id, FeedPatch(folderId: .some(999)))
    }
    #expect(try await env.kit.counts.get().unread == 3)
    try await env.kit.feeds.remove(feed.id)
    #expect(try await env.kit.counts.get().unread == 0)
    #expect(try await env.list(.feed(feed.id)).isEmpty)
  }
}
