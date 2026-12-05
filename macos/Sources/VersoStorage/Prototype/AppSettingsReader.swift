// 读 settings 表 'app' 键里翻译相关的三项（S0 只读；S1 实现完整的 Settings 编解码与写回）。

public import VersoModels
import Foundation
import GRDB

public struct TranslationConfig: Sendable, Equatable {
  public var baseUrl = "https://api.deepseek.com"
  public var model = "deepseek-flash"
  /// fluent | literal
  public var style = "fluent"
}

extension LibraryDatabase {
  public func translationConfig() throws(VersoError) -> TranslationConfig {
    let raw = try wrap("读取设置") { try writer.read { try String.fetchOne($0, sql: "SELECT value FROM settings WHERE key = 'app'") } }
    var c = TranslationConfig()
    guard let raw, let obj = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else { return c }
    if let v = obj["baseUrl"] as? String, !v.isEmpty { c.baseUrl = v }
    if let v = obj["model"] as? String, !v.isEmpty { c.model = v }
    if let v = obj["translationStyle"] as? String, ["fluent", "literal"].contains(v) { c.style = v }
    return c
  }
}
