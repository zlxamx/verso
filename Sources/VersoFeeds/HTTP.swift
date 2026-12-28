// HTTP（对应 src/main/services/feeds/http.ts）：网址规范化、15 秒总超时（发现源首页 30 秒）、ETag/304、错误码映射。

public import Foundation
import VersoDOM
public import VersoModels

public enum URLTools {
  /// normalizeHttpUrl：没有协议时补 https://；只收 http(s)；域名要完整。返回 WHATWG 序列化结果（与 Node 的 new URL().toString() 相同）
  public static func normalizeHttpUrl(_ raw: String) throws(VersoError) -> String {
    let trimmed = raw.jsTrimmed
    guard !trimmed.isEmpty else { throw VersoError(.validation, "请输入有效的网址。") }
    let hasScheme = trimmed.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*:"#, options: .regularExpression) != nil
    guard let url = WHATWGURL(hasScheme ? trimmed : "https://\(trimmed)") else {
      throw VersoError(.validation, "网址格式不正确，请检查后重试。")
    }
    guard url.protocol == "http:" || url.protocol == "https:" else { throw VersoError(.validation, "只支持 http 或 https 网址。") }
    let host = url.hostname
    guard !host.isEmpty, host == "localhost" || host.contains(".") || host.hasPrefix("[") else {
      throw VersoError(.validation, "网址格式不正确，请检查域名是否完整。")
    }
    return url.href
  }

  /// resolveAbsoluteUrl：相对地址按 baseUrl 补成绝对 http(s) 地址；失败返回 nil
  public static func resolveAbsoluteUrl(_ raw: String?, _ baseUrl: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.jsTrimmed
    guard !trimmed.isEmpty else { return nil }
    let resolved: WHATWGURL?
    if let baseUrl, !baseUrl.isEmpty { resolved = WHATWGURL(trimmed, base: baseUrl) } else { resolved = WHATWGURL(trimmed) }
    guard let resolved, resolved.protocol == "http:" || resolved.protocol == "https:" else { return nil }
    return resolved.href
  }

  /// refresh.ts hostOf：小写主机名；解析不了就用原串
  public static func hostOf(_ url: String) -> String {
    WHATWGURL(url).map { $0.hostname.lowercased() } ?? url
  }

  /// `new URL('/', feedUrl).toString()`
  public static func siteRoot(_ feedUrl: String) -> String? { WHATWGURL("/", base: feedUrl)?.href }
}

extension String {
  /// ECMAScript String.prototype.trim 的空白集合
  var jsTrimmed: String {
    let ws: Set<UInt32> = [
      0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009,
      0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF,
    ]
    let scalars = unicodeScalars
    guard let start = scalars.firstIndex(where: { !ws.contains($0.value) }) else { return "" }
    let end = scalars.lastIndex(where: { !ws.contains($0.value) })!
    return String(scalars[start...end])
  }
}

public struct HTTPResponse: Sendable {
  public var status: Int
  /// 跟随跳转后的最终地址
  public var url: String
  /// 键都是小写
  public var headers: [String: String]
  /// 解码后的文字（UTF-8 优先，其他编码见 BodyDecoder；去掉开头的 BOM，坏字节换成 U+FFFD）；304 时为空
  public var body: String
  public init(status: Int, url: String, headers: [String: String], body: String) {
    self.status = status
    self.url = url
    self.headers = headers
    self.body = body
  }
  public func header(_ name: String) -> String? { headers[name.lowercased()] }
}

public struct HTTPRequestOptions: Sendable {
  public var accept: String?
  public var etag: String?
  public var lastModified: String?
  /// 秒，默认 15（契约 §0.4）
  public var timeout: Double
  /// nil = 用 Verso 自己的
  public var userAgent: String?
  public init(accept: String? = nil, etag: String? = nil, lastModified: String? = nil, timeout: Double = 15, userAgent: String? = nil) {
    self.accept = accept
    self.etag = etag
    self.lastModified = lastModified
    self.timeout = timeout
    self.userAgent = userAgent
  }
}

/// 外部副作用抽成协议，测试用 MockURLProtocol 驱动的 URLSession
public protocol HTTPFetching: Sendable {
  /// 只抛 TIMEOUT / NETWORK / CANCELLED；HTTP 状态码不算错误，由调用方判断
  func get(_ url: String, _ options: HTTPRequestOptions) async throws(VersoError) -> HTTPResponse
}

