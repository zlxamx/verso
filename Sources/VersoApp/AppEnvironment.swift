// 依赖装配：打开库、建 DOMWorker、装配 FeedsKit 和设置服务。
// 开发期只打开 VERSO_DB 指向的库副本（make dev / make smoke 指向 .local/），绝不碰正在使用的库。

import Foundation
import VersoBooks
import VersoDOM
import VersoFeeds
import VersoModels
import VersoStorage
import VersoTranslation

final class AppEnvironment {
  let kit: FeedsKit?
  let settings: LiveSettingsService?
  let translation: TranslationCoordinator?
  let usage: LiveUsageService?
  /// 笔记与卡片库（N1-01）；界面在 N1-03 / N1-04 接入
  let notes: LiveNoteService?
  let positions: LiveReadingProgressService?
  /// 整理订阅用的阅读情况
  let articleRepository: ArticleRepository?
  /// 电子书；原文件副本在数据目录的 books/
  let books: LiveBookService?
  let events = LocalEventBus()
  /// 阅读页切段专用（刷新用 FeedsKit 里另一个 DOMWorker，避免刷新时阻塞打开文章）
  let readerWorker: DOMWorker?
  let startupError: String?
  let smokePath: String?
  /// 数据目录：库文件所在目录（正式版是 ~/Library/Application Support/Verso；开发时是 VERSO_DB 所在目录），logs/ 在它下面
  let dataDir: URL?
  /// 每天备份用；VERSO_DB 指向的开发副本不备份（nil）
  private let backup: (db: LibraryDatabase, dir: String)?

  init() {
    var problems: [String] = []
    let location = DataLocation.resolve(&problems)
    dataDir = location.map { URL(filePath: $0.dbPath).deletingLastPathComponent() }
    if let dataDir { VersoLog.configure(directory: dataDir.appending(path: "logs")) }
    // 截图路径走环境变量：命令行里的裸参数会被 AppKit 当成「要打开的文件」，SwiftUI 就不建默认窗口
    smokePath = ProcessInfo.processInfo.environment["VERSO_SMOKE"]
    var refreshWorker: DOMWorker?
    var readerWorker: DOMWorker?
    do {
      // 懒加载（S5-06）：JSContext 在第一次用到时才在 DOMWorker 自己的执行器上建，不占启动时的主线程
      refreshWorker = try DOMWorker(bundle: .main, lazy: true)
      readerWorker = try DOMWorker(bundle: .main, lazy: true)
    } catch {
      problems.append("dom-worker：\(error.message) \(error.detail ?? "")")
    }
    let db = location.flatMap { Self.openDatabase($0, &problems) }
    notes = db.map { LiveNoteService($0) }
    positions = db.map { LiveReadingProgressService($0) }
    articleRepository = db.map { ArticleRepository($0) }
    let books = db.flatMap { db in location.map { LiveBookService(db, booksDir: $0.booksDir, backupDir: $0.booksBackupDir, trash: Self.bookTrash) } }
    self.books = books
    backup = db.flatMap { db in location?.backupDir.map { (db, $0) } }
    if let db, let refreshWorker, let readerWorker {
      kit = FeedsKit(db: db, http: URLSessionHTTPClient(), worker: refreshWorker, events: events)
      // make smoke-translate：指向本地模拟 DeepSeek，用假 Key，不读钥匙串
      let mock = ProcessInfo.processInfo.environment["VERSO_MOCK_DEEPSEEK"]
      // VERSO_NO_KEYCHAIN（S5 在临时数据目录上的自查）：不读钥匙串，当作没有 Key
      let noKeychain = ProcessInfo.processInfo.environment["VERSO_NO_KEYCHAIN"] != nil
      let secrets: any SecretStoring
      if mock != nil {
        secrets = InMemorySecretStore("sk-smoke-0000")
      } else if noKeychain {
        secrets = InMemorySecretStore()
      } else {
        secrets = KeychainSecretStore()
      }
      let svc = LiveSettingsService(db, secrets: secrets)
      settings = svc
      let read: @Sendable () throws(VersoError) -> VersoModels.Settings = {
        var s = try svc.settings()
        if let mock { s.baseUrl = mock }
        return s
      }
      // 翻译和阅读页切段共用一个 DOMWorker（切段缓存在 TranslationCoordinator 里）
      translation = TranslationCoordinator(db: db, worker: readerWorker, client: DeepSeekClient(), secrets: secrets, settings: read, events: events, chapters: books)
      usage = LiveUsageService(db: db, settings: read)
    } else {
      kit = nil
      settings = nil
      translation = nil
      usage = nil
    }
    self.readerWorker = readerWorker
    startupError = problems.isEmpty ? nil : problems.joined(separator: "\n")
    Log.info("启动：版本 \(AppInfo.version) db=\(location?.dbPath ?? "-") \(startupError ?? "")")
    Log.info(String(format: "启动：进程启动后 %.0f ms 装配完成", msSinceProcessStart()))
  }

