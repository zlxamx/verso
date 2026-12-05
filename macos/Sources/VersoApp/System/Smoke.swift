// make smoke：加载第一篇文章，把窗口（含 WKWebView 内容）画到 PNG，然后退出。
import AppKit
import WebKit

enum Smoke {
  static func run(list: ArticleListStore, reader: ReaderStore, output: String) async {
    try? await Task.sleep(for: .seconds(1))
    if let first = list.rows.first { list.selection = first.id }
    await reader.bridge.waitUntilReady()
    try? await Task.sleep(for: .seconds(3))
    guard let window = NSApp.windows.first(where: { $0.isVisible }), let content = window.contentView else {
      Log.error("smoke：没有窗口")
      exit(1)
    }
    guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { exit(1) }
    content.cacheDisplay(in: content.bounds, to: rep)
    // cacheDisplay 画不出 WKWebView 的内容，单独截一张再叠上去
    let web = reader.bridge.webView
    if let snap = try? await web.takeSnapshot(configuration: nil) {
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
      snap.draw(in: web.convert(web.bounds, to: content))
      NSGraphicsContext.restoreGraphicsState()
    }
    let url = URL(filePath: output)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    do {
      try rep.representation(using: .png, properties: [:])?.write(to: url)
      Log.info("smoke 截图：\(output)（\(list.rows.count) 行，\(reader.metrics.first ?? "")）")
      exit(0)
    } catch {
      Log.error("smoke 截图失败：\(error)")
      exit(1)
    }
  }
}
