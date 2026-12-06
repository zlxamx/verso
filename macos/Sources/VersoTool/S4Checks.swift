// S4 的副本库验证（只允许 macos/.local/ 下的副本，真实联网）：
//   s4-fulltext <副本>  —— S4-03：发现 selfh.st 时 summaryOnly = true（默认勾「总是抓取全文」），添加后新文章是全文；
//                         S4-04：Nature 付费文章抓全文 → FULLTEXT_FAILED（文案含「在浏览器中打开」）；
//                         抓全文后已翻译文章降为 partial（S3 的建议）
//   s4-opml <副本> <空库路径> —— S4-01：从副本导出 OPML → 导入空库：结构一致、进度事件；再导入一次中途取消：CANCELLED、已导入的保留
import Foundation
import GRDB
import VersoFeeds
import VersoModels
import VersoStorage

enum S4Checks {
  static func kit(_ db: LibraryDatabase, _ bus: LocalEventBus = LocalEventBus()) throws -> FeedsKit {
    FeedsKit(db: db, http: URLSessionHTTPClient(), worker: try makeWorker(), events: bus)
  }

  static func fullText(_ path: String) async throws {
    S1Checks.requireCopy(path)
    let db = try LibraryDatabase.open(path: path)
    let k = try kit(db)

    // S4-03
    let cands = try await k.feeds.discover("https://selfh.st")
    for c in cands { print("selfh.st 候选：\(c.feedUrl) 「\(c.title)」\(c.itemCount) 篇，summaryOnly=\(c.summaryOnly)，已订阅=\(c.alreadySubscribedFeedId.map(String.init) ?? "否")") }
    guard let c = cands.first else { fail("selfh.st 没有找到订阅源") }
    let feed: Feed
    if let id = c.alreadySubscribedFeedId {
      feed = try await k.feeds.tree().feeds.first { $0.id == id }!
    } else {
      feed = try await k.feeds.add(AddFeedInput(feedUrl: c.feedUrl, title: c.title, folderId: nil, alwaysFullText: c.summaryOnly))
    }
    let stats = try await db.writer.read { db in
      try Row.fetchAll(db, sql: "SELECT is_full_text, word_count FROM articles WHERE feed_id = ?", arguments: [feed.id])
        .map { (($0["is_full_text"] as Int64? ?? 0) == 1, $0["word_count"] as Int? ?? 0) }
    }
    let full = stats.filter(\.0)
    print("selfh.st 添加后：alwaysFullText=\(feed.alwaysFullText)，文章 \(stats.count) 篇，全文 \(full.count) 篇，全文平均 \(full.isEmpty ? 0 : full.map(\.1).reduce(0, +) / full.count) 词；摘要篇平均 \(stats.isEmpty ? 0 : stats.map(\.1).reduce(0, +) / stats.count) 词")

    // S4-04：Nature 的订阅源里挑文章抓全文
    // 默认用 Nature 研究论文的订阅源（多数要付费）；直接添加，不经过 discover（discover 会回到站点主订阅）
    let natureURL = ProcessInfo.processInfo.environment["NATURE_FEED"] ?? "https://www.nature.com/nature/research-articles.rss"
    let nfeed: Feed
    do throws(VersoError) {
      nfeed = try await k.feeds.add(AddFeedInput(feedUrl: natureURL, title: "Nature research", folderId: nil, alwaysFullText: false))
    } catch where error.code == .duplicate {
      nfeed = try await k.feeds.tree().feeds.first { $0.feedUrl == natureURL }!
    }
    let ids = try await db.writer.read { try Int64.fetchAll($0, sql: "SELECT id FROM articles WHERE feed_id = ? ORDER BY (url LIKE '%/s41586-%') DESC, published_at DESC LIMIT 8", arguments: [nfeed.id]) }
    var failed = 0, ok = 0
    for id in ids {
      let a = try await k.articles.get(id)
      do throws(VersoError) {
        let r = try await k.articles.fetchFullText(id)
        ok += 1
        print("Nature 全文成功（可能是开放获取）：\(a.item.title.prefix(50)) \(r.wordCount) 词")
      } catch {
        failed += 1
        print("Nature 全文失败：\(a.item.title.prefix(50)) → \(error.code.rawValue)「\(error.message)」(\(error.detail ?? ""))")
      }
    }
    print("Nature：\(ids.count) 篇里失败 \(failed)、成功 \(ok)")

    // 抓全文后已翻译文章降为 partial
    if let tid = try await db.writer.read({ try Int64.fetchOne($0, sql: "SELECT id FROM articles WHERE translation_state = 'done' AND url LIKE 'http%' ORDER BY published_at DESC LIMIT 1") }) {
      do throws(VersoError) {
        _ = try await k.articles.fetchFullText(tid)
        let st = try? await db.writer.read { try String.fetchOne($0, sql: "SELECT translation_state FROM articles WHERE id = ?", arguments: [tid]) }
        print("已翻译文章 \(tid) 抓全文成功后 translation_state = \((st ?? nil) ?? "?")（期望 partial）")
      } catch {
        print("已翻译文章 \(tid) 抓全文失败（\(error.message)），状态不变")
      }
    }
  }

