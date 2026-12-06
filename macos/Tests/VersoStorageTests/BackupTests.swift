// 首次启动前的备份（S5-02，方案 §6）：在线备份合并 WAL、只做一次、不迁移源库。

import Foundation
import GRDB
import Testing
@testable import VersoStorage

@Suite("首次启动备份")
struct BackupTests {
  @Test("备份包含还在 WAL 里的写入；源库保持 v2 不迁移；已有备份时不再覆盖")
  func backupOnce() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "verso-backup-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let src = dir.appending(path: "rss.db").path
    let backup = dir.appending(path: "backups/rss.db.pre-swift.bak").path

    // 造一个 v2 的 WAL 库，写入后不做 checkpoint，模拟 Electron 版正在用的库
    let pool = try DatabasePool(path: src)
    try pool.write { db in
      try db.execute(sql: "CREATE TABLE t (x INTEGER)")
      try db.execute(sql: "INSERT INTO t VALUES (1), (2), (3)")
      try db.execute(sql: "PRAGMA user_version = 2")
    }
    #expect(FileManager.default.fileExists(atPath: src + "-wal"))

    #expect(try LibraryDatabase.backupBeforeFirstOpen(dbPath: src, backupPath: backup) == true)
    let copy = try DatabaseQueue(path: backup)
    #expect(try copy.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM t") } == 3)
    #expect(try copy.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == 2)
    try copy.close()
    #expect(try pool.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == 2)

    // 第二次：备份已存在，不覆盖
    try pool.write { try $0.execute(sql: "INSERT INTO t VALUES (4)") }
    #expect(try LibraryDatabase.backupBeforeFirstOpen(dbPath: src, backupPath: backup) == false)
    let again = try DatabaseQueue(path: backup)
    #expect(try again.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM t") } == 3)
    #expect(!FileManager.default.fileExists(atPath: backup + ".partial"))
  }

  @Test("Electron 版正常退出后（WAL 库，没有 -wal / -shm 文件）也能备份，且不在源目录留下文件")
  func backupCleanlyClosedWalDatabase() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "verso-backup-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let src = dir.appending(path: "rss.db").path
    let backup = dir.appending(path: "backups/rss.db.pre-swift.bak").path

    let pool = try DatabasePool(path: src)
    try pool.write { db in
      try db.execute(sql: "CREATE TABLE t (x INTEGER)")
      try db.execute(sql: "INSERT INTO t VALUES (1), (2)")
      try db.execute(sql: "PRAGMA user_version = 2")
    }
    // 模拟 Electron（better-sqlite3）退出：合并 WAL 后最后一个连接关闭，-wal / -shm 被删掉
    try pool.writeWithoutTransaction { try $0.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)") }
    try pool.close()
    try? FileManager.default.removeItem(atPath: src + "-wal")
    try? FileManager.default.removeItem(atPath: src + "-shm")
    #expect(!FileManager.default.fileExists(atPath: src + "-wal"))
    #expect(!FileManager.default.fileExists(atPath: src + "-shm"))

    #expect(try LibraryDatabase.backupBeforeFirstOpen(dbPath: src, backupPath: backup) == true)
    let copy = try DatabaseQueue(path: backup)
    #expect(try copy.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM t") } == 2)
    #expect(try copy.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == 2)
    try copy.close()
    #expect(!FileManager.default.fileExists(atPath: src + "-wal"))
    #expect(!FileManager.default.fileExists(atPath: src + "-shm"))
  }

  @Test("库文件不存在（全新安装）：不备份")
  func noSource() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "verso-backup-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(try LibraryDatabase.backupBeforeFirstOpen(dbPath: dir.appending(path: "rss.db").path, backupPath: dir.appending(path: "b.bak").path) == false)
  }
}
