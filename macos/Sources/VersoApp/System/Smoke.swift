// make smoke：加载第一篇文章，把窗口（含 WKWebView 内容）画到 PNG，然后退出。
import AppKit
import WebKit

enum Smoke {
  static func run(list: ArticleListStore, reader: ReaderStore, output: String) async {
    try? await Task.sleep(for: .seconds(1))
    let env = ProcessInfo.processInfo.environment
    if let id = env["VERSO_SMOKE_ARTICLE"].flatMap(Int64.init) { list.selection = id } else if let first = list.rows.first { list.selection = first.id }
    await reader.bridge.waitUntilReady()
    try? await Task.sleep(for: .seconds(3))
    if env["VERSO_SMOKE_SWITCH"] != nil { await switchScopes(list) }
    if let mock = env["VERSO_MOCK_DEEPSEEK"] { await translateAgainstMock(reader, baseUrl: mock, output: output) }
    await capture(reader: reader, list: list, output: output)
  }

  /// S0-07：轮流切换几个范围，每次等两帧，日志里记下耗时
  static func switchScopes(_ list: ArticleListStore) async {
    let options = Array(list.scopeOptions.prefix(6)) + [.all, .unread, .all]
    for o in options {
      list.select(scope: o)
      try? await Task.sleep(for: .milliseconds(400))
    }
  }

  /// 用本地模拟服务器跑一遍：视口优先流式翻译 → 三种模式切换（记录锚点位移）→ 深色外观下导出 PDF
  static func translateAgainstMock(_ reader: ReaderStore, baseUrl: String, output: String) async {
    reader.translate(override: (baseUrl, "mock-key"))
    for _ in 0..<600 where !reader.isIdle { try? await Task.sleep(for: .milliseconds(100)) }
    await reader.bridge.call("window.scrollTo(0, document.body.scrollHeight * 0.4)")
    try? await Task.sleep(for: .milliseconds(300))
    for m in [ReadMode.original, .zh, .bilingual] { await reader.setMode(m) }
    // 靠近文末再切一次：只看译文时页面变短，验证位移是否只出现在被底部顶住的情况
    await reader.bridge.call("window.scrollTo(0, document.documentElement.scrollHeight - window.innerHeight * 1.5)")
    try? await Task.sleep(for: .milliseconds(300))
    for m in [ReadMode.zh, .bilingual, .original, .zh] { await reader.setMode(m) }
    NSApp.appearance = NSAppearance(named: .darkAqua)
    try? await Task.sleep(for: .milliseconds(300))
    let pdf = URL(filePath: output).deletingPathExtension().appendingPathExtension("pdf")
    do { try await reader.bridge.exportPDF(to: pdf); Log.info("smoke PDF：\(pdf.path)") } catch { Log.error("smoke PDF 失败：\(error)") }
    reader.metrics.forEach { Log.info("指标：\($0)") }
  }

  static func capture(reader: ReaderStore, list: ArticleListStore, output: String) async {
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
