// 导入书的窗口：选好的文件逐本解析、列出结果，用户确认后才入库。可以边解析边继续添加、去掉某一本。

import Foundation
import VersoBooks
import VersoModels

/// 导入窗口里的一行
struct BookImportRow: Identifiable {
  enum State {
    case waiting
    case parsing
    case ready(BookPreview)
    case failed(String)
  }
  enum Duplicate: Equatable {
    case onShelf(Book)
    case inBatch(fileName: String)
  }

  let id = UUID()
  let url: URL
  fileprivate(set) var state = State.waiting
  fileprivate(set) var item: BookImportItem?
  fileprivate(set) var duplicate: Duplicate?
  /// 有同一本时：false = 跳过，true = 保留两份
  var keepBoth = false

  var format: String { url.pathExtension.uppercased() }
  var title: String {
    if case .ready(let p) = state { return p.title }
    return url.deletingPathExtension().lastPathComponent
  }
  var busy: Bool {
    switch state {
    case .waiting, .parsing: true
    case .ready, .failed: false
    }
  }
  var failed: Bool { if case .failed = state { true } else { false } }
  /// 点「导入」时会不会入库
  var willImport: Bool {
    guard case .ready = state else { return false }
    return duplicate == nil || keepBoth
  }

  /// 书名下面那行
  var detail: String {
    switch state {
    case .waiting: "等待读取"
    case .parsing: "正在读取…"
    case .failed(let message): message
    case .ready(let p):
      switch duplicate {
      case .onShelf(let b): "书架上已经有这本，\(ShelfText.status(b))"
      case .inBatch(let name): "和「\(name)」是同一本"
      case nil: Self.describe(p)
      }
    }
  }
  var warnings: [String] { if case .ready(let p) = state { p.warnings } else { [] } }

  static func describe(_ p: BookPreview) -> String {
    let split =
      switch p.split {
      case .toc: "\(p.chapterCount) 章"
      case .files: "没有目录，按文件分成 \(p.chapterCount) 章"
      case .headings: "按章节标题分成 \(p.chapterCount) 章"
      case .length: "没有找到章节标题，已按长度分成 \(p.chapterCount) 段"
      }
    return p.author.isEmpty ? split : "\(p.author) · \(split)"
  }
}

@MainActor
@Observable
final class BookImportStore {
  /// 关窗时的结果：入库的、点了导入但书架上已经有的
  struct Outcome {
    var added: [Book] = []
    var skipped = 0
  }

  static let extensions = ["epub", "txt", "text"]

  private let service: (any BookService)?
  var isOpen = false
  private(set) var rows: [BookImportRow] = []
  /// 正在入库：第几本 / 共几本
  private(set) var importing: (done: Int, total: Int)?
  /// 窗口关掉、有书入库时调用
  @ObservationIgnored var onFinish: (Outcome) -> Void = { _ in }
  @ObservationIgnored private var outcome = Outcome()
  @ObservationIgnored private var parseTask: Task<Void, Never>?
  @ObservationIgnored private var importTask: Task<Void, Never>?

  init(service: (any BookService)?) { self.service = service }

  var parsing: Bool { rows.contains(where: \.busy) }
  var importCount: Int { rows.count(where: \.willImport) }
  /// 有的进了书架、有的没进时，窗口还留着
  var hasImported: Bool { !outcome.added.isEmpty }
  var canImport: Bool { importing == nil && !parsing && importCount > 0 }

  /// 拖过来的里面有没有书。只要有一本就全收下，别的格式在窗口里说明原因
  static func acceptsDrop(_ urls: [URL]) -> Bool { urls.contains { extensions.contains($0.pathExtension.lowercased()) } }

  // MARK: - 添加、去掉

  func add(_ urls: [URL]) { add(urls, unreadable: [], reason: "") }

  /// unreadable 是连文件都拿不到的（手机上还在 iCloud 里），直接列成失败
  func add(_ urls: [URL], unreadable: [URL], reason: String) {
    guard service != nil, importing == nil else { return }
    // 没读成的重新添加就是再试一次
    let all = urls + unreadable
    let again = Set(all.map(\.standardizedFileURL.path))
    rows.removeAll { $0.failed && again.contains($0.url.standardizedFileURL.path) }
    var known = Set(rows.map { $0.url.standardizedFileURL.path })
    rows += all.filter { known.insert($0.standardizedFileURL.path).inserted }.map {
      BookImportRow(url: $0, state: unreadable.contains($0) ? .failed(reason) : .waiting)
    }
    guard !rows.isEmpty else { return }
    isOpen = true
    if parseTask == nil { parseTask = Task { await parseWaiting() } }
  }

