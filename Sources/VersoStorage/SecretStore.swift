// API Key 存 Keychain（契约 §6.3：service local.verso.reader，account deepseek-api-key）。
// 明文只出现在这里和 DeepSeekClient 的请求头里；任何错误信息都不带 Key。

public import VersoModels
import Foundation
import Security

public protocol SecretStoring: Sendable {
  func read() throws(VersoError) -> String?
  /// 空串 → VALIDATION
  func write(_ value: String) throws(VersoError)
  /// 本来就没有也不算错
  func delete() throws(VersoError)
}

public struct KeychainSecretStore: SecretStoring {
  public let service: String
  public let account: String

  public init(service: String = "local.verso.reader", account: String = "deepseek-api-key") {
    self.service = service
    self.account = account
  }

  private var baseQuery: [String: Any] {
    // 用传统的登录钥匙串（不加 kSecUseDataProtectionKeychain）：自签名开发构建没有 keychain-access-groups 权限
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
  }

  public func read() throws(VersoError) -> String? {
    var q = baseQuery
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var out: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &out)
    if status == errSecItemNotFound { return nil }
    try Self.check(status)
    guard let data = out as? Data else { return nil }
    return String(decoding: data, as: UTF8.self)
  }

  public func write(_ value: String) throws(VersoError) {
    let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !v.isEmpty else { throw VersoError(.validation, "API Key 不能为空。") }
    let data = Data(v.utf8)
    let update = SecItemUpdate(baseQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if update == errSecItemNotFound {
      var add = baseQuery
      add[kSecValueData as String] = data
      add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
      add[kSecAttrLabel as String] = "Verso DeepSeek API Key"
      try Self.check(SecItemAdd(add as CFDictionary, nil))
    } else {
      try Self.check(update)
    }
  }

  public func delete() throws(VersoError) {
    let status = SecItemDelete(baseQuery as CFDictionary)
    if status == errSecItemNotFound { return }
    try Self.check(status)
  }

  static func check(_ status: OSStatus) throws(VersoError) {
    guard status != errSecSuccess else { return }
    if status == errSecUserCanceled || status == errSecAuthFailed || status == errSecInteractionNotAllowed {
      throw VersoError(.cancelled, "钥匙串访问被拒绝。", detail: "OSStatus \(status)")
    }
    let msg = (SecCopyErrorMessageString(status, nil) as String?) ?? ""
    throw .internal("Keychain OSStatus \(status): \(msg)")
  }
}

/// 测试和预览用
public final class InMemorySecretStore: SecretStoring, @unchecked Sendable {
  private let lock = NSLock()
  private var value: String?
  public init(_ initial: String? = nil) { value = initial }
  public func read() throws(VersoError) -> String? { lock.withLock { value } }
  public func write(_ v: String) throws(VersoError) {
    let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { throw VersoError(.validation, "API Key 不能为空。") }
    lock.withLock { value = t }
  }
  public func delete() throws(VersoError) { lock.withLock { value = nil } }
}

/// "sk-1234567890abcdef8f2a" → "sk-••••••••8f2a"
public func maskApiKey(_ key: String) -> String {
  guard key.count >= 8 else { return String(repeating: "•", count: 8) }
  var prefix = ""
  if let dash = key.firstIndex(of: "-"), key[..<dash].allSatisfy(\.isLetter), !key[..<dash].isEmpty {
    prefix = String(key[...dash])
  }
  return prefix + String(repeating: "•", count: 8) + String(key.suffix(4))
}
