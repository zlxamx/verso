// 只依赖数据库的服务：文件夹（§2.2）、计数（§2.4）。

public import VersoModels
import GRDB

public struct LiveFolderService: FolderService {
  let db: LibraryDatabase
  public init(_ db: LibraryDatabase) { self.db = db }

  public func create(_ name: String) async throws(VersoError) -> Folder {
    let trimmed = try Self.validName(name)
    let id = try wrap("新建文件夹") {
      try db.writer.write { db -> Int64 in
        if try Self.nameTaken(db, trimmed, except: nil) { throw Self.duplicate }
        let next = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(sort_order), -1) + 1 FROM folders") ?? 0
        try db.execute(sql: "INSERT INTO folders (name, sort_order) VALUES (?, ?)", arguments: [trimmed, next])
        return db.lastInsertedRowID
      }
    }
    return try folder(id)
  }

  public func rename(_ id: Int64, _ name: String) async throws(VersoError) -> Folder {
    let trimmed = try Self.validName(name)
    try wrap("重命名文件夹") {
      try db.writer.write { db in
        guard try Bool.fetchOne(db, sql: "SELECT 1 FROM folders WHERE id = ?", arguments: [id]) == true else { throw Self.notFound(id) }
        if try Self.nameTaken(db, trimmed, except: id) { throw Self.duplicate }
        try db.execute(sql: "UPDATE folders SET name = ? WHERE id = ?", arguments: [trimmed, id])
      }
    }
    return try folder(id)
  }

  /// 外键 ON DELETE SET NULL：里面的源变成不放入文件夹
  public func remove(_ id: Int64) async throws(VersoError) {
    try wrap("删除文件夹") { try db.writer.write { try $0.execute(sql: "DELETE FROM folders WHERE id = ?", arguments: [id]) } }
  }

  public func reorder(_ ids: [Int64]) async throws(VersoError) {
    try wrap("调整文件夹顺序") {
      try db.writer.write { db in
        for (index, id) in ids.enumerated() {
          try db.execute(sql: "UPDATE folders SET sort_order = ? WHERE id = ?", arguments: [index, id])
        }
      }
    }
  }

  func folder(_ id: Int64) throws(VersoError) -> Folder {
    let found = try wrap("读取文件夹") {
      try db.writer.read { db -> Folder? in
        guard let r = try Row.fetchOne(db, sql: "SELECT id, name, sort_order FROM folders WHERE id = ?", arguments: [id]) else { return nil }
        let unread = try Int.fetchOne(
          db,
          sql: "SELECT COUNT(*) FROM articles a JOIN feeds f ON f.id = a.feed_id WHERE f.folder_id = ? AND a.is_read = 0",
          arguments: [id]) ?? 0
        return Folder(id: r["id"], name: r["name"], sortOrder: r["sort_order"], unread: unread)
      }
    }
    guard let found else { throw Self.notFound(id) }
    return found
  }

  static func validName(_ name: String) throws(VersoError) -> String {
    let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { throw VersoError(.validation, "文件夹名称不能为空。") }
    return t
  }

  static func nameTaken(_ db: Database, _ name: String, except id: Int64?) throws -> Bool {
    try Bool.fetchOne(db, sql: "SELECT 1 FROM folders WHERE name = ? AND id IS NOT ?", arguments: [name, id]) == true
  }

  /// 契约 §2.2：重名 → VALIDATION（TS 版用的是 DUPLICATE，文案相同）
  static let duplicate = VersoError(.validation, "已经有同名的文件夹了。")
  static func notFound(_ id: Int64) -> VersoError { VersoError(.validation, "找不到这个文件夹。", detail: "folder id=\(id)") }
}

public struct LiveCountsService: CountsService {
  let db: LibraryDatabase
  public init(_ db: LibraryDatabase) { self.db = db }

  public func get() async throws(VersoError) -> Counts {
    try wrap("读取计数") { try db.writer.read(Self.fetch) }
  }

  public func observe() -> AsyncStream<Counts> { db.observe("counts", Self.fetch) }

  /// 与 articles.ts getCounts 相同：未读按源汇总，每个源、每个文件夹都有键（没有未读为 0）
  static func fetch(_ db: Database) throws -> Counts {
    let feeds = try Row.fetchAll(db, sql: "SELECT id, folder_id FROM feeds")
    let folders = try Int64.fetchAll(db, sql: "SELECT id FROM folders")
    let unread = try FeedRepository.unreadByFeed(db)
    var byFeed: [Int64: Int] = [:]
    var byFolder = Dictionary(uniqueKeysWithValues: folders.map { ($0, 0) })
    var total = 0
    for f in feeds {
      let id: Int64 = f["id"]
      let n = unread[id] ?? 0
      byFeed[id] = n
      total += n
      if let folder: Int64 = f["folder_id"] { byFolder[folder, default: 0] += n }
    }
    let starred = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM articles WHERE is_starred = 1") ?? 0
    return Counts(unread: total, starred: starred, byFeed: byFeed, byFolder: byFolder)
  }
}

extension LibraryDatabase {
  /// OPML 导入时新建文件夹（sort_order 取 MAX + 1，不查重：调用方按名字缓存）
  public func insertFolder(_ name: String) throws(VersoError) -> Int64 {
    try wrap("新建文件夹") {
      try writer.write { db in
        let next = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(sort_order), -1) + 1 FROM folders") ?? 0
        try db.execute(sql: "INSERT INTO folders (name, sort_order) VALUES (?, ?)", arguments: [name, next])
        return db.lastInsertedRowID
      }
    }
  }
}
