// 依赖装配。S0：只打开 VERSO_DB 指向的库副本，绝不碰正在使用的库。

import Foundation
import VersoDOM
import VersoModels
import VersoStorage

@Observable
final class AppEnvironment {
  let db: LibraryDatabase?
  let articles: ArticleRepository?
  let worker: DOMWorker?
  let secrets: any SecretStoring = KeychainSecretStore()
  let startupError: String?
  let smokePath: String?

  init() {
    // 截图路径走环境变量：命令行里的裸参数会被 AppKit 当成「要打开的文件」，SwiftUI 就不建默认窗口
    smokePath = ProcessInfo.processInfo.environment["VERSO_SMOKE"]
    var problems: [String] = []
    var worker: DOMWorker?
    do { worker = try DOMWorker(bundle: .main) } catch { problems.append("dom-worker：\(error.message) \(error.detail ?? "")") }
    var db: LibraryDatabase?
    let path = ProcessInfo.processInfo.environment["VERSO_DB"] ?? ""
    let real = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Verso/rss.db").path
    if path.isEmpty {
      problems.append("没有设置 VERSO_DB。请用 make dev 启动（会指向 macos/.local/work.db 副本）。")
    } else if URL(filePath: path).standardizedFileURL.path == URL(filePath: real).standardizedFileURL.path {
      problems.append("S0 原型不允许打开正在使用的库：\(path)")
    } else {
      do { db = try LibraryDatabase.open(path: path) } catch { problems.append("数据库：\(error.detail ?? error.message)") }
    }
    self.worker = worker
    self.db = db
    self.articles = db.map(ArticleRepository.init)
    self.startupError = problems.isEmpty ? nil : problems.joined(separator: "\n")
    Log.info("启动：db=\(path) worker=\(worker != nil) \(startupError ?? "")")
  }
}
