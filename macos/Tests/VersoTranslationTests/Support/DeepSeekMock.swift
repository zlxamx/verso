// DeepSeek 接口的 mock（移植自 tests/mocks/deepseek.ts，契约 §8.3）。自动测试绝不调用真实接口。
// URLProtocol 子类；每个 DeepSeekMock 有自己的编号，URLSession 通过请求头带上它，测试可以并行。
// 「翻译」规则：在文本前加「译:」，保留标签。默认回非流式 JSON（与 TS 版 mock 相同），.stream(…) 可自定义 SSE 分块。

import Foundation
import VersoTranslation

enum Behavior: Sendable, Equatable {
  case ok
  /// 一直不返回，直到请求被取消（测超时 / 停止）
  case hang
  case network
  case status(Int)
  case badjson
  /// 用 ```json 包起来
  case fence
  /// 漏掉指定 id
  case drop([String])
  /// 把指定 id 的标签弄乱
  case mangle([String])
  /// 自定义 SSE：依次推送这些原始字节块；gate 非 nil 时推完前 gateAfter 块后等 gate 打开再推剩下的
  case sse([String], gateAfter: Int?)
}

final class DeepSeekMock: @unchecked Sendable {
  static let header = "X-DeepSeek-Mock"
  let id = UUID().uuidString
  private let lock = NSLock()
  private var _calls: [[String]] = []
  private var _queue: [Behavior] = []
  private var _fallback: Behavior
  private var _authHeaders: [String] = []
  private var _bodies: [Data] = []
  private var inFlight = 0
  private var _peak = 0
  private var gate: CheckedContinuation<Void, Never>?
  private var gateOpen = false
  var models = ["deepseek-chat", "deepseek-reasoner"]
  /// 每个请求在回复前等多久（测并发用）
  var delayMs = 0

  init(_ fallback: Behavior = .ok) {
    _fallback = fallback
    DeepSeekMockProtocol.register(self)
  }

  deinit { DeepSeekMockProtocol.unregister(id) }

  /// 每次 chat 请求收到的条目 id
  var calls: [[String]] {
    get { lock.withLock { _calls } }
    set { lock.withLock { _calls = newValue } }
  }
  /// 依次使用的行为；用完后一直用 fallback
  var queue: [Behavior] {
    get { lock.withLock { _queue } }
    set { lock.withLock { _queue = newValue } }
  }
  var fallback: Behavior {
    get { lock.withLock { _fallback } }
    set { lock.withLock { _fallback = newValue } }
  }
  var authHeaders: [String] { lock.withLock { _authHeaders } }
  /// 原始请求体（S3-04 比对用）
  var bodies: [Data] { lock.withLock { _bodies } }
  var peakInFlight: Int { lock.withLock { _peak } }

  func openGate() {
    let c: CheckedContinuation<Void, Never>? = lock.withLock {
      gateOpen = true
      defer { gate = nil }
      return gate
    }
    c?.resume()
  }

  fileprivate func waitGate() async {
    await withCheckedContinuation { c in
      let open = lock.withLock {
        if gateOpen { return true }
        gate = c
        return false
      }
      if open { c.resume() }
    }
  }

