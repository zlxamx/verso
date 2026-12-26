// 翻译测试的装配：内存库 + 一个源 + 文章、共享的 DOMWorker（加载 dom-worker.js 较慢，测试共用一个）、
// 内存 Key、同步记录事件的 EventBus、DeepSeekMock。对应 tests/helpers.ts 的 makeDeps + translator.test.ts 的 setup。

import Foundation
import GRDB
import VersoDOM
import VersoModels
import VersoStorage
@testable import VersoTranslation

/// emit 时同步记录，测试里 idle() 之后直接断言
final class RecordingBus: EventBus, @unchecked Sendable {
  private let lock = NSLock()
  private var _events: [VersoEvent] = []
  var events: [VersoEvent] { lock.withLock { _events } }
  func stream() -> AsyncStream<VersoEvent> { AsyncStream { $0.finish() } }
  func emit(_ event: VersoEvent) { lock.withLock { _events.append(event) } }

  var statuses: [TranslationStatus] {
    events.compactMap { if case .translationStatus(_, let s, _) = $0 { s } else { nil } }
  }
  var blocks: [(id: String, block: BlockView)] {
    events.compactMap { if case .translationBlock(_, let id, let b) = $0 { (id, b) } else { nil } }
  }
  var titles: [Int64: String] {
    var out: [Int64: String] = [:]
    for e in events { if case .titleTranslated(let id, let zh) = e { out[id] = zh } }
    return out
  }
  var fatal: (content: ContentID, error: VersoError)? {
    for e in events { if case .translationFatal(let id, let err) = e { return (id, err) } }
    return nil
  }
}

struct FixedClock: VersoClock {
  var ms: EpochMillis
  func now() -> EpochMillis { ms }
}

enum Shared {
  static let macos = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  static let worker: DOMWorker = {
    let src = try! String(contentsOf: macos.appending(path: "Sources/VersoDOM/Resources/dom-worker.js"), encoding: .utf8)
    return try! DOMWorker(scriptSource: src)
  }()
}

/// translator.test.ts 的 ARTICLE：5 段可译（b0 b1 b2 b3 b5），代码块和中文段跳过
let sampleArticle = [
  #"<p>First paragraph with a <a href="https://example.com/x">link</a> and <strong>bold</strong>.</p>"#,
  "<p>Second paragraph of the article.</p>",
  "<h2>A section heading</h2>",
  "<p>Third paragraph of the article.</p>",
  "<pre><code>const x = 1</code></pre>",
  "<p>Fourth paragraph of the article.</p>",
  "<p>这一段是中文，不需要翻译。</p>"
].joined()

struct TestEnv {
  let db: LibraryDatabase
  let ds: DeepSeekMock
  let bus = RecordingBus()
  let secrets: InMemorySecretStore
  let settings: LiveSettingsService
  let t: TranslationCoordinator

  /// 默认串行（concurrency 1）、每批最多 2 条、请求超时 30 ms、退避不等待
  init(
    key: Bool = true, html: String = sampleArticle, title: String = "Positional Embeddings", batchMaxItems: Int = 2,
    concurrency: Int = 1, timeout: TimeInterval = 0.03, clock: EpochMillis = 0
  ) throws {
    db = try LibraryDatabase.inMemory()
    ds = DeepSeekMock()
    secrets = InMemorySecretStore(key ? "sk-test-key-0000" : nil)
    settings = LiveSettingsService(db, secrets: secrets)
    try db.writer.write { db in
      try db.execute(sql: "INSERT INTO feeds (id, title, feed_url, created_at) VALUES (1, 'Feed', 'https://f.test/rss', 0)")
      try db.execute(
        sql: "INSERT INTO articles (id, feed_id, guid, title, content_html, published_at, fetched_at) VALUES (1, 1, 'g1', ?, ?, 0, 0)",
        arguments: [title, html])
    }
    let svc = settings
    t = TranslationCoordinator(
      db: db, worker: Shared.worker, client: ds.client(), secrets: secrets, settings: { () throws(VersoError) in try svc.settings() },
      events: bus, clock: FixedClock(ms: clock),
      options: TranslatorOptions(sleep: { _ in }, concurrency: concurrency, batchMaxItems: batchMaxItems, requestTimeout: timeout))
  }

  func insertArticle(id: Int64, title: String, html: String = "") throws {
    try db.writer.write {
      try $0.execute(
        sql: "INSERT INTO articles (id, feed_id, guid, title, content_html, published_at, fetched_at) VALUES (?, 1, ?, ?, ?, 0, 0)",
        arguments: [id, "g\(id)", title, html])
    }
  }

  func row(_ sql: String, _ args: StatementArguments = []) throws -> Row? {
    try db.writer.read { try Row.fetchOne($0, sql: sql, arguments: args) }
  }
}
