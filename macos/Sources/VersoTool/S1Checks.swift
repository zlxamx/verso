// S1 的副本库验证（只允许 macos/.local/ 下的副本）：
//   open-db  —— S1-02：原生版打开 v2 老库并读写一次（之后由 Scripts/electron-open-check.mjs 用 Electron 版的代码再打开读写）
//   refresh  —— S1-07：用原生版在副本上刷新全部订阅，统计新增文章里与旧文章重复的数量（同一源里网址相同，或标题 + 发布时间相同）
import Foundation
import GRDB
import VersoDOM
import VersoFeeds
import VersoModels
import VersoStorage

enum S1Checks {
  static func requireCopy(_ path: String) {
    guard path.contains("/.local/") || path.hasPrefix(".local/") else { fail("只允许 macos/.local/ 下的副本：\(path)") }
  }

  static func openDB(_ path: String) async throws {
    requireCopy(path)
    let before = try schemaDump(path)
    let db = try LibraryDatabase.open(path: path)
    let after = try schemaDump(path)
    print("user_version：\(try db.userVersion())；表结构\(before == after ? "未改动" : "有变化！")")
    let settings = LiveSettingsService(db, secrets: InMemorySecretStore())
    let cur = try settings.settings()
    let p = cur.price
    let dump: [(String, String)] = [
      ("baseUrl", cur.baseUrl), ("model", cur.model), ("translationStyle", cur.translationStyle.rawValue),
      ("translationQuoteStyle", "\(cur.translationQuoteStyle)"), ("showTokenEstimate", "\(cur.showTokenEstimate)"),
      ("autoTranslateTitles", "\(cur.autoTranslateTitles)"), ("listTitleMode", cur.listTitleMode.rawValue),
      ("refreshIntervalMin", "\(cur.refreshIntervalMin)"), ("theme", cur.theme.rawValue), ("accentColor", cur.accentColor.rawValue),
      ("readerFont", cur.readerFont.rawValue), ("readerFontSize", "\(cur.readerFontSize)"), ("readerLineHeight", cur.readerLineHeight.rawValue),
      ("sidebarShowUnreadCount", "\(cur.sidebarShowUnreadCount)"), ("hideReadFeeds", "\(cur.hideReadFeeds)"), ("showDockBadge", "\(cur.showDockBadge)"),
      ("launchAtLogin", "\(cur.launchAtLogin)"), ("reduceMotion", "\(cur.reduceMotion)"),
      ("price", [p.inputPerM, p.outputPerM, p.offPeakInputPerM, p.offPeakOutputPerM].map { $0.map { String(format: "%g", $0) } ?? "null" }.joined(separator: "/")),
    ]
    for (k, v) in dump { print("setting \(k)=\(v)") }
    let s = try await settings.update { $0.reduceMotion.toggle() }
    _ = try await settings.update { $0.reduceMotion = !s.reduceMotion }
    let tree = try await LiveCountsService(db).get()
    print("原生版读写完成：未读 \(tree.unread)，星标 \(tree.starred)，订阅源 \(tree.byFeed.count) 个；设置 reduceMotion 来回改了一次")
  }

  static func schemaDump(_ path: String) throws -> [String] {
    let q = try DatabaseQueue(path: path, configuration: { var c = Configuration(); c.readonly = true; return c }())
    return try q.read { try String.fetchAll($0, sql: "SELECT type || ' ' || name || ' ' || IFNULL(sql, '') FROM sqlite_master ORDER BY type, name") }
  }

