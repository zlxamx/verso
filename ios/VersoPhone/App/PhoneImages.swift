// 手机端图片加载：阅读页图片代理、列表缩略图、订阅源图标共用。
// 有些图床（如少数派）拒绝不带 Referer 的请求：先不带（绕过禁止外链的图床），遇到 401 / 403 补同源 Referer 再试一次。
// 规则同 Mac 版 System/VersoImagePipeline.swift；手机不引入 Nuke，磁盘缓存用 URLCache。
import ImageIO
import SwiftUI

nonisolated struct PhoneImageLoader: Sendable {
  static let shared = PhoneImageLoader(session: makeSession())

  let session: URLSession

  private static func makeSession() -> URLSession {
    let cfg = URLSessionConfiguration.default
    cfg.timeoutIntervalForRequest = 12
    cfg.timeoutIntervalForResource = 25
    cfg.requestCachePolicy = .returnCacheDataElseLoad
    cfg.urlCache = URLCache(
      memoryCapacity: 8 << 20, diskCapacity: 150 << 20, directory: URL.cachesDirectory.appending(path: "images"))
    cfg.httpAdditionalHeaders = [
      "User-Agent":
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
      "Accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
    ]
    return URLSession(configuration: cfg)
  }

  func load(_ url: URL) async throws -> (data: Data, mime: String) {
    var req = URLRequest(url: url)
    var (data, resp) = try await session.data(for: req)
    if let code = (resp as? HTTPURLResponse)?.statusCode, code == 401 || code == 403, let scheme = url.scheme, let host = url.host() {
      req.setValue("\(scheme)://\(host)/", forHTTPHeaderField: "Referer")
      (data, resp) = try await session.data(for: req)
    }
    guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
    return (data, http.mimeType ?? "application/octet-stream")
  }

  /// 列表用的小图：解码时就缩到最长边 400 像素，不把整张大图留在内存里
  func thumbnail(_ url: URL) async -> UIImage? {
    guard let data = try? await load(url).data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 400,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
  }
}

/// 代替 AsyncImage（它不能带请求头，也不会重试）
struct RemoteImage<Content: View, Placeholder: View>: View {
  let url: URL?
  @ViewBuilder let content: (Image) -> Content
  @ViewBuilder let placeholder: () -> Placeholder
  @State private var loaded: (url: URL, image: UIImage)?

  var body: some View {
    Group {
      if let image = current { content(Image(uiImage: image)) } else { placeholder() }
    }
    .task(id: url) {
      guard let url, current == nil, let image = await PhoneImageLoader.shared.thumbnail(url), !Task.isCancelled else { return }
      RemoteImageCache.images.setObject(image, forKey: url as NSURL)
      loaded = (url, image)
    }
  }

  private var current: UIImage? {
    guard let url else { return nil }
    if let loaded, loaded.url == url { return loaded.image }
    return RemoteImageCache.images.object(forKey: url as NSURL)
  }
}

private enum RemoteImageCache {
  static let images: NSCache<NSURL, UIImage> = {
    let c = NSCache<NSURL, UIImage>()
    c.countLimit = 200
    return c
  }()
}