  static func opml(_ src: String, _ empty: String) async throws {
    S1Checks.requireCopy(src)
    S1Checks.requireCopy(empty)
    let fm = FileManager.default
    for suffix in ["", "-wal", "-shm"] { try? fm.removeItem(atPath: empty + suffix) }
    let source = try kit(try LibraryDatabase.open(path: src))
    let out = URL(filePath: empty).deletingLastPathComponent().appending(path: "s4-export.opml")
    try await source.opml.exportFile(to: out)
    let srcTree = try await source.feeds.tree()
    let withFeeds = Set(srcTree.feeds.compactMap(\.folderId))
    print("导出：\(out.path)，源库 \(srcTree.feeds.count) 个订阅、\(srcTree.folders.count) 个文件夹（有订阅的 \(withFeeds.count) 个）")

    let db = try LibraryDatabase.open(path: empty)
    let bus = LocalEventBus()
    let k = try kit(db, bus)
    let events = bus.stream()
    let progress = Task { () -> [(Int, Int)] in
      var seen: [(Int, Int)] = []
      for await e in events { if case .opmlProgress(let d, let t) = e { seen.append((d, t)) } }
      return seen
    }
    let r = try await k.opml.importFile(out)
    try await Task.sleep(for: .milliseconds(200))
    progress.cancel()
    let seen = await progress.value
    let tree = try await k.feeds.tree()
    func shape(_ t: FeedTree) -> [String] {
      let names = Dictionary(uniqueKeysWithValues: t.folders.map { ($0.id, $0.name) })
      return t.feeds.map { "\($0.folderId.flatMap { names[$0] } ?? "-") / \($0.feedUrl)" }.sorted()
    }
    print("导入空库：\(r.feeds) 个订阅、\(r.folders) 个文件夹、跳过 \(r.skipped)；进度事件 \(seen.count) 个，最后 \(seen.last.map { "\($0.0)/\($0.1)" } ?? "-")")
    print("结构与源库一致（文件夹/订阅地址）：\(shape(tree) == shape(srcTree))")

    // 取消：新空库，收到第 3 个进度事件后取消
    for suffix in ["", "-wal", "-shm"] { try? fm.removeItem(atPath: empty + suffix) }
    let db2 = try LibraryDatabase.open(path: empty)
    let bus2 = LocalEventBus()
    let k2 = try kit(db2, bus2)
    let events2 = bus2.stream()
    let job = Task { () -> Result<OPMLImportResult, VersoError> in
      do throws(VersoError) { return .success(try await k2.opml.importFile(out)) } catch { return .failure(error) }
    }
    var n = 0
    for await e in events2 {
      if case .opmlProgress = e { n += 1 }
      if n == 3 { job.cancel(); break }
    }
    let result = await job.value
    let kept = try await k2.feeds.tree().feeds.count
    switch result {
    case .success(let r): print("取消测试：没来得及取消，导入完成 \(r.feeds) 个")
    case .failure(let e): print("取消测试：\(e.code.rawValue)「\(e.message)」，已导入保留 \(kept) 个订阅（\(e.detail ?? "")）")
    }
  }
}
