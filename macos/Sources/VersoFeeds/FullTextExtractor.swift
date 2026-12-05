// 全文抽取（S0 最小版）：URLSession 抓网页 → DOMWorker.readability。
// S1 补齐：补全相对路径、算词数、「变短即失败」、更新封面（见 src/main/services/feeds/fulltext.ts）。

public import Foundation
public import VersoDOM
public import VersoModels

public let fullTextFailedMessage = "没能抓取到全文，可能需要登录或付费。可以在浏览器中打开原文。"

public struct FullTextResult: Sendable {
  public var finalURL: String
  public var title: String?
  public var contentHtml: String
  public var fetchMs: Int
  public var extractMs: Int
}

public struct FullTextExtractor: Sendable {
  let worker: DOMWorker
  let session: URLSession

  public init(worker: DOMWorker, session: URLSession = .shared) {
    self.worker = worker
    self.session = session
  }

  public func extract(_ articleURL: String) async throws(VersoError) -> FullTextResult {
    guard let url = URL(string: articleURL), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
      throw VersoError(.fulltextFailed, fullTextFailedMessage, detail: "article url is missing or invalid")
    }
    var req = URLRequest(url: url, timeoutInterval: 15)
    req.setValue("text/html, application/xhtml+xml;q=0.9, */*;q=0.8", forHTTPHeaderField: "Accept")
    let t0 = ContinuousClock.now
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await session.data(for: req)
    } catch {
      throw VersoError(.fulltextFailed, fullTextFailedMessage, detail: "\(error)")
    }
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    let body = String(decoding: data, as: UTF8.self)
    guard (200..<300).contains(status), !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw VersoError(.fulltextFailed, fullTextFailedMessage, detail: "HTTP \(status)")
    }
    let t1 = ContinuousClock.now
    let finalURL = response.url?.absoluteString ?? articleURL
    guard let extracted = try await worker.readability(body, url: finalURL) else {
      throw VersoError(.fulltextFailed, fullTextFailedMessage, detail: "readability returned empty content")
    }
    let t2 = ContinuousClock.now
    return FullTextResult(
      finalURL: finalURL, title: extracted.title, contentHtml: extracted.contentHtml,
      fetchMs: Self.ms(t1 - t0), extractMs: Self.ms(t2 - t1))
  }

  static func ms(_ d: Duration) -> Int { Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000) }
}
