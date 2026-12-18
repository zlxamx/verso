// M3 设置页「翻译」：Key 存进 SecretStore（测试用内存版）、保存后自动校验、清除、空 Key 报错、设置项写库。
import Foundation
import Testing
import VersoModels
import VersoStorage
@testable import VersoPhone

@MainActor
struct TranslationSettingsTests {
  func make(test: Result<ConnectionTest, VersoError> = .success(ConnectionTest(latencyMs: 1200, model: "deepseek-flash")))
    throws -> (TranslationSettingsModel, InMemorySecretStore, URL)
  {
    let dir = FileManager.default.temporaryDirectory.appending(path: "verso-phone-settings-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let db = try LibraryDatabase.open(path: dir.appending(path: "rss.db").path)
    let secrets = InMemorySecretStore()
    let m = TranslationSettingsModel(service: LiveSettingsService(db, secrets: secrets), testConnection: { test })
    return (m, secrets, dir)
  }

  @Test func saveKeyStoresMaskedAndVerifies() async throws {
    let (m, secrets, dir) = try make()
    defer { try? FileManager.default.removeItem(at: dir) }
    await m.load()
    #expect(m.editingKey)
    m.keyDraft = "  sk-abcdefgh12345678  "
    await m.saveKey()
    #expect(try secrets.read() == "sk-abcdefgh12345678")
    #expect(m.keyStatus.configured)
    #expect(m.keyStatus.masked?.hasSuffix("5678") == true)
    #expect(m.keyDraft.isEmpty)
    #expect(!m.editingKey)
    #expect(m.test == .ok("连接正常，模型可用（1.2 秒）"))
  }

  @Test func emptyKeyIsRejected() async throws {
    let (m, secrets, dir) = try make()
    defer { try? FileManager.default.removeItem(at: dir) }
    m.keyDraft = "   "
    await m.saveKey()
    #expect(m.keyError == "请粘贴 API Key。")
    #expect(try secrets.read() == nil)
  }

  @Test func authFailureMessageAndClear() async throws {
    let (m, secrets, dir) = try make(test: .failure(VersoError(.auth, "API Key 无效")))
    defer { try? FileManager.default.removeItem(at: dir) }
    m.keyDraft = "sk-wrong-key-0000"
    await m.saveKey()
    #expect(m.test == .fail("连接失败：API Key 未通过验证（401）。请检查 Key 和接口地址。"))
    await m.clearKey()
    #expect(try secrets.read() == nil)
    #expect(!m.keyStatus.configured)
    #expect(m.editingKey)
  }

  @Test func settingsAreWrittenToDatabase() async throws {
    let (m, _, dir) = try make()
    defer { try? FileManager.default.removeItem(at: dir) }
    await m.load()
    m.update { $0.translationStyle = .literal }
    m.baseUrlDraft = "http://127.0.0.1:8766"
    await m.commitBaseUrl()
    try await Task.sleep(for: .milliseconds(300))
    let db = try LibraryDatabase.open(path: dir.appending(path: "rss.db").path)
    let saved = try LiveSettingsService(db, secrets: InMemorySecretStore()).settings()
    #expect(saved.translationStyle == .literal)
    #expect(saved.baseUrl == "http://127.0.0.1:8766")
  }

  @Test func runTestCommitsDraftBaseUrlAndModelBeforeTesting() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "verso-phone-settings-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try LibraryDatabase.open(path: dir.appending(path: "rss.db").path)
    let svc = LiveSettingsService(db, secrets: InMemorySecretStore())
    var observedDuringTest: (String, String)?
    let m = TranslationSettingsModel(service: svc) {
      let s = (try? svc.settings()) ?? VersoModels.Settings()
      observedDuringTest = (s.baseUrl, s.model)
      return .success(ConnectionTest(latencyMs: 500, model: s.model))
    }
    await m.load()
    m.baseUrlDraft = "http://127.0.0.1:8766"
    m.modelDraft = "deepseek-reasoner"
    await m.runTest()
    #expect(observedDuringTest?.0 == "http://127.0.0.1:8766")
    #expect(observedDuringTest?.1 == "deepseek-reasoner")
    #expect(m.test == .ok("连接正常，模型可用（0.5 秒）"))
  }

