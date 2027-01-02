// 自动备份：升级表结构之前一份（保留最近 3 份），平时每天一份（保留最近 7 份），都放在数据目录的 backups/ 里。
// 首次从 Electron 版切换的那份（rss.db.pre-swift.bak）和手工放进去的文件不归这里管，不会被清理。

public import Foundation
public import VersoModels
import GRDB

extension LibraryDatabase {
  static let dailyPrefix = "rss.db.daily-"
  static let migratePrefix = "rss.db.migrate-"

  /// 今天还没有备份就做一份；返回新备份的路径，已有时返回 nil。读的是快照，不挡正在进行的写入
  @discardableResult
  public func backupDaily(to dir: String, now: Date = Date(), keep: Int = 7) throws(VersoError) -> String? {
    let path = "\(dir)/\(Self.dailyPrefix)\(Self.stamp(now, "yyyy-MM-dd")).bak"
    if FileManager.default.fileExists(atPath: path) { return nil }
    try Self.backup(writer, to: path)
    Self.prune(dir, prefix: Self.dailyPrefix, keep: keep)
    return path
  }

  /// 升级表结构之前的备份；失败就抛出，由调用方停止升级
  static func backupBeforeMigration(_ db: any DatabaseReader, from version: Int, to dir: String, now: Date = Date()) throws(VersoError) {
    try backup(db, to: "\(dir)/\(migratePrefix)\(stamp(now, "yyyy-MM-dd-HHmmss"))-v\(version).bak")
    prune(dir, prefix: migratePrefix, keep: 3)
  }

  /// 这份文件能不能当成库用：是 Verso 的库、没有损坏、不是更新的版本做的。只读打开，不升级
  public static func checkRestorable(path: String) throws(VersoError) {
    var config = Configuration()
    config.readonly = true
    config.label = "verso.restore.check"
    let version: Int
    do {
      let queue = try DatabaseQueue(path: path, configuration: config)
      defer { try? queue.close() }
      version = try queue.read { db in
        guard try String.fetchOne(db, sql: "PRAGMA quick_check(1)") == "ok", try db.tableExists("feeds"), try db.tableExists("articles") else { return 0 }
        return try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
      }
    } catch {
      throw VersoError(.validation, "这不是 Verso 的备份，或者文件已经损坏。", detail: "\(error)")
    }
    guard version >= 2 else { throw VersoError(.validation, "这不是 Verso 的备份，或者文件已经损坏。", detail: "user_version \(version)") }
    guard version <= Migrations.all.count else {
      throw VersoError(.validation, "这份备份是更新版本的 Verso 做的，请先更新 Verso 再恢复。", detail: "user_version \(version)")
    }
  }

  /// 恢复备份时，有几项设置要照现在的、不跟着备份回去：写进还没换上的那份文件（现在没有的就从里面去掉）
  public func keepSettings(_ keys: [String], in path: String) throws(VersoError) {
    try wrap("沿用现在的设置") {
      let sql = "SELECT value FROM settings WHERE key = 'app'"
      let current = SettingsCodec.parse(try writer.read { try String.fetchOne($0, sql: sql) })
      let file = try DatabaseQueue(path: path)
      try file.write { db in
        var obj = SettingsCodec.parse(try String.fetchOne(db, sql: sql))
        for key in keys { obj[key] = current[key] }
        try db.execute(
          sql: "INSERT INTO settings (key, value) VALUES ('app', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
          arguments: [try SettingsCodec.serialize(obj)])
      }
      // 只剩一个文件，改名就能用
      try file.writeWithoutTransaction { try $0.execute(sql: "PRAGMA journal_mode = DELETE") }
      try file.close()
    }
  }

  /// 先写 .partial，检查完整再改名：中途失败或库已损坏时，不会留下坏备份，也不会挤掉旧的好备份
  private static func backup(_ source: any DatabaseReader, to path: String) throws(VersoError) {
    let fm = FileManager.default
    let tmp = path + ".partial"
    func removeTemp() { for s in ["", "-wal", "-shm", "-journal"] { try? fm.removeItem(atPath: tmp + s) } }
    removeTemp()
    defer { removeTemp() }
    do {
      try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
      let dest = try DatabaseQueue(path: tmp)
      try source.backup(to: dest)
      let check = try dest.writeWithoutTransaction { db in
        // 改回单文件模式：备份不依赖 -wal / -shm，拷走就能用
        try db.execute(sql: "PRAGMA journal_mode = DELETE")
        return try String.fetchOne(db, sql: "PRAGMA quick_check(1)")
      }
      try dest.close()
      guard check == "ok" else { throw VersoError.internal("备份没有通过完整性检查：\(check ?? "-")") }
      try fm.moveItem(atPath: tmp, toPath: path)
    } catch let e as VersoError {
      throw e
    } catch {
      throw .internal("备份数据库失败：\(error)")
    }
  }

  /// 文件名里是日期，按名字排序就是按时间；只清理自己这一类
  private static func prune(_ dir: String, prefix: String, keep: Int) {
    let fm = FileManager.default
    let mine = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasPrefix(prefix) && $0.hasSuffix(".bak") }.sorted()
    for name in mine.dropLast(keep) { try? fm.removeItem(atPath: "\(dir)/\(name)") }
  }

  private static func stamp(_ date: Date, _ format: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = format
    return f.string(from: date)
  }
}
