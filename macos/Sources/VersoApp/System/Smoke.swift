// make smoke：启动 → 等列表加载 → 打开第一篇 → 把窗口（含 WKWebView 内容）画到 PNG → 退出。
// VERSO_SMOKE_ARTICLE=<id> 打开指定文章；VERSO_SMOKE_SWITCH=1 轮流切换范围和文章，日志里记耗时（S2-07 / S2-16）；
// VERSO_SMOKE_SKIM=1 截速览模式；VERSO_SMOKE_SCHEME=dark 截深色。

import AppKit
import WebKit

enum Smoke {
  static func run(app: AppStore, output: String) async {
    let env = ProcessInfo.processInfo.environment
    if env["VERSO_SMOKE_SCHEME"] == "dark" { NSApp.appearance = NSAppearance(named: .darkAqua) }
    await waitUntil { app.list.loadedOnce && app.treeLoaded }
    if env["VERSO_SMOKE_SWITCH"] != nil { await switchAround(app) }
    if let id = env["VERSO_SMOKE_ARTICLE"].flatMap(Int64.init) {
      app.list.select(id)
    } else if let first = app.list.rows.first {
      app.list.select(first.id)
    }
    await app.reader.bridge.waitUntilReady()
    await waitUntil { app.reader.article != nil || app.reader.error != nil }
    if env["VERSO_SMOKE_SKIM"] != nil { app.skimMode = true }
    try? await Task.sleep(for: .seconds(2))
    await capture(app: app, output: output)
  }

  static func waitUntil(_ cond: () -> Bool) async {
    for _ in 0..<100 where !cond() { try? await Task.sleep(for: .milliseconds(100)) }
  }

  /// 轮流切换范围（全部 / 未读 / 星标 / 前几个源）和相邻文章，每次等列表或正文上屏
  static func switchAround(_ app: AppStore) async {
    let feeds = app.tree.feeds.prefix(5).map { SidebarItem.feed($0.id) }
    for item in [SidebarItem.unread, .starred] + feeds + [.all] {
      app.select(item)
      await waitUntil { !app.list.loading }
      try? await Task.sleep(for: .milliseconds(300))
    }
    // 顺序往下（J）：下一篇在打开上一篇后已预切段；再回看前 3 篇（缓存）
    let rows = Array(app.list.rows.prefix(8))
    for row in rows + Array(rows.prefix(3)) {
      app.list.select(row.id)
      await waitUntil { app.reader.article?.id == row.id }
      try? await Task.sleep(for: .milliseconds(300))
    }
  }

  static func capture(app: AppStore, output: String) async {
    guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }), let content = window.contentView else {
      Log.error("smoke：没有窗口")
      exit(1)
    }
    guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { exit(1) }
    content.cacheDisplay(in: content.bounds, to: rep)
    // cacheDisplay 画不出 WKWebView 的内容，单独截一张再叠上去
    let web = app.reader.bridge.webView
    if web.window != nil, let snap = try? await web.takeSnapshot(configuration: nil) {
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
      snap.draw(in: web.convert(web.bounds, to: content))
      NSGraphicsContext.restoreGraphicsState()
    }
    let url = URL(filePath: output)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    do {
      try rep.representation(using: .png, properties: [:])?.write(to: url)
      Log.info("smoke 截图：\(output)（\(app.list.rows.count) 行，打开 \(app.reader.lastOpenMs.map { String(format: "%.0f ms", $0) } ?? "-")）")
      exit(0)
    } catch {
      Log.error("smoke 截图失败：\(error)")
      exit(1)
    }
  }
}
