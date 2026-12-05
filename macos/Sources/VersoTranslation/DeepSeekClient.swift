// DeepSeek（OpenAI 兼容）客户端，移植自 src/main/services/translation/deepseek.ts。
// 绝不记录 Key：错误详情里只放状态码和响应体前 300 字。

public import Foundation
public import VersoModels

public struct ChatMessage: Codable, Equatable, Sendable {
  public enum Role: String, Codable, Sendable { case system, user }
  public var role: Role
  public var content: String
  public init(role: Role, content: String) {
    self.role = role
    self.content = content
  }
}

public struct ChatUsage: Equatable, Sendable {
  public var promptTokens: Int
  public var completionTokens: Int
  public init(promptTokens: Int = 0, completionTokens: Int = 0) {
    self.promptTokens = promptTokens
    self.completionTokens = completionTokens
  }
}

public struct ChatResponse: Equatable, Sendable {
  public var content: String
  public var usage: ChatUsage
  public init(content: String, usage: ChatUsage) {
    self.content = content
    self.usage = usage
  }
}

public struct ChatRequest: Sendable {
  public var baseUrl: String
  public var apiKey: String
  public var model: String
  public var messages: [ChatMessage]
  public var json: Bool
  public var stream: Bool
  public var maxTokens: Int?
  public var timeout: TimeInterval

  public init(
    baseUrl: String, apiKey: String, model: String, messages: [ChatMessage],
    json: Bool = true, stream: Bool = false, maxTokens: Int? = nil, timeout: TimeInterval = 60
  ) {
    self.baseUrl = baseUrl
    self.apiKey = apiKey
    self.model = model
    self.messages = messages
    self.json = json
    self.stream = stream
    self.maxTokens = maxTokens
    self.timeout = timeout
  }
}

public struct DeepSeekClient: Sendable {
  let session: URLSession
  public init(session: URLSession = .shared) { self.session = session }

  static func join(_ base: String, _ path: String) -> String {
    var b = base
    while b.hasSuffix("/") { b.removeLast() }
    return b + path
  }

  static func statusError(_ status: Int, _ body: String) -> VersoError {
    let detail = "HTTP \(status): \(String(body.prefix(300)))"
    switch status {
    case 401, 403: return VersoError(.auth, "API Key 未通过验证。请到设置里检查 API Key 和接口地址。", detail: detail)
    case 402: return VersoError(.balance, "账户余额不足，充值后再继续翻译。", detail: detail)
    case 429: return VersoError(.rateLimit, "请求太频繁，被限流了。", detail: detail)
    case 500...: return VersoError(.upstream, "翻译服务暂时出错（\(status)）。", detail: detail)
    case 404: return VersoError(.upstream, "接口地址或模型名不对（404）。请到设置里检查。", detail: detail)
    default: return VersoError(.upstream, "翻译服务返回错误（\(status)）。", detail: detail)
    }
  }

  static func wrap(_ error: any Error) -> VersoError {
    if let e = error as? VersoError { return e }
    if error is CancellationError || Task.isCancelled { return VersoError(.cancelled, "已停止。") }
    if let u = error as? URLError {
      if u.code == .cancelled { return VersoError(.cancelled, "已停止。") }
      if u.code == .timedOut { return VersoError(.timeout, "请求超时。") }
    }
    return VersoError(.network, "网络连接失败，请检查网络或代理。", detail: error.localizedDescription)
  }

