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

/// para_hash 的算法：与 TS 版 `createHash('sha256').update(s).digest('hex').slice(0, 16)` 相同
public enum ParaHash {
  public static func of(_ input: String) -> String {
    let digest = SHA256.hash(data: Data(input.utf8))
    return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
  }
}

/// 串行复用一个 JSContext（JSContext 不能并发重入）。不注入任何网络、文件、定时器能力。
public actor DOMWorker {
  private let context: JSContext
  private let api: JSValue

  /// scriptSource：dom-worker.js 的内容
  public init(scriptSource: String) throws(VersoError) {
    guard let ctx = JSContext() else { throw .internal("JSContext 创建失败") }
    ctx.name = "VersoDOM"
    ctx.evaluateScript(scriptSource, withSourceURL: URL(string: "verso://dom-worker.js"))
    if let ex = ctx.exception { throw .internal("dom-worker.js 加载失败：\(ex)") }
    guard let api = ctx.objectForKeyedSubscript("VersoDOM"), api.isObject else {
      throw .internal("dom-worker.js 没有定义全局 VersoDOM")
    }
    self.context = ctx
    self.api = api
  }

  /// 从 .app 的 Contents/Resources 读 dom-worker.js（不用 Bundle.module）
  public init(bundle: Bundle) throws(VersoError) {
    guard let url = bundle.url(forResource: "dom-worker", withExtension: "js") else {
      throw .internal("找不到 dom-worker.js（\(bundle.bundlePath)）")
    }
    let source: String
    do { source = try String(contentsOf: url, encoding: .utf8) } catch { throw .internal("读取 dom-worker.js 失败：\(error)") }
    try self.init(scriptSource: source)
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

  // MARK: - JS 调用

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