  @Test func clearKeyDuringInFlightTestIgnoresStaleResult() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "verso-phone-settings-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try LibraryDatabase.open(path: dir.appending(path: "rss.db").path)
    let svc = LiveSettingsService(db, secrets: InMemorySecretStore())
    _ = try await svc.setApiKey("sk-initial-key-1234")
    let gate = TestGate<Result<ConnectionTest, VersoError>>()
    let m = TranslationSettingsModel(service: svc) {
      await gate.wait()
    }
    await m.load()
    let testTask = Task { await m.runTest() }
    for _ in 0..<100 where !(await gate.hasWaiter) { await Task.yield() }
    #expect(m.test == .testing)
    await m.clearKey()
    #expect(m.test == .idle)
    await gate.resume(with: .success(ConnectionTest(latencyMs: 200, model: "deepseek-flash")))
    await testTask.value
    #expect(m.test == .idle)
  }

  @Test func concurrentSaveKeyRunsOnce() async {
    let svc = StubSettingsService()
    await svc.setHoldSetApiKey(true)
    let m = TranslationSettingsModel(service: svc) {
      .success(ConnectionTest(latencyMs: 100, model: "deepseek-flash"))
    }
    m.keyDraft = "sk-concurrent-test-9999"
    let t1 = Task { await m.saveKey() }
    let t2 = Task { await m.saveKey() }
    for _ in 0..<100 where await svc.setApiKeyCount == 0 { await Task.yield() }
    await svc.releaseSetApiKey()
    await t1.value
    await t2.value
    #expect(await svc.setApiKeyCount == 1)
  }

  @Test func invalidBaseUrlRollsBackSettings() async throws {
    let (m, _, dir) = try make()
    defer { try? FileManager.default.removeItem(at: dir) }
    await m.load()
    let originalUrl = m.settings.baseUrl
    m.baseUrlDraft = "not-a-valid-url"
    let ok = await m.commitBaseUrl()
    #expect(!ok)
    #expect(m.settings.baseUrl == originalUrl)
    #expect(m.keyError != nil)
  }

  @Test func observeStopsWhenTaskCancelled() async {
    let svc = StubSettingsService()
    let m = TranslationSettingsModel(service: svc, testConnection: nil)
    let task = Task { await m.observe() }
    for _ in 0..<100 where !(await svc.hasObserver) { await Task.yield() }
    var updated = VersoModels.Settings()
    updated.translationStyle = .literal
    await svc.emit(updated)
    for _ in 0..<100 where m.settings.translationStyle != .literal { await Task.yield() }
    #expect(m.settings.translationStyle == .literal)
    task.cancel()
    await task.value
    for _ in 0..<100 where !(await svc.observerTerminated) { await Task.yield() }
    #expect(await svc.observerTerminated)
  }
}

private actor TestGate<T: Sendable> {
  private var waiter: CheckedContinuation<T, Never>?
  var hasWaiter: Bool { waiter != nil }

  func wait() async -> T {
    await withCheckedContinuation { waiter = $0 }
  }

  func resume(with value: T) {
    waiter?.resume(returning: value)
    waiter = nil
  }
}

private actor StubSettingsService: SettingsService {
  private var current = VersoModels.Settings()
  private var holdSetApiKey = false
  private var setApiKeyWaiter: CheckedContinuation<Void, Never>?
  private(set) var setApiKeyCount = 0
  private var streamContinuation: AsyncStream<VersoModels.Settings>.Continuation?
  private(set) var observerTerminated = false

  var hasObserver: Bool { streamContinuation != nil }

  func setHoldSetApiKey(_ on: Bool) { holdSetApiKey = on }

  func releaseSetApiKey() {
    holdSetApiKey = false
    setApiKeyWaiter?.resume()
    setApiKeyWaiter = nil
  }

  func emit(_ s: VersoModels.Settings) {
    streamContinuation?.yield(s)
  }

  private func registerObserver(_ c: AsyncStream<VersoModels.Settings>.Continuation) {
    streamContinuation = c
  }

  private func markTerminated() {
    observerTerminated = true
    streamContinuation = nil
  }

  func get() async throws(VersoError) -> (VersoModels.Settings, ApiKeyStatus) {
    (current, ApiKeyStatus(configured: false, masked: nil))
  }

  func update(_ edit: @Sendable (inout VersoModels.Settings) -> Void) async throws(VersoError) -> VersoModels.Settings {
    edit(&current)
    return current
  }

  nonisolated func observe() -> AsyncStream<VersoModels.Settings> {
    AsyncStream { c in
      c.onTermination = { _ in
        Task { await self.markTerminated() }
      }
      Task { await self.registerObserver(c) }
    }
  }

  func setApiKey(_ key: String) async throws(VersoError) -> ApiKeyStatus {
    setApiKeyCount += 1
    if holdSetApiKey {
      await withCheckedContinuation { setApiKeyWaiter = $0 }
    }
    return ApiKeyStatus(configured: true, masked: "sk-••••9999")
  }

  func clearApiKey() async throws(VersoError) -> ApiKeyStatus {
    ApiKeyStatus(configured: false, masked: nil)
  }
}
