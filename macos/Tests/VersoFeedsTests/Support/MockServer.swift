// 测试用 HTTP mock（契约 §8.3）：URLProtocol 子类，按网址配置响应（状态码、头、延迟、错误、跳转后的最终地址），
// 记录请求内容和最大并发（全局 / 按域名）。每个 MockServer 有自己的编号，URLSession 通过请求头带上它，测试可以并行。
import Foundation
import VersoDOM
import VersoFeeds
import VersoModels
import VersoStorage

struct MockResponse: Sendable {
  var status = 200
  var headers: [String: String] = [:]
  var body = ""
  /// 跟随跳转后的最终地址（默认 = 请求地址）
  var url: String?
  init(_ body: String = "", status: Int = 200, headers: [String: String] = [:], url: String? = nil) {
    self.body = body
    self.status = status
    self.headers = headers
    self.url = url
  }
}

struct MockNetworkError: Error {}

final class MockServer: @unchecked Sendable {
  typealias Handler = @Sendable (URLRequest) async throws -> MockResponse

  private let lock = NSLock()
  private var routes: [String: Handler] = [:]
  private(set) var requests: [URLRequest] = []
  private var inFlight = 0
  private var hostInFlight: [String: Int] = [:]
  private(set) var maxInFlight = 0
  private(set) var maxHostInFlight: [String: Int] = [:]
  let id = UUID().uuidString

  init(_ routes: [String: Handler] = [:]) {
    self.routes = routes
    MockURLProtocol.register(self)
  }

  deinit { MockURLProtocol.unregister(id) }

  func route(_ url: String, _ handler: @escaping Handler) { lock.withLock { routes[url] = handler } }
  /// 固定响应
  func route(_ url: String, _ response: MockResponse) { route(url) { _ in response } }

  func requestCount(_ url: String) -> Int { lock.withLock { requests.filter { $0.url?.absoluteString == url }.count } }
  func header(_ name: String, ofLastRequestTo url: String) -> String? {
    lock.withLock { requests.last { $0.url?.absoluteString == url }?.value(forHTTPHeaderField: name) }
  }
  var maxInFlightSnapshot: Int { lock.withLock { maxInFlight } }
  func maxInFlight(host: String) -> Int { lock.withLock { maxHostInFlight[host] ?? 0 } }

  func client() -> URLSessionHTTPClient {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockURLProtocol.self]
    config.urlCache = nil
    config.httpAdditionalHeaders = [MockURLProtocol.header: id]
    config.httpMaximumConnectionsPerHost = 100
    return URLSessionHTTPClient(session: URLSession(configuration: config))
  }

  fileprivate func handle(_ request: URLRequest) async throws -> MockResponse {
    let url = request.url?.absoluteString ?? ""
    let host = request.url?.host() ?? ""
    let handler: Handler? = lock.withLock {
      requests.append(request)
      inFlight += 1
      maxInFlight = max(maxInFlight, inFlight)
      hostInFlight[host, default: 0] += 1
      maxHostInFlight[host] = max(maxHostInFlight[host] ?? 0, hostInFlight[host]!)
      return routes[url]
    }
    defer {
      lock.withLock {
        inFlight -= 1
        hostInFlight[host, default: 1] -= 1
      }
    }
    guard let handler else { return MockResponse("Not Found", status: 404) }
    return try await handler(request)
  }
}

final class MockURLProtocol: URLProtocol, @unchecked Sendable {
  static let header = "X-Verso-Mock"
  nonisolated(unsafe) private static var servers: [String: MockServer] = [:]
  private static let lock = NSLock()
  private var loading: Task<Void, Never>?

  static func register(_ s: MockServer) { lock.withLock { servers[s.id] = s } }
  static func unregister(_ id: String) { _ = lock.withLock { servers.removeValue(forKey: id) } }
  static func server(_ id: String?) -> MockServer? { lock.withLock { id.flatMap { servers[$0] } } }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    struct Box: @unchecked Sendable { let p: MockURLProtocol }
    let box = Box(p: self)
    let request = self.request
    loading = Task { await box.p.load(request) }
  }

  private func load(_ request: URLRequest) async {
    do {
      guard let server = Self.server(request.value(forHTTPHeaderField: Self.header)) else { throw MockNetworkError() }
      let r = try await server.handle(request)
      let url = URL(string: r.url ?? request.url!.absoluteString)!
      let resp = HTTPURLResponse(url: url, statusCode: r.status, httpVersion: "HTTP/1.1", headerFields: r.headers)!
      client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(r.body.utf8))
      client?.urlProtocolDidFinishLoading(self)
    } catch {
      client?.urlProtocol(self, didFailWithError: (error as? URLError) ?? URLError(.networkConnectionLost))
    }
  }

  override func stopLoading() { loading?.cancel() }
}

