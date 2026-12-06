// 导出 PDF（S4-14）：保存面板 → setPrintMode(true) + WKWebView 临时浅色 → NSPrintOperation 按 A4 分页存成文件 → 恢复。
// 不用 webView.pdf()：它输出的是按 14400pt 切开的长页（S0 坑 9）。
// WKWebView 的打印操作必须用 runModal(for:…) 跑（runOperation() 会出空白页），且要给 op.view 设 frame。

import AppKit
import WebKit

@MainActor
enum PDFExport {
  /// 文件名里去掉不允许的字符，限制长度（同 src/main/index.ts pdfFileName）
  static func fileName(_ title: String) -> String {
    let cleaned = title.replacingOccurrences(of: #"[\\/:*?"<>|\n\r]+"#, with: " ", options: .regularExpression)
      .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespaces)
    let base = cleaned.isEmpty ? "Verso" : String(cleaned.prefix(120))
    return base.lowercased().hasSuffix(".pdf") ? base : base + ".pdf"
  }

  /// 弹保存框；取消 → nil（不报错）
  static func askDestination(title: String, window: NSWindow?) async -> URL? {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.pdf]
    panel.nameFieldStringValue = fileName(title)
    panel.canCreateDirectories = true
    let response: NSApplication.ModalResponse
    if let window { response = await panel.beginSheetModal(for: window) } else { response = panel.runModal() }
    guard response == .OK, var url = panel.url else { return nil }
    if url.pathExtension.lowercased() != "pdf" { url.appendPathExtension("pdf") }
    return url
  }

  static func a4PrintInfo(saving url: URL) -> NSPrintInfo {
    let info = NSPrintInfo(dictionary: [.jobSavingURL: url])
    info.jobDisposition = .save
    info.paperSize = NSSize(width: 595.28, height: 841.89)
    info.orientation = .portrait
    // 页边距：上下约 16mm、左右约 14mm（与 reader.css 的 @page 相同）
    info.topMargin = 45
    info.bottomMargin = 45
    info.leftMargin = 40
    info.rightMargin = 40
    info.horizontalPagination = .fit
    info.verticalPagination = .automatic
    info.isHorizontallyCentered = false
    info.isVerticallyCentered = false
    return info
  }

  /// 把当前阅读页打印成 PDF
  static func export(bridge: ReaderBridge, to url: URL, window: NSWindow) async throws {
    let webView = bridge.webView
    let oldAppearance = webView.appearance
    await bridge.setPrintMode(true)
    webView.appearance = NSAppearance(named: .aqua)
    defer {
      webView.appearance = oldAppearance
      Task { await bridge.setPrintMode(false) }
    }
    // 等一帧让浅色样式生效
    try? await Task.sleep(for: .milliseconds(120))
    try? FileManager.default.removeItem(at: url)
    let op = webView.printOperation(with: a4PrintInfo(saving: url))
    op.showsPrintPanel = false
    op.showsProgressPanel = false
    op.jobTitle = url.deletingPathExtension().lastPathComponent
    op.view?.frame = webView.bounds
    let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
      let delegate = PrintDelegate { c.resume(returning: $0) }
      op.runModal(for: window, delegate: delegate, didRun: #selector(PrintDelegate.printOperationDidRun(_:success:contextInfo:)), contextInfo: nil)
    }
    guard ok, FileManager.default.fileExists(atPath: url.path) else {
      throw VersoPDFError.failed
    }
  }
}

enum VersoPDFError: Error { case failed }

/// runModal 的回调对象：自己持有自己，直到回调到达。回调在打印线程上（不是主线程），所以 nonisolated
nonisolated private final class PrintDelegate: NSObject, @unchecked Sendable {
  private var retainSelf: PrintDelegate?
  private let done: @Sendable (Bool) -> Void

  init(done: @escaping @Sendable (Bool) -> Void) {
    self.done = done
    super.init()
    retainSelf = self
  }

  @objc func printOperationDidRun(_ op: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
    done(success)
    retainSelf = nil
  }
}
