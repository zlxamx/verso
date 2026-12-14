// 阅读页划词浮层与高亮面板（N1-03，设计方案 §3.2）的状态与操作。
// 浮层弹出时把 JS 上报的选区负载复制一份（WebView 失焦后选区可能消失），保存时只用这份；块 id 存库前换成段落 hash。
// 收起规则：Esc、点正文其他处、滚动、换文章。展开了输入框的草稿不丢：按「文章 + 选区」记下，再次选中同一段时连同面板一起恢复。

import Foundation
import VersoModels

@MainActor
@Observable
final class ReaderNotesStore {
  weak var app: AppStore?
  private let service: (any NoteService)?

  /// 划词浮层展开的面板
  enum Panel: Equatable { case none, thought, picker, writeCard }

  /// 浮层收起时还留着的草稿（只留有内容的）
  struct Draft: Equatable {
    var panel: Panel
    var thought = ""
    var pickerQuery = ""
    var pickerNote = ""
    var cardTitle = ""
    var cardBody = ""

    var isEmpty: Bool {
      [thought, pickerNote, cardTitle, cardBody].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
  }

  struct DraftKey: Hashable {
    var articleId: Int64
    var quote: String
    var startBlockId: String?
    var startOffset: Int?
    var endOffset: Int?
  }

  // MARK: 划词浮层
  /// 浮层对应的选区（缓存的 JS 负载）；nil = 浮层不显示
  private(set) var selection: ReaderBridge.Selection?
  private(set) var articleId: Int64?
  private(set) var panel: Panel = .none
  var thought = ""
  var pickerQuery = ""
  var pickerNote = ""
  var cardTitle = ""
  var cardBody = ""
  @ObservationIgnored private var drafts: [DraftKey: Draft] = [:]
  private(set) var saving = false

  // MARK: 高亮面板
  enum HighlightMode: Equatable { case main, picker, writeCard }
  /// 点开的已有高亮；nil = 面板不显示
  private(set) var highlight: Excerpt?
  private(set) var highlightRect: ReaderBridge.Rect?
  private(set) var highlightMode: HighlightMode = .main
  var highlightNote = ""
  var highlightPickerQuery = ""
  var highlightCardTitle = ""
  var highlightCardBody = ""
  /// 带想法或已关联卡片的高亮，删除前确认（§4.5）
  var confirmDelete = false
  @ObservationIgnored let noteSaver = Debouncer()

  init(service: (any NoteService)?) {
    self.service = service
  }

  var hasOverlay: Bool { selection != nil || highlight != nil }

  private var key: DraftKey? {
    guard let s = selection, let articleId else { return nil }
    return DraftKey(
      articleId: articleId, quote: s.quoteText.isEmpty ? (s.quoteTranslated ?? "") : s.quoteText,
      startBlockId: s.startBlockId, startOffset: s.startOffset, endOffset: s.endOffset)
  }

  /// 附带在「写成卡片」面板里的原句
  var quoteForCard: String {
    guard let s = selection else { return "" }
    return s.quoteText.isEmpty ? (s.quoteTranslated ?? "") : s.quoteText
  }

  // MARK: - 阅读页消息（ReaderStore 转过来）

  func selectionChanged(_ sel: ReaderBridge.Selection, articleId: Int64?) {
    guard let articleId else { return }
    closeHighlightPanel()
    let newKey = DraftKey(
      articleId: articleId, quote: sel.quoteText.isEmpty ? (sel.quoteTranslated ?? "") : sel.quoteText,
      startBlockId: sel.startBlockId, startOffset: sel.startOffset, endOffset: sel.endOffset)
    if newKey == key {
      // 同一选区重新上报（滚动停下）：只更新位置
      selection = sel
      return
    }
    stashDraft()
    selection = sel
    self.articleId = articleId
    restore(drafts[newKey] ?? Draft(panel: .none))
  }

  /// 选区收起 / 开始滚动。面板展开时不理会（点进输入框会让 WebView 失焦、选区可能消失），由点正文、滚动、Esc 收起
  func selectionCleared() {
    if panel == .none { selection = nil }
  }

  /// 换文章：浮层和面板都收起，草稿留着
  func articleChanged() {
    dismissSelection()
    closeHighlightPanel()
  }

  /// 点正文其他处、滚动：收起，有内容的草稿留到下次选中同一段
  func dismissForOutsideAction() {
    dismissSelection()
    closeHighlightPanel()
  }

  func dismissSelection() {
    stashDraft()
    selection = nil
    panel = .none
  }

  /// Esc：取消当前面板（丢掉它的草稿）并收起
  func cancelSelection() {
    if let key { drafts[key] = nil }
    selection = nil
    panel = .none
    clearFields()
  }

  func open(_ p: Panel) {
    panel = panel == p ? .none : p
  }

