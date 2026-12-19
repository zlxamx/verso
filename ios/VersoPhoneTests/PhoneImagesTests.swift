// 图床拒绝空 Referer 时的重试，和阅读页图片代理的地址校验。不联网：请求由 RefererGate 应答。
import Foundation
import Testing
import UIKit
@testable import VersoPhone

@MainActor
struct PhoneImagesTests {
  private var loader: PhoneImageLoader {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.protocolClasses = [RefererGate.self]
    return PhoneImageLoader(session: URLSession(configuration: cfg))
  }

  @Test func retriesWithSameOriginRefererOn403() async throws {
    let r = try await loader.load(URL(string: "https://img.test/a.png")!)
    #expect(r.mime == "image/png")
    #expect(r.data == RefererGate.png)
    #expect(await loader.thumbnail(URL(string: "https://img.test/a.png")!) != nil)
  }

  @Test func stillFailsWhenRefererDoesNotHelp() async {
    await #expect(throws: URLError.self) { try await loader.load(URL(string: "https://blocked.test/a.png")!) }
  }

  @Test func proxyTargetOnlyAcceptsHTTPImages() {
    let target = { ReaderSchemeHandler.proxyTarget(URL(string: $0)) }
    #expect(
      target("verso-reader://app/image-proxy?url=https%3A%2F%2Fcdnfile.sspai.com%2Fa.png%3FimageView2%2F2%2Fw%2F1120")?.absoluteString
        == "https://cdnfile.sspai.com/a.png?imageView2/2/w/1120")
    for bad in [
      "verso-reader://app/image-proxy?url=file%3A%2F%2F%2Fetc%2Fpasswd", "verso-reader://app/image-proxy?url=javascript%3Aalert(1)",
      "verso-reader://app/image-proxy", "verso-reader://app/reader-shell.html?url=https%3A%2F%2Fa.com%2Fb.png",
    ] { #expect(target(bad) == nil, "应拒绝 \(bad)") }
  }
}

nonisolated final class RefererGate: URLProtocol {
  static let png = Data(
    base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let ok = request.value(forHTTPHeaderField: "Referer") == "https://img.test/"
    let resp = HTTPURLResponse(
      url: request.url!, statusCode: ok ? 200 : 403, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": ok ? "image/png" : "text/html"])!
    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: ok ? Self.png : Data("no".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
