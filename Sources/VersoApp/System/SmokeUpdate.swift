// make smoke-update：应用内更新从检查到重启走完整条路。旧版、新版都是开发版的副本，放在 .local/smoke-update/，
// 更新信息由本地服务器给。VERSO_SMOKE_UPDATE=<结果文件>；VERSO_SMOKE_UPDATE_MODE：
// install 一直装到重启，新版启动后在结果文件里写下版本号；reject 新版是别的证书签的，要拒绝并且旧版还在；
// online 真的去 GitHub 检查并下载最新版，只核对校验值，不安装。

import AppKit
import VersoModels

enum SmokeUpdate {
  static func run(_ app: AppStore, result: URL) async {
    let env = ProcessInfo.processInfo.environment
    let mode = env["VERSO_SMOKE_UPDATE_MODE"] ?? "install"
    // 换上新版以后重启的就是这里
    if env["VERSO_SMOKE_UPDATE_TO"] == AppInfo.shortVersion {
      try? "已更新到 \(AppInfo.shortVersion)，订阅 \(app.tree.feeds.count) 个\n".write(to: result, atomically: true, encoding: .utf8)
      exit(0)
    }
    app.openSettingsWindow(tab: "about")
    try? await Task.sleep(for: .seconds(1))
    let u = app.updater
    u.check(manual: true)
    await wait(20) { if case .checking = u.state { false } else { true } }
    guard case .available(let r) = u.state else { return Smoke.fail("没有发现新版本：\(u.state)") }
    Smoke.check(r.version > AppInfo.semVer, "发现 \(r.tagName)，现在是 \(AppInfo.shortVersion)")
    await shot(mode + "-1-available")
    u.download()
    await wait(120) { if case .downloading = u.state { false } else { true } }
    guard case .readyToInstall(_, let file) = u.state else { return Smoke.fail("没有下载好：\(u.state)") }
    Smoke.check(FileManager.default.fileExists(atPath: file.path), "下载并通过校验：\(file.lastPathComponent)")
    await shot(mode + "-2-ready")
    guard mode != "online" else { Smoke.exitIfFailed(); exit(0) }
    u.installAndRelaunch()
    guard mode == "reject" else { return }  // 换好以后自己退出
    await wait(30) { if case .failed = u.state { true } else { false } }
    guard case .failed(.install, let message, _) = u.state else { return Smoke.fail("应该拒绝安装：\(u.state)") }
    Smoke.check(message.contains("签名者"), "拒绝安装：\(message)")
    await shot("reject-3-refused")
    Smoke.exitIfFailed()
    exit(0)
  }

  private static func wait(_ seconds: Double, _ done: () -> Bool) async {
    let end = Date(timeIntervalSinceNow: seconds)
    while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
  }

  private static func shot(_ name: String) async {
    guard let dir = ProcessInfo.processInfo.environment["VERSO_SMOKE_UPDATE_SHOTS"],
      let w = NSApp.windows.first(where: { $0.isVisible && $0 !== KeyboardShortcuts.shared.mainWindow && $0.styleMask.contains(.titled) })
    else { return }
    try? await Task.sleep(for: .milliseconds(400))
    let p = Process()
    p.executableURL = URL(filePath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "-o", "-l\(w.windowNumber)", "\(dir)/\(name).png"]
    try? p.run()
    while p.isRunning { try? await Task.sleep(for: .milliseconds(30)) }
  }
}
