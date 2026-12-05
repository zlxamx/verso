import Foundation
import Testing
import VersoModels
@testable import VersoTranslation

/// 假的 HTTP 层：不发真实网络请求
final class MockURLProtocol: URLProtocol, @unchecked Sendable {
  struct Reply: Sendable {
    var status: Int
    var contentType: String
    var chunks: [Data]
  }
  nonisolated(unsafe) static var reply = Reply(status: 200, contentType: "application/json", chunks: [])
  nonisolated(unsafe) static var lastRequest: URLRequest?
  nonisolated(unsafe) static var lastBody: Data?

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    Self.lastRequest = request
    Self.lastBody = request.httpBody ?? request.httpBodyStream.map { s in
      s.open()
      defer { s.close() }
      var d = Data()
      var buf = [UInt8](repeating: 0, count: 4096)
      while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; d.append(buf, count: n) }
      return d
    }
    let r = Self.reply
    let resp = HTTPURLResponse(url: request.url!, statusCode: r.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": r.contentType])!
    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
    for c in r.chunks { client?.urlProtocol(self, didLoad: c) }
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}

  static func session() -> URLSession {
    let c = URLSessionConfiguration.ephemeral
    c.protocolClasses = [MockURLProtocol.self]
    return URLSession(configuration: c)
  }
}

final class Collected: @unchecked Sendable {
  let lock = NSLock()
  var items: [String] = []
  func add(_ s: String) { lock.withLock { items.append(s) } }
}

@Suite("DeepSeek 客户端", .serialized)
struct DeepSeekClientTests {
  let client = DeepSeekClient(session: MockURLProtocol.session())
  func req(stream: Bool) -> ChatRequest {
    ChatRequest(baseUrl: "https://api.example.com//", apiKey: "k", model: "m", messages: [ChatMessage(role: .user, content: "hi")], stream: stream)
  }

  static func sse(_ pieces: [String]) -> String {
    var s = ""
    for p in pieces {
      let chunk = try! JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": p]]]])
      s += "data: \(String(decoding: chunk, as: UTF8.self))\n\n"
    }
    s += "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":11,\"completion_tokens\":22}}\n\ndata: [DONE]\n\n"
    return s
  }

  @Test("流式：切在多字节字符中间也能正确拼接，逐段回调")
  func streaming() async throws {
    let full = Self.sse([#"{"translations":[{"id":"b0","te"#, #"xt":"第一段"},{"id":"#, #""b1","text":"第二段"}]}"#])
    let bytes = Data(full.utf8)
    let cut = bytes.firstIndex(of: 0xE7)! + 1  // 切在「第」的 UTF-8 中间
    MockURLProtocol.reply = .init(status: 200, contentType: "text/event-stream; charset=utf-8", chunks: [bytes[..<cut], bytes[cut...]].map { Data($0) })
    let got = Collected()
    let r = try await client.chat(req(stream: true)) { id, text in got.add("\(id)=\(text)") }
    #expect(got.items == ["b0=第一段", "b1=第二段"])
    #expect(r.content == #"{"translations":[{"id":"b0","text":"第一段"},{"id":"b1","text":"第二段"}]}"#)
    #expect(r.usage == ChatUsage(promptTokens: 11, completionTokens: 22))
    #expect(MockURLProtocol.lastRequest?.url?.absoluteString == "https://api.example.com/chat/completions")
    #expect(MockURLProtocol.lastRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer k")
    let body = try JSONSerialization.jsonObject(with: MockURLProtocol.lastBody ?? Data()) as? [String: Any]
    #expect(body?["stream"] as? Bool == true)
    #expect((body?["stream_options"] as? [String: Any])?["include_usage"] as? Bool == true)
    #expect((body?["response_format"] as? [String: Any])?["type"] as? String == "json_object")
    #expect(body?["temperature"] as? Double == 0.3)
  }

  @Test("非流式 JSON 响应")
  func nonStream() async throws {
    let json = #"{"choices":[{"message":{"content":"{\"translations\":[]}"}}],"usage":{"prompt_tokens":3,"completion_tokens":4}}"#
    MockURLProtocol.reply = .init(status: 200, contentType: "application/json", chunks: [Data(json.utf8)])
    let r = try await client.chat(req(stream: false))
    #expect(r.content == #"{"translations":[]}"#)
    #expect(r.usage == ChatUsage(promptTokens: 3, completionTokens: 4))
  }

  @Test("状态码映射", arguments: [(401, ErrorCode.auth), (402, .balance), (429, .rateLimit), (503, .upstream), (404, .upstream)])
  func statusMapping(_ status: Int, _ code: ErrorCode) async {
    MockURLProtocol.reply = .init(status: status, contentType: "application/json", chunks: [Data("{\"error\":\"x\"}".utf8)])
    do {
      _ = try await client.chat(req(stream: true))
      Issue.record("应当抛错")
    } catch {
      #expect(error.code == code)
      #expect(error.detail?.contains("HTTP \(status)") == true)
      #expect(error.detail?.contains("Bearer") == false)
      if status == 404 { #expect(error.message == "接口地址或模型名不对（404）。请到设置里检查。") }
    }
  }

  @Test("parseTranslations：容忍围栏；坏 JSON → UPSTREAM")
  func parse() throws {
    #expect(try parseTranslations("```json\n{\"translations\":[{\"id\":\"b0\",\"text\":\" 甲 \"},{\"id\":\"b1\",\"text\":\"\"}]}\n```") == ["b0": "甲"])
    #expect(throws: VersoError(.upstream, "翻译结果格式不对。", detail: "not json")) { try parseTranslations("not json") }
  }
}
