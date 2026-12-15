// 阅读页「本文笔记」右侧抽屉（N3-01）：集中浏览、编辑当前文章的全部摘录——原文（及译文）、想法、颜色、已关联卡片；
// 「找不到原句」的摘录（ReaderStore.missingHighlightIds）也列出来并标明。点一条：正文滚到对应高亮，这一条展开编辑。
//
// 数据流：打开文章（ReaderStore.open）→ articleChanged 清空；每次画完高亮（打开文章、摘录增删改、抓全文重载）
// → highlightsDrawn 带上找不到的 id，抽屉开着时重读本文摘录。想法停顿 500ms 自动保存，换一条 / 换文章 / 关抽屉时立即存。

import Foundation
import VersoModels

@MainActor
@Observable
final class ArticleNotesStore {
  weak var app: AppStore?
  private let service: (any NoteService)?

  private(set) var isOpen = false
  /// 抽屉对应的文章
  private(set) var articleId: Int64?
  /// 本文摘录，按在文中的先后（段落顺序 + 段内偏移；定位不到段落的排在最后，再按创建时间）
  private(set) var excerpts: [Excerpt] = []
  private(set) var rows: [ArticleNoteRowModel] = []
  /// 当前文章里找不到原句的摘录
  private(set) var missingIds: Set<Int64> = []
  /// 读过一次本文摘录（之前不显示空状态）
  private(set) var loaded = false
  /// 展开编辑的那一条
  private(set) var selectedId: Int64?

  // MARK: 想法草稿
  private(set) var noteDraft = ""
  private(set) var noteDraftId: Int64?
  @ObservationIgnored let noteSaver = Debouncer()
  @ObservationIgnored private var noteSavesInFlight = 0

  /// 带想法或已关联卡片的摘录：删除前确认（§4.5）
  var confirmingDelete: Excerpt?

  @ObservationIgnored private var loadSeq = 0
  /// 段落 hash → 文中位置（排序用），由 ReaderStore 的 blockHashMap 换算
  @ObservationIgnored var blockOrder: (String?) -> Int? = { _ in nil }

  static let emptyText = "选中打动你的句子，高亮或写下一句回应。"
  static let missingText = "原文已变更，找不到这段了"

  init(service: (any NoteService)?) {
    self.service = service
  }

  var selectedExcerpt: Excerpt? { excerpts.first { $0.id == selectedId } }

  var hasPendingSaves: Bool { noteSaver.isBusy || noteSavesInFlight > 0 }

  // MARK: - 开关与文章

  func toggle() {
    if isOpen {
      close()
    } else {
      Task { await open() }
    }
  }

  func open() async {
    isOpen = true
    await reload()
  }

  func close() {
    noteSaver.flushSoon()
    isOpen = false
    selectedId = nil
    confirmingDelete = nil
  }

  /// 换文章（ReaderStore.open）：先存掉上一篇的想法，抽屉内容清空，等新文章的高亮画好再读
  func articleChanged(_ id: Int64?) {
    guard id != articleId else { return }
    noteSaver.flushSoon()
    loadSeq += 1
    articleId = id
    excerpts = []
    rows = []
    missingIds = []
    loaded = false
    selectedId = nil
    noteDraftId = nil
    noteDraft = ""
    confirmingDelete = nil
  }

  /// 画完高亮：记下找不到原句的；抽屉开着就重读（摘录可能刚增删改过）
  func highlightsDrawn(articleId id: Int64, missing: [Int64]) async {
    if id != articleId { articleChanged(id) }
    missingIds = Set(missing)
    if isOpen {
      await reload()
    } else {
      rebuildRows()
    }
  }

  // MARK: - 读取

  func reload() async {
    guard let service, let id = articleId else { return }
    loadSeq += 1
    let seq = loadSeq
    guard let list = try? await service.excerpts(forArticle: id) else { return }
    guard seq == loadSeq, id == articleId else { return }
    excerpts = sorted(list)
    loaded = true
    if let s = selectedId, !excerpts.contains(where: { $0.id == s }) { selectedId = nil }
    rebuildRows()
    syncDraft()
  }

  private func sorted(_ list: [Excerpt]) -> [Excerpt] {
    let order = blockOrder
    // 找不到原句的一律排最后（段落 hash 可能还对得上、或重复段落拿到了靠前的序号）
    func key(_ e: Excerpt) -> (Int, Int, Int, EpochMillis, Int64) {
      (missingIds.contains(e.id) ? 1 : 0, order(e.anchor.startBlockHash) ?? .max, e.anchor.startOffset ?? 0, e.createdAt, e.id)
    }
    return list.sorted { key($0) < key($1) }
  }

  private func rebuildRows() {
    rows = excerpts.map { ArticleNoteRowModel($0, missing: missingIds.contains($0.id)) }
  }

  // MARK: - 选中与跳转

  /// 点一条：展开它，正文滚到对应高亮；找不到原句时提示
  func select(_ id: Int64) async {
    if selectedId != id {
      noteSaver.flushSoon()
      selectedId = id
      syncDraft()
    }
    guard let reader = app?.reader else { return }
    let found = missingIds.contains(id) ? false : await reader.scrollToHighlight(id)
    if !found { app?.show(Self.missingText) }
  }

  func collapse() {
    noteSaver.flushSoon()
    selectedId = nil
  }

  // MARK: - 编辑

  /// 换了一条：载入它的想法；同一条在外面被改了（高亮面板、笔记页）且没有待存的内容时跟着刷新
  private func syncDraft() {
    guard let e = selectedExcerpt else { return }
    if noteDraftId != e.id {
      noteDraftId = e.id
      noteDraft = e.note
    } else if !noteSaver.isBusy, noteSavesInFlight == 0, noteDraft != e.note {
      noteDraft = e.note
    }
  }

