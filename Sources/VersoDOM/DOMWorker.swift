// JavaScriptCore 里跑打包好的 dom-worker.js（linkedom + 原版 segmenter.ts + Readability），契约 §3。
// 切段、译文还原、全文抽取与 TS 版是同一份代码，para_hash 才能和旧译文缓存逐字节对上。

public import Foundation
public import VersoModels
import CryptoKit
import JavaScriptCore

public struct SegBlock: Equatable, Sendable, Codable {
  public enum Kind: String, Codable, Sendable { case heading, text }
  /// "b0"…
  public var id: String
  /// 发给模型：只保留 a[data-i] / strong / em / code / sup / sub
  public var source: String
  /// source 里 <a data-i="n"> 对应的真实地址
  public var links: [String]
  /// 纯文本，用于估算和上下文
  public var text: String
  /// sha256(hashInput 的 UTF-8).hex 前 16 位 —— 译文缓存键 para_hash
  public var hash: String
  public var kind: Kind
  public var skipped: Bool
}

public struct Segmented: Sendable {
  public var segmentedHtml: String
  public var blocks: [SegBlock]
}

public struct Restored: Equatable, Sendable, Codable {
  public var html: String
  public var plainFallback: Bool
}

public struct Extracted: Equatable, Sendable, Codable {
  public var title: String?
  public var contentHtml: String
}

public struct HTMLProcessInput: Codable, Sendable, Equatable {
  public var rawHtml: String
  public var baseUrl: String?
  public var snippetFallback: String?
  public var needImage: Bool
  public init(rawHtml: String, baseUrl: String?, snippetFallback: String?, needImage: Bool) {
    self.rawHtml = rawHtml
    self.baseUrl = baseUrl
    self.snippetFallback = snippetFallback
    self.needImage = needImage
  }
  // 可选值也要写成 null（JS 侧用 ?? / 真值判断，undefined 和 null 等价，这里只为与 TS 的 JSON 一致）
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(rawHtml, forKey: .rawHtml)
    try c.encode(baseUrl, forKey: .baseUrl)
    try c.encode(snippetFallback, forKey: .snippetFallback)
    try c.encode(needImage, forKey: .needImage)
  }
  enum CodingKeys: String, CodingKey { case rawHtml, baseUrl, snippetFallback, needImage }
}

public struct HTMLProcessOutput: Codable, Sendable, Equatable {
  public var contentHtml: String
  public var plainText: String
  public var snippet: String
  public var wordCount: Int
  public var firstImageUrl: String?
}

public struct HTMLLinks: Codable, Sendable, Equatable {
  public var feedUrls: [String]
  public var iconUrl: String?
}

public struct FullTextExtraction: Codable, Sendable, Equatable {
  public var ok: Bool
  public var contentHtml: String?
  public var wordCount: Int?
  public var detail: String?
}

/// 整页里取出的一篇（page.ts）
public struct PageContent: Codable, Sendable, Equatable {
  public enum Status: String, Codable, Sendable { case ok, blocked, deleted, `private`, paid, empty }
  public var status: Status
  public var title: String
  public var site: String
  public var author: String
  /// 毫秒；0 = 不知道
  public var publishedAt: Double
  public var contentHtml: String
}

/// 入库前的 HTML 处理（FeedParser 用；DOMWorker 实现，测试也用真的 DOMWorker）
public protocol ArticleHTMLProcessing: Sendable {
  func processArticles(_ inputs: [HTMLProcessInput]) async throws(VersoError) -> [HTMLProcessOutput]
}

extension DOMWorker: ArticleHTMLProcessing {}

/// para_hash 的算法：与 TS 版 `createHash('sha256').update(s).digest('hex').slice(0, 16)` 相同
public enum ParaHash {
  public static func of(_ input: String) -> String {
    let digest = SHA256.hash(data: Data(input.utf8))
    return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
  }
}

