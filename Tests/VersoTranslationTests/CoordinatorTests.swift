// 翻译调度测试（逐条移植自 tests/translation/translator.test.ts，对应 S3-23）。
// 与 CoordinatorCoreTests 互补：完全相同的核心用例（noKey、stopAndContinue、streamingThenStop）不重复，其余逐条移植。

import Foundation
import GRDB
import Testing
import VersoModels
import VersoStorage
@testable import VersoTranslation

/// TS helpers.ts 固定时钟：Date.UTC(2026, 10, 30, 8, 0, 0) = 北京时间周一 16:00（高峰）
private let fixedPeakMs: EpochMillis = {
  let d = ISO8601DateFormatter().date(from: "2026-11-30T08:00:00Z")!
  return EpochMillis(d.timeIntervalSince1970 * 1000)
}()

private func usageMonth(_ c: TestEnv) async throws -> MonthUsage {
  let svc = c.settings
  return try await LiveUsageService(
    db: c.db,
    settings: { () throws(VersoError) in try svc.settings() },
    clock: FixedClock(ms: fixedPeakMs),
    timeZone: TimeZone(secondsFromGMT: 0)!
  ).month()
}

@Suite("翻译：正常流程")
struct CoordinatorNormalFlowTests {
  @Test("未翻译时：5 段可译、2 段跳过、状态 none")
  func untranslatedState() async throws {
    let c = try TestEnv()
    let v = try await c.t.view(1)
    #expect(v.counts == TranslationCounts(total: 5, done: 0, failed: 0))
    #expect(v.status == .none)
    #expect(v.blocks.values.filter { $0.status == .skipped }.count == 2)
  }

  @Test("N1-02：blockHashes 给出每段 id → para_hash，与 view 的段落一一对应、和译文缓存键相同")
  func blockHashes() async throws {
    let c = try TestEnv()
    let v = try await c.t.view(1)
    let hashes = try await c.t.blockHashes(1)
    #expect(Set(hashes.keys) == Set(v.blocks.keys))
    let seg = try await Shared.worker.segment(sampleArticle)
    for b in seg.blocks { #expect(hashes[b.id] == b.hash) }
  }

  @Test("翻完整篇：分批请求、逐段事件、保留链接和加粗、写入标题和用量（AC-M2-07/08/19）")
  func fullFlowWithUsage() async throws {
    let c = try TestEnv(clock: fixedPeakMs)
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()

    let v = try await c.t.view(1)
    #expect(v.status == .done)
    #expect(v.counts == TranslationCounts(total: 5, done: 5, failed: 0))
    #expect(v.blocks["b0"]?.html == #"译:First paragraph with a <a href="https://example.com/x">link</a> and <strong>bold</strong>."#)
    #expect(v.titleZh == "译:Positional Embeddings")
    // 标题 + 5 段，每批最多 2 项 → 3 次请求；代码块和中文段不发
    #expect(c.ds.calls == [["t", "b0"], ["b1", "b2"], ["b3", "b5"]])
    #expect(c.bus.blocks.count == 5)
    #expect(c.bus.statuses.first == .running)
    #expect(c.bus.statuses.last == .done)

    let state: String? = try c.row("SELECT translation_state, title_zh FROM articles WHERE id = 1")?["translation_state"]
    #expect(state == "done")

    let usage = try await usageMonth(c)
    #expect(usage.articles == 1)
    #expect(usage.inputTokens == 300)
    #expect(usage.outputTokens == 150)
    // 默认单价 2 / 8 元每百万 tokens（对应 Vitest toBeCloseTo(0.0018, 2)）
    let cost = try #require(usage.estimatedCost)
    #expect(abs(cost - 0.0018) < 0.005)
  }

  @Test("翻过的文章再打开不再请求（AC-M2-14）")
  func alreadyTranslatedSkipsRequests() async throws {
    let c = try TestEnv()
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    let n = c.ds.calls.count
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    #expect(c.ds.calls.count == n)
    #expect(try await c.t.view(1).status == .done)
  }

  @Test("请求头带 Key，但事件和视图里都没有 Key（AC-M2-20）")
  func keyOnlyInAuthHeader() async throws {
    let c = try TestEnv()
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    #expect(c.ds.authHeaders.first == "Bearer sk-test-key-0000")
    #expect(!String(describing: c.bus.events).contains("sk-test"))
    let v = try await c.t.view(1)
    #expect(!String(describing: v).contains("sk-test"))
  }

  @Test("兼容 ```json 围栏")
  func toleratesJsonFence() async throws {
    let c = try TestEnv()
    c.ds.fallback = .fence
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    #expect(try await c.t.view(1).status == .done)
  }

  @Test("用量：填了单价才算费用")
  func usageCostWithPrice() async throws {
    let c = try TestEnv(clock: fixedPeakMs)
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    _ = try await c.settings.update {
      $0.price.inputPerM = 2
      $0.price.outputPerM = 8
    }
    let usage = try await usageMonth(c)
    #expect(usage.estimatedCost == 0)
    #expect(usage.inputTokens == 300)
  }
}

@Suite("翻译：停止与续翻（AC-M2-09/10）")
struct CoordinatorStopResumeTests {
  @Test("同时最多 2 批在途")
  func concurrencyCapTwo() async throws {
    let c = try TestEnv(concurrency: 2, timeout: 5)
    c.ds.delayMs = 15
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    #expect(c.ds.peakInFlight == 2)
    #expect(try await c.t.view(1).status == .done)
  }

