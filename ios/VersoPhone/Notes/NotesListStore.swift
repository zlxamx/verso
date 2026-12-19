// 笔记列表的状态（M4，设计稿 Notes.dc.html）：第一版只有摘录。
// 搜索走 NoteService.search(.excerpts, …)（原文、译文、想法、文章标题，空格分隔的词都要命中，与 Mac 相同）；
// 「全部 / 有想法」在本地筛；行数据预先算成值类型（NoteRowModel）。库里摘录有任何写入（阅读页里改了）都重读。
import Foundation
import Observation
import VersoModels

@MainActor
@Observable
final class NotesListStore {
  @ObservationIgnored private let service: (any NoteService)?

  var query = ""
  var onlyThoughts = false {
    didSet { if onlyThoughts != oldValue { rebuild() } }
  }
  /// 当前搜索结果（未按「有想法」筛）
  private(set) var excerpts: [Excerpt] = []
  /// 预先映射好的行数据（仅在 excerpts / onlyThoughts 变化时重算）
  private(set) var rows: [NoteRowModel] = []
  private(set) var loaded = false
  var confirmingDelete: Excerpt?
  var errorMessage: String?
  @ObservationIgnored private var seq = 0

  init(service: (any NoteService)?) {
    self.service = service
  }

  private func rebuild() {
    let now = EpochMillis(Date().timeIntervalSince1970 * 1000)
    rows = excerpts.filter { !onlyThoughts || $0.hasThought }.map { NoteRowModel($0, now: now) }
  }

  /// 「36 条摘录，12 条有想法」；筛「有想法」时只说「12 条有想法」
  var summary: String {
    let thoughts = excerpts.count(where: \.hasThought)
    return onlyThoughts ? "\(thoughts) 条有想法" : "\(excerpts.count) 条摘录，\(thoughts) 条有想法"
  }

  var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

  func reload() async {
    guard let service else { return }
    seq += 1
    let s = seq
    do throws(VersoError) {
      let hits = try await service.search(.excerpts, query.trimmingCharacters(in: .whitespaces))
      guard s == seq else { return }
      excerpts = hits.compactMap { if case .excerpt(let e) = $0 { e } else { nil } }
      rebuild()
      loaded = true
    } catch {
      guard s == seq else { return }
      loaded = true
      errorMessage = error.message
    }
  }

  /// 库里摘录变了就重读（阅读页里新增、改色、改想法、删除后回到列表）。
  /// GRDB ValueObservation 订阅后会立刻推一次初始值；首次加载已由 `.task(id: store.query)` 触发，这里跳过首条避免重复查库。
  func observe() async {
    guard let service else { return }
    var skippedInitial = false
    for await _ in service.observe() {
      if !skippedInitial {
        skippedInitial = true
        continue
      }
      await reload()
    }
  }

  func excerpt(_ id: Int64) -> Excerpt? { excerpts.first { $0.id == id } }

  /// 左滑删除：有想法 / 已挂进卡片的先确认（同阅读页）
  func requestDelete(_ id: Int64) async {
    guard let e = excerpt(id) else { return }
    if ReaderExcerptStore.needsConfirm(e) {
      confirmingDelete = e
    } else {
      await delete(e)
    }
  }

  /// 确认框点了「删除」
  func confirmDelete(_ e: Excerpt) async {
    confirmingDelete = nil
    await delete(e)
  }

  private func delete(_ e: Excerpt) async {
    guard let service else { return }
    do throws(VersoError) {
      try await service.deleteExcerpt(e.id)
      excerpts.removeAll { $0.id == e.id }
      rebuild()
    } catch {
      errorMessage = error.message
    }
  }
}

/// 列表一行：颜色圆点、主引文（3 行）、另一侧（2 行）、想法、「源 · 文章标题」、时间
struct NoteRowModel: Identifiable, Equatable {
  let id: Int64
  /// 文章被删除后为 nil（不能跳回原文）
  let articleId: Int64?
  let color: HighlightColor
  let quote: String
  let sub: String?
  let thought: String?
  let source: String
  let time: String

  init(_ e: Excerpt, now: EpochMillis) {
    id = e.id
    articleId = e.articleId
    color = e.color
    quote = Self.oneLine(e.phoneMainQuote)
    sub = e.phoneSubQuote.map(Self.oneLine)
    thought = e.hasThought ? e.note.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    let title = e.sourceTitle.isEmpty ? "未命名文章" : e.sourceTitle
    source = e.feedTitle.isEmpty ? title : "\(e.feedTitle) · \(title)"
    time = NoteTimeText.relative(e.createdAt, now: now)
  }

  static func oneLine(_ s: String) -> String {
    s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
  }
}

/// 与 Mac 的 TimeText.relative 相同（刚刚 / 5 分钟前 / … / 2026 年 11 月 28 日）
enum NoteTimeText {
  static func relative(_ ts: EpochMillis, now: EpochMillis) -> String {
    let s = max(0, Int(((Double(now - ts)) / 1000).rounded()))
    if s < 60 { return "刚刚" }
    let m = Int((Double(s) / 60).rounded())
    if m < 60 { return "\(m) 分钟前" }
    let h = Int((Double(m) / 60).rounded())
    if h < 24 { return "\(h) 小时前" }
    let d = Int((Double(h) / 24).rounded())
    if d < 7 { return "\(d) 天前" }
    if d < 28 { return "\(Int((Double(d) / 7).rounded())) 周前" }
    let c = Calendar.current.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(ts) / 1000))
    return "\(c.year ?? 0) 年 \(c.month ?? 0) 月 \(c.day ?? 0) 日"
  }
}
