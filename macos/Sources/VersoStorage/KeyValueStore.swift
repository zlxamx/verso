// settings 表里 'app' 以外的键（契约 §6.2）：playerState、playerPositions。同步读写，值是 JSON 字符串。
// 写这两个键会让 SettingsService.observe() 重算一次 'app'，但结果去重，不会推送。

public import VersoModels
import GRDB

public struct KeyValueStore: Sendable {
  let db: LibraryDatabase

  public init(_ db: LibraryDatabase) { self.db = db }

  public func get(_ key: String) throws(VersoError) -> String? {
    try wrap("读取 \(key)") { try db.writer.read { try String.fetchOne($0, sql: "SELECT value FROM settings WHERE key = ?", arguments: [key]) } }
  }

  public func set(_ values: [String: String]) throws(VersoError) {
    try wrap("保存设置") {
      try db.writer.write { db in
        for (k, v) in values {
          try db.execute(
            sql: "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", arguments: [k, v])
        }
      }
    }
  }
}
