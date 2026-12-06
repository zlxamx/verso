// make smoke-system（S4 系统集成的自查）：定时刷新（启动 5 秒后一次、模拟唤醒补一次、间隔 0 时唤醒不刷）、
// Dock 角标随开关出现 / 消失、登录项开了再关（最后恢复原状）、版本号、数据目录里有 rss.db、诊断快照内容且不含 sk-、日志是 JSONL 且不含 sk-。
// 只在 .local/ 的库副本上跑；任何一项不过退出码 1。

import AppKit
import Foundation
import VersoModels
import VersoStorage

enum SmokeSystem {
  static func run(_ app: AppStore) async {
    await refresh(app)
    await dock(app)
    login(app)
    await info(app)
    await snapshot(app)
    logs(app)
    Smoke.exitIfFailed()
  }

  private static func check(_ ok: Bool, _ what: String) { Smoke.check(ok, what) }

  private static func wait(_ seconds: Double, until cond: () async -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
      if await cond() { return true }
      try? await Task.sleep(for: .milliseconds(200))
    }
    return await cond()
  }

  static func refresh(_ app: AppStore) async {
    guard let s = app.scheduler else { return check(false, "没有定时刷新调度") }
    app.updateSettings { $0.refreshIntervalMin = 30 }
    let first = await wait(60) { await s.runs >= 1 && app.refreshDoneCount >= 1 }
    check(first, "定时刷新：间隔 30 分钟，启动后约 5 秒刷新一次（runs=\(await s.runs)）")
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: NSWorkspace.shared)
    let woke = await wait(60) { await s.runs >= 2 && app.refreshDoneCount >= 2 }
    check(woke, "模拟睡眠唤醒后补刷一次（runs=\(await s.runs)）")
    let failed = app.tree.feeds.filter { $0.lastError?.code == .cancelled }.count
    check(failed == 0, "刷新没有被重新计时取消（标为「已取消」的源 \(failed) 个）")
    app.updateSettings { $0.refreshIntervalMin = 0 }
    _ = await wait(3) { await s.interval == 0 }
    let before = await s.runs
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: NSWorkspace.shared)
    try? await Task.sleep(for: .seconds(2))
    check(await s.runs == before, "间隔设 0（只手动刷新）：唤醒不刷新")
    app.updateSettings { $0.refreshIntervalMin = 30 }
  }

  static func dock(_ app: AppStore) async {
    app.updateSettings { $0.showDockBadge = true }
    _ = await wait(5) { app.settings.showDockBadge }
    let unread = app.counts.unread
    let expect = unread > 0 ? (unread > 9999 ? "9999+" : "\(unread)") : nil
    check(NSApp.dockTile.badgeLabel == expect, "Dock 角标 = 未读数（\(NSApp.dockTile.badgeLabel ?? "无") / \(unread)）")
    if let id = app.list.rows.first(where: { !$0.isRead })?.id {
      app.list.toggleRead(id)
      let changed = await wait(5) { app.counts.unread == unread - 1 }
      check(changed && NSApp.dockTile.badgeLabel == "\(unread - 1)", "标一篇已读后角标自动变成 \(NSApp.dockTile.badgeLabel ?? "无")")
      app.list.toggleRead(id)
    }
    app.updateSettings { $0.showDockBadge = false }
    _ = await wait(5) { !app.settings.showDockBadge }
    check(NSApp.dockTile.badgeLabel == nil, "关掉「Dock 图标显示未读数」后角标消失")
    app.updateSettings { $0.showDockBadge = true }
  }

  /// 打开再关闭登录项，最后恢复成测试前的状态
  static func login(_ app: AppStore) {
    let original = LoginItem.isEnabled
    Log.info("smoke-system：登录项原状态 \(original ? "开" : "关")")
    app.setLaunchAtLogin(true)
    check(LoginItem.isEnabled || LoginItem.needsApproval, "登录项打开后系统状态为已启用或待批准")
    app.setLaunchAtLogin(false)
    check(!LoginItem.isEnabled, "登录项关闭后系统里不再启用")
    if original { app.setLaunchAtLogin(true) }
    check(LoginItem.isEnabled == original, "登录项已恢复原状（\(original ? "开" : "关")）")
  }

  static func info(_ app: AppStore) async {
    // S5-06 把工具栏推迟到列表上屏后：确认按钮确实放出来了（侧栏 2 + 列表组 + 正文翻译 + 正文组）
    let items = KeyboardShortcuts.shared.mainWindow?.toolbar?.items ?? []
    let labels = items.map(\.label).filter { !$0.isEmpty }
    check(items.count >= 5, "工具栏已放出 \(items.count) 项（\(labels.prefix(8).joined(separator: "、"))）")
    check(app.versionText.hasPrefix("0."), "版本号：\(app.versionText)")
    let dir = app.env.dataDir
    let hasDB = dir.map { FileManager.default.fileExists(atPath: $0.appending(path: "rss.db").path) } ?? false
    check(hasDB, "数据目录 \(dir?.path ?? "-") 里有 rss.db")
  }

  static func snapshot(_ app: AppStore) async {
    guard let url = app.env.dataDir?.appending(path: "logs/last-snapshot.json") else { return check(false, "没有数据目录") }
    try? FileManager.default.removeItem(at: url)
    app.writeDiagnosticSnapshot()
    _ = await wait(10) { FileManager.default.fileExists(atPath: url.path) }
    guard let text = try? String(contentsOf: url, encoding: .utf8),
      let obj = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    else { return check(false, "诊断快照写出并能解析") }
    let a = obj["article"] as? [String: Any]
    let fields = ["contentHtml", "segmentedHtml", "blocks", "counts", "translationStatus"]
    check(a != nil && fields.allSatisfy { a?[$0] != nil }, "快照含当前文章：原始 HTML、切段结果、段落状态、计数")
    check((obj["settings"] as? [String: String])?["model"] != nil, "快照含逐字段设置")
    check(((obj["window"] as? [String: Any])?["width"] as? Int ?? 0) > 0, "快照含窗口尺寸")
    check(!text.contains("sk-"), "快照里没有 Key（明文或掩码前缀）（\(text.utf8.count) 字节）")
  }

  static func logs(_ app: AppStore) {
    guard let url = VersoLog.fileURL, let text = try? String(contentsOf: url, encoding: .utf8) else { return check(false, "有日志文件") }
    let lines = text.split(separator: "\n")
    let bad = lines.filter { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) == nil }.count
    check(bad == 0, "日志 \(lines.count) 行全部是合法 JSON")
    check(text.contains("\"cat\":\"refresh\""), "日志里有刷新记录")
    check(!text.contains("sk-"), "日志里没有 Key（明文或掩码前缀）")
  }
}