// MARK: - 装配

enum FeedsFixtures {
  static let macos = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()
  static let repo = macos.deletingLastPathComponent()
  static let golden = macos.appending(path: "Tests/Golden")

  /// tests/fixtures/feeds 或 macos/Tests/Fixtures/feeds 下的样本
  static func read(_ name: String) -> String {
    for dir in [repo.appending(path: "tests/fixtures/feeds"), macos.appending(path: "Tests/Fixtures/feeds")] {
      if let s = try? String(contentsOf: dir.appending(path: name), encoding: .utf8) { return s }
    }
    fatalError("找不到样本 \(name)")
  }
}

let testWorker: DOMWorker = {
  let source = try! String(contentsOf: FeedsFixtures.macos.appending(path: "Sources/VersoDOM/Resources/dom-worker.js"), encoding: .utf8)
  return try! DOMWorker(scriptSource: source)
}()

final class FakeClock: VersoClock, @unchecked Sendable {
  private let lock = NSLock()
  private var t: EpochMillis
  init(_ t: EpochMillis = 1_795_000_000_000) { self.t = t }
  func now() -> EpochMillis { lock.withLock { t } }
  func advance(_ ms: EpochMillis) { lock.withLock { t += ms } }
}

/// 收集事件（测试里断言进度、完成次数）
final class EventLog: @unchecked Sendable {
  private let lock = NSLock()
  private var events: [VersoEvent] = []
  private var loading: Task<Void, Never>?
  init(_ bus: any EventBus) {
    let stream = bus.stream()
    loading = Task { [weak self] in for await e in stream { self?.append(e) } }
  }
  private func append(_ e: VersoEvent) { lock.withLock { events.append(e) } }
  var all: [VersoEvent] { lock.withLock { events } }
  var progress: [(Int, Int)] { all.compactMap { if case .refreshProgress(let d, let t) = $0 { (d, t) } else { nil } } }
  var doneCount: Int { all.filter { if case .refreshDone = $0 { true } else { false } }.count }
  var opmlProgress: [(Int, Int)] { all.compactMap { if case .opmlProgress(let d, let t) = $0 { (d, t) } else { nil } } }
  /// 事件是异步送达的：等到满足条件（最多 2 秒）
  func wait(_ cond: @escaping (EventLog) -> Bool) async {
    for _ in 0..<200 where !cond(self) { try? await Task.sleep(for: .milliseconds(10)) }
  }
}

struct TestEnv {
  let db: LibraryDatabase
  let server: MockServer
  let clock: FakeClock
  let bus: LocalEventBus
  let events: EventLog
  let kit: FeedsKit

  init(_ server: MockServer = MockServer(), limits: RefreshCoordinator.Limits = .init()) throws {
    db = try LibraryDatabase.inMemory()
    self.server = server
    clock = FakeClock()
    bus = LocalEventBus()
    events = EventLog(bus)
    var l = limits
    l.retryDelay = min(l.retryDelay, 0.05)
    kit = FeedsKit(
      db: db, http: server.client(), worker: testWorker, events: bus, clock: clock, limits: l, timeZone: TimeZone(identifier: "Asia/Shanghai")!)
  }

  func add(_ url: String, title: String = "", folderId: Int64? = nil, alwaysFullText: Bool = false) async throws -> Feed {
    try await kit.feeds.add(AddFeedInput(feedUrl: url, title: title, folderId: folderId, alwaysFullText: alwaysFullText))
  }

  func list(_ scope: Scope, unreadOnly: Bool = false) async throws -> [ArticleListItem] {
    try await kit.articles.list(ListQuery(scope: scope, unreadOnly: unreadOnly, limit: 1000)).items
  }
}
