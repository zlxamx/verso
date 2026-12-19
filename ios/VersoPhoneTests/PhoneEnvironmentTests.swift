// 在模拟器里跑（宿主是 App）：确认资源进了 App bundle、库能在沙盒目录里打开、路由映射齐全。
import Foundation
import Testing
import VersoModels
import VersoStorage
@testable import VersoPhone

@MainActor
struct PhoneEnvironmentTests {
  @Test func resourcesAreInMainBundle() {
    #expect(Bundle.main.url(forResource: "dom-worker", withExtension: "js") != nil)
    for name in ["reader-shell.html", "reader.css", "reader-bridge.js"] {
      let parts = name.split(separator: ".")
      #expect(Bundle.main.url(forResource: String(parts[0]), withExtension: String(parts[1]), subdirectory: "reader") != nil, "\(name)")
    }
  }

  @Test func opensDatabaseInDataDir() {
    let dir = FileManager.default.temporaryDirectory.appending(path: "verso-phone-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let env = PhoneEnvironment(dataDir: dir, secrets: InMemorySecretStore())
    #expect(env.startupError == nil)
    #expect(env.kit != nil && env.translation != nil && env.notes != nil)
    #expect(FileManager.default.fileExists(atPath: dir.appending(path: "rss.db").path))
  }

  @Test func routerPushPop() {
    let router = Router()
    router.push(.articles(.unread))
    router.push(.reader(articleId: 3))
    #expect(router.path == [.articles(.unread), .reader(articleId: 3, excerptId: nil)])
    router.pop()
    router.popToRoot()
    #expect(router.path.isEmpty)
  }
}