  /// 关联选择器最后一行：切到写成卡片面板，搜索词作标题，已写的想法带过去当正文
  func switchToWriteCard(title: String) {
    cardTitle = title
    if cardBody.isEmpty { cardBody = pickerNote }
    panel = .writeCard
  }

  private func stashDraft() {
    guard let key else { return }
    let d = Draft(
      panel: panel, thought: thought, pickerQuery: pickerQuery, pickerNote: pickerNote, cardTitle: cardTitle, cardBody: cardBody)
    drafts[key] = d.isEmpty ? nil : d
  }

  private func restore(_ d: Draft) {
    panel = d.isEmpty ? .none : d.panel
    thought = d.thought
    pickerQuery = d.pickerQuery
    pickerNote = d.pickerNote
    cardTitle = d.cardTitle
    cardBody = d.cardBody
  }

  private func clearFields() {
    restore(Draft(panel: .none))
  }

  // MARK: - 划词浮层的四个操作

  /// 选区 → 新摘录（块 id 换成段落 hash）
  func newExcerpt(note: String = "") -> NewExcerpt? {
    guard let s = selection, let articleId, let reader = app?.reader else { return nil }
    return Self.newExcerpt(s, articleId: articleId, hashes: reader.blockHashMap, note: note)
  }

  static func newExcerpt(_ s: ReaderBridge.Selection, articleId: Int64, hashes: BlockHashMap, note: String) -> NewExcerpt {
    let anchor = ExcerptAnchor(
      quoteText: s.quoteText, prefixText: s.prefixText, suffixText: s.suffixText,
      startBlockHash: hashes.hash(ofBlock: s.startBlockId), startOffset: s.startOffset,
      endBlockHash: hashes.hash(ofBlock: s.endBlockId), endOffset: s.endOffset)
    let translated = s.quoteTranslated.flatMap { $0.isEmpty ? nil : $0 }
    return NewExcerpt(articleId: articleId, anchor: anchor, quoteTranslated: translated, note: note, color: .default)
  }

  /// 「高亮」：一次完成，用默认色
  func highlightSelection() async {
    guard let input = newExcerpt() else { return }
    await save { s throws(VersoError) in _ = try await s.createExcerpt(input) }
  }

  /// 「记想法」：存为带想法的摘录
  func saveThought() async {
    let note = thought.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !note.isEmpty, let input = newExcerpt(note: note) else { return }
    await save { s throws(VersoError) in _ = try await s.createExcerpt(input) }
  }

  /// 「关联卡片」：新摘录挂进选中的卡片（摘录变已整理，不进待整理）
  func link(to card: CardRef) async {
    let note = pickerNote.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let input = newExcerpt(note: note) else { return }
    let ok = await save { s throws(VersoError) in
      let e = try await s.createExcerpt(input)
      try await s.link(excerptId: e.id, cardId: card.id)
    }
    if ok { app?.show("已关联到『\(card.title)』") }
  }

  /// 「写成卡片」：新摘录 + 新卡片 + 关联一个事务。撞名抛 DUPLICATE，由面板提示「已有同名卡片」
  func writeCard(title: String, body: String) async throws(VersoError) {
    guard let service, let input = newExcerpt() else { return }
    let detail = try await service.writeCard(from: input, title: title, body: body)
    finishSelection()
    offerOpenCard(detail.card)
  }

  /// 保存成功后：清掉草稿、浮层和网页里的选区，重画高亮
  @discardableResult
  private func save(_ op: (any NoteService) async throws(VersoError) -> Void) async -> Bool {
    guard let service, !saving else { return false }
    saving = true
    defer { saving = false }
    do throws(VersoError) {
      try await op(service)
      finishSelection()
      return true
    } catch {
      app?.show(error.message)
      return false
    }
  }

  private func finishSelection() {
    if let key { drafts[key] = nil }
    selection = nil
    panel = .none
    clearFields()
    guard let reader = app?.reader else { return }
    reader.clearSelection()
    Task { await reader.refreshHighlights() }
  }

  private func offerOpenCard(_ card: Card) {
    app?.show("已写成卡片『\(card.title)』", action: "打开", duration: .seconds(6)) { [weak self] in
      self?.app?.openCardInNotes(card.id)
    }
  }

  /// 撞名时「打开它」
  func openCard(titled title: String) {
    Task {
      guard let id = try? await service?.cardId(titled: title) else { return }
      dismissSelection()
      closeHighlightPanel()
      app?.openCardInNotes(id)
    }
  }

  func searchCards(_ q: String) async -> [CardSummary] {
    guard let service, let hits = try? await service.search(.cards, q) else { return [] }
    return hits.compactMap { if case .card(let c) = $0 { c } else { nil } }
  }

  // MARK: - 高亮面板（点已有高亮）

