// 图片加载管线配置：给 Nuke 的 ImagePipeline.shared 注入浏览器 User-Agent / Accept 请求头、
// 12 秒快速超时与 HTTP 403/401 自动补同源 Referer 重试，解决缩略图与大图灯箱被 CDN 拦截或长时间卡住的问题。

import Foundation
import Nuke

enum VersoImagePipeline {
  private static var configured = false

  static func configure() {
    guard !configured else { return }
    configured = true

    var config = ImagePipeline.Configuration()
    config.dataLoader = VersoImageDataLoader()
    if let diskCache = try? DataCache(name: "local.verso.reader.images") {
      diskCache.sizeLimit = 150 * 1024 * 1024
      config.dataCache = diskCache
    }
    ImagePipeline.shared = ImagePipeline(configuration: config)
  }
}

/// 包装 URLSession：
/// 1. 统一带上 Safari User-Agent 与现代图片 Accept 头，避免 Cloudflare / CDN 拒绝 CFNetwork 默认请求头；
/// 2. 12 秒单请求超时，避免慢图/死链导致大图灯箱转圈 60 秒；
/// 3. 默认不带 Referer（绕过禁止外链的图床），遇到 403/401 时自动补同源 Referer 重试一次。
nonisolated final class VersoImageDataLoader: DataLoading, @unchecked Sendable {
  private let session: URLSession

  private static let browserHeaders: [String: String] = [
    "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
    "Accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
    "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8"
  ]

  init() {
    let cfg = DataLoader.defaultConfiguration
    cfg.timeoutIntervalForRequest = 12
    cfg.timeoutIntervalForResource = 25
    cfg.httpAdditionalHeaders = Self.browserHeaders
    cfg.requestCachePolicy = .returnCacheDataElseLoad
    session = URLSession(configuration: cfg)
  }

  func loadData(
    with request: URLRequest,
    didReceiveData: @escaping (Data, URLResponse) -> Void,
    completion: @escaping ((any Error)?) -> Void
  ) -> any Cancellable {
    var req = request
    req.timeoutInterval = 12
    for (k, v) in Self.browserHeaders where req.value(forHTTPHeaderField: k) == nil {
      req.setValue(v, forHTTPHeaderField: k)
    }

    let callbacks = CallbackBox(didReceiveData: didReceiveData, completion: completion)
    let box = CancelBox()
    let task = Task.detached(priority: .utility) { [session, req] in
      do {
        let (data, response) = try await Self.fetchWithRefererRetry(req, session: session)
        guard !Task.isCancelled else { return }
        callbacks.didReceiveData(data, response)
        callbacks.completion(nil)
      } catch {
        guard !Task.isCancelled else { return }
        callbacks.completion(error)
      }
    }
    box.task = task
    return box
  }

  private static func fetchWithRefererRetry(_ request: URLRequest, session: URLSession) async throws -> (Data, URLResponse) {
    let (data, response) = try await session.data(for: request)
    if let http = response as? HTTPURLResponse,
      (http.statusCode == 403 || http.statusCode == 401),
      request.value(forHTTPHeaderField: "Referer") == nil,
      let url = request.url,
      let scheme = url.scheme,
      let host = url.host
    {
      var retry = request
      retry.setValue("\(scheme)://\(host)/", forHTTPHeaderField: "Referer")
      let (retryData, retryResponse) = try await session.data(for: retry)
      if let retryHttp = retryResponse as? HTTPURLResponse, (200..<300).contains(retryHttp.statusCode) {
        return (retryData, retryResponse)
      }
    }
    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
      throw URLError(.badServerResponse)
    }
    return (data, response)
  }
}

private nonisolated final class CallbackBox: @unchecked Sendable {
  let didReceiveData: (Data, URLResponse) -> Void
  let completion: ((any Error)?) -> Void
  init(didReceiveData: @escaping (Data, URLResponse) -> Void, completion: @escaping ((any Error)?) -> Void) {
    self.didReceiveData = didReceiveData
    self.completion = completion
  }
}

private nonisolated final class CancelBox: Cancellable, @unchecked Sendable {
  var task: Task<Void, Never>?
  func cancel() { task?.cancel() }
}