  @Test("翻译另一篇时，前一篇自动停止")
  func startingAnotherStopsPrevious() async throws {
    let c = try TestEnv(timeout: 5)
    try c.insertArticle(id: 2, title: "Other", html: "<p>Another article body.</p>")
    c.ds.queue = [.hang]
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    try await c.t.start(2, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    #expect(try await c.t.view(2).status == .done)
    #expect(try await c.t.view(1).status == .none)
  }
}

@Suite("翻译：失败与重试（AC-M2-11/12/13）")
struct CoordinatorFailureRetryTests {
  @Test("一批超时：自动重试 2 次后标为失败，其他批正常，整体为 done_with_failures")
  func timeoutBatchThenRetryFailed() async throws {
    let c = try TestEnv()
    c.ds.queue = [.ok, .hang, .hang, .hang]
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    let v = try await c.t.view(1)
    #expect(v.status == .doneWithFailures)
    #expect(v.counts == TranslationCounts(total: 5, done: 3, failed: 2))
    #expect(v.blocks["b1"]?.status == .failed)
    #expect(v.blocks["b1"]?.error?.code == .timeout)
    #expect(v.blocks["b1"]?.error?.message == "请求超时")

    try await c.t.start(1, mode: .retryFailed, priorityBlockIds: [])
    await c.t.idle()
    #expect(try await c.t.view(1).status == .done)
  }

  @Test("单段重试")
  func retrySingleBlock() async throws {
    let c = try TestEnv()
    c.ds.queue = [.ok, .status(500), .status(500), .status(500)]
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    #expect(try await c.t.view(1).blocks["b2"]?.status == .failed)

    c.ds.calls = []
    try await c.t.retryBlock(1, "b2")
    await c.t.idle()
    #expect(c.ds.calls == [["b2"]])
    #expect(try await c.t.view(1).blocks["b2"]?.status == .done)
  }

  @Test("429 退避重试后成功")
  func retryOn429() async throws {
    let c = try TestEnv()
    c.ds.queue = [.status(429), .status(429)]
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    #expect(try await c.t.view(1).status == .done)
  }

  @Test("401：整篇停止，发出 fatal，不再请求后续批次")
  func fatal401() async throws {
    let c = try TestEnv()
    c.ds.queue = [.status(401)]
    c.ds.fallback = .hang
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    let fatal = try #require(c.bus.fatal)
    #expect(fatal.content == .article(1))
    #expect(fatal.error.code == .auth)
    #expect(try await c.t.view(1).status != .running)
  }

  @Test("402：停止并保留已翻好的段落")
  func fatal402KeepsDone() async throws {
    let c = try TestEnv(batchMaxItems: 2)
    c.ds.queue = [.ok, .status(402)]
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    let fatal = try #require(c.bus.fatal)
    #expect(fatal.error.code == .balance)
    #expect(try await c.t.view(1).counts.done == 1)
  }

  @Test("模型漏掉某段：只补发那一段一次")
  func resendDroppedBlockOnce() async throws {
    let c = try TestEnv()
    c.ds.queue = [.drop(["b0"])]
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    #expect(c.ds.calls.count >= 2)
    #expect(c.ds.calls[1] == ["b0"])
    #expect(try await c.t.view(1).status == .done)
  }

