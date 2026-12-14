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
  @State private var app = AppStore(env: AppEnvironment())

  init() {
    VersoImagePipeline.configure()
  }

  var body: some Scene {
    Window("Verso", id: "main") {
      MainView(app: app)
        .onAppear {
          KeyboardShortcuts.shared.install(app)
          if let path = app.env.smokePath { Task { await Smoke.run(app: app, output: path) } }
        }
    }
    .windowStyle(.hiddenTitleBar)
    .defaultSize(width: 1280, height: 820)
    .commands { AppCommands(app: app) }

    Settings {
      SettingsView(app: app)
    }
  }
}

struct AppCommands: Commands {
  let app: AppStore

  private var checkUpdateTitle: String {
    if let r = app.updater.state.release { return "有新版本（\(r.tagName)）…" }
    return "检查更新…"
  }

  var body: some Commands {
    CommandGroup(after: .appInfo) {
      Button(checkUpdateTitle) {
        app.openSettingsWindow(tab: "about")
        if !app.updater.state.hasUpdate {
          app.updater.check(manual: true)
        }
      }
    }
    CommandGroup(replacing: .newItem) {
      Button("添加订阅…") { app.showAddFeed = true }.keyboardShortcut("n")
      Button("新建卡片") { app.newCard() }.keyboardShortcut("n", modifiers: [.command, .shift])
      Divider()
      Button("导入 OPML…") { app.importOPML() }.disabled(app.importingOPML)
      Button("导出 OPML…") { app.exportOPML() }
      Divider()
      Button("导出 PDF…") { app.exportPDF() }
        .keyboardShortcut("e", modifiers: [.command, .shift])
        .disabled(app.reader.article == nil || app.exportingPDF)
    }
    CommandGroup(replacing: .saveItem) {
      Button("保存卡片") { Task { await app.notes.saveCardNow() } }
        .keyboardShortcut("s")
        .disabled(!(app.selection == .notes && app.notes.isEditingCard))
    }
    CommandGroup(after: .toolbar) {
      Button(app.sidebarCollapsed ? "展开侧栏" : "收起侧栏") { app.toggleSidebar() }
        .keyboardShortcut("s", modifiers: [.control, .command])
      Button("切换编辑 / 预览") { Task { await app.notes.toggleCardMode() } }
        .keyboardShortcut("e")
        .disabled(!(app.selection == .notes && app.notes.hasOpenCard))
    }
    CommandGroup(after: .help) {
      Button("生成诊断快照") { app.writeDiagnosticSnapshot() }.keyboardShortcut("d", modifiers: [.command, .shift])
      Button("打开数据目录") { app.openDataDir() }
    }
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