  func highlightClicked(_ excerptId: Int64, rect: ReaderBridge.Rect) {
    dismissSelection()
    Task {
      guard let service, let e = try? await service.excerpt(excerptId) else { return }
      if highlight?.id != e.id { noteSaver.flush() }
      highlight = e
      highlightRect = rect
      highlightMode = .main
      highlightNote = e.note
    }
  }

  /// 面板内切换：主面板 / 「+ 关联卡片」/ 「+ 写成卡片」
  func highlightModeChange(_ m: HighlightMode) {
    if m == .main {
      highlightPickerQuery = ""
    }
    highlightMode = m
  }

  func closeHighlightPanel() {
    noteSaver.flush()
    if app?.reader.clickedHighlight != nil { app?.reader.clickedHighlight = nil }
    highlight = nil
    highlightRect = nil
    highlightMode = .main
    confirmDelete = false
    highlightPickerQuery = ""
    highlightCardTitle = ""
    highlightCardBody = ""
  }

  /// 面板里换了内容后重读这条摘录（颜色、想法、关联）
  private func reloadHighlight() async {
    guard let id = highlight?.id, let service else { return }
    if let e = try? await service.excerpt(id), highlight?.id == id { highlight = e }
  }

  func setHighlightColor(_ c: HighlightColor) async {
    guard let e = highlight, e.color != c else { return }
    await mutate { s throws(VersoError) in _ = try await s.updateExcerpt(e.id, ExcerptPatch(color: c)) }
  }

  /// 想法：停顿 500ms 自动保存，关面板时立即保存
  func highlightNoteEdited(_ text: String) {
    guard let e = highlight, text != e.note else { return }
    let id = e.id
    noteSaver.schedule { [weak self] in
      Task { await self?.saveHighlightNote(id, text) }
    }
  }

  private func saveHighlightNote(_ id: Int64, _ text: String) async {
    guard let service else { return }
    do throws(VersoError) {
      let e = try await service.updateExcerpt(id, ExcerptPatch(note: text))
      if highlight?.id == id { highlight = e }
      await app?.reader.refreshHighlights()
    } catch {
      app?.show(error.message)
    }
  }

  func unlinkHighlight(from card: CardRef) async {
    guard let e = highlight else { return }
    await mutate { s throws(VersoError) in try await s.unlink(excerptId: e.id, cardId: card.id) }
  }

  /// 「+ 关联卡片」选好卡片
  func linkHighlight(to card: CardRef) async {
    guard let e = highlight else { return }
    noteSaver.flush()
    let ok = await mutate { s throws(VersoError) in try await s.link(excerptId: e.id, cardId: card.id) }
    if ok {
      highlightMode = .main
      app?.show("已关联到『\(card.title)』")
    }
  }

  /// 「+ 写成卡片」：已有摘录挂进新卡片
  func writeCardFromHighlight(title: String, body: String) async throws(VersoError) {
    guard let e = highlight, let service else { return }
    let card = try await service.createCard(title: title, body: body, excerptId: e.id)
    highlightMode = .main
    highlightCardTitle = ""
    highlightCardBody = ""
    await reloadHighlight()
    offerOpenCard(card)
  }

  func openHighlightCard(_ card: CardRef) {
    closeHighlightPanel()
    app?.openCardInNotes(card.id)
  }

  /// 删除：纯高亮直接删（可撤销），带想法或已关联卡片的先确认
  func deleteHighlight(confirmed: Bool = false) async {
    noteSaver.flush()
    guard let e = highlight.map({ var x = $0; x.note = highlightNote; return x }), let service else { return }
    let level = NotesStore.deleteLevel(e)
    if level == .confirmExcerpt && !confirmed {
      confirmDelete = true
      return
    }
    do throws(VersoError) {
      try await service.deleteExcerpt(e.id)
    } catch {
      app?.show(error.message)
      return
    }
    closeHighlightPanel()
    await app?.reader.refreshHighlights()
    guard level == .immediate, let articleId = e.articleId else {
      app?.show(level == .immediate ? "已删除高亮" : "已删除摘录")
      return
    }
    let input = NewExcerpt(articleId: articleId, anchor: e.anchor, quoteTranslated: e.quoteTranslated, note: "", color: e.color)
    app?.show("已删除高亮", action: "撤销", duration: .seconds(8)) { [weak self] in
      Task {
        _ = try? await service.createExcerpt(input)
        await self?.app?.reader.refreshHighlights()
      }
    }
  }

  @discardableResult
  private func mutate(_ op: (any NoteService) async throws(VersoError) -> Void) async -> Bool {
    guard let service else { return false }
    do throws(VersoError) {
      try await op(service)
      await reloadHighlight()
      await app?.reader.refreshHighlights()
      return true
    } catch {
      app?.show(error.message)
      return false
    }
  }
}
