// 依赖装配：打开库、建 DOMWorker、装配 FeedsKit 和设置服务。
// 开发期只打开 VERSO_DB 指向的库副本（make dev / make smoke 指向 .local/），绝不碰正在使用的库。

import Foundation
import VersoDOM
import VersoFeeds
import VersoModels
import VersoPlayer
import VersoStorage
import VersoTranslation

final class AppEnvironment {
  let kit: FeedsKit?
  let settings: LiveSettingsService?
  let translation: TranslationCoordinator?
  let usage: LiveUsageService?
  let events = LocalEventBus()
  /// 阅读页切段专用（刷新用 FeedsKit 里另一个 DOMWorker，避免刷新时阻塞打开文章）
  let readerWorker: DOMWorker?
  let startupError: String?
  let smokePath: String?
  /// 数据目录：库文件所在目录（正式版是 ~/Library/Application Support/Verso；开发时是 VERSO_DB 所在目录），logs/ 在它下面
  let dataDir: URL?
  let player: PlayerController

  init() {
    let dbPath = ProcessInfo.processInfo.environment["VERSO_DB"] ?? ""
    dataDir = dbPath.isEmpty ? nil : URL(filePath: dbPath).standardizedFileURL.deletingLastPathComponent()
    if let dataDir { VersoLog.configure(directory: dataDir.appending(path: "logs")) }
    // 截图路径走环境变量：命令行里的裸参数会被 AppKit 当成「要打开的文件」，SwiftUI 就不建默认窗口
    smokePath = ProcessInfo.processInfo.environment["VERSO_SMOKE"]
    var problems: [String] = []
    var refreshWorker: DOMWorker?
    var readerWorker: DOMWorker?
    do {
      refreshWorker = try DOMWorker(bundle: .main)
      readerWorker = try DOMWorker(bundle: .main)
    } catch {
      problems.append("dom-worker：\(error.message) \(error.detail ?? "")")
    }
    let db = Self.openDatabase(&problems)
    if let db, let refreshWorker, let readerWorker {
      kit = FeedsKit(db: db, http: URLSessionHTTPClient(), worker: refreshWorker, events: events)
      // make smoke-translate：指向本地模拟 DeepSeek，用假 Key，不读钥匙串
      let mock = ProcessInfo.processInfo.environment["VERSO_MOCK_DEEPSEEK"]
      let secrets: any SecretStoring = mock == nil ? KeychainSecretStore() : InMemorySecretStore("sk-smoke-0000")
      let svc = LiveSettingsService(db, secrets: secrets)
      settings = svc
      let read: @Sendable () throws(VersoError) -> VersoModels.Settings = {
        var s = try svc.settings()
        if let mock { s.baseUrl = mock }
        return s
      }
      // 翻译和阅读页切段共用一个 DOMWorker（切段缓存在 TranslationCoordinator 里）
      translation = TranslationCoordinator(db: db, worker: readerWorker, client: DeepSeekClient(), secrets: secrets, settings: read, events: events)
      usage = LiveUsageService(db: db, settings: read)
    } else {
      kit = nil
      settings = nil
      translation = nil
      usage = nil
    }
    self.readerWorker = readerWorker
    player = PlayerController(
      backend: AVAudioBackend(), persistence: db.map { DBPlayerPersistence(store: KeyValueStore($0)) },
      nowPlaying: NowPlayingCenter(artworkLoader: Artwork.load))
    startupError = problems.isEmpty ? nil : problems.joined(separator: "\n")
    Log.info("启动：db=\(ProcessInfo.processInfo.environment["VERSO_DB"] ?? "") \(startupError ?? "")")
  }

  private static func openDatabase(_ problems: inout [String]) -> LibraryDatabase? {
    let path = ProcessInfo.processInfo.environment["VERSO_DB"] ?? ""
    let real = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Verso/rss.db").path
    if path.isEmpty {
      problems.append("没有设置 VERSO_DB。请用 make dev 启动（会指向 macos/.local/ 里的库副本）。")
      return nil
    }
    if URL(filePath: path).standardizedFileURL.path == URL(filePath: real).standardizedFileURL.path {
      problems.append("开发版不允许打开正在使用的库：\(path)")
      return nil
    }
    do { return try LibraryDatabase.open(path: path) } catch {
      problems.append("数据库：\(error.detail ?? error.message)")
      return nil
    }
  }
}

/// playerState / playerPositions 存在 settings 表（契约 §6.2）
struct DBPlayerPersistence: PlayerPersisting {
  let store: KeyValueStore

  func load() -> (state: String?, positions: String?) {
    (try? store.get("playerState"), try? store.get("playerPositions"))
  }

  func save(state: String, positions: String) {
    do throws(VersoError) { try store.set(["playerState": state, "playerPositions": positions]) } catch {
      Log.error("保存播放进度失败：\(error.detail ?? error.message)", "player")
    }
  }
}
