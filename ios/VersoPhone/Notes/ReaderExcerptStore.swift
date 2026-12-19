// 阅读页里的摘录（M4，设计稿 Main.dc.html 的摘录栏 / 记想法面板 / 点已有高亮 / 删除确认）。
// 移植自 Mac 的 Sources/VersoApp/Stores/ReaderNotesStore.swift，按手机交互简化：
// - 选中文字（reader.selection）→ 底栏换成摘录栏：点颜色直接存为该色高亮；「记想法」先存成默认色高亮，再打开面板编辑这条的想法。
//   所以面板里什么都不写也留下高亮（想法为空 → 阅读页不画想法圆点），与 Mac「自动保存」一致。
// - 点已有高亮（reader.clickedHighlight）→ 同一条摘录栏：当前色带选中环，点别的色即改色；「改想法」/「记想法」；「删除」。
// - 想法停顿 500ms 自动保存，「完成」或下拉关掉面板时立即保存。
// - 删除分级同 Mac（NotesStore.deleteLevel）：有想法或已挂进卡片的先确认，纯高亮直接删。
// 存库字段与 Mac 完全相同：块 id 先经 reader.blockHashMap 换成段落 hash，side 记在 anchor.side（quote_side）。

import Foundation
import Observation
import VersoModels

@MainActor
@Observable
final class ReaderExcerptStore {
  @ObservationIgnored let reader: ReaderStore
  @ObservationIgnored private let service: (any NoteService)?

  /// 点开的已有高亮（读出来的摘录）；nil = 没有
  private(set) var highlight: Excerpt?
  /// 记想法面板正在编辑的摘录；nil = 面板关着
  private(set) var editing: Excerpt?
  /// 面板里的想法（绑定输入框）
  var thought = ""
  /// 等确认删除的摘录（有想法 / 已挂进卡片）
  var confirmingDelete: Excerpt?
  /// 正在分享的摘录（分享图面板开着）；nil = 面板关着
  var sharing: Excerpt?
  /// 出错提示（存库失败）
  var errorMessage: String?
  private(set) var busy = false

  @ObservationIgnored private var saveTask: Task<Void, Never>?
  /// 串行写库任务：自动保存与「完成」/切换高亮的 flush 共用同一条写链，避免乱序覆盖
  @ObservationIgnored private var writeTask: Task<Void, Never>?
  /// 还没存的想法：哪条摘录、什么内容
  @ObservationIgnored private var pending: (id: Int64, text: String)?
  @ObservationIgnored private var loadSeq = 0
  /// 想法停顿多久自动保存（测试里调短）
  @ObservationIgnored var saveDelay: Duration = .milliseconds(500)

  init(reader: ReaderStore, service: (any NoteService)? = nil) {
    self.reader = reader
    self.service = service ?? reader.noteService
  }

  /// 底栏的样子：nil = 普通阅读工具栏
  enum Bar: Equatable {
    case selection
    case highlight(Excerpt)
  }

  var bar: Bar? {
    if reader.selection != nil { return .selection }
    if let h = highlight, reader.clickedHighlight?.excerptId == h.id { return .highlight(h) }
    return nil
  }

  // MARK: - 点已有高亮

  /// reader.clickedHighlight 变了（视图 onChange 调用）：读出那条摘录，或收起
  func highlightChanged(_ click: ReaderStore.HighlightClick?) async {
    loadSeq += 1
    let seq = loadSeq
    guard let id = click?.excerptId else {
      highlight = nil
      return
    }
    // 面板里刚改的想法可能还在排队：先存掉，读到的才是最新的
    await flushThought()
    guard let service, let e = try? await service.excerpt(id) else { return }
    guard seq == loadSeq, reader.clickedHighlight?.excerptId == id else { return }
    highlight = e
  }

  func closeHighlight() {
    if reader.clickedHighlight != nil { reader.clickedHighlight = nil }
    highlight = nil
  }

  // MARK: - 摘录栏

  /// 颜色圆点：有选区 → 存为这个颜色的高亮；已有高亮 → 改成这个颜色。之后摘录栏收起
  func pickColor(_ c: HighlightColor) async {
    if reader.selection != nil {
      _ = await createFromSelection(color: c)
    } else if let h = highlight {
      guard !busy else { return }
      if h.color != c {
        guard await perform({ s throws(VersoError) in _ = try await s.updateExcerpt(h.id, ExcerptPatch(color: c)) }) else { return }
      }
      closeHighlight()
      await reader.refreshHighlights()
    }
  }

  /// 「记想法」/「改想法」：有选区先存成默认色高亮，然后打开面板编辑它的想法
  func openThought() async {
    if reader.selection != nil {
      guard let e = await createFromSelection(color: .default) else { return }
      beginEditing(e)
    } else if let h = highlight {
      beginEditing(h)
    }
  }

  /// 想法预览卡片：点了进编辑
  func editHighlightThought() {
    if let h = highlight { beginEditing(h) }
  }

  /// 「分享」：已有高亮直接分享；有选区时只拿来画图，不存成高亮
  func openShare() {
    if let sel = reader.selection {
      sharing = Self.unsavedExcerpt(
        Self.newExcerpt(sel, articleId: reader.articleId, hashes: reader.blockHashMap, color: .default),
        sourceTitle: reader.article?.item.title ?? "", sourceUrl: reader.article?.url, feedTitle: reader.feed?.title ?? "")
    } else if let h = highlight {
      sharing = h
    }
  }

