// 系统集成（S4）：定时刷新与唤醒补刷、登录启动、打开数据目录、导出 PDF、⇧⌘D 诊断快照、
// OPML 导入进度与取消、把刷新失败 / 翻译状态写进日志。

import AppKit
import Foundation
import VersoFeeds
import VersoModels
import VersoStorage

extension AppStore {
  // MARK: - 启动时挂一次

  func startSystemIntegration() {
    guard !systemStarted else { return }
    systemStarted = true
    let center = NSWorkspace.shared.notificationCenter
    center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        Log.info("系统唤醒，补刷一次", "refresh")
        guard let s = self?.scheduler else { return }
        Task { await s.didWake() }
      }
    }
    syncLoginItemFromSystem()
    setupAutoUpdateCheck()
  }

  func openSettingsWindow(tab: String) {
    settingsTab = tab
    openSettingsSeq += 1
  }

  private func setupAutoUpdateCheck() {
    updater.onSilentUpdateFound = { [weak self] release in
      guard let self else { return }
      self.show("发现新版本 \(release.tagName)", action: "查看更新") { [weak self] in
        self?.openSettingsWindow(tab: "about")
      }
    }
    guard env.smokePath == nil, updater.autoCheckOnLaunch else { return }
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(8))
      guard let self, self.updater.autoCheckOnLaunch else { return }
      self.updater.check(manual: false)
    }
  }

  /// 设置推送过来时调用：间隔变了重新计时（第一次带 5 秒的启动刷新）
  func applySchedule(_ s: VersoModels.Settings) {
    // make smoke 系列不做定时刷新（结果要可重复，不联网）；make smoke-system 专门测它
    let smokeSystem = ProcessInfo.processInfo.environment["VERSO_SMOKE_SYSTEM"] != nil
    guard let scheduler, env.smokePath == nil || smokeSystem else { return }
    let first = !scheduleStarted
    scheduleStarted = true
    let minutes = s.refreshIntervalMin
    Task { await scheduler.setInterval(minutes, initialDelay: first && minutes > 0 ? .seconds(5) : nil) }
  }

  // MARK: - 登录启动（以系统设置里的登录项为准，S4-16）

  private func syncLoginItemFromSystem() {
    let actual = LoginItem.isEnabled
    guard settings.launchAtLogin != actual, env.settings != nil else { return }
    updateSettings { $0.launchAtLogin = actual }
  }

  func setLaunchAtLogin(_ on: Bool) {
    do {
      try LoginItem.set(on)
    } catch {
      Log.error("登录项设置失败：\(error)", "system")
      show(on ? "没能加入登录项：\(error.localizedDescription)" : "没能移出登录项：\(error.localizedDescription)")
    }
    let actual = LoginItem.isEnabled
    updateSettings { $0.launchAtLogin = actual }
    if on, LoginItem.needsApproval { show("请在「系统设置 → 通用 → 登录项」里允许 Verso") }
  }

  // MARK: - 关于、数据目录

  var versionText: String { AppInfo.version }

  func openDataDir() {
    guard let dir = env.dataDir else { return show("还没有打开数据库") }
    NSWorkspace.shared.open(dir)
  }

  // MARK: - 导出 PDF（S4-14）

  func exportPDF() {
    guard let a = reader.article, !exportingPDF else { return }
    let window = KeyboardShortcuts.shared.mainWindow ?? NSApp.mainWindow
    exportingPDF = true
    Task {
      defer { exportingPDF = false }
      guard let url = await PDFExport.askDestination(title: a.item.title, window: window), let window else { return }
      do {
        try await PDFExport.export(bridge: reader.bridge, to: url, window: window)
        Log.info("导出 PDF：\(url.lastPathComponent)", "system")
        show("已导出 PDF", action: "在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
      } catch {
        Log.error("导出 PDF 失败：\(error)", "system")
        show("导出 PDF 失败，请重试")
      }
    }
  }

  // MARK: - 诊断快照（⇧⌘D，S4-18）

  func writeDiagnosticSnapshot() {
    guard let dir = env.dataDir?.appending(path: "logs") else { return show("还没有打开数据库") }
    let article = reader.article
    let translation = env.translation
    let window = KeyboardShortcuts.shared.mainWindow ?? NSApp.mainWindow
    let s = settings
    Task {
      var snap: [String: Any] = [
        "createdAt": Date().formatted(.iso8601), "version": AppInfo.version,
        "settings": Self.redactedSettings(s), "window": Self.windowInfo(window),
        "refreshing": refreshing.map { ["done": $0.done, "total": $0.total] } ?? NSNull()
      ]
      if let article {
        var a: [String: Any] = [
          "id": article.id, "feedId": article.item.feedId, "title": article.item.title, "url": article.url ?? NSNull(),
          "isFullText": article.isFullText, "wordCount": article.wordCount, "translationState": article.item.translationState.rawValue,
          "contentHtml": article.contentHtml
        ]
        if let v = try? await translation?.view(article.id) {
          a["segmentedHtml"] = v.segmentedHtml
          a["translationStatus"] = v.status.rawValue
          a["counts"] = ["total": v.counts.total, "done": v.counts.done, "failed": v.counts.failed]
          a["blocks"] = Dictionary(uniqueKeysWithValues: v.blocks.map { id, b in
            (id, ["status": b.status.rawValue, "error": b.error.map { "\($0.code.rawValue) \($0.message)" } ?? NSNull()] as [String: Any])
          })
        }
        snap["article"] = a
      } else {
        snap["article"] = NSNull()
      }
      do {
        let data = try JSONSerialization.data(withJSONObject: snap, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let text = VersoLog.redact(String(decoding: data, as: UTF8.self))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "last-snapshot.json")
        try Data(text.utf8).write(to: url, options: .atomic)
        Log.info("诊断快照：\(url.path)（\(text.utf8.count) 字节）", "system")
        show("已生成诊断快照", action: "在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
      } catch {
        Log.error("诊断快照失败：\(error)", "system")
        show("诊断快照生成失败")
      }
    }
  }

  /// 设置里本来就没有 Key（只有 Keychain 里有）；逐字段转成字符串
  static func redactedSettings(_ s: VersoModels.Settings) -> [String: String] {
    var out: [String: String] = [:]
    for child in Mirror(reflecting: s).children {
      if let label = child.label { out[label] = VersoLog.redact(String(describing: child.value)) }
    }
    return out
  }

  static func windowInfo(_ w: NSWindow?) -> [String: Any] {
    guard let w else { return [:] }
    return [
      "width": Int(w.frame.width), "height": Int(w.frame.height),
      "contentWidth": Int(w.contentLayoutRect.width), "contentHeight": Int(w.contentLayoutRect.height),
      "screenScale": w.backingScaleFactor, "fullScreen": w.styleMask.contains(.fullScreen)
    ]
  }

  // MARK: - OPML 导入（进度 + 取消，S4-01）

  func importOPML() {
    guard let kit = env.kit, opmlTask == nil else { return }
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.xml, .init(filenameExtension: "opml") ?? .xml]
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let url = panel.url else { return }
    opmlProgress = (0, 0)
    opmlTask = Task {
      defer {
        opmlTask = nil
        opmlProgress = nil
      }
      do throws(VersoError) {
        let r = try await kit.opml.importFile(url)
        Log.info("导入 OPML：\(r.feeds) 个订阅、\(r.folders) 个文件夹、跳过 \(r.skipped)", "opml")
        show("已导入 \(r.feeds) 个订阅、\(r.folders) 个文件夹\(r.skipped > 0 ? "，跳过 \(r.skipped) 个已订阅的" : "")")
      } catch where error.code == .cancelled {
        let done = opmlProgress?.done ?? 0
        Log.info("导入 OPML 已取消（已导入 \(done) 个）", "opml")
        show("已取消导入，已导入的 \(done) 个订阅保留")
      } catch {
        Log.error("导入 OPML 失败：\(error.message) \(error.detail ?? "")", "opml")
        show(error.message)
      }
    }
  }

  func cancelOPMLImport() { opmlTask?.cancel() }

  func exportOPML() {
    guard let kit = env.kit else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.init(filenameExtension: "opml") ?? .xml]
    panel.nameFieldStringValue = "Verso.opml"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    Task {
      do throws(VersoError) {
        try await kit.opml.exportFile(to: url)
        show("已导出 OPML", action: "在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
      } catch {
        show(error.message)
      }
    }
  }

  // MARK: - 日志（S4-19）

  private static func logName(_ c: ContentID) -> String {
    switch c {
    case .article(let id): "article=\(id)"
    case .chapter(let id): "chapter=\(id)"
    }
  }

  func logEvent(_ e: VersoEvent) {
    switch e {
    case .refreshDone(let summary):
      let names = feedsById
      for f in summary.failed {
        Log.error("刷新失败 feed=\(f.feedId)「\(names[f.feedId]?.title ?? "")」\(f.error.code.rawValue)：\(f.error.message) \(f.error.detail ?? "")", "refresh")
      }
      Log.info("刷新完成：新增 \(summary.added) 篇，失败 \(summary.failed.count) 个源", "refresh")
    case .translationStatus(let id, let status, let c):
      Log.info("翻译状态 \(Self.logName(id)) \(status.rawValue) \(c.done)/\(c.total) 失败 \(c.failed)", "translation")
    case .translationFatal(let id, let error):
      Log.error("翻译中止 \(Self.logName(id)) \(error.code.rawValue)：\(error.message)", "translation")
    case .translationBlock(let id, let blockId, let block) where block.status == .failed:
      Log.error("段落翻译失败 \(Self.logName(id)) \(blockId)：\(block.error?.message ?? "") \(block.error?.detail ?? "")", "translation")
    default: break
    }
  }
}