  /// 请求体，与 TS 版 JSON.stringify 的输出逐字节相同（键顺序 model、temperature、messages、response_format、stream、stream_options、max_tokens；
  /// 字符串转义规则同 JSON.stringify：不转义 / 和非 ASCII）。S3-04 用 Golden/prompts 基准比对。
  public static func requestBody(_ req: ChatRequest) -> Data {
    var s = #"{"model":"# + JSString.quote(req.model) + #","temperature":0.3,"messages":["#
    s += req.messages.map { #"{"role":"\#($0.role.rawValue)","content":"# + JSString.quote($0.content) + "}" }.joined(separator: ",")
    s += "]"
    if req.json { s += #","response_format":{"type":"json_object"}"# }
    if req.stream { s += #","stream":true,"stream_options":{"include_usage":true}"# }
    if let m = req.maxTokens, m != 0 { s += #","max_tokens":\#(m)"# }
    return Data((s + "}").utf8)
  }

  /// 流式事件：每闭合一个 {id, text} 发一个 .item，最后发 .done。取消迭代的 Task 即中止请求。
  public enum ChatEvent: Sendable {
    case item(id: String, text: String)
    case done(ChatResponse)
  }

  /// 错误一律是 VersoError（取消 → CANCELLED）
  public func events(_ req: ChatRequest) -> AsyncThrowingStream<ChatEvent, any Error> {
    AsyncThrowingStream { cont in
      let task = Task {
        do throws(VersoError) {
          let r = try await chat(req) { id, text in cont.yield(.item(id: id, text: text)) }
          cont.yield(.done(r))
          cont.finish()
        } catch {
          cont.finish(throwing: error)
        }
      }
      cont.onTermination = { _ in task.cancel() }
    }
  }

  /// onItem：流式时每闭合一个 {id, text} 回调一次（在任意线程）
  public func chat(_ req: ChatRequest, onItem: (@Sendable (_ id: String, _ text: String) -> Void)? = nil) async throws(VersoError) -> ChatResponse {
    guard let url = URL(string: Self.join(req.baseUrl, "/chat/completions")) else {
      throw VersoError(.validation, "接口地址不对。")
    }
    var request = URLRequest(url: url, timeoutInterval: req.timeout)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("Bearer \(req.apiKey)", forHTTPHeaderField: "Authorization")
    request.httpBody = Self.requestBody(req)
    let finalRequest = request
    let session = self.session

    do {
      return try await withTimeout(req.timeout) {
        let (bytes, response) = try await session.bytes(for: finalRequest)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        if !(200..<300).contains(status) {
          throw Self.statusError(status, try await Self.collect(bytes, limit: 65_536))
        }
        let ct = (http?.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if req.stream, ct.contains("text/event-stream") {
          return try await Self.readSSE(bytes, onItem: onItem)
        }
        return try Self.parseNonStream(try await Self.collect(bytes, limit: .max))
      }
    } catch {
      throw Self.wrap(error)
    }
  }

  public func listModels(baseUrl: String, apiKey: String) async throws(VersoError) -> [String] {
    guard let url = URL(string: Self.join(baseUrl, "/models")) else { throw VersoError(.validation, "接口地址不对。") }
    var request = URLRequest(url: url, timeoutInterval: 15)
    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    let data: Data, response: URLResponse
    do { (data, response) = try await session.data(for: request) } catch { throw Self.wrap(error) }
    let text = String(decoding: data, as: UTF8.self)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else { throw Self.statusError(status, text) }
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw VersoError(.upstream, "模型列表无法解析。", detail: String(text.prefix(300)))
    }
    return ((obj["data"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }.sorted()
  }

  // MARK: - 响应处理

  static func collect(_ bytes: URLSession.AsyncBytes, limit: Int) async throws -> String {
    var data = Data()
    for try await b in bytes {
      if data.count < limit { data.append(b) }
    }
    return String(decoding: data, as: UTF8.self)
  }

  static func parseNonStream(_ text: String) throws(VersoError) -> ChatResponse {
    guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
      throw VersoError(.upstream, "翻译服务返回的内容无法解析。", detail: String(text.prefix(300)))
    }
    guard let content = ((obj["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String else {
      throw VersoError(.upstream, "翻译服务返回的内容不完整。", detail: String(text.prefix(300)))
    }
    let usage = obj["usage"] as? [String: Any]
    return ChatResponse(
      content: content,
      usage: ChatUsage(promptTokens: usage?["prompt_tokens"] as? Int ?? 0, completionTokens: usage?["completion_tokens"] as? Int ?? 0))
  }

  /// 按 \n 切行（自己切字节，不用 AsyncBytes.lines：它会丢空行、合并 \r\n）
  static func readSSE(_ bytes: URLSession.AsyncBytes, onItem: (@Sendable (String, String) -> Void)?) async throws -> ChatResponse {
    var line: [UInt8] = []
    var content: [UInt8] = []
    var usage = ChatUsage()
    var scanner = IncrementalScanner()
    func handle(_ raw: [UInt8]) throws(VersoError) {
      let r = try SSEChunk.process(line: String(decoding: raw, as: UTF8.self))
      if let piece = r.piece, !piece.isEmpty {
        content.append(contentsOf: Array(piece.utf8))
        if let onItem { for item in scanner.feed(content) { onItem(item.id, item.text) } }
      }
      if let u = r.usage { usage = u }
    }
    for try await b in bytes {
      if b == 0x0A {
        try handle(line)
        line.removeAll(keepingCapacity: true)
      } else {
        line.append(b)
      }
    }
    if !line.isEmpty { try handle(line) }
    guard !content.isEmpty else { throw VersoError(.upstream, "翻译服务返回的内容不完整。", detail: "empty SSE content") }
    return ChatResponse(content: String(decoding: content, as: UTF8.self), usage: usage)
  }
}

/// 一行 SSE 的处理（与 TS 版 processLine 相同）
public enum SSEChunk {
  public static func process(line rawLine: String) throws(VersoError) -> (piece: String?, usage: ChatUsage?) {
    let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
    guard line.hasPrefix("data:") else { return (nil, nil) }
    let payload = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !payload.isEmpty, payload != "[DONE]",
      let chunk = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any]
    else { return (nil, nil) }
    if let err = chunk["error"] as? [String: Any] {
      let msg = (err["message"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "翻译流式服务返回错误。"
      throw VersoError(.upstream, msg)
    }
    let choice = (chunk["choices"] as? [[String: Any]])?.first
    let piece = ((choice?["delta"] as? [String: Any])?["content"] as? String) ?? ((choice?["message"] as? [String: Any])?["content"] as? String)
    var usage: ChatUsage?
    if let u = chunk["usage"] as? [String: Any] {
      usage = ChatUsage(promptTokens: u["prompt_tokens"] as? Int ?? 0, completionTokens: u["completion_tokens"] as? Int ?? 0)
    }
    return (piece, usage)
  }
}

/// 解析 {"translations":[{id,text}]}，容忍 ```json 围栏（与 TS 版 parseTranslations 相同）
public func parseTranslations(_ content: String) throws(VersoError) -> [String: String] {
  var s = content.trimmingCharacters(in: .whitespacesAndNewlines)
  if let r = s.range(of: #"^```(?:json)?\s*"#, options: [.regularExpression, .caseInsensitive]) { s.removeSubrange(r) }
  if let r = s.range(of: #"\s*```$"#, options: .regularExpression) { s.removeSubrange(r) }
  let bad = VersoError(.upstream, "翻译结果格式不对。", detail: String(content.prefix(300)))
  guard let obj = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else { throw bad }
  guard let list = obj["translations"] as? [Any] else { throw bad }
  var out: [String: String] = [:]
  for item in list {
    guard let d = item as? [String: Any], let id = d["id"] as? String, let text = d["text"] as? String else { continue }
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if !t.isEmpty { out[id] = t }
  }
  return out
}

/// 整个请求（含读完流）的总超时，对应 TS 版的 AbortSignal.timeout
func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
  try await withThrowingTaskGroup(of: T.self) { group in
    group.addTask { try await body() }
    group.addTask {
      try await Task.sleep(for: .seconds(seconds))
      throw VersoError(.timeout, "请求超时。")
    }
    defer { group.cancelAll() }
    return try await group.next()!
  }
}
