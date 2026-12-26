// 设置窗口「翻译」「用量」两页调用的接口（视图只调这里，不直接碰服务）。Key 明文只经过 setApiKey 交给 SettingsService，不留在任何状态里。

import Foundation
import VersoModels

extension AppStore {
  private static let notReady = VersoError(.internal, "出了点问题，请重试。", detail: "services not ready")

  func apiKeyStatus() async throws(VersoError) -> ApiKeyStatus {
    guard let svc = env.settings else { throw Self.notReady }
    return try await svc.get().1
  }

  /// 空串 → VALIDATION「API Key 不能为空。」
  func setApiKey(_ key: String) async throws(VersoError) -> ApiKeyStatus {
    guard let svc = env.settings else { throw Self.notReady }
    let status = try await svc.setApiKey(key)
    reader.dismissBanner()
    bookReader?.translation.dismissBanner()
    list.requestTitles()
    return status
  }

  func clearApiKey() async throws(VersoError) -> ApiKeyStatus {
    guard let svc = env.settings else { throw Self.notReady }
    return try await svc.clearApiKey()
  }

  /// NO_KEY / AUTH / NETWORK / TIMEOUT
  func testConnection() async throws(VersoError) -> ConnectionTest {
    guard let t = env.translation else { throw Self.notReady }
    return try await t.testConnection()
  }

  /// GET {baseUrl}/models
  func listModels() async throws(VersoError) -> [String] {
    guard let t = env.translation else { throw Self.notReady }
    return try await t.listModels()
  }

  func usageMonth() async throws(VersoError) -> MonthUsage {
    guard let u = env.usage else { throw Self.notReady }
    return try await u.month()
  }
}
