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
    m.commitBaseUrl()
    try await Task.sleep(for: .milliseconds(300))
    let db = try LibraryDatabase.open(path: dir.appending(path: "rss.db").path)
    let saved = try LiveSettingsService(db, secrets: InMemorySecretStore()).settings()
    #expect(saved.translationStyle == .literal)
    #expect(saved.baseUrl == "http://127.0.0.1:8766")
  }
}
