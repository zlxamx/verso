// verso-reader://app/… 从 App bundle 的 reader/ 子目录提供阅读页资源（同 Mac 版 Sources/VersoApp/Reader/ReaderSchemeHandler.swift，坑 6）。
// 另外提供手机专用样式 reader-phone.css（在 bundle 根目录，见 ReaderBridge.phoneStyleScript）：共享的 reader.css 不用为手机改。
// verso-reader://app/image-proxy?url=…：正文图片加载失败时 reader-bridge.js 改走这里，由 PhoneImageLoader 补 Referer 重试。

import Foundation
import WebKit

final class ReaderSchemeHandler: NSObject, WKURLSchemeHandler {
  static let scheme = "verso-reader"
  static let shellURL = URL(string: "\(scheme)://app/reader-shell.html")!
  /// 只在手机上加载的样式，不在 reader/ 子目录里
  static let phoneStyle = "reader-phone.css"
  static let imageProxyPath = "/image-proxy"
  static let mime = [
    "html": "text/html; charset=utf-8",
    "css": "text/css; charset=utf-8",
    "js": "text/javascript; charset=utf-8",
    "woff2": "font/woff2",
  ]

  private let images: PhoneImageLoader
  /// 进行中的图片代理；停止后的 WKURLSchemeTask 不能再回调，否则 WebKit 抛异常
  private var proxyTasks: [ObjectIdentifier: Task<Void, Never>] = [:]

  init(images: PhoneImageLoader = .shared) { self.images = images }

  /// 代理地址里的目标图片，只认 http / https
  static func proxyTarget(_ url: URL?) -> URL? {
    guard let url, url.host() == "app", url.path == imageProxyPath,
      let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value,
      let target = URL(string: raw), ["http", "https"].contains(target.scheme?.lowercased()), target.host() != nil
    else { return nil }
    return target
  }

  /// 路径 → bundle 里的文件；不认识或越界的返回 nil
  static func fileURL(forPath path: String, bundle: Bundle = .main) -> URL? {
    let parts = path.split(separator: "/").map(String.init)
    guard !parts.isEmpty, parts.count <= 2, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
    let name = parts.last!
    let base = (name as NSString).deletingPathExtension
    let ext = (name as NSString).pathExtension.lowercased()
    guard mime[ext] != nil else { return nil }
    if parts.count == 1, name == phoneStyle { return bundle.url(forResource: base, withExtension: ext) }
    let subdir = parts.count == 2 ? "reader/\(parts[0])" : "reader"
    return bundle.url(forResource: base, withExtension: ext, subdirectory: subdir)
  }

  func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
    if let reqURL = task.request.url, let target = Self.proxyTarget(reqURL) {
      proxy(task, reqURL, target)
      return
    }
    guard let reqURL = task.request.url, let url = Self.fileURL(forPath: reqURL.path), let data = try? Data(contentsOf: url),
      let type = Self.mime[url.pathExtension.lowercased()]
    else {
      task.didFailWithError(URLError(.fileDoesNotExist))
      return
    }
    let resp = HTTPURLResponse(
      url: reqURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type, "Content-Length": "\(data.count)"])!
    task.didReceive(resp)
    task.didReceive(data)
    task.didFinish()
  }

  func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
    proxyTasks.removeValue(forKey: ObjectIdentifier(task))?.cancel()
  }

  private func proxy(_ task: any WKURLSchemeTask, _ reqURL: URL, _ target: URL) {
    let key = ObjectIdentifier(task)
    proxyTasks[key] = Task { [weak self, images] in
      let result: Result<(data: Data, mime: String), any Error>
      do { result = .success(try await images.load(target)) } catch { result = .failure(error) }
      guard let self, self.proxyTasks.removeValue(forKey: key) != nil else { return }
      switch result {
      case .success(let r):
        let resp = HTTPURLResponse(
          url: reqURL, statusCode: 200, httpVersion: "HTTP/1.1",
          headerFields: ["Content-Type": r.mime, "Content-Length": "\(r.data.count)"])!
        task.didReceive(resp)
        task.didReceive(r.data)
        task.didFinish()
      case .failure(let e):
        task.didFailWithError(e)
      }
    }
  }
}