  func session() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [DeepSeekMockProtocol.self]
    config.urlCache = nil
    config.httpAdditionalHeaders = [Self.header: id]
    config.httpMaximumConnectionsPerHost = 100
    return URLSession(configuration: config)
  }

  func client() -> DeepSeekClient { DeepSeekClient(session: session()) }

  static func fakeTranslate(_ text: String) -> String { "译:\(text)" }

  // MARK: - 处理一次请求

  enum Reply {
    case response(status: Int, contentType: String, chunks: [Data], gateAfter: Int?)
    case hang
    case fail
  }

  fileprivate func begin(_ request: URLRequest, body: Data) -> Reply {
    let url = request.url?.absoluteString ?? ""
    let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
    if url.hasSuffix("/models") {
      lock.withLock { _authHeaders.append(auth) }
      let json = try! JSONSerialization.data(withJSONObject: ["data": models.map { ["id": $0] }])
      return .response(status: 200, contentType: "application/json", chunks: [json], gateAfter: nil)
    }
    let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    let user = ((obj?["messages"] as? [[String: Any]]) ?? []).first { $0["role"] as? String == "user" }?["content"] as? String ?? ""
    let marker = "需要翻译的段落："
    var items: [(id: String, text: String)] = []
    if let r = user.range(of: marker),
      let arr = try? JSONSerialization.jsonObject(with: Data(user[r.upperBound...].utf8)) as? [[String: String]]
    {
      items = arr.map { ($0["id"] ?? "", $0["text"] ?? "") }
    }
    let b: Behavior = lock.withLock {
      _authHeaders.append(auth)
      _bodies.append(body)
      _calls.append(items.map(\.id))
      inFlight += 1
      _peak = max(_peak, inFlight)
      return _queue.isEmpty ? _fallback : _queue.removeFirst()
    }
    switch b {
    case .hang: return .hang
    case .network: return .fail
    case .status(let s):
      return .response(status: s, contentType: "application/json", chunks: [Data(#"{"error":{"message":"status \#(s)"}}"#.utf8)], gateAfter: nil)
    case .badjson: return Self.json(Self.reply("this is not json"))
    case .sse(let chunks, let gateAfter):
      return .response(status: 200, contentType: "text/event-stream", chunks: chunks.map { Data($0.utf8) }, gateAfter: gateAfter)
    default:
      var out: [[String: String]] = []
      for it in items {
        if case .drop(let ids) = b, ids.contains(it.id) { continue }
        let mangled: Bool = if case .mangle(let ids) = b { ids.contains(it.id) } else { false }
        out.append(["id": it.id, "text": mangled ? "<div>\(Self.fakeTranslate(it.text))</div>" : Self.fakeTranslate(it.text)])
      }
      let content = String(decoding: try! JSONSerialization.data(withJSONObject: ["translations": out], options: [.withoutEscapingSlashes]), as: UTF8.self)
      return Self.json(Self.reply(b == .fence ? "```json\n\(content)\n```" : content))
    }
  }

  fileprivate func end() { lock.withLock { inFlight -= 1 } }

  static func reply(_ content: String) -> [String: Any] {
    ["choices": [["message": ["content": content]]], "usage": ["prompt_tokens": 100, "completion_tokens": 50]]
  }

  static func json(_ obj: [String: Any]) -> Reply {
    .response(status: 200, contentType: "application/json", chunks: [try! JSONSerialization.data(withJSONObject: obj)], gateAfter: nil)
  }

  /// 一行 SSE：data: {"choices":[{"delta":{"content":piece}}]}
  static func sseLine(_ piece: String, usage: (Int, Int)? = nil) -> String {
    var obj: [String: Any] = ["choices": [["delta": ["content": piece]]]]
    if let usage { obj["usage"] = ["prompt_tokens": usage.0, "completion_tokens": usage.1] }
    return "data: \(String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self))\n\n"
  }
}

final class DeepSeekMockProtocol: URLProtocol, @unchecked Sendable {
  nonisolated(unsafe) private static var mocks: [String: DeepSeekMock] = [:]
  private static let lock = NSLock()
  private var work: Task<Void, Never>?

  static func register(_ m: DeepSeekMock) { lock.withLock { mocks[m.id] = m } }
  static func unregister(_ id: String) { _ = lock.withLock { mocks.removeValue(forKey: id) } }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let request = self.request
    guard let id = request.value(forHTTPHeaderField: DeepSeekMock.header), let mock = Self.lock.withLock({ Self.mocks[id] }) else {
      client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
      return
    }
    let body = request.httpBody ?? Self.read(request.httpBodyStream)
    let reply = mock.begin(request, body: body)
    let box = Box(proto: self, client: client)
    work = Task {
      defer { mock.end() }
      if mock.delayMs > 0 { try? await Task.sleep(for: .milliseconds(mock.delayMs)) }
      guard !Task.isCancelled else { return }
      let client = box.client
      let `self` = box.proto
      switch reply {
      case .hang:
        while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
      case .fail:
        client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
      case .response(let status, let ct, let chunks, let gateAfter):
        let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": ct])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        for (i, c) in chunks.enumerated() {
          if i == gateAfter {
            await mock.waitGate()
            if Task.isCancelled { return }
          }
          client?.urlProtocol(self, didLoad: c)
        }
        client?.urlProtocolDidFinishLoading(self)
      }
    }
  }

  override func stopLoading() { work?.cancel() }

  private struct Box: @unchecked Sendable {
    let proto: DeepSeekMockProtocol
    let client: (any URLProtocolClient)?
  }

  static func read(_ stream: InputStream?) -> Data {
    guard let s = stream else { return Data() }
    s.open()
    defer { s.close() }
    var d = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    while s.hasBytesAvailable {
      let n = s.read(&buf, maxLength: buf.count)
      if n <= 0 { break }
      d.append(buf, count: n)
    }
    return d
  }
}