  /// VERSO_TRASH_DIR（make smoke-shelf）：删书时移到这里，不往用户的废纸篓里放测试文件
  private static var bookTrash: LiveBookService.Trash {
    guard let dir = ProcessInfo.processInfo.environment["VERSO_TRASH_DIR"] else { return LiveBookService.moveToTrash }
    return { try FileManager.default.moveItem(at: $0, to: URL(filePath: dir).appending(path: "\(UUID().uuidString.prefix(8))-\($0.lastPathComponent)")) }
  }

  /// 记「上次停在书架还是订阅」的地方。没打开库时不记；自查时不读写平时的（make smoke-shelf、smoke-books 用单独的一份）
  var sideDefaults: UserDefaults? {
    guard kit != nil else { return nil }
    if smokePath == nil { return .standard }
    let env = ProcessInfo.processInfo.environment
    return env["VERSO_SMOKE_SHELF"] ?? env["VERSO_SMOKE_BOOKS"] == nil ? nil : UserDefaults(suiteName: "local.verso.reader.smoke-shelf")
  }

  /// 今天还没备份过就备份一份（后台执行），再备份新导入的书；失败时抛出，由界面提示
  func backupDaily() async throws(VersoError) {
    guard let backup else { return }
    let r = await Task.detached(priority: .utility) { () -> Result<String?, VersoError> in
      do throws(VersoError) { return .success(try backup.db.backupDaily(to: backup.dir)) } catch { return .failure(error) }
    }.value
    if let path = try r.get() { Log.info("每日备份：\(path)") }
    if let n = try await books?.backupBooks(), n > 0 { Log.info("备份书：\(n) 本", "books") }
  }

  private static func openDatabase(_ loc: DataLocation, _ problems: inout [String]) -> LibraryDatabase? {
    if let dir = loc.backupDir {
      do throws(VersoError) {
        let backup = "\(dir)/rss.db.pre-swift.bak"
        if try LibraryDatabase.backupBeforeFirstOpen(dbPath: loc.dbPath, backupPath: backup) { Log.info("首次启动：已备份到 \(backup)") }
      } catch {
        // 备份失败就不打开（不能在没有备份的情况下迁移真实库）
        problems.append("备份数据库失败，没有打开：\(error.detail ?? error.message)")
        return nil
      }
    }
    do { return try LibraryDatabase.open(path: loc.dbPath, backupDir: loc.backupDir) } catch {
      problems.append("数据库：\(error.detail ?? error.message)")
      return nil
    }
  }
}

/// 库文件在哪（S5）：
/// - `VERSO_DB=<文件>`：开发和 smoke 用的副本，不做首次备份；任何构建都不允许指向正在使用的真实库。
/// - `VERSO_DATA_DIR=<目录>`：用 <目录>/rss.db，像正式版一样做首次备份（S5 在临时目录上演练迁移、覆盖安装）。
/// - 都没有：正式版（Bundle ID local.verso.reader）用 ~/Library/Application Support/Verso/rss.db；开发版报错。
struct DataLocation {
  let dbPath: String
  let backupFirst: Bool
  /// 自动备份放哪（首次切换、升级表结构前、每天）；开发副本不备份
  var backupDir: String? {
    backupFirst ? URL(filePath: dbPath).deletingLastPathComponent().appending(path: "backups").path : nil
  }

  var booksBackupDir: URL? { backupDir.map { URL(filePath: $0).appending(path: "books") } }

  /// 书的原文件副本和封面
  var booksDir: URL { URL(filePath: dbPath).deletingLastPathComponent().appending(path: "books") }

  static let realDir = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Verso")
  static var isRelease: Bool { Bundle.main.bundleIdentifier == "local.verso.reader" }

  static func resolve(_ problems: inout [String]) -> DataLocation? {
    let env = ProcessInfo.processInfo.environment
    let real = realDir.appending(path: "rss.db").standardizedFileURL.path
    if let p = env["VERSO_DB"], !p.isEmpty {
      let path = URL(filePath: p).standardizedFileURL.path
      if path == real {
        problems.append("VERSO_DB 不允许指向正在使用的库：\(p)")
        return nil
      }
      return DataLocation(dbPath: path, backupFirst: false)
    }
    if let d = env["VERSO_DATA_DIR"], !d.isEmpty {
      let path = URL(filePath: d).standardizedFileURL.appending(path: "rss.db").path
      if path == real, !isRelease {
        problems.append("开发版不允许打开正在使用的库：\(path)")
        return nil
      }
      try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
      return DataLocation(dbPath: path, backupFirst: true)
    }
    guard isRelease else {
      problems.append("没有设置 VERSO_DB。请用 make dev 启动（会指向 .local/ 里的库副本）。")
      return nil
    }
    try? FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
    return DataLocation(dbPath: real, backupFirst: true)
  }
}
