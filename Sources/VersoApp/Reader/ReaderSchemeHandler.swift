// verso-reader://app/… 从 .app 的 Contents/Resources/reader/ 提供阅读页资源。
// 用自定义 scheme 而不是 file://：CSP 的 'self' 能正常匹配，也不用给 WebView 开文件目录读权限。

import Foundation
import WebKit

final class ReaderSchemeHandler: NSObject, WKURLSchemeHandler {
  static let scheme = "verso-reader"
  static let shellURL = URL(string: "\(scheme)://app/reader-shell.html")!
  static let mime = [
    "html": "text/html; charset=utf-8",
    "css": "text/css; charset=utf-8",
    "js": "text/javascript; charset=utf-8",
    "woff2": "font/woff2",
  ]

  func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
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

  func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
