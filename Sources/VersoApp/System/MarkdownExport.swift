// N3-03：卡片导出 Markdown 的界面部分——保存面板与提示；渲染和写文件在 VersoStorage/NoteExporter（不依赖界面）。
// 单张：保存面板选 <文件名>.md；全库：保存面板给一个新文件夹名（默认「Verso 卡片 日期」），每张卡片一个 .md 写进去。
// make smoke-p3 直接传目标路径，不弹面板。

import AppKit
import UniformTypeIdentifiers
import VersoModels
import VersoStorage

extension AppStore {
  /// 单张卡片导出（卡片顶栏「导出 Markdown」）。preset 给了就不弹面板（smoke 用）
  func exportCardMarkdown(_ cardId: Int64, to preset: URL? = nil) async {
    guard let svc = noteService, !exportingMarkdown else { return }
    exportingMarkdown = true
    defer { exportingMarkdown = false }
    // 正在编辑的正文、标题，各处防抖中的摘录想法先存掉，并等已经发出的保存写完：导出的是最新的
    await flushBeforeQuit()
    do throws(VersoError) {
      let name = try await NoteExporter.suggestedFileName(cardId: cardId, service: svc)
      var url = preset
      if url == nil { url = await Self.askMarkdownFile(name) }
      guard let url else { return }
      if url == Self.unconfirmedOverwrite { return show("已有同名的 .md 文件，没有覆盖。请换个文件名再导出。") }
      try await NoteExporter.exportCard(cardId, to: url, service: svc)
      Log.info("导出卡片 Markdown：\(url.lastPathComponent)", "notes")
      show("已导出 Markdown", action: "在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    } catch {
      show(error.message)
    }
  }

  /// 全库导出（文件菜单「导出全部卡片为 Markdown…」）
  func exportAllCardsMarkdown(to preset: URL? = nil) async {
    guard let svc = noteService, !exportingMarkdown else { return }
    exportingMarkdown = true
    defer { exportingMarkdown = false }
    await flushBeforeQuit()
    // 没有卡片：不弹面板、不建空文件夹
    if (try? await svc.totals().cards) == 0 { return show("还没有卡片") }
    let day = Date().formatted(.iso8601.year().month().day())
    var folder = preset
    if folder == nil { folder = await Self.askMarkdownFolder("Verso 卡片 \(day)") }
    guard let folder else { return }
    do throws(VersoError) {
      let n = try await NoteExporter.exportAll(to: folder, service: svc)
      Log.info("导出全部卡片 Markdown：\(n) 张 → \(folder.lastPathComponent)", "notes")
      show(n == 0 ? "还没有卡片" : "已导出 \(n) 张卡片", action: "在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
    } catch {
      show(error.message)
    }
  }

  private static func askMarkdownFile(_ name: String) async -> URL? {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
    panel.nameFieldStringValue = name
    panel.canCreateDirectories = true
    guard await run(panel) == .OK, var url = panel.url else { return nil }
    if url.pathExtension.lowercased() != "md" {
      // 面板只对它返回的名字问过要不要替换：补上 .md 后撞上已有文件就不写（没问过用户）
      url.appendPathExtension("md")
      if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { return unconfirmedOverwrite }
    }
    return url
  }

  /// askMarkdownFile 的特殊返回值：补扩展名后会覆盖一个没确认过的文件
  private static let unconfirmedOverwrite = URL(fileURLWithPath: "/dev/null/verso-unconfirmed-overwrite")

  /// 给一个新文件夹的名字：卡片都写进这个文件夹（已存在时面板会先问要不要替换；同名文件覆盖，别的文件不动）
  private static func askMarkdownFolder(_ name: String) async -> URL? {
    let panel = NSSavePanel()
    panel.title = "导出全部卡片"
    panel.message = "每张卡片一个 Markdown 文件，放进这个文件夹（可以直接放进 Obsidian 仓库）。"
    panel.prompt = "导出"
    panel.nameFieldStringValue = name
    panel.canCreateDirectories = true
    guard await run(panel) == .OK else { return nil }
    return panel.url
  }

  private static func run(_ panel: NSSavePanel) async -> NSApplication.ModalResponse {
    if let window = KeyboardShortcuts.shared.mainWindow ?? NSApp.mainWindow { return await panel.beginSheetModal(for: window) }
    return panel.runModal()
  }
}
