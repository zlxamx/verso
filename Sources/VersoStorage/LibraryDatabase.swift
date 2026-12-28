// 打开 Verso 数据库并迁移（契约 §6.1）。PRAGMA 与迁移逻辑对应 src/main/db/client.ts：
// 按 user_version 逐版执行 Migrations.all，每版一个事务；从 v1 以下升到 v2 后做一次 VACUUM。
// 不用 GRDB 的 DatabaseMigrator：它会多建一张 grdb_migrations 表，和 Electron 版的表结构不一致（S1-01）。

public import GRDB
public import VersoModels
import Foundation

public struct LibraryDatabase: Sendable {
  public let writer: any DatabaseWriter

  /// 读写打开（不存在则新建），并迁移到最新版本。只能指向副本或新库；拒绝正在使用的真实库由 App 层负责。
  /// backupDir 非空时，已有的库需要升级表结构就先备份到那里；备份失败则不升级、不打开。
  public static func open(path: String, backupDir: String? = nil) throws(VersoError) -> LibraryDatabase {
    let existed = FileManager.default.fileExists(atPath: path)
    do {
      let pool = try DatabasePool(path: path, configuration: configuration(label: "verso"))
      if let backupDir, existed {
        let v = try pool.read { try Int.fetchOne($0, sql: "PRAGMA user_version") ?? 0 }
        if v < Migrations.all.count { try backupBeforeMigration(pool, from: v, to: backupDir) }
      }
      let from = try migrate(pool)
      // 与 client.ts 相同：迁移起点 < 2（含新建库）时紧凑重排一次；空间不足等失败不影响正确性
      if let from, from < 2 { try? pool.vacuum() }
      return LibraryDatabase(writer: pool)
    } catch let e as VersoError {
      throw e
    } catch {
      throw .internal("打开数据库失败：\(error)")
    }
  }

  /// 首次用原生版打开前的备份（契约 §6.3、方案 §6）：库存在且备份还没有时，用 SQLite 在线备份（会合并 WAL）
  /// 写到 backupPath；源库只读打开，不迁移。返回是否新建了备份。
  @discardableResult
  public static func backupBeforeFirstOpen(dbPath: String, backupPath: String) throws(VersoError) -> Bool {
    let fm = FileManager.default
    guard fm.fileExists(atPath: dbPath), !fm.fileExists(atPath: backupPath) else { return false }
    let tmp = backupPath + ".partial"
    do {
      try fm.createDirectory(atPath: (backupPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
      try? fm.removeItem(atPath: tmp)
      // 没有 -wal：Electron 版已正常退出，数据全在主文件里，直接复制。
      // （只读连接打开没有 -shm 的 WAL 库会报 SQLITE_CANTOPEN，且不能为了备份去写源目录）
      if !fm.fileExists(atPath: dbPath + "-wal") {
        try fm.copyItem(atPath: dbPath, toPath: tmp)
        try fm.moveItem(atPath: tmp, toPath: backupPath)
        return true
      }
      var config = Configuration()
      config.readonly = true
      config.label = "verso.backup.source"
      let source = try DatabaseQueue(path: dbPath, configuration: config)
      let dest = try DatabaseQueue(path: tmp)
      try source.backup(to: dest)
      try dest.close()
      try source.close()
      try fm.moveItem(atPath: tmp, toPath: backupPath)
      return true
    } catch {
      try? fm.removeItem(atPath: tmp)
      throw .internal("备份数据库失败：\(error)")
    }
  }

  /// 内存库（测试用）。迁移同上。
  public static func inMemory() throws(VersoError) -> LibraryDatabase {
    do {
      let queue = try DatabaseQueue(configuration: configuration(label: "verso.memory"))
      _ = try migrate(queue)
      return LibraryDatabase(writer: queue)
    } catch {
      throw .internal("创建内存数据库失败：\(error)")
    }
  }

  /// 只读打开（对账脚本用）：不迁移、不写库；要求已经是 v2 及以上。
  public static func openReadOnly(path: String) throws(VersoError) -> LibraryDatabase {
    var config = Configuration()
    config.readonly = true
    config.label = "verso.readonly"
    config.prepareDatabase { $0.add(function: ArticleSearch.function) }
    do {
      let queue = try DatabaseQueue(path: path, configuration: config)
      let v = try queue.read { try Int.fetchOne($0, sql: "PRAGMA user_version") ?? 0 }
      guard v >= 2 else { throw VersoError.internal("只读打开要求 user_version ≥ 2，实际是 \(v)") }
      return LibraryDatabase(writer: queue)
    } catch let e as VersoError {
      throw e
    } catch {
      throw .internal("只读打开数据库失败：\(error)")
    }
  }

  /// 当前 user_version
  public func userVersion() throws(VersoError) -> Int {
    try wrap("读取版本") { try writer.read { try Int.fetchOne($0, sql: "PRAGMA user_version") ?? 0 } }
  }

  /// PRAGMA 与 client.ts 相同：WAL（DatabasePool 自动开启）、synchronous NORMAL、temp_store MEMORY、mmap 64MB、外键、busy 3 秒
  static func configuration(label: String) -> Configuration {
    var config = Configuration()
    config.label = label
    config.busyMode = .timeout(3)
    config.foreignKeysEnabled = true
    config.prepareDatabase { db in
      try db.execute(sql: "PRAGMA synchronous = NORMAL; PRAGMA temp_store = MEMORY; PRAGMA mmap_size = 67108864;")
      db.add(function: ArticleSearch.function)
    }
    return config
  }

  /// 返回迁移前的版本；已是最新（或更高，由更新的版本创建）时返回 nil
  static func migrate(_ writer: any DatabaseWriter) throws -> Int? {
    try writer.writeWithoutTransaction { db in
      let start = try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
      guard start < Migrations.all.count else { return nil }
      for v in start..<Migrations.all.count {
        try db.inTransaction {
          try db.execute(sql: Migrations.all[v])
          try db.execute(sql: "PRAGMA user_version = \(v + 1)")
          return .commit
        }
      }
      return start
    }
  }
}

/// GRDB 抛的错误统一包成 INTERNAL
func wrap<T>(_ what: String, _ body: () throws -> T) throws(VersoError) -> T {
  do { return try body() } catch let e as VersoError { throw e } catch { throw .internal("\(what)：\(error)") }
}

func wrapAsync<T>(_ what: String, _ body: () async throws -> T) async throws(VersoError) -> T {
  do { return try await body() } catch let e as VersoError { throw e } catch is CancellationError {
    throw VersoError(.cancelled, "已取消。")
  } catch { throw .internal("\(what)：\(error)") }
}
