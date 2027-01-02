import AppKit
import SwiftUI

@main
enum Main {
  static func main() {
    if CommandLine.arguments.contains("--self-check") { exit(SelfCheck.run()) }
    if CommandLine.arguments.contains("--keychain-check") { exit(SelfCheck.keychain()) }
    // 不用系统的窗口状态恢复：换过签名证书后，系统读不出旧签名存下的状态，会一个窗口都不开（崩溃后还会弹「是否重新打开窗口」卡住启动）。
    // 窗口大小和位置另存在「NSWindow Frame」里，不受影响
    UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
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
          delegate.app = app
          KeyboardShortcuts.shared.install(app)
          app.openBookFromEnvironment()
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
      Button("存下网页…") { app.showSavePage = true }.keyboardShortcut("l", modifiers: [.command, .shift]).disabled(app.env.kit == nil)
      Button("导入书…") { app.importBooks() }.keyboardShortcut("o").disabled(app.env.books == nil)
      Button("新建卡片") { app.newCard() }.keyboardShortcut("n", modifiers: [.command, .shift])
      Divider()
      Button("导入 OPML…") { app.importOPML() }.disabled(app.importingOPML)
      Button("导出 OPML…") { app.exportOPML() }
      Button("整理订阅…") { app.showFeedReview = true }.disabled(!app.hasSubscriptions)
      Divider()
      Button("导出 PDF…") { app.exportPDF() }
        .keyboardShortcut("e", modifiers: [.command, .shift])
        .disabled(app.reader.article == nil || app.exportingPDF || app.bookReader != nil)
      Button("导出全部卡片为 Markdown…") { Task { await app.exportAllCardsMarkdown() } }
        .disabled(app.noteService == nil || app.exportingMarkdown)
    }
    CommandGroup(replacing: .saveItem) {
      Button("保存卡片") { Task { await app.notes.saveCardNow() } }
        .keyboardShortcut("s")
        .disabled(!(app.selection == .notes && app.notes.isEditingCard))
    }
    CommandGroup(after: .textEditing) {
      Button("在正文中查找…") { app.currentFind?.open() }.keyboardShortcut("f").disabled(app.currentFind == nil)
      Button("下一处") { app.currentFind?.step(1) }.keyboardShortcut("g").disabled(app.currentFind?.isOpen != true)
      Button("上一处") { app.currentFind?.step(-1) }.keyboardShortcut("g", modifiers: [.command, .shift]).disabled(app.currentFind?.isOpen != true)
      Button("搜索文章…") { app.searchArticles() }.keyboardShortcut("f", modifiers: [.command, .shift]).disabled(!app.hasSubscriptions)
    }
    CommandGroup(after: .toolbar) {
      if app.hasBooks {
        Button("订阅") { app.showSubscriptions() }.keyboardShortcut("1").disabled(!app.hasSubscriptions)
        Button("书架") { app.switchToShelf() }.keyboardShortcut("2")
        Divider()
      }
      Button(app.sidebarCollapsed ? "展开侧栏" : "收起侧栏") { app.toggleSidebar() }
        .keyboardShortcut("s", modifiers: [.control, .command])
        .disabled(app.focus.isActive || app.bookReader != nil)
      // 单键快捷键不能设成菜单的按键（打字时也会触发），写在标题里
      Button((app.isFocused ? "退出专注阅读" : "专注阅读") + app.settings.shortcutHint(.toggleFocus)) { app.currentFocus.toggle() }
        .disabled(app.selection.scope == nil && app.bookReader == nil)
      Button("切换编辑 / 预览") { Task { await app.notes.toggleCardMode() } }
        .keyboardShortcut("e")
        .disabled(!(app.selection == .notes && app.notes.hasOpenCard && app.bookReader == nil))
    }
    CommandGroup(after: .help) {
      Button("生成诊断快照") { app.writeDiagnosticSnapshot() }.keyboardShortcut("d", modifiers: [.command, .shift])
      Button("打开数据目录") { app.openDataDir() }
    }
  }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
  weak var app: AppStore?
  /// 退出前等保存的上限（秒）：存库卡住时也要能退出
  static let quitFlushTimeout: TimeInterval = 3

  /// ⌘Q / 关窗退出：卡片正文、想法框停顿 500ms 才自动保存，先把挂起的保存都存完再退出（.terminateLater）。
  /// 等待期间 AppKit 在模态模式下转主线程的 run loop，主队列照常执行，存库的任务能跑完。
  /// 超时用 run loop 计时器而不是 Task：在主队列的任务里同步调用 terminate 时（主队列被占着），Task 永远轮不到，
  /// 这时存不了，计时器保证 3 秒后照样退出。所以代码里主动退出要在任务外面调（AppUpdater 用 RunLoop.main.perform）。
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let app, app.hasPendingSaves else { return .terminateNow }
    let gate = QuitReply(sender)
    Task {
      await app.flushBeforeQuit()
      gate.send()
    }
    let timer = Timer(timeInterval: Self.quitFlushTimeout, repeats: false) { _ in
      MainActor.assumeIsolated {
        if !gate.sent { Log.error("退出前保存超时，直接退出") }
        gate.send()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    RunLoop.main.add(timer, forMode: .modalPanel)
    return .terminateLater
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    // 直接执行 .app 里的二进制（make dev）时也要成为前台应用，才能拿到焦点和输入法
    NSApp.setActivationPolicy(.regular)
    NSApp.activate()
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// 推迟的退出只回复一次（存完或超时，先到的那个）
final class QuitReply {
  private let sender: NSApplication
  private(set) var sent = false
  init(_ sender: NSApplication) { self.sender = sender }

  func send() {
    guard !sent else { return }
    sent = true
    sender.reply(toApplicationShouldTerminate: true)
  }
}
