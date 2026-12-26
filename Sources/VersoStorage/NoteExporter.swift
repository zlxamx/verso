// N3-03：卡片导出成 Markdown 文件（渲染规则见 VersoModels/CardMarkdown.swift）。通过 NoteService 读，写进给定的文件 / 文件夹。
// 单张导出和全库导出用同一套文件名（按全部卡片分配），单张导出的 [[双链]] 与全库导出里的文件对得上。

public import Foundation
public import VersoModels

public enum NoteExporter {
  /// 全部卡片的文件名（不含 .md）和改写双链用的「标题键 → 文件名」
  static func naming(_ service: any NoteService) async throws(VersoError) -> (byId: [Int64: String], byKey: [String: String]) {
    let all = try await service.cards()
    let byId = CardMarkdown.fileNames(all.map { ($0.id, $0.title, $0.createdAt) })
    var byKey: [String: String] = [:]
    for c in all { if let n = byId[c.id] { byKey[CardLinkSyntax.key(c.title)] = n } }
    return (byId, byKey)
  }

  /// 单张卡片的建议文件名（保存面板的默认名，含 .md）
  public static func suggestedFileName(cardId: Int64, service: any NoteService) async throws(VersoError) -> String {
    let n = try await naming(service)
    let d = try await service.card(cardId)
    return (n.byId[cardId] ?? CardMarkdown.baseName(d.card.title)) + ".md"
  }

  /// 单张卡片的 Markdown
  public static func markdown(cardId: Int64, service: any NoteService, timeZone: TimeZone = .current) async throws(VersoError) -> String {
    let n = try await naming(service)
    let d = try await service.card(cardId)
    return CardMarkdown.render(d, fileName: n.byId[cardId] ?? CardMarkdown.baseName(d.card.title), names: n.byKey, timeZone: timeZone)
  }

  /// 单张卡片写到 url
  public static func exportCard(_ cardId: Int64, to url: URL, service: any NoteService, timeZone: TimeZone = .current) async throws(VersoError) {
    let text = try await markdown(cardId: cardId, service: service, timeZone: timeZone)
    try write(text, to: url)
  }

  /// 全库导出：每张卡片一个 <文件名>.md，写进 folder（不存在就建；同名文件覆盖，别的文件不动）。返回写了几张
  @discardableResult
  public static func exportAll(to folder: URL, service: any NoteService, timeZone: TimeZone = .current) async throws(VersoError) -> Int {
    let n = try await naming(service)
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    } catch {
      throw VersoError(.internal, "建不了导出文件夹。", detail: "\(error)")
    }
    var count = 0
    for (id, name) in n.byId.sorted(by: { $0.value < $1.value }) {
      let d = try await service.card(id)
      try write(CardMarkdown.render(d, fileName: name, names: n.byKey, timeZone: timeZone), to: folder.appending(path: name + ".md"))
      count += 1
    }
    return count
  }

  /// 一本书的全部笔记写成一个文件（书删掉后也能导出）
  public static func exportBook(_ uid: String, to url: URL, service: any NoteService, timeZone: TimeZone = .current) async throws(VersoError) {
    let all = try await service.excerpts(forBook: uid)
    guard !all.isEmpty else { throw VersoError(.validation, "这本书还没有笔记。") }
    try write(CardMarkdown.renderBook(all, timeZone: timeZone), to: url)
  }

  static func write(_ text: String, to url: URL) throws(VersoError) {
    do {
      try Data(text.utf8).write(to: url, options: .atomic)
    } catch {
      throw VersoError(.internal, "写不了文件「\(url.lastPathComponent)」。", detail: "\(error)")
    }
  }
}