/// 串行复用一个 JSContext（JSContext 不能并发重入）。不注入任何网络、文件、定时器能力。
public actor DOMWorker {
  private var loaded: (context: JSContext, api: JSValue)?
  /// 懒加载时还没执行的 dom-worker.js 源码（S5-06：不在启动时占主线程建 JSContext）
  private var pendingSource: String?

  /// scriptSource：dom-worker.js 的内容。立即建 JSContext 并执行，脚本有错当场抛出。
  public init(scriptSource: String) throws(VersoError) {
    loaded = try Self.load(scriptSource)
  }

  /// 从 .app 的 Contents/Resources 读 dom-worker.js（不用 Bundle.module）。
  /// lazy = true 时只读文件，JSContext 在第一次调用时（在这个 actor 自己的后台执行器上）才建。
  public init(bundle: Bundle, lazy: Bool = false) throws(VersoError) {
    guard let url = bundle.url(forResource: "dom-worker", withExtension: "js") else {
      throw .internal("找不到 dom-worker.js（\(bundle.bundlePath)）")
    }
    let source: String
    do { source = try String(contentsOf: url, encoding: .utf8) } catch { throw .internal("读取 dom-worker.js 失败：\(error)") }
    if lazy { pendingSource = source } else { loaded = try Self.load(source) }
  }

  /// 提前建好 JSContext（启动后空闲时调用，第一次打开文章不用等）
  public func warmUp() {
    _ = try? ensureLoaded()
  }

  private static func load(_ scriptSource: String) throws(VersoError) -> (context: JSContext, api: JSValue) {
    guard let ctx = JSContext() else { throw .internal("JSContext 创建失败") }
    ctx.name = "VersoDOM"
    // JavaScriptCore 没有 URL：注入 Swift 的 WHATWGURL，dom-worker.js 开头的垫片据此定义 globalThis.URL（纯计算，不联网）
    let parseURL: @convention(block) (String, JSValue) -> Any = { input, base in
      let b: String? = base.isNull || base.isUndefined ? nil : base.toString()
      guard let u = WHATWGURL(input, base: b) else { return NSNull() }
      return [
        "href": u.href, "protocol": u.protocol, "username": u.username, "password": u.password, "host": u.host,
        "hostname": u.hostname, "port": u.port, "pathname": u.pathname, "search": u.search, "hash": u.hash, "origin": u.origin,
      ]
    }
    ctx.setObject(parseURL, forKeyedSubscript: "__versoParseURL" as NSString)
    ctx.evaluateScript(scriptSource, withSourceURL: URL(string: "verso://dom-worker.js"))
    if let ex = ctx.exception { throw .internal("dom-worker.js 加载失败：\(ex)") }
    guard let api = ctx.objectForKeyedSubscript("VersoDOM"), api.isObject else {
      throw .internal("dom-worker.js 没有定义全局 VersoDOM")
    }
    return (ctx, api)
  }

  private func ensureLoaded() throws(VersoError) -> (context: JSContext, api: JSValue) {
    if let loaded { return loaded }
    guard let source = pendingSource else { throw .internal("dom-worker 没有脚本") }
    let l = try Self.load(source)
    loaded = l
    pendingSource = nil
    return l
  }

  public func segment(_ html: String) throws(VersoError) -> Segmented {
    let raw: RawSegmented = try call("segment", ["html": html])
    let blocks = raw.blocks.map {
      SegBlock(id: $0.id, source: $0.source, links: $0.links, text: $0.text, hash: ParaHash.of($0.hashInput), kind: $0.kind, skipped: $0.skipped)
    }
    return Segmented(segmentedHtml: raw.segmentedHtml, blocks: blocks)
  }

  public func restore(_ translated: String, source: String, links: [String]) throws(VersoError) -> Restored {
    try call("restore", RestoreInput(translated: translated, source: source, links: links))
  }

  /// nil = 抽不到正文
  public func readability(_ html: String, url: String) throws(VersoError) -> Extracted? {
    try call("readability", ["html": html, "url": url])
  }

  // MARK: - 订阅源 HTML（html.ts / discover.ts / parser.ts 的原版代码）

  /// processArticleHtml 批量版：输出顺序与输入相同
  public func processArticles(_ inputs: [HTMLProcessInput]) throws(VersoError) -> [HTMLProcessOutput] {
    guard !inputs.isEmpty else { return [] }
    return try call("processArticles", inputs)
  }

  public func htmlToPlainText(_ html: String) throws(VersoError) -> String {
    try call("htmlToPlainText", ["html": html])
  }

  public func extractFirstHtmlImage(_ html: String, baseUrl: String?) throws(VersoError) -> String? {
    try call("extractFirstHtmlImage", FirstImageInput(html: html, baseUrl: baseUrl))
  }

  public func extractHtmlLinks(_ html: String, pageUrl: String) throws(VersoError) -> HTMLLinks {
    try call("extractHtmlLinks", ["html": html, "pageUrl": pageUrl])
  }

  /// 抓到网页后的全文抽取（fulltext.ts）：nil = 抽不到或比原内容短，detail 写进 reason
  public func extractFullText(_ html: String, baseUrl: String, existingHtml: String) throws(VersoError) -> FullTextExtraction {
    try call("extractFullText", ["html": html, "baseUrl": baseUrl, "existingHtml": existingHtml])
  }

  /// 存下单个网页：标题、作者、日期、正文；公众号单独处理。url 是跳转后的地址
  public func extractPage(_ html: String, url: String) throws(VersoError) -> PageContent {
    try call("extractPage", ["html": html, "url": url])
  }

  // MARK: - JS 调用

  private struct FirstImageInput: Encodable {
    var html: String
    var baseUrl: String?
    func encode(to encoder: any Encoder) throws {
      var c = encoder.container(keyedBy: CodingKeys.self)
      try c.encode(html, forKey: .html)
      try c.encode(baseUrl, forKey: .baseUrl)
    }
    enum CodingKeys: String, CodingKey { case html, baseUrl }
  }

  private struct RawBlock: Decodable {
    var id: String, source: String, links: [String], text: String, hashInput: String
    var kind: SegBlock.Kind, skipped: Bool
  }
  private struct RawSegmented: Decodable { var segmentedHtml: String; var blocks: [RawBlock] }
  private struct RestoreInput: Encodable { var translated: String; var source: String; var links: [String] }

  private func call<In: Encodable, Out: Decodable>(_ fn: String, _ input: In) throws(VersoError) -> Out {
    let json: String
    do {
      json = String(decoding: try JSONEncoder().encode(input), as: UTF8.self)
    } catch {
      throw .internal("\(fn) 入参编码失败：\(error)")
    }
    let (context, api) = try ensureLoaded()
    context.exception = nil
    let result = api.invokeMethod(fn, withArguments: [json])
    if let ex = context.exception {
      let stack = ex.objectForKeyedSubscript("stack")?.toString() ?? ""
      context.exception = nil
      throw .internal("dom-worker \(fn) 出错：\(ex) \(stack)")
    }
    guard let result, result.isString, let text = result.toString() else {
      throw .internal("dom-worker \(fn) 没有返回字符串")
    }
    do {
      return try JSONDecoder().decode(Out.self, from: Data(text.utf8))
    } catch {
      throw .internal("dom-worker \(fn) 返回值解析失败：\(error)")
    }
  }
}
