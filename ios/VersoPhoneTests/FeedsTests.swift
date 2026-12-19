// 订阅源页（M1）：树的数据映射（FeedsMapper）与 OPML 导入 → 订阅树 → 出错源标红的整条链路。
// 导入后的自动刷新只连 127.0.0.1:9（无人监听，立刻失败），不联网。
import Foundation
import Testing
import VersoFeeds
import VersoModels
import VersoStorage
@testable import VersoPhone

@MainActor
struct FeedsTests {
  private func feed(_ id: Int64, _ title: String, folder: Int64? = nil, unread: Int = 0, error: VersoError? = nil, fetched: EpochMillis? = nil) -> Feed {
    Feed(id: id, folderId: folder, title: title, feedUrl: "https://e.com/\(id)", siteUrl: nil, iconUrl: nil,
         alwaysFullText: false, lastFetchedAt: fetched, lastError: error, unread: unread)
  }

  private var tree: FeedTree {
    FeedTree(
      folders: [Folder(id: 1, name: "科技", sortOrder: 0, unread: 31), Folder(id: 2, name: "随笔", sortOrder: 1, unread: 5)],
      feeds: [
        feed(10, "Slow Signals", folder: 1, unread: 23, fetched: 1_000),
        feed(11, "Paper Trail", folder: 1, unread: 8, fetched: 3_000),
        feed(12, "Field Notes", folder: 2, unread: 5),
        feed(13, "Hacker Digest", unread: 75, fetched: 2_000),
        feed(14, "Old Blog", error: VersoError(.network, "页面不存在（404）")),
      ])
  }

  @Test func collapsedFoldersHideTheirFeeds() {
    let rows = FeedsMapper.rows(tree: tree, counts: nil, expanded: [], sort: .added)
    #expect(rows.map(\.id) == ["folder-1", "folder-2", "feed-13", "feed-14"])
    guard case .folder(let tech) = rows[0] else { Issue.record("第一行应是文件夹"); return }
    #expect(tech.unread == 31 && tech.feedCount == 2 && !tech.expanded)
  }

  @Test func expandedFolderListsChildrenIndented() {
    let rows = FeedsMapper.rows(tree: tree, counts: nil, expanded: [1], sort: .added)
    #expect(rows.map(\.id) == ["folder-1", "feed-10", "feed-11", "folder-2", "feed-13", "feed-14"])
    guard case .feed(let child) = rows[1], case .feed(let loose) = rows[4] else { Issue.record("行类型不对"); return }
    #expect(child.indented && !loose.indented)
  }

  @Test func countsOverrideTreeUnread() {
    let counts = Counts(unread: 9, starred: 0, byFeed: [13: 2], byFolder: [1: 4])
    let rows = FeedsMapper.rows(tree: tree, counts: counts, expanded: [], sort: .added)
    guard case .folder(let tech) = rows[0], case .feed(let hd) = rows[2] else { Issue.record("行类型不对"); return }
    #expect(tech.unread == 4 && hd.unread == 2)
  }

  @Test func errorFeedShowsReason() {
    let rows = FeedsMapper.rows(tree: tree, counts: nil, expanded: [], sort: .added)
    guard case .feed(let old) = rows[3] else { Issue.record("行类型不对"); return }
    #expect(old.errorMessage == "更新失败：页面不存在（404）")
  }

  @Test func sortByNameOnlyWithinFolder() {
    let rows = FeedsMapper.rows(tree: tree, counts: nil, expanded: [1], sort: .name)
    #expect(rows.map(\.id) == ["folder-1", "feed-11", "feed-10", "folder-2", "feed-13", "feed-14"])
    let read = FeedsMapper.rows(tree: tree, counts: nil, expanded: [1], sort: .mostRead, scores: [10: 5])
    #expect(read.map(\.id).prefix(3) == ["folder-1", "feed-10", "feed-11"])
  }