public struct URLSessionHTTPClient: HTTPFetching {
  let session: URLSession

  public init(session: URLSession? = nil) {
    if let session {
      self.session = session
    } else {
      // 不用 URLCache：自己带 If-None-Match 时，系统缓存会把 304 换成 200，刷新就分不清「没变」了
      let config = URLSessionConfiguration.ephemeral
      config.urlCache = nil
      config.requestCachePolicy = .reloadIgnoringLocalCacheData
      config.httpCookieStorage = nil
      self.session = URLSession(configuration: config)
    }
  }

  public static let userAgent = "Verso/0.1 (RSS reader)"

  public func get(_ urlString: String, _ options: HTTPRequestOptions) async throws(VersoError) -> HTTPResponse {
    guard let url = URL(string: urlString) ?? URL(string: urlString, encodingInvalidCharacters: true) else {
      throw VersoError(.network, "网络连接失败，请检查网络或代理设置。", detail: "invalid url \(urlString)")
    }
    var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: options.timeout)
    req.setValue(options.userAgent ?? Self.userAgent, forHTTPHeaderField: "User-Agent")
    if let a = options.accept { req.setValue(a, forHTTPHeaderField: "Accept") }
    if let e = options.etag, !e.isEmpty { req.setValue(e, forHTTPHeaderField: "If-None-Match") }
    if let m = options.lastModified, !m.isEmpty { req.setValue(m, forHTTPHeaderField: "If-Modified-Since") }
    let request = req
    let session = self.session
    let timeout = options.timeout

    let result: Result<(Data, URLResponse), any Error> = await withTaskGroup(of: Result<(Data, URLResponse), any Error>?.self) { group in
      group.addTask {
        do { return .success(try await session.data(for: request)) } catch { return .failure(error) }
      }
      group.addTask {
        // 总超时（URLRequest.timeoutInterval 只管两次收包之间的间隔）
        try? await Task.sleep(for: .seconds(timeout))
        return Task.isCancelled ? nil : .failure(URLError(.timedOut))
      }
      var first: Result<(Data, URLResponse), any Error>?
      while first == nil, let next = await group.next() { first = next }
      group.cancelAll()
      return first ?? .failure(CancellationError())
    }

    switch result {
    case .failure(let error):
      throw Self.map(error)
    case .success(let (data, response)):
      let http = response as? HTTPURLResponse
      var headers: [String: String] = [:]
      for (k, v) in http?.allHeaderFields ?? [:] {
        if let k = k as? String, let v = v as? String { headers[k.lowercased()] = v }
      }
      let status = http?.statusCode ?? 0
      var body = status == 304 ? "" : BodyDecoder.decode(data, contentType: headers["content-type"])
      if body.unicodeScalars.first == "\u{FEFF}" { body.unicodeScalars.removeFirst() }
      return HTTPResponse(status: status, url: response.url?.absoluteString ?? urlString, headers: headers, body: body)
    }
  }

  static func map(_ error: any Error) -> VersoError {
    let detail = String(describing: error)
    if error is CancellationError || Task.isCancelled { return VersoError(.cancelled, "请求已取消。", detail: detail) }
    if let e = error as? URLError {
      if e.code == .timedOut { return VersoError(.timeout, "请求超时，请检查网络或代理后重试。", detail: detail) }
      if e.code == .cancelled { return VersoError(.cancelled, "请求已取消。", detail: detail) }
    }
    return VersoError(.network, "网络连接失败，请检查网络或代理设置。", detail: detail)
  }
}

/// httpStatusToFailure
public func httpStatusFailure(_ status: Int, _ url: String) -> VersoError {
  if status == 404 || status == 410 {
    return VersoError(.feedNotFound, "无法访问该订阅源（HTTP \(status)），请检查地址。", detail: "\(status) \(url)")
  }
  if status >= 500 {
    return VersoError(.upstream, "订阅源服务器返回错误（HTTP \(status)），请稍后重试。", detail: "\(status) \(url)")
  }
  return VersoError(.network, "请求失败（HTTP \(status)），请稍后重试。", detail: "\(status) \(url)")
}
