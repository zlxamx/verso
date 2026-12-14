// TranslationCoordinator 的关键路径（Claude 写）：调度、取消、流式落库、视口优先、并发上限、致命错误。
// translator.test.ts 的逐条移植在 CoordinatorTests.swift。

import Foundation
import Testing
import VersoModels
@testable import VersoTranslation

@Suite("翻译调度：关键路径")
struct CoordinatorCoreTests {
  @Test("翻完整篇：标题 + 5 段，每批 2 条 → 3 次请求；逐段事件；状态 running → done")
  func fullFlow() async throws {
    let c = try TestEnv()
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    let v = try await c.t.view(1)
    #expect(v.status == .done)
    #expect(v.counts == TranslationCounts(total: 5, done: 5, failed: 0))
    #expect(v.blocks["b0"]?.html == #"译:First paragraph with a <a href="https://example.com/x">link</a> and <strong>bold</strong>."#)
    #expect(v.titleZh == "译:Positional Embeddings")
    #expect(c.ds.calls == [["t", "b0"], ["b1", "b2"], ["b3", "b5"]])
    #expect(c.bus.blocks.count == 5)
    #expect(c.bus.titles == [1: "译:Positional Embeddings"])
    #expect(c.bus.statuses.first == .running)
    #expect(c.bus.statuses.last == .done)
    #expect(try c.row("SELECT translation_state FROM articles WHERE id = 1")?["translation_state"] == "done")
  }

  @Test("中文为主的文章：夹着几个英文小标题也标记为中文，界面禁用「翻译」（S3-17）")
  func chineseArticleFlag() async throws {
    let zh = [
      "<p>这是一篇以中文为主的周刊，介绍本周值得分享的科技内容和工具。</p>",
      "<h3>1、 Entropy</h3>", "<p>一个终端里的随机数可视化工具，可以观察熵的变化。</p>",
      "<h3>2、 RustNet</h3>", "<p>用 Rust 写的网络监控工具，按进程显示连接。</p>"
    ].joined()
    let c = try TestEnv(html: zh)
    let v = try await c.t.view(1)
    #expect(v.counts.total > 0)  // 切段器（TS 原码）仍把英文小标题算作可译段
    #expect(v.sourceIsChinese)
    #expect(try await TestEnv().t.view(1).sourceIsChinese == false)
  }

  @Test("没有 Key：立即 NO_KEY，请求数为 0（S3-03）")
  func noKey() async throws {
    let c = try TestEnv(key: false)
    await #expect(throws: VersoError(.noKey, "还没有设置 API Key。")) { try await c.t.start(1, mode: .continue, priorityBlockIds: []) }
    #expect(c.ds.calls.isEmpty)
  }

  @Test("停止后保留已翻段落，继续只发剩下的（S3-09）")
  func stopAndContinue() async throws {
    let c = try TestEnv(timeout: 5)
    c.ds.queue = [.ok, .hang]
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    while c.ds.calls.count < 2 { try await Task.sleep(for: .milliseconds(2)) }
    await c.t.stop(1)
    await c.t.idle()
    var v = try await c.t.view(1)
    #expect(v.status == .partial)
    #expect(v.counts.done == 1)
    #expect(try await c.t.estimate(1).remainingBlocks == 4)
    c.ds.calls = []
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    v = try await c.t.view(1)
    #expect(v.status == .done)
    #expect(c.ds.calls.flatMap { $0 } == ["b1", "b2", "b3", "b5"])
  }

  @Test("SSE：流没结束时已闭合的段落已落库并推事件；中途停止保留已流出的段落")
  func streamingThenStop() async throws {
    let c = try TestEnv(batchMaxItems: 5, timeout: 5)
    let head = #"{"translations":[{"id":"t","text":"译:标题"},"#
    let b0 = #"{"id":"b0","text":"译:第一段"},"#
    let rest = #"{"id":"b1","text":"译:第二段"}]}"#
    c.ds.queue = [
      .sse([DeepSeekMock.sseLine(head), DeepSeekMock.sseLine(b0), DeepSeekMock.sseLine(rest, usage: (80, 40)), "data: [DONE]\n\n"], gateAfter: 2)
    ]
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    while c.bus.blocks.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
    #expect(c.bus.blocks.map(\.id) == ["b0"])
    #expect(try await c.t.view(1).blocks["b0"]?.html == "译:第一段")
    #expect(try await c.t.view(1).titleZh == "译:标题")
    await c.t.stop(1)
    c.ds.openGate()
    await c.t.idle()
    let v = try await c.t.view(1)
    #expect(v.status == .partial)
    #expect(v.counts.done == 1)
  }

  @Test("视口优先：标题 + 优先段排在最前，第一批最多 3 条（S3-05）")
  func priority() async throws {
    let c = try TestEnv(batchMaxItems: 8)
    try await c.t.start(1, mode: .continue, priorityBlockIds: ["b3", "b5"])
    await c.t.idle()
    #expect(c.ds.calls == [["t", "b3", "b5"], ["b0", "b1", "b2"]])
  }

  @Test("同时最多 3 批在途（默认并发）")
  func concurrencyCap() async throws {
    let html = (0..<20).map { "<p>Paragraph number \($0) of the long article.</p>" }.joined()
    let c = try TestEnv(html: html, batchMaxItems: 2, concurrency: 3, timeout: 5)
    c.ds.delayMs = 20
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    #expect(c.ds.peakInFlight == 3)
    #expect(try await c.t.view(1).status == .done)
  }

  @Test("401：整篇停止，发 fatal，不再请求后续批次（S3-12）")
  func fatalAuth() async throws {
    let c = try TestEnv()
    c.ds.queue = [.status(401)]
    c.ds.fallback = .hang
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    #expect(c.bus.fatal?.error.code == .auth)
    #expect(c.ds.calls.count == 1)
    #expect(try await c.t.view(1).status != .running)
  }

  @Test("一批超时：重试 2 次后标失败（文案「请求超时」），其他批正常（S3-11）")
  func timeoutBatch() async throws {
    let c = try TestEnv()
    c.ds.queue = [.ok, .hang, .hang, .hang]
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    let v = try await c.t.view(1)
    #expect(v.status == .doneWithFailures)
    #expect(v.counts == TranslationCounts(total: 5, done: 3, failed: 2))
    #expect(v.blocks["b1"]?.error?.code == .timeout)
    #expect(v.blocks["b1"]?.error?.message == "请求超时")
  }
}
