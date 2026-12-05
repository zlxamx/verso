// 打开 Verso 数据库（契约 §6.1）。S0：只接管 user_version = 2 的现有库，不跑迁移（S1 实现迁移）。

public import GRDB
public import VersoModels
import Foundation

public struct LibraryDatabase: Sendable {
  public let writer: any DatabaseWriter

  /// 只读打开（对账脚本用）。不会创建 -wal / -shm 以外的任何东西，也不会写库。
  public static func openReadOnly(path: String) throws(VersoError) -> LibraryDatabase {
    var config = Configuration()
    config.readonly = true
    config.label = "verso.readonly"
    do {
      let queue = try DatabaseQueue(path: path, configuration: config)
      try queue.read { db in try requireVersion2(db) }
      return LibraryDatabase(writer: queue)
    } catch let e as VersoError {
      throw e
    } catch {
      throw .internal("只读打开数据库失败：\(error)")
    }
  }

  /// 读写打开（原型阅读器用，只能指向副本）。PRAGMA 与 src/main/db/client.ts 相同。
  public static func open(path: String) throws(VersoError) -> LibraryDatabase {
    var config = Configuration()
    config.label = "verso"
    config.busyMode = .timeout(3)
    config.foreignKeysEnabled = true
    config.prepareDatabase { db in
      try db.execute(sql: "PRAGMA synchronous = NORMAL; PRAGMA temp_store = MEMORY; PRAGMA mmap_size = 67108864;")
    }
    do {
      let pool = try DatabasePool(path: path, configuration: config)
      try pool.read { db in try requireVersion2(db) }
      return LibraryDatabase(writer: pool)
    } catch let e as VersoError {
      throw e
    } catch {
      throw .internal("打开数据库失败：\(error)")
    }
  }

  private static func requireVersion2(_ db: Database) throws {
    let v = try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
    guard v == 2 else { throw VersoError.internal("S0 原型只支持 user_version = 2 的库，实际是 \(v)") }
  }
}

/// GRDB 抛的错误统一包成 INTERNAL
func wrap<T>(_ what: String, _ body: () throws -> T) throws(VersoError) -> T {
  do { return try body() } catch let e as VersoError { throw e } catch { throw .internal("\(what)：\(error)") }
}
