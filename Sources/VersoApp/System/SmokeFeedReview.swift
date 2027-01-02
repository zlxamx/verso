// make smoke-feed-review：整理订阅在真的窗口里走一遍，改的是真实库的临时副本。
// 面板里的勾选用另一个 FeedReviewStore 走同样的代码（SwiftUI 的复选框没法从程序里点）。

import AppKit
import VersoModels

enum SmokeFeedReview {
  static func run(_ app: AppStore) async {
    await Smoke.waitUntil { !app.tree.feeds.isEmpty && !app.list.loading }
    KeyboardShortcuts.shared.mainWindow?.setContentSize(NSSize(width: 1180, height: 820))
    app.showFeedReview = true
    try? await Task.sleep(for: .seconds(1.5))
    let sheet = KeyboardShortcuts.shared.mainWindow?.attachedSheet
    Smoke.check(sheet != nil, "面板打开了")
    if let sheet { await shot(sheet, "light") }
    NSApp.appearance = NSAppearance(named: .darkAqua)
    try? await Task.sleep(for: .milliseconds(600))
    if let sheet { await shot(sheet, "dark") }

    let store = FeedReviewStore(app: app)
    store.refresh(app.tree.feeds)
    let never = store.rows(in: .neverOpened)
    Log.info("整理订阅：没打开过 \(never.count)，读过 \(store.rows(in: .read).count)，不算 \(store.rows(in: .tooEarly).count)")
    Smoke.check(!never.isEmpty && store.rows.count == app.tree.feeds.filter { !$0.isSavedPages }.count, "每个订阅都列出来了")
    store.toggleAll(in: .neverOpened)
    let n = await store.unsubscribeSelected()
    Smoke.check(n == never.count && store.error == nil, "退订了 \(n) 个")
    let gone = Set(never.map(\.id))
    await Smoke.waitUntil { app.tree.feeds.allSatisfy { !gone.contains($0.id) } }
    Smoke.check(app.tree.feeds.allSatisfy { !gone.contains($0.id) }, "侧栏里没有了")
    Smoke.exitIfFailed()
    exit(0)
  }

  private static func shot(_ window: NSWindow, _ name: String) async {
    let p = Process()
    p.executableURL = URL(filePath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "-o", "-l\(window.windowNumber)", "build/smoke-feed-review/\(name).png"]
    try? p.run()
    while p.isRunning { try? await Task.sleep(for: .milliseconds(30)) }
  }
}