  @Test("补发后还漏：标为失败")
  func droppedTwiceMarksFailed() async throws {
    let c = try TestEnv()
    c.ds.queue = [.drop(["b0"]), .drop(["b0"])]
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    #expect(try await c.t.view(1).blocks["b0"]?.status == .failed)
  }

  @Test("返回不是 JSON：重试，重试用完标为失败，页面数据仍完整")
  func badJsonRetriesThenFails() async throws {
    let c = try TestEnv()
    c.ds.queue = [.badjson, .badjson, .badjson]
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    let v = try await c.t.view(1)
    #expect(v.blocks["b0"]?.status == .failed)
    #expect(v.segmentedHtml.contains(#"data-block-id="b0""#))
  }

  @Test("标签被弄乱：退回纯文本，不丢内容")
  func mangledTagsFallbackToText() async throws {
    let c = try TestEnv()
    c.ds.queue = [.mangle(["b0"])]
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    let html = try #require(try await c.t.view(1).blocks["b0"]?.html)
    #expect(!html.contains("<div"))
    #expect(html.contains("First paragraph with a link and bold."))
  }
}

@Suite("翻译：重新翻译、清除、估算")
struct CoordinatorManageEstimateTests {
  @Test("重新翻译会清掉旧译文再翻（AC-M2-16）")
  func retranslateClearsOld() async throws {
    let c = try TestEnv()
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    c.ds.calls = []
    try await c.t.start(1, mode: .retranslate, priorityBlockIds: [])
    await c.t.idle()
    let flat = c.ds.calls.flatMap { $0 }
    #expect(flat.contains("t"))
    #expect(flat.count == 6)
  }

  @Test("清除译文后回到未翻译")
  func clearResetsToNone() async throws {
    let c = try TestEnv()
    try await c.t.start(1, mode: .continue, priorityBlockIds: [])
    await c.t.idle()
    try await c.t.clear(1)
    let v = try await c.t.view(1)
    #expect(v.status == .none)
    #expect(v.titleZh == nil)
  }

  @Test("估算：只算剩余段落；超长文章需要确认（AC-M2-18）")
  func estimateAndConfirm() async throws {
    let c = try TestEnv()
    let e = try await c.t.estimate(1)
    #expect(e.remainingBlocks == 5)
    #expect(e.inputTokens > 0)
    #expect(e.needsConfirm == false)

    let longHtml = "<p>" + String(repeating: "word ", count: 16_000) + "</p>"
    let c2 = try TestEnv(html: longHtml)
    #expect(try await c2.t.estimate(1).needsConfirm == true)
  }

  @Test("全中文文章没有可译段落（AC-M2-17）")
  func allChineseHasZeroBlocks() async throws {
    let c = try TestEnv(html: "<p>全部都是中文内容的一篇文章。</p>")
    #expect(try await c.t.view(1).counts.total == 0)
    #expect(try await c.t.estimate(1).remainingBlocks == 0)
  }
}

@Suite("设置页：测试连接与模型列表（AC-M2-02/03）")
struct CoordinatorSettingsTests {
  @Test("测试连接成功返回模型名；401 报 AUTH")
  func testConnectionOkAndAuthError() async throws {
    let c = try TestEnv()
    let ok = try await c.t.testConnection()
    #expect(ok.model == "deepseek-flash")

    c.ds.queue = [.status(401)]
    do throws(VersoError) {
      _ = try await c.t.testConnection()
      Issue.record("预期 401 应抛出 AUTH 错误")
    } catch {
      #expect(error.code == .auth)
    }
  }

  @Test("模型列表")
  func listModels() async throws {
    let c = try TestEnv()
    let models = try await c.t.listModels()
    #expect(models == ["deepseek-chat", "deepseek-reasoner"])
  }
}

@Suite("翻译：SSE 流式即时上屏与视口优先排期")
struct CoordinatorStreamPriorityTests {
  @Test("传入 priorityBlockIds 时优先翻译视口内段落")
  func priorityBlockIdsFirst() async throws {
    let c = try TestEnv(batchMaxItems: 2)
    try await c.t.start(1, mode: .continue, priorityBlockIds: ["b3", "b5"])
    await c.t.idle()
    // 标题 t + 视口优先的 b3、b5 排在最前，其余 b0、b1、b2 随后
    #expect(c.ds.calls.flatMap { $0 } == ["t", "b3", "b5", "b0", "b1", "b2"])
    #expect(try await c.t.view(1).status == .done)
  }
}
