// 首次启动前的备份（S5-02，方案 §6）：在线备份合并 WAL、只做一次、不迁移源库。

import Foundation
import GRDB
import Testing
import VersoModels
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

  private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "verso-backup-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func names(_ dir: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted() }

  @Test("升级表结构前先备份旧版本；新建库、已是最新时不备份")
  func beforeMigration() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appending(path: "rss.db").path
    let backups = dir.appending(path: "backups").path

    // 造一个停在 v5 的库
    let old = try DatabaseQueue(path: path)
    try old.write { db in
      for sql in Migrations.all.prefix(5) { try db.execute(sql: sql) }
      try db.execute(sql: "INSERT INTO folders (name, sort_order) VALUES ('升级前', 0)")
      try db.execute(sql: "PRAGMA user_version = 5")
    }
    try old.close()

    let db = try LibraryDatabase.open(path: path, backupDir: backups)
    #expect(try db.userVersion() == Migrations.all.count)
    let made = names(backups)
    #expect(made.count == 1 && made[0].hasPrefix("rss.db.migrate-") && made[0].hasSuffix("-v5.bak"))
    // 单个文件拷走就能只读打开
    var ro = Configuration()
    ro.readonly = true
    let copy = try DatabaseQueue(path: "\(backups)/\(made[0])", configuration: ro)
    #expect(try copy.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == 5)
    #expect(try copy.read { try String.fetchOne($0, sql: "SELECT name FROM folders") } == "升级前")

    _ = try LibraryDatabase.open(path: path, backupDir: backups)
    _ = try LibraryDatabase.open(path: dir.appending(path: "new.db").path, backupDir: backups)
    #expect(names(backups) == made)
  }

  @Test("备份失败就不升级，库保持原版本")
  func migrationStopsWhenBackupFails() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appending(path: "rss.db").path
    let old = try DatabaseQueue(path: path)
    try old.write { db in
      for sql in Migrations.all.prefix(5) { try db.execute(sql: sql) }
      try db.execute(sql: "PRAGMA user_version = 5")
    }
    // backups 的位置被一个普通文件占住，建不了目录
    let blocked = dir.appending(path: "backups")
    try Data().write(to: blocked)
    #expect(throws: VersoError.self) { try LibraryDatabase.open(path: path, backupDir: blocked.path) }
    #expect(try old.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == 5)
  }

  @Test("每天一份，同一天不重复，只留最近 7 份；别的备份文件不动；新写入的数据在备份里")
  func daily() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let backups = dir.appending(path: "backups").path
    let db = try LibraryDatabase.open(path: dir.appending(path: "rss.db").path)
    try FileManager.default.createDirectory(atPath: backups, withIntermediateDirectories: true)
    try Data("keep".utf8).write(to: URL(filePath: "\(backups)/rss.db.pre-swift.bak"))
    let start = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 12)))

    for day in 0..<9 {
      let now = try #require(Calendar.current.date(byAdding: .day, value: day, to: start))
      try db.writer.write { try $0.execute(sql: "INSERT INTO folders (name, sort_order) VALUES (?, 0)", arguments: ["第 \(day) 天"]) }
      #expect(try db.backupDaily(to: backups, now: now) != nil)
      #expect(try db.backupDaily(to: backups, now: now) == nil)
    }
    let all = names(backups)
    #expect(all.count == 8 && all.contains("rss.db.pre-swift.bak"))
    #expect(all.first == "rss.db.daily-2026-12-30.bak" && all.contains("rss.db.daily-2027-01-05.bak"))
    let copy = try DatabaseQueue(path: "\(backups)/rss.db.daily-2027-01-05.bak")
    #expect(try copy.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM folders") } == 9)
  }

  @Test("恢复前的检查：自己的备份可以；别的库、坏文件、更新的版本做的不行")
  func restorable() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "restorable-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try LibraryDatabase.open(path: dir.appending(path: "rss.db").path)
    let copy = try #require(try db.backupDaily(to: dir.path))
    try LibraryDatabase.checkRestorable(path: copy)

    let other = dir.appending(path: "other.db").path
    try DatabaseQueue(path: other).write { try $0.execute(sql: "CREATE TABLE t (a); PRAGMA user_version = 5") }
    #expect(throws: VersoError.self) { try LibraryDatabase.checkRestorable(path: other) }
    let text = dir.appending(path: "text.db")
    try Data(repeating: 65, count: 5000).write(to: text)
    #expect(throws: VersoError.self) { try LibraryDatabase.checkRestorable(path: text.path) }

    try DatabaseQueue(path: copy).writeWithoutTransaction { try $0.execute(sql: "PRAGMA user_version = 999") }
    do {
      try LibraryDatabase.checkRestorable(path: copy)
      Issue.record("应该拒绝")
    } catch { #expect((error as? VersoError)?.message.contains("更新") == true) }
  }

  @Test("恢复时沿用现在的几项设置：改过的照现在的，现在没有的去掉，别的跟着备份")
  func keepSettings() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "keep-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try LibraryDatabase.open(path: dir.appending(path: "rss.db").path)
    func set(_ host: String?, _ size: Int) async throws {
      let value = host.map { #"{"aiConsentHost":"\#($0)","readerFontSize":\#(size)}"# } ?? #"{"readerFontSize":\#(size)}"#
      try await db.writer.write { try $0.execute(sql: "INSERT OR REPLACE INTO settings (key, value) VALUES ('app', ?)", arguments: [value]) }
    }
    try await set("api.example.com", 15)
    let copy = try #require(try db.backupDaily(to: dir.path))
    func restored() throws -> Settings {
      let value = try DatabaseQueue(path: copy).read { try String.fetchOne($0, sql: "SELECT value FROM settings WHERE key = 'app'") }
      return SettingsCodec.decode(SettingsCodec.parse(value))
    }
    try await set("declined", 18)
    try db.keepSettings(["aiConsentHost"], in: copy)
    #expect(try restored().aiConsentHost == "declined")
    #expect(try restored().readerFontSize == 15)
    try await set(nil, 18)
    try db.keepSettings(["aiConsentHost"], in: copy)
    #expect(try restored().aiConsentHost.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: copy + "-wal"))
    try LibraryDatabase.checkRestorable(path: copy)
  }
}
