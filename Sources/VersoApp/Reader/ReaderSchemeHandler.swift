// verso-reader://app/… 从 .app 的 Contents/Resources/reader/ 提供阅读页资源；
// verso-reader://app/image-proxy?url=… 供正文图片加载失败时回退代理，复用 VersoImagePipeline 的
// 浏览器请求头、403 自动补同源 Referer 重试与磁盘缓存。
// verso-reader://app/book/<书 id>/<包里的路径> 供图书阅读页取书内图片：只给当前这本，而且只给图片。
// 用自定义 scheme 而不是 file://：CSP 的 'self' 能正常匹配，也不用给 WebView 开文件目录读权限。

import Foundation
import Nuke
import VersoModels
import WebKit

final class ReaderSchemeHandler: NSObject, WKURLSchemeHandler {
  static let scheme = "verso-reader"
  static let shellURL = URL(string: "\(scheme)://app/reader-shell.html")!
  static let bookShellURL = URL(string: "\(scheme)://app/book-shell.html")!
  static let imageProxyPath = "/image-proxy"
  static let mime = [
    "html": "text/html; charset=utf-8",
    "css": "text/css; charset=utf-8",
    "js": "text/javascript; charset=utf-8",
    "woff2": "font/woff2",
  ]

  /// 正在读的书；nil = 读文章
  private let book: (id: Int64, images: any BookImageProviding)?

  init(book: (id: Int64, images: any BookImageProviding)? = nil) { self.book = book }

  /// 追踪进行中的异步代理任务，防止 stop 后继续向已终止的 WKURLSchemeTask 回调导致 WebKit 异常。
  private var activeTasks: [ObjectIdentifier: Task<Void, Never>] = [:]

  /// 从代理 URL 中解析并校验目标图片地址（仅允许 http / https）。
  static func proxyTargetURL(from requestURL: URL?) -> URL? {
    guard let requestURL,
      requestURL.scheme?.lowercased() == scheme,
      requestURL.host?.lowercased() == "app",
      requestURL.path == imageProxyPath,
      let components = URLComponents(url: requestURL, resolvingAgainstBaseURL: false),
      let raw = components.queryItems?.first(where: { $0.name == "url" })?.value,
      let target = URL(string: raw),
      let targetScheme = target.scheme?.lowercased(),
      targetScheme == "http" || targetScheme == "https",
      target.host != nil
    else {
      return nil
    }
    return target
  }

  func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
    if task.request.url?.path == Self.imageProxyPath {
      // 书里不加载任何远程资源，代理也不行
      if book == nil { handleImageProxy(task) } else { task.didFailWithError(URLError(.noPermissionsToReadFile)) }
      return
    }
    if task.request.url?.path.hasPrefix("/book/") == true {
      handleBookImage(task)
      return
    }

    let rawComponents = (task.request.url?.path ?? "")
      .split(separator: "/")
      .map(String.init)
    guard !rawComponents.isEmpty,
      rawComponents.count <= 2,
      rawComponents.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
    else {
      task.didFailWithError(URLError(.fileDoesNotExist))
      return
    }
    let name = rawComponents.last!
    let subdir = rawComponents.count == 2 ? "reader/\(rawComponents[0])" : "reader"
    let ext = (name as NSString).pathExtension.lowercased()
    guard let type = Self.mime[ext],
      let url = Bundle.main.url(forResource: (name as NSString).deletingPathExtension, withExtension: ext, subdirectory: subdir),
      let data = try? Data(contentsOf: url)
    else {
      task.didFailWithError(URLError(.fileDoesNotExist))
      return
    }
    let resp = HTTPURLResponse(
      url: task.request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": type, "Content-Length": "\(data.count)"])!
    task.didReceive(resp)
    task.didReceive(data)
    task.didFinish()
  }

  func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
    let key = ObjectIdentifier(task as AnyObject)
    activeTasks.removeValue(forKey: key)?.cancel()
  }

  private func handleBookImage(_ task: any WKURLSchemeTask) {
    guard let book, let url = task.request.url, let target = BookImageURL.parse(url.absoluteString), target.bookId == book.id else {
      task.didFailWithError(URLError(.noPermissionsToReadFile))
      return
    }
    let key = ObjectIdentifier(task as AnyObject)
    activeTasks[key] = Task { @MainActor [weak self] in
      let image = try? await book.images.image(bookId: target.bookId, path: target.path)
      // 已被 stop 的任务不能再回调
      guard let self, self.activeTasks.removeValue(forKey: key) != nil else { return }
      guard let image else {
        task.didFailWithError(URLError(.fileDoesNotExist))
        return
      }
      task.didReceive(
        HTTPURLResponse(
          url: url, statusCode: 200, httpVersion: "HTTP/1.1",
          headerFields: ["Content-Type": image.mimeType, "Content-Length": "\(image.data.count)", "X-Content-Type-Options": "nosniff"])!)
      task.didReceive(image.data)
      task.didFinish()
    }
  }

  private func handleImageProxy(_ task: any WKURLSchemeTask) {
    guard let requestURL = task.request.url,
      let targetURL = Self.proxyTargetURL(from: requestURL)
    else {
      task.didFailWithError(URLError(.badURL))
      return
    }

    let key = ObjectIdentifier(task as AnyObject)
    let work = Task { @MainActor [weak self] in
      do {
        let (data, response) = try await ImagePipeline.shared.data(for: ImageRequest(url: targetURL))
        guard let self, self.activeTasks.removeValue(forKey: key) != nil else { return }
        let contentType = response?.mimeType ?? "application/octet-stream"
        let httpResp = HTTPURLResponse(
          url: requestURL,
          statusCode: 200,
          httpVersion: "HTTP/1.1",
          headerFields: [
            "Content-Type": contentType,
            "Content-Length": "\(data.count)",
          ]
        )!
        task.didReceive(httpResp)
        task.didReceive(data)
        task.didFinish()
      } catch {
        guard let self, self.activeTasks.removeValue(forKey: key) != nil else { return }
        task.didFailWithError(error)
      }
    }
    activeTasks[key] = work
  }
}
