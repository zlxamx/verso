// verso-reader://app/… 从 .app 的 Contents/Resources/reader/ 提供阅读页资源。
// 用自定义 scheme 而不是 file://：CSP 的 'self' 能正常匹配，也不用给 WebView 开文件目录读权限。

import Foundation
import WebKit

final class ReaderSchemeHandler: NSObject, WKURLSchemeHandler {
  static let scheme = "verso-reader"
  static let shellURL = URL(string: "\(scheme)://app/reader-shell.html")!
  static let mime = ["html": "text/html", "css": "text/css", "js": "text/javascript"]

  func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
    let name = task.request.url?.lastPathComponent ?? ""
    let ext = (name as NSString).pathExtension
    guard let type = Self.mime[ext],
      let url = Bundle.main.url(forResource: (name as NSString).deletingPathExtension, withExtension: ext, subdirectory: "reader"),
      let data = try? Data(contentsOf: url)
    else {
      task.didFailWithError(URLError(.fileDoesNotExist))
      return
    }
    let resp = HTTPURLResponse(
      url: task.request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "\(type); charset=utf-8", "Content-Length": "\(data.count)"])!
    task.didReceive(resp)
    task.didReceive(data)
    task.didFinish()
  }

  func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