  func remove(_ id: UUID) {
    guard importing == nil else { return }
    rows.removeAll { $0.id == id }
    markDuplicates()
  }

  func setKeepBoth(_ id: UUID, _ on: Bool) {
    guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
    rows[i].keepBoth = on
  }

  /// 一批一批地读，读的时候又加进来的归下一批
  private func parseWaiting() async {
    guard let service else { return }
    while !Task.isCancelled {
      let batch = rows.filter(\.busy)
      guard !batch.isEmpty else { break }
      setParsing(batch[0].id)
      var next = 0
      for await item in service.previewImport(batch.map(\.url)) {
        guard !Task.isCancelled, next < batch.count else { return }
        finish(batch[next].id, item)
        next += 1
        if next < batch.count { setParsing(batch[next].id) }
      }
      // 流提前断了也不能一直转下去
      if !Task.isCancelled {
        for r in batch[next...] { update(r.id) { $0.state = .failed("没有读完，请重新添加。") } }
      }
    }
    if !Task.isCancelled { parseTask = nil }
  }

  private func update(_ id: UUID, _ edit: (inout BookImportRow) -> Void) {
    if let i = rows.firstIndex(where: { $0.id == id }) { edit(&rows[i]) }
  }

  private func setParsing(_ id: UUID) { update(id) { $0.state = .parsing } }

  private func finish(_ id: UUID, _ item: BookImportItem) {
    update(id) {
      $0.item = item
      $0.state = item.preview.map { .ready($0) } ?? .failed(item.error?.message ?? "读不了这个文件。")
    }
    markDuplicates()
  }

  /// 服务只认同一批里的重复，这里按整个列表重算：分几次添加、去掉前一本都对得上
  private func markDuplicates() {
    var seen: [(hash: String?, preview: BookPreview, name: String)] = []
    for i in rows.indices {
      guard case .ready(let p) = rows[i].state, let item = rows[i].item else { continue }
      let hash = (item.parsed as? ParsedBook)?.fileHash
      if case .onShelf(let b) = item.duplicate {
        rows[i].duplicate = .onShelf(b)
      } else if let twin = seen.first(where: { ($0.hash != nil && $0.hash == hash) || Self.sameBook($0.preview, p) }) {
        rows[i].duplicate = .inBatch(fileName: twin.name)
      } else {
        rows[i].duplicate = nil
      }
      seen.append((hash, p, rows[i].url.lastPathComponent))
    }
  }

  /// 与服务同一条规则：书名和作者都一样；没写作者的不算
  private static func sameBook(_ a: BookPreview, _ b: BookPreview) -> Bool {
    !a.author.isEmpty && a.title.lowercased() == b.title.lowercased() && a.author.lowercased() == b.author.lowercased()
  }

  // MARK: - 入库

  func confirm() {
    guard canImport else { return }
    let todo = rows.filter(\.willImport)
    importing = (0, todo.count)
    importTask = Task { await run(todo) }
  }

  private func run(_ todo: [BookImportRow]) async {
    guard let service else { return }
    for (n, row) in todo.enumerated() {
      guard !Task.isCancelled, let item = row.item else { break }
      do throws(VersoError) {
        switch try await service.importBook(item, keepBoth: row.duplicate != nil && row.keepBoth) {
        case .added(let b): outcome.added.append(b)
        case .skipped: outcome.skipped += 1
        }
        rows.removeAll { $0.id == row.id }
      } catch {
        Log.error("导入失败 \(row.url.lastPathComponent)：\(error.message) \(error.detail ?? "")", "books")
        update(row.id) { $0.state = .failed(error.message) }
      }
      importing = (n + 1, todo.count)
    }
    importing = nil
    importTask = nil
    // 有没进去的就留着窗口，让用户看到原因
    let stillFailed = rows.contains { r in r.failed && todo.contains { $0.id == r.id } }
    if Task.isCancelled || !stillFailed { close() }
  }

  /// 取消。正在入库时放完手上这本就停，已经放进书架的保留
  func cancel() {
    if let importTask { importTask.cancel() } else { close() }
  }

  private func close() {
    parseTask?.cancel()
    parseTask = nil
    isOpen = false
    rows = []
    let done = outcome
    outcome = Outcome()
    if !done.added.isEmpty || done.skipped > 0 { onFinish(done) }
  }
}