  /// 没存库的摘录（id = 0），只用来画分享图
  static func unsavedExcerpt(_ n: NewExcerpt, sourceTitle: String, sourceUrl: String?, feedTitle: String) -> Excerpt {
    Excerpt(
      id: 0, articleId: n.articleId, sourceTitle: sourceTitle, sourceUrl: sourceUrl, feedTitle: feedTitle, anchor: n.anchor,
      quoteTranslated: n.quoteTranslated, note: n.note, color: n.color, status: .inbox, createdAt: 0, updatedAt: 0, cards: [])
  }

  private func beginEditing(_ e: Excerpt) {
    thought = e.note
    editing = e
  }

  /// 选区 → 新摘录（块 id 换成段落 hash）；成功后清掉网页选区、重画高亮
  private func createFromSelection(color: HighlightColor) async -> Excerpt? {
    guard let sel = reader.selection, let service, !busy else { return nil }
    busy = true
    defer { busy = false }
    let input = Self.newExcerpt(sel, articleId: reader.articleId, hashes: reader.blockHashMap, color: color)
    do throws(VersoError) {
      let e = try await service.createExcerpt(input)
      reader.clearSelection()
      await reader.refreshHighlights()
      return e
    } catch {
      errorMessage = error.message
      return nil
    }
  }

  /// 与 Mac ReaderNotesStore.newExcerpt 相同的映射
  static func newExcerpt(_ s: ReaderBridge.Selection, articleId: Int64, hashes: BlockHashMap, color: HighlightColor) -> NewExcerpt {
    let anchor = ExcerptAnchor(
      quoteText: s.quoteText, prefixText: s.prefixText, suffixText: s.suffixText,
      startBlockHash: hashes.hash(ofBlock: s.startBlockId), startOffset: s.startOffset,
      endBlockHash: hashes.hash(ofBlock: s.endBlockId), endOffset: s.endOffset,
      side: s.quoteSide)
    let translated = s.quoteTranslated.flatMap { $0.isEmpty ? nil : $0 }
    return NewExcerpt(articleId: articleId, anchor: anchor, quoteTranslated: translated, note: "", color: color)
  }

  // MARK: - 记想法面板

  /// 输入框变了：停顿后自动保存
  func thoughtEdited(_ text: String) {
    guard let e = editing else { return }
    // 改回已保存的内容：不用存（有保存正在写时不算，库里马上就是那次写的内容）
    guard text != e.note || writeTask != nil else {
      saveTask?.cancel()
      pending = nil
      return
    }
    pending = (e.id, text)
    saveTask?.cancel()
    let delay = saveDelay
    saveTask = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      await self?.saveNote()
    }
  }

  /// 立即存掉排队的想法，并等正在进行的写入完成
  func flushThought() async {
    saveTask?.cancel()
    saveTask = nil
    await saveNote()
  }

  private func saveNote() async {
    while let existing = writeTask {
      await existing.value
      if pending == nil { return }
    }
    guard pending != nil else { return }
    let task = Task { [weak self] () -> Void in
      await self?.drainPendingNotes()
    }
    writeTask = task
    await task.value
  }

  private func drainPendingNotes() async {
    defer { writeTask = nil }
    guard let service else { return }
    while let (id, text) = pending {
      pending = nil
      let note = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : text
      do throws(VersoError) {
        let e = try await service.updateExcerpt(id, ExcerptPatch(note: note))
        if editing?.id == id { editing = e }
        if highlight?.id == id { highlight = e }
        await reader.refreshHighlights()
      } catch {
        if pending == nil { pending = (id, text) }
        errorMessage = error.message
        break
      }
    }
  }

  /// 「完成」/ 下拉关掉：存掉想法，面板和摘录栏都收起
  func finishThought() {
    editing = nil
    closeHighlight()
    guard pending != nil || saveTask != nil || writeTask != nil else { return }
    Task { await flushThought() }
  }

  // MARK: - 删除

  /// 摘录栏的「删除」：有想法 / 已挂进卡片的先确认，纯高亮直接删
  func requestDelete() async {
    guard let h = highlight, !busy else { return }
    if Self.needsConfirm(h) {
      confirmingDelete = h
    } else {
      await delete(h)
    }
  }

  static func needsConfirm(_ e: Excerpt) -> Bool {
    !e.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !e.cards.isEmpty
  }

  /// 确认框点了「删除」
  func confirmDelete(_ e: Excerpt) async {
    confirmingDelete = nil
    await delete(e)
  }

  private func delete(_ e: Excerpt) async {
    guard await perform({ s throws(VersoError) in try await s.deleteExcerpt(e.id) }) else { return }
    if highlight?.id == e.id { closeHighlight() }
    await reader.refreshHighlights()
  }

  @discardableResult
  private func perform(_ op: (any NoteService) async throws(VersoError) -> Void) async -> Bool {
    guard let service, !busy else { return false }
    busy = true
    defer { busy = false }
    do throws(VersoError) {
      try await op(service)
      return true
    } catch {
      errorMessage = error.message
      return false
    }
  }
}

extension Excerpt {
  /// 主引文：划在译文上的是选中的译文，其余是原文（没有原文文字时用译文）。同 Mac 的 mainQuote
  var phoneMainQuote: String {
    if anchor.side == .translation, let t = quoteTranslated, !t.isEmpty { return t }
    return anchor.quoteText.isEmpty ? (quoteTranslated ?? "") : anchor.quoteText
  }

  /// 副引文：主引文的另一侧（划原文 → 对应译文；划译文 → 所在段原文）
  var phoneSubQuote: String? {
    let main = phoneMainQuote
    let other = anchor.side == .translation ? anchor.quoteText : (quoteTranslated ?? "")
    let t = other.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty || t == main ? nil : t
  }

  var hasThought: Bool { !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
