// S0-04 / S0-06：DOMWorker 的输出与 TS 版基准文件（make golden 生成）逐字节相同。
import Foundation
import Testing
import VersoDOM
import VersoModels

enum Paths {
  static let macos = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  static let golden = macos.appending(path: "Tests/Golden")
  static let workerScript = macos.appending(path: "Sources/VersoDOM/Resources/dom-worker.js")

  static func files(_ dir: String) -> [String] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: golden.appending(path: dir).path)) ?? []
    return names.filter { $0.hasSuffix(".json") }.sorted()
  }
}

let sharedWorker: DOMWorker = {
  let source = try! String(contentsOf: Paths.workerScript, encoding: .utf8)
  return try! DOMWorker(scriptSource: source)
}()

private func load<T: Decodable>(_ type: T.Type, _ dir: String, _ name: String) throws -> T {
  try JSONDecoder().decode(T.self, from: Data(contentsOf: Paths.golden.appending(path: "\(dir)/\(name)")))
}

struct SegmentGolden: Decodable {
  struct Output: Decodable { var segmentedHtml: String; var blocks: [SegBlock] }
  var input: String
  var output: Output
}

struct RestoreGolden: Decodable {
  struct Input: Decodable { var translated: String; var source: String; var links: [String] }
  var input: Input
  var output: Restored
}

struct ReadabilityGolden: Decodable {
  struct Input: Decodable { var html: String; var url: String }
  var input: Input
  var output: Extracted?
}

@Suite("基准一致性")
struct GoldenTests {
  @Test("基准文件齐全")
  func goldenFilesExist() {
    #expect(Paths.files("segment").count >= 26)
    #expect(Paths.files("restore").count >= 11)
    #expect(Paths.files("readability").count == 2)
  }

  @Test("segment 与 TS 版逐字节相同", arguments: Paths.files("segment"))
  func segment(_ name: String) async throws {
    let g = try load(SegmentGolden.self, "segment", name)
    let r = try await sharedWorker.segment(g.input)
    #expect(r.segmentedHtml == g.output.segmentedHtml)
    #expect(r.blocks.count == g.output.blocks.count)
    for (a, b) in zip(r.blocks, g.output.blocks) {
      #expect(a == b, "\(name) \(b.id)")
    }
  }

  @Test("restore 与 TS 版逐字节相同", arguments: Paths.files("restore"))
  func restore(_ name: String) async throws {
    let g = try load(RestoreGolden.self, "restore", name)
    let r = try await sharedWorker.restore(g.input.translated, source: g.input.source, links: g.input.links)
    #expect(r == g.output)
  }

  @Test("readability 与 TS 版逐字节相同", arguments: Paths.files("readability"))
  func readability(_ name: String) async throws {
    let g = try load(ReadabilityGolden.self, "readability", name)
    let r = try await sharedWorker.readability(g.input.html, url: g.input.url)
    #expect(r == g.output)
  }
}

@Suite("DOMWorker 行为")
struct DOMWorkerTests {
  @Test("para_hash 算法与 Node 的 sha256 前 16 位相同")
  func hash() {
    // node -e "console.log(require('crypto').createHash('sha256').update('Hello 世界 👋').digest('hex').slice(0,16))"
    #expect(ParaHash.of("Hello 世界 👋") == "99d1ea825e507fb1")
    #expect(ParaHash.of("") == "e3b0c44298fc1c14")
  }

  @Test("书里藏起来的段落不翻译，切段和 hash 不变")
  func hiddenParagraphs() async throws {
    func html(_ attr: String) -> String { "<p>The first paragraph.</p><p\(attr)>A hidden paragraph.</p><div\(attr)><p>Inside a hidden box.</p></div>" }
    let plain = try await sharedWorker.segment(html("")), hidden = try await sharedWorker.segment(html(" data-verso-hidden=\"\""))
    #expect(plain.blocks.map(\.skipped) == [false, false, false] && hidden.blocks.map(\.skipped) == [false, true, true])
    #expect(plain.blocks.map(\.hash) == hidden.blocks.map(\.hash))
  }

  @Test("JS 异常包成 INTERNAL")
  func jsErrorIsInternal() async throws {
    let w = try DOMWorker(scriptSource: "globalThis.VersoDOM = { segment() { throw new Error('boom') } }")
    do {
      _ = try await w.segment("<p>x</p>")
      Issue.record("应当抛错")
    } catch {
      #expect(error.code == .internal)
      #expect(error.detail?.contains("boom") == true)
    }
  }

  @Test("缺少 VersoDOM 全局对象时初始化失败")
  func missingGlobal() {
    #expect(throws: (any Error).self) { try DOMWorker(scriptSource: "var x = 1") }
  }

  @Test("JSContext 里没有网络和定时器能力")
  func noSideEffectAPIs() async throws {
    let probe = "globalThis.VersoDOM = { segment() { return JSON.stringify({segmentedHtml: [typeof fetch, typeof XMLHttpRequest, typeof setTimeout, typeof require].join(','), blocks: []}) } }"
    let w = try DOMWorker(scriptSource: probe)
    let r = try await w.segment("")
    #expect(r.segmentedHtml == "undefined,undefined,undefined,undefined")
  }
}
