// ReaderSchemeHandler 图片代理 URL 解析与安全校验测试。

import Foundation
import Testing

@testable import VersoApp

struct ReaderSchemeHandlerTests {
  @Test func proxyTargetURLAcceptsHttpAndHttps() {
    let raw = "https://cdnfile.sspai.com/2026/12/06/demo.png?imageView2/2/w/1120/q/90"
    let encoded = raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
    let req = URL(string: "verso-reader://app/image-proxy?url=\(encoded)")!
    #expect(ReaderSchemeHandler.proxyTargetURL(from: req)?.absoluteString == raw)

    let httpReq = URL(string: "verso-reader://app/image-proxy?url=http%3A%2F%2Fexample.com%2Fa.jpg")!
    #expect(ReaderSchemeHandler.proxyTargetURL(from: httpReq)?.absoluteString == "http://example.com/a.jpg")
  }

  @Test func proxyTargetURLRejectsUnsafeSchemesAndInvalidPaths() {
    let badCases = [
      "verso-reader://app/image-proxy?url=file%3A%2F%2F%2Fetc%2Fpasswd",
      "verso-reader://app/image-proxy?url=javascript%3Aalert(1)",
      "verso-reader://app/image-proxy?url=data%3Aimage%2Fpng%3Bbase64%2CAAA",
      "verso-reader://app/image-proxy?url=https%3A%2F%2F",
      "verso-reader://app/image-proxy",
      "verso-reader://other/image-proxy?url=https%3A%2F%2Fexample.com%2Fa.jpg",
      "verso-reader://app/reader-shell.html?url=https%3A%2F%2Fexample.com%2Fa.jpg",
    ]
    for raw in badCases {
      #expect(ReaderSchemeHandler.proxyTargetURL(from: URL(string: raw)) == nil, "应拒绝 \(raw)")
    }
  }
}
