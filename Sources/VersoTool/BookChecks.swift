import Foundation
import VersoBooks
import VersoDOM
import VersoModels
import VersoStorage

enum BookChecks {
  /// 解析每一本，打印章目录、字数、耗时、警告。有解析不了的退出码 1
  static func inspect(_ paths: [String], quiet: Bool) {
    var files: [URL] = []
    for p in paths {
      let url = URL(filePath: p)
      var isDir: ObjCBool = false
      FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
      guard isDir.boolValue, url.pathExtension.lowercased() != "epub" else {
        files.append(url)
        continue
      }
      let all = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
      files += all.filter { ["epub", "txt"].contains($0.pathExtension.lowercased()) }.sorted { $0.path < $1.path }
    }
    var failed = 0
    for f in files {
      let t0 = ContinuousClock.now
      do throws(VersoError) {
        let b = try BookParser.parse(f)
        let ms = elapsedMs(since: t0), p = b.preview
        print("✓ \(f.lastPathComponent)")
        print(
          "  《\(p.title)》\(p.author.isEmpty ? "（没有作者）" : p.author) · \(p.format.rawValue)\(b.encoding.map { " \($0)" } ?? "") · \(p.chapterCount) 章 · \(p.charCount) 字 · 封面\(b.cover == nil ? "无" : "有") · \(splitName(p.split)) · \(String(format: "%.0f", ms)) ms")
        for w in p.warnings { print("  ⚠︎ \(w)") }
        if !quiet {
          for t in b.outline {
            let indent = String(repeating: "  ", count: t.level + 2)
            print("\(indent)\(t.title)\(t.isPart ? "（分组）" : t.chars > 0 ? " · \(t.chars) 字" : "（在第 \(t.chapter + 1) 章里）")")
          }
          for e in b.extras { print("    ［附属］\(e.title) · \(e.chars) 字") }
        }
      } catch {
        failed += 1
        print("✗ \(f.lastPathComponent)\n  \(error.message)（\(error.detail ?? "-")）")
      }
    }
    print("共 \(files.count) 个文件，\(files.count - failed) 本可以导入，\(failed) 个不行")
    if failed > 0 { exit(1) }
  }

  private static func splitName(_ s: BookSplit) -> String {
    switch s {
    case .toc: "按目录分章"
    case .files: "没有目录，按文件和标题分"
    case .headings: "按章节标题分"
    case .length: "没有找到章节标题，按长度分"
    }
  }

  /// 临时目录里走一遍：预览 → 导入 → 逐章打开（取正文 + 切段，等于阅读页上屏前要做的事）
  static func perf(_ path: String) async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "verso-book-perf-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try LibraryDatabase.open(path: dir.appending(path: "rss.db").path)
    let books = LiveBookService(db, booksDir: dir.appending(path: "books"))
    let worker = try makeWorker()
    await worker.warmUp()
    var t0 = ContinuousClock.now
    var item: BookImportItem?
    for await i in books.previewImport([URL(filePath: path)]) { item = i }
    let previewMs = elapsedMs(since: t0)
    guard let item else { return }
    t0 = .now
    guard case .added(let book) = try await books.importBook(item, keepBoth: false) else { return }
    let importMs = elapsedMs(since: t0)
    let chapters = try await books.outline(book.id).chapters
    // 新开一个服务：第一章含重新打开原文件的时间
    let cold = LiveBookService(db, booksDir: dir.appending(path: "books"))
    var ms: [(Double, Double)] = []
    for c in chapters {
      t0 = .now
      let content = try await cold.chapter(c.id)
      let load = elapsedMs(since: t0)
      t0 = .now
      _ = try await worker.segment(content.html)
      ms.append((load, elapsedMs(since: t0)))
    }
    let totals = ms.map { $0.0 + $0.1 }.sorted()
    print(
      String(
        format: "《%@》%d 章 %d 字\n  解析预览 %.0f ms，入库（含复制文件）%.0f ms\n  打开第一章 %.1f ms（取正文 %.1f + 切段 %.1f）；全部 %d 章：中位 %.1f ms，最长 %.1f ms",
        book.title, book.chapterCount, book.charCount, previewMs, importMs, ms[0].0 + ms[0].1, ms[0].0, ms[0].1, chapters.count,
        totals[totals.count / 2], totals[totals.count - 1]))
  }
}