  /// 想法改了：停顿 500ms 自动保存；删回已保存的内容就丢掉排队的保存。
  /// 有保存正在写时不算「删回」：库里马上就是那次写的内容，改回原值也要再存一次
  func noteEdited(_ text: String) {
    guard let id = noteDraftId, text != noteDraft else { return }
    noteDraft = text
    if noteSavesInFlight == 0, text == excerpts.first(where: { $0.id == id })?.note { return noteSaver.cancel() }
    noteSaver.schedule { [weak self] in await self?.saveNote(id, text) }
  }

  /// 这条摘录的想法已经搬进卡片（§4.11，库里已清空）：草稿和列表跟着清空，排队的保存作废
  func thoughtMoved(_ excerptId: Int64) {
    if noteDraftId == excerptId {
      noteSaver.cancel()
      noteDraft = ""
    }
    guard let i = excerpts.firstIndex(where: { $0.id == excerptId }) else { return }
    excerpts[i].note = ""
    rebuildRows()
  }

  private func saveNote(_ id: Int64, _ text: String) async {
    noteSavesInFlight += 1
    defer { noteSavesInFlight -= 1 }
    guard await perform({ (s: any NoteService) async throws(VersoError) in _ = try await s.updateExcerpt(id, ExcerptPatch(note: text)) }) else {
      return
    }
    // 已经换了文章（这条不在当前列表里）：不去重画别的文章的高亮
    guard let i = excerpts.firstIndex(where: { $0.id == id }) else { return }
    excerpts[i].note = text
    rebuildRows()
    await app?.reader.refreshHighlights()
  }

  func setColor(_ e: Excerpt, _ c: HighlightColor) async {
    guard c != e.color else { return }
    await mutate { (s: any NoteService) async throws(VersoError) in _ = try await s.updateExcerpt(e.id, ExcerptPatch(color: c)) }
  }

  func unlink(_ e: Excerpt, from card: CardRef) async {
    await mutate { (s: any NoteService) async throws(VersoError) in try await s.unlink(excerptId: e.id, cardId: card.id) }
  }

  func openCard(_ card: CardRef) {
    noteSaver.flushSoon()
    app?.openCardInNotes(card.id)
  }

  /// 删除：纯高亮直接删（Toast 可撤销），带想法或已关联卡片的先确认（§4.5）。分级按正在写的想法判断
  func requestDelete(_ e: Excerpt) async {
    var x = e
    if noteDraftId == e.id { x.note = noteDraft }
    if NotesStore.deleteLevel(x) == .confirmExcerpt {
      confirmingDelete = x
    } else {
      await delete(x)
    }
  }

  /// 确认框的「删除」按钮：同步取走要删的摘录再开任务（确认框关闭时 binding 会把 confirmingDelete 清空，见 NotesStore.confirmDeleteTapped）
  func confirmDeleteTapped() {
    guard let e = confirmingDelete else { return }
    confirmingDelete = nil
    Task { await delete(e) }
  }

  func confirmDelete() async {
    guard let e = confirmingDelete else { return }
    confirmingDelete = nil
    await delete(e)
  }

  private func delete(_ e: Excerpt) async {
    if noteDraftId == e.id { noteSaver.cancel() }
    let level = NotesStore.deleteLevel(e)
    guard await mutate({ (s: any NoteService) async throws(VersoError) in try await s.deleteExcerpt(e.id) }) else { return }
    guard level == .immediate, let articleId = e.articleId, let service else {
      app?.show(level == .immediate ? "已删除高亮" : "已删除摘录")
      return
    }
    let input = NewExcerpt(articleId: articleId, anchor: e.anchor, quoteTranslated: e.quoteTranslated, note: "", color: e.color)
    app?.show("已删除高亮", action: "撤销", duration: .seconds(8)) { [weak self] in
      Task {
        if let restored = try? await service.createExcerpt(input), e.status == .archived {
          _ = try? await service.updateExcerpt(restored.id, ExcerptPatch(status: .archived))
        }
        await self?.app?.reader.refreshHighlights()
        await self?.reload()
      }
    }
  }

  /// 退出前（⌘Q）
  func flushBeforeQuit() async {
    await noteSaver.settle()
    while noteSavesInFlight > 0 { try? await Task.sleep(for: .milliseconds(10)) }
  }

  // MARK: - 内部

  @discardableResult
  private func mutate(_ op: (any NoteService) async throws(VersoError) -> Void) async -> Bool {
    guard await perform(op) else { return false }
    await reload()
    await app?.reader.refreshHighlights()
    return true
  }

  private func perform(_ op: (any NoteService) async throws(VersoError) -> Void) async -> Bool {
    guard let service else { return false }
    do throws(VersoError) {
      try await op(service)
      return true
    } catch {
      app?.show(error.message)
      return false
    }
  }
}

/// 抽屉里的一行：高亮色 + 原文（只有译文时显示译文）+ 对应的另一侧（有时）+ 想法 + 已关联卡片 + 是否找不到原句
struct ArticleNoteRowModel: Identifiable, Equatable {
  let id: Int64
  let color: HighlightColor
  let quote: String
  /// 只有译文（原文为空）
  let translatedOnly: Bool
  /// 原文和译文都有时的译文
  let translation: String?
  let note: String
  let cards: [CardRef]
  let missing: Bool

  init(_ e: Excerpt, missing: Bool) {
    id = e.id
    color = e.color
    let original = e.anchor.quoteText
    translatedOnly = original.isEmpty
    quote = original.isEmpty ? (e.quoteTranslated ?? "") : original
    translation = original.isEmpty ? nil : e.quoteTranslated.flatMap { $0.isEmpty ? nil : $0 }
    note = e.note
    cards = e.cards
    self.missing = missing
  }
}
