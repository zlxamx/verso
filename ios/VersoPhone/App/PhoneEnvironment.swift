// 手机端依赖装配：打开库、建 DOMWorker、装配 FeedsKit / 设置 / 翻译 / 笔记服务（对应 Mac 版 AppEnvironment）。
// 库在 App 沙盒的 Application Support/Verso/rss.db。沙盒里没有 Mac 上的「正在使用的真实库」，
// 所以不需要 Mac 版那套 VERSO_DB / 拒绝真实库路径的检查；开发构建（.dev Bundle ID）和正式版沙盒天然分开。
import Foundation
import Observation
import VersoDOM
import VersoFeeds
import VersoModels
import VersoStorage
import VersoTranslation

@Observable
final class PhoneEnvironment {
  @ObservationIgnored let kit: FeedsKit?
  @ObservationIgnored let settings: LiveSettingsService?
  @ObservationIgnored let translation: TranslationCoordinator?
  @ObservationIgnored let usage: LiveUsageService?
  @ObservationIgnored let notes: LiveNoteService?
  @ObservationIgnored let events = LocalEventBus()
  /// 本次运行里已经自动抓过全文的文章（抓不到的不反复请求）
  @ObservationIgnored let autoFullTextAttempts = AutoFullTextAttempts()
  /// 阅读页切段专用（刷新用 FeedsKit 里另一个 DOMWorker，与 Mac 版相同）
  @ObservationIgnored let readerWorker: DOMWorker?
  @ObservationIgnored let db: LibraryDatabase?
  /// 库文件所在目录，logs/ 在它下面
  let dataDir: URL
  /// 装配失败的原因（界面顶部显示）；nil 表示一切正常
  let startupError: String?

  /// 正式启动：App 沙盒的 Application Support/Verso
  static func live() -> PhoneEnvironment {
    let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
      ?? URL(filePath: NSTemporaryDirectory())
    let env = PhoneEnvironment(dataDir: base.appending(path: "Verso"), secrets: KeychainSecretStore())
    env.enableFullTextOnce()
    return env
  }

  /// 旧版导入 OPML 时一律关掉了「总是抓取全文」：升级后把已有的源打开一次，之后手动关掉的不再动
  func enableFullTextOnce(_ defaults: UserDefaults = .standard) {
    let key = "fullTextDefaultOnApplied"
    guard let db, !defaults.bool(forKey: key) else { return }
    do throws(VersoError) {
      try FeedRepository(db).enableFullTextForAll()
      defaults.set(true, forKey: key)
    } catch {
      VersoLog.error("app", "打开总是抓取全文失败：\(error.detail ?? error.message)")
    }
  }

  /// - Parameters:
  ///   - dataDir: 放 rss.db 和 logs/ 的目录，不存在会创建
  ///   - secrets: DeepSeek Key 的存取（正式是钥匙串，测试用 InMemorySecretStore）
  init(dataDir: URL, secrets: any SecretStoring, bundle: Bundle = .main) {
    self.dataDir = dataDir
    var problems: [String] = []
    try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
    VersoLog.configure(directory: dataDir.appending(path: "logs"))
    var refreshWorker: DOMWorker?
    var readerWorker: DOMWorker?
    do {
      refreshWorker = try DOMWorker(bundle: bundle, lazy: true)
      readerWorker = try DOMWorker(bundle: bundle, lazy: true)
    } catch {
      problems.append("dom-worker：\(error.message) \(error.detail ?? "")")
    }
    var db: LibraryDatabase?
    do {
      db = try LibraryDatabase.open(path: dataDir.appending(path: "rss.db").path)
    } catch {
      problems.append("数据库：\(error.detail ?? error.message)")
    }
    self.db = db
    notes = db.map { LiveNoteService($0) }
    if let db, let refreshWorker, let readerWorker {
      kit = FeedsKit(db: db, http: URLSessionHTTPClient(), worker: refreshWorker, events: events)
      let svc = LiveSettingsService(db, secrets: secrets)
      settings = svc
      let read: @Sendable () throws(VersoError) -> VersoModels.Settings = { try svc.settings() }
      translation = TranslationCoordinator(db: db, worker: readerWorker, client: DeepSeekClient(), secrets: secrets, settings: read, events: events)
      usage = LiveUsageService(db: db, settings: read)
    } else {
      kit = nil
      settings = nil
      translation = nil
      usage = nil
    }
    self.readerWorker = readerWorker
    startupError = problems.isEmpty ? nil : problems.joined(separator: "\n")
    VersoLog.info("app", "启动：db=\(dataDir.path) \(startupError ?? "")")
  }
}
