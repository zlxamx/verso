// verso-reader://app/… 从 App bundle 的 reader/ 子目录提供阅读页资源（同 Mac 版 Sources/VersoApp/Reader/ReaderSchemeHandler.swift，坑 6）。
// 另外提供手机专用样式 reader-phone.css（在 bundle 根目录，见 ReaderBridge.phoneStyleScript）：共享的 reader.css 不用为手机改。

import Foundation
import WebKit

final class ReaderSchemeHandler: NSObject, WKURLSchemeHandler {
  static let scheme = "verso-reader"
  static let shellURL = URL(string: "\(scheme)://app/reader-shell.html")!
  /// 只在手机上加载的样式，不在 reader/ 子目录里
  static let phoneStyle = "reader-phone.css"
  static let mime = [
    "html": "text/html; charset=utf-8",
    "css": "text/css; charset=utf-8",
    "js": "text/javascript; charset=utf-8",
    "woff2": "font/woff2",
  ]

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

  func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