  static func refresh(_ path: String) async throws {
    requireCopy(path)
    let db = try LibraryDatabase.open(path: path)
    let maxBefore = try await db.writer.read { try Int64.fetchOne($0, sql: "SELECT IFNULL(MAX(id), 0) FROM articles") ?? 0 }
    let countBefore = try await db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM articles") ?? 0 }
    let bus = LocalEventBus()
    let kit = FeedsKit(db: db, http: URLSessionHTTPClient(), worker: try makeWorker(), events: bus)
    let start = ContinuousClock.now
    let summary = await kit.feeds.refresh(.all)
    print(String(format: "刷新完成：%.1f 秒，新增 %d 篇，失败 %d 个源", elapsedMs(since: start) / 1000, summary.added, summary.failed.count))
    for f in summary.failed { print("  源 \(f.feedId)：\(f.error.code.rawValue) \(f.error.message) \(f.error.detail ?? "")") }
    let (dupUrl, dupTitle, samples) = try await db.writer.read { db -> (Int, Int, [String]) in
      let byUrl = try Row.fetchAll(
        db,
        sql: """
          SELECT n.id, n.title, n.url, n.guid, o.guid AS old_guid FROM articles n JOIN articles o
            ON o.feed_id = n.feed_id AND o.url = n.url AND o.id <= ?
          WHERE n.id > ? AND n.url IS NOT NULL
          """, arguments: [maxBefore, maxBefore])
      let byTitle = try Int.fetchOne(
        db,
        sql: """
          SELECT COUNT(DISTINCT n.id) FROM articles n JOIN articles o
            ON o.feed_id = n.feed_id AND o.title = n.title AND o.published_at = n.published_at AND o.id <= ?
          WHERE n.id > ?
          """, arguments: [maxBefore, maxBefore]) ?? 0
      let s = byUrl.prefix(10).map { "  \($0["title"] as String) | 新 guid=\($0["guid"] as String) | 旧 guid=\($0["old_guid"] as String)" }
      return (Set(byUrl.map { $0["id"] as Int64 }).count, byTitle, s)
    }
    let countAfter = try await db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM articles") ?? 0 }
    print("文章数：\(countBefore) → \(countAfter)（播客清理会删掉超出 50 集的旧节目）")
    print("新增文章里与旧文章重复：网址相同 \(dupUrl) 篇，标题 + 发布时间相同 \(dupTitle) 篇")
    samples.forEach { print($0) }
  }
}

/// S1-06 真实数据补充：把副本库里每个订阅源抓一次存到目录（body + 元数据），再用 Swift 解析，输出 JSON 给 compare-parse.mjs 和 TS 版比对
enum ParseCorpus {
  struct Meta: Codable { var feedUrl: String; var finalUrl: String; var contentType: String?; var status: Int }

  static func fetch(_ dbPath: String, _ dir: String) async throws {
    S1Checks.requireCopy(dbPath)
    S1Checks.requireCopy(dir)
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let rows = try FeedRepository(try LibraryDatabase.openReadOnly(path: dbPath)).allRows()
    let http = URLSessionHTTPClient()
    for (i, row) in rows.enumerated() {
      do {
        let res = try await http.get(row.feedUrl, HTTPRequestOptions(accept: RefreshCoordinator.feedAccept))
        try res.body.write(toFile: "\(dir)/\(i).body", atomically: true, encoding: .utf8)
        let meta = Meta(feedUrl: row.feedUrl, finalUrl: res.url, contentType: res.header("content-type"), status: res.status)
        try JSONEncoder().encode(meta).write(to: URL(filePath: "\(dir)/\(i).meta.json"))
        print("\(i) \(res.status) \(res.body.utf8.count) 字节 \(row.feedUrl)")
      } catch {
        print("\(i) 抓取失败 \(row.feedUrl)：\(error)")
      }
    }
  }

  static func parse(_ dir: String, now: Int64) async throws {
    let worker = try makeWorker()
    var out: [String: Any] = [:]
    let files = try FileManager.default.contentsOfDirectory(atPath: dir).filter { $0.hasSuffix(".meta.json") }
    for f in files {
      let id = String(f.dropLast(".meta.json".count))
      let meta = try JSONDecoder().decode(Meta.self, from: Data(contentsOf: URL(filePath: "\(dir)/\(f)")))
      let body = try String(contentsOfFile: "\(dir)/\(id).body", encoding: .utf8)
      let result: Result<ParsedFeed, VersoError>
      do {
        result = .success(try await FeedParser.parse(body: body, feedUrl: meta.finalUrl, contentType: meta.contentType, now: now, html: worker))
      } catch {
        result = .failure(error)
      }
      switch result {
      case .success(let parsed): out[id] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(parsed))
      case .failure(let e): out[id] = ["error": ["code": e.code.rawValue, "message": e.message]]
      }
    }
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]))
  }
}
