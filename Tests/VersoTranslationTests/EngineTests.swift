// 手机端的两种翻译：选哪种、没同意不发请求、系统翻译的译文怎么存。Mac 不传 system / requiresConsent，行为不变（其余测试）。
import Foundation
import Testing
import VersoModels
import VersoStorage
@testable import VersoTranslation

final class FakeSystem: SystemTranslating, @unchecked Sendable {
  private let lock = NSLock()
  private var _seen: [PromptItem] = []
  var seen: [PromptItem] { lock.withLock { _seen } }
  let error: VersoError?
  init(error: VersoError? = nil) { self.error = error }

  func translate(
    _ items: [PromptItem], separateLanguages: Bool, onItem: @escaping @Sendable (String, String) -> Void
  ) async throws(VersoError) {
    lock.withLock { _seen += items }
    if let error { throw error }
    for i in items { onItem(i.id, "译 <\(i.text)> & 完") }
  }
}

struct EngineTests {
  func coordinator(_ env: TestEnv, system: FakeSystem? = nil) -> TranslationCoordinator {
    let svc = env.settings
    return TranslationCoordinator(
      db: env.db, worker: Shared.worker, client: env.ds.client(), secrets: env.secrets,
      settings: { () throws(VersoError) in try svc.settings() }, events: env.bus, clock: FixedClock(ms: 0),
      options: TranslatorOptions(sleep: { _ in }, concurrency: 1, batchMaxItems: 2, requestTimeout: 1), system: system, requiresConsent: true)
  }

  @Test func nothingIsSentWithoutConsent() async throws {
    let env = try TestEnv()
    let t = coordinator(env)
    await #expect { try await t.start(.article(1), mode: .continue, priorityBlockIds: []) } throws: { ($0 as? VersoError)?.code == .needsConsent }
    await #expect { try await t.retryBlock(.article(1), "b0") } throws: { ($0 as? VersoError)?.code == .needsConsent }
    await #expect { _ = try await t.translateTitles([1]) } throws: { ($0 as? VersoError)?.code == .needsConsent }
    await #expect { _ = try await t.translateNote("<p>A footnote in English.</p>", of: .article(1)) } throws: { ($0 as? VersoError)?.code == .needsConsent }
    #expect(env.ds.bodies.isEmpty)
  }

  @Test func consentIsPerAddress() async throws {
    let env = try TestEnv()
    let t = coordinator(env)
    _ = try await env.settings.update { $0.aiConsentHost = $0.aiHost }
    #expect(try env.settings.settings().aiConsentHost == "api.deepseek.com")
    try await t.start(.article(1), mode: .continue, priorityBlockIds: [])
    await t.idle()
    #expect(!env.ds.bodies.isEmpty)
    _ = try await env.settings.update { $0.baseUrl = "https://other.example.com" }
    await #expect { try await t.start(.article(1), mode: .retranslate, priorityBlockIds: []) } throws: { ($0 as? VersoError)?.code == .needsConsent }
    // 没同意时「重新翻译」不能先把旧译文清掉
    #expect(try await t.view(.article(1)).counts.done > 0)
  }

  @Test func systemEngineWithoutKey() async throws {
    let env = try TestEnv(key: false)
    let system = FakeSystem()
    let t = coordinator(env, system: system)
    let e = try await t.estimate(.article(1))
    #expect(!e.usesTokens && !e.needsConfirm && e.inputTokens == 0 && e.remainingBlocks == 5)
    try await t.start(.article(1), mode: .continue, priorityBlockIds: [])
    await t.idle()
    let v = try await t.view(.article(1))
    #expect(v.status == .done)
    // 给系统的是不带标签的文字；译文里的 < & 是文字，不是标签
    #expect(system.seen.contains { $0.text == "First paragraph with a link and bold." })
    #expect(v.blocks["b0"]?.html == "译 &lt;First paragraph with a link and bold.&gt; &amp; 完")
    #expect(env.ds.bodies.isEmpty)
    #expect(try env.row("SELECT count(*) AS n FROM usage_log")?["n"] == 0)
  }

  @Test func explicitChoiceWins() async throws {
    let env = try TestEnv()
    let system = FakeSystem()
    let t = coordinator(env, system: system)
    // 有 Key、没选过 → DeepSeek（要同意）
    await #expect { try await t.start(.article(1), mode: .continue, priorityBlockIds: []) } throws: { ($0 as? VersoError)?.code == .needsConsent }
    _ = try await env.settings.update { $0.translationEngine = .system }
    try await t.start(.article(1), mode: .continue, priorityBlockIds: [])
    await t.idle()
    #expect(try await t.view(.article(1)).status == .done)
    #expect(env.ds.bodies.isEmpty)
    // 没 Key 但选了 DeepSeek → 提示填 Key
    _ = try await env.settings.update { $0.translationEngine = .deepseek }
    try env.secrets.delete()
    await #expect { try await t.start(.article(1), mode: .continue, priorityBlockIds: []) } throws: { ($0 as? VersoError)?.code == .noKey }
  }

  @Test func systemFailureStopsOnceAndIsReported() async throws {
    let env = try TestEnv(key: false)
    let system = FakeSystem(error: VersoError(.systemTranslation, "没有下载语言包。"))
    let t = coordinator(env, system: system)
    try await t.start(.article(1), mode: .continue, priorityBlockIds: [])
    await t.idle()
    // 不重试：每试一次系统都会再弹一次下载窗口
    #expect(system.seen.count <= 2)
    #expect(env.bus.events.contains { if case .translationFatal(_, let e) = $0 { e.code == .systemTranslation } else { false } })
  }
}
