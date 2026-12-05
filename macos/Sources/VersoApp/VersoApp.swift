import AppKit
import SwiftUI

@main
enum Main {
  static func main() {
    if CommandLine.arguments.contains("--self-check") { exit(SelfCheck.run()) }
    if CommandLine.arguments.contains("--keychain-check") { exit(SelfCheck.keychain()) }
    VersoApp.main()
  }
}

struct VersoApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @State private var env = AppEnvironment()

  var body: some Scene {
    WindowGroup("Verso") {
      MainView(env: env)
        .frame(minWidth: 1000, minHeight: 600)
    }
    .defaultSize(width: 1280, height: 820)
  }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    // 直接执行 .app 里的二进制（make dev）时也要成为前台应用，才能拿到焦点和输入法
    NSApp.setActivationPolicy(.regular)
    NSApp.activate()
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