  @Test func lastUpdatedAndTexts() {
    #expect(FeedsMapper.lastUpdated(tree) == 3_000)
    #expect(PhoneTime.relative(0, now: 5 * 60_000) == "5 分钟前")
    #expect(FeedsMapper.importSummary(OPMLImportResult(feeds: 3, folders: 1, skipped: 2))
      == "导入了 3 个订阅源、1 个文件夹，跳过 2 个（已订阅或网址无效）。正在更新，失败的源会用红字标出。")
    #expect(FeedsMapper.importSummary(OPMLImportResult(feeds: 0, folders: 0, skipped: 1)) == "导入了 0 个订阅源，跳过 1 个（已订阅或网址无效）。")
    let fail = FeedFailure(feedId: 1, error: VersoError(.network, "x"))
    #expect(FeedsMapper.refreshSummary(RefreshSummary(added: 0, failed: []), manual: false) == nil)
    #expect(FeedsMapper.refreshSummary(RefreshSummary(added: 4, failed: [fail]), manual: true) == "新增 4 篇文章；1 个订阅源更新失败，已用红字标出")
  }

  @Test func importOPMLBuildsTreeAndMarksFailures() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "verso-phone-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let env = PhoneEnvironment(dataDir: dir, secrets: InMemorySecretStore())
    let kit = try #require(env.kit)
    let xml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <opml version="2.0"><head><title>t</title></head><body>
        <outline text="科技" title="科技">
          <outline type="rss" text="A" title="A" xmlUrl="http://127.0.0.1:9/a.xml"/>
          <outline type="rss" text="B" title="B" xmlUrl="http://127.0.0.1:9/b.xml"/>
        </outline>
        <outline type="rss" text="C" title="C" xmlUrl="http://127.0.0.1:9/c.xml"/>
        <outline type="rss" text="坏" title="坏" xmlUrl="not a url"/>
      </body></opml>
      """
    let events = env.events.stream()
    let result = try await kit.opml.importXML(xml)
    #expect(result == OPMLImportResult(feeds: 3, folders: 1, skipped: 1))

    // 导入后自动刷新全部：等 refreshDone，三个源都失败并带上原因
    for await e in events { if case .refreshDone = e { break } }
    let tree = try await kit.feeds.tree()
    let folderId = try #require(tree.folders.first?.id)
    let rows = FeedsMapper.rows(tree: tree, counts: nil, expanded: [folderId], sort: .added)
    #expect(rows.count == 4)
    #expect(rows.allSatisfy { if case .feed(let f) = $0 { f.errorMessage?.hasPrefix("更新失败：") == true } else { true } })

    // 再导一次同一份：全部跳过
    let again = try await kit.opml.importXML(xml)
    #expect(again == OPMLImportResult(feeds: 0, folders: 0, skipped: 4))
  }

  @Test func autoRefreshDelayClampsClockRollbackAndManualMode() {
    #expect(FeedsStore.autoRefreshDelaySeconds(intervalMin: 0, lastUpdated: 0, now: 60_000) == nil)
    #expect(FeedsStore.autoRefreshDelaySeconds(intervalMin: -10, lastUpdated: 0, now: 60_000) == nil)
    #expect(FeedsStore.autoRefreshDelaySeconds(intervalMin: 30, lastUpdated: nil, now: 1_000_000) == 2)
    // 系统时间回拨：now < lastUpdated 时等待时间不超过完整间隔
    #expect(FeedsStore.autoRefreshDelaySeconds(intervalMin: 30, lastUpdated: 10_000_000, now: 5_000_000) == 1800)
    #expect(FeedsStore.autoRefreshDelaySeconds(intervalMin: 30, lastUpdated: 0, now: 600_000) == 1200)
    #expect(FeedsStore.autoRefreshDelaySeconds(intervalMin: 30, lastUpdated: 0, now: 3_600_000) == 2)
  }

  @Test func dialogStateClearsTextAndDefersUnsubscribe() {
    let dialogs = FeedsDialogState()
    dialogs.startRename(.feed(1), current: "旧名称")
    #expect(dialogs.text == "旧名称")
    dialogs.startNewFolder(feedId: nil)
    #expect(dialogs.text == "")
    #expect(dialogs.newFolder?.feedId == nil)

    dialogs.pendingUnsubscribe = 42
    #expect(dialogs.confirmUnsubscribe == nil)
    dialogs.flushPendingUnsubscribe()
    #expect(dialogs.pendingUnsubscribe == nil)
    #expect(dialogs.confirmUnsubscribe == 42)

    dialogs.confirmUnsubscribe = nil
    dialogs.flushPendingUnsubscribe()
    #expect(dialogs.confirmUnsubscribe == nil)
  }

  @Test func expandedFoldersSurviveRelaunch() {
    let id: Int64 = 987_654_321
    let store = FeedsStore()
    store.toggle(id)
    #expect(FeedsStore().expanded.contains(id))
    store.toggle(id)
    #expect(!FeedsStore().expanded.contains(id))
  }

  @Test func checkApiKeyWorksBeforeObserve() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "verso-phone-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let env = PhoneEnvironment(dataDir: dir, secrets: InMemorySecretStore())
    let store = FeedsStore()
    #expect(store.apiKeyConfigured)
    await store.checkApiKey(env)
    #expect(!store.apiKeyConfigured)
  }

  @Test func observeReusesSchedulerRestartsAfterPopAndStopsOnManualInterval() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "verso-phone-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let env = PhoneEnvironment(dataDir: dir, secrets: InMemorySecretStore())
    let settings = try #require(env.settings)

    let probe = SleepProbe()
    var created = 0
    let store = FeedsStore(makeScheduler: { refresh in
      created += 1
      return RefreshScheduler(sleep: { try await probe.sleep($0) }, refresh: refresh)
    })

    let first = Task { await store.observe(env) }
    try await yieldUntil {
      guard store.treeLoaded else { return false }
      return await probe.sleepCount >= 1
    }
    #expect(created == 1)

    // 模拟导航 push：取消 .task，定时刷新不停（进子页面阅读时也要按间隔刷新）
    first.cancel()
    await first.value
    await store.flushScheduler()
    #expect(await probe.cancellations == 0)

    // 模拟 pop 回来：复用同一个 scheduler，且 treeLoaded 已为 true 仍重新排一次定时刷新
    let second = Task { await store.observe(env) }
    try await yieldUntil { await probe.sleepCount >= 2 }
    #expect(created == 1)

    // 切到「只手动刷新」：停掉定时器，不再开启新的等待
    let cancelsBeforeManual = await probe.cancellations
    let countBeforeManual = await probe.sleepCount
    _ = try await settings.update { $0.refreshIntervalMin = 0 }
    try await yieldUntil { store.settings.refreshIntervalMin == 0 }
    await store.flushScheduler()
    try await yieldUntil { await probe.cancellations > cancelsBeforeManual }
    #expect(await probe.sleepCount == countBeforeManual)

    second.cancel()
    await second.value
    await store.flushScheduler()
  }

  @Test func refreshAllResetsRefreshingWhenObserveStoppedAndPopulatesFeedsById() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "verso-phone-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let env = PhoneEnvironment(dataDir: dir, secrets: InMemorySecretStore())
    let kit = try #require(env.kit)
    let added = try await kit.feeds.add(AddFeedInput(feedUrl: "http://127.0.0.1:9/a.xml", title: "测试源", folderId: nil, alwaysFullText: false))

    let probe = SleepProbe()
    let store = FeedsStore(makeScheduler: { refresh in
      RefreshScheduler(sleep: { try await probe.sleep($0) }, refresh: refresh)
    })

    let task = Task { await store.observe(env) }
    try await yieldUntil { store.feedsById[added.id]?.title == "测试源" }
    task.cancel()
    await task.value
    await store.flushScheduler()

    // 事件监听已停止时触发下拉刷新，refreshAll 返回后 refreshing 必须复位，不会永久卡死
    await store.refreshAll()
    #expect(store.refreshing == nil)
  }

  private func yieldUntil(limit: Int = 500, _ condition: () async -> Bool) async throws {
    for _ in 0..<limit {
      if await condition() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("等待条件超时")
  }
}

private actor SleepProbe {
  private var delays: [Duration] = []
  private(set) var cancellations = 0
  private var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]

  var sleepCount: Int { delays.count }

  func sleep(_ duration: Duration) async throws {
    delays.append(duration)
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
        if Task.isCancelled {
          cont.resume(throwing: CancellationError())
        } else {
          waiters[id] = cont
        }
      }
    } onCancel: {
      Task { await self.cancel(id) }
    }
  }

  private func cancel(_ id: UUID) {
    cancellations += 1
    waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
  }
}
