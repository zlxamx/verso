// 阅读页划词浮层与高亮面板（N1-03，设计方案 §3.2）的状态与操作。
// 浮层弹出时把 JS 上报的选区负载复制一份（WebView 失焦后选区可能消失），保存时只用这份；块 id 存库前换成段落 hash。
// 收起规则：Esc、点正文其他处、滚动、换文章。展开了输入框的草稿不丢：按「文章 + 选区」记下，再次选中同一段时连同面板一起恢复。

import AppKit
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
  /// 等确认的那条（面板里的删除、右键菜单的删除共用一个确认框）
  @ObservationIgnored private var deleteTarget: Excerpt?
  /// 面板打开后想法框要拿焦点（右键菜单「记想法…」）；视图拿到焦点后置回 false
  var wantsNoteFocus = false

  // MARK: 高亮右键菜单（N6-03）
  enum HighlightMenuAction: Equatable { case color(HighlightColor), thought, writeCard, share, copyQuote, delete }
  struct HighlightMenuRequest: Equatable {
    let excerpt: Excerpt
    /// 右键处（视口 CSS 像素 = WKWebView 里的点，左上角为原点）
    let point: CGPoint
    /// 这条高亮最后一行（打开高亮面板时贴着它放）
    let rect: ReaderBridge.Rect
  }
  /// 最近一次右键到的高亮（make smoke-notes 核对 Swift 收到了哪条）
  private(set) var lastHighlightMenu: HighlightMenuRequest?
  /// 换掉真正的弹出（NSMenu 弹出后要人点，smoke 里换成直接记下）
  @ObservationIgnored var highlightMenuHook: ((HighlightMenuRequest) -> Void)?
  @ObservationIgnored private var menuSeq = 0
  @ObservationIgnored let noteSaver = Debouncer()
  /// 点高亮的请求序号：查询期间关面板、换文章、新划选区、又点了别的高亮，旧请求的结果作废
  @ObservationIgnored private var clickSeq = 0
  /// 浮层的点外收起监视器（make smoke-notes 核对坐标换算用）
  @ObservationIgnored weak var overlayMonitor: OutsideEventMonitor?

  init(service: (any NoteService)?) {
    self.service = service
  }

  var hasOverlay: Bool { selection != nil || highlight != nil }

  var hasPendingSaves: Bool { noteSaver.isBusy }

  /// 退出前（⌘Q）：高亮面板里排队的想法存掉，并等正在存的写完
  func flushBeforeQuit() async {
    await noteSaver.settle()
  }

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
    // 已经在「记想法」里打了字再点「写成卡片」：打的字带过去当正文
    if panel == .writeCard, cardBody.isEmpty { cardBody = NotesStore.cardBodySeed(thought, pickerNote) }
  }

  /// 关联选择器最后一行：切到写成卡片面板，搜索词作标题，已写的想法带过去当正文
  func switchToWriteCard(title: String) {
    cardTitle = title
    if cardBody.isEmpty { cardBody = NotesStore.cardBodySeed(pickerNote, thought) }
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
      do throws(VersoError) {
        try await s.link(excerptId: e.id, cardId: card.id)
      } catch {
        // 第二步失败（如卡片刚被删）：去掉刚建的摘录，不留半截
        try? await s.deleteExcerpt(e.id)
        throw error
      }
    }
    if ok { app?.show("已关联到『\(card.title)』") }
  }

  /// 「写成卡片」：新摘录 + 新卡片 + 关联一个事务。填了标题且撞名时抛 DUPLICATE，由面板提示「已有同名卡片」；没填标题按正文派生
  func writeCard(title: String, body: String) async throws(VersoError) {
    guard let service, !saving, let input = newExcerpt() else { return }
    saving = true
    defer { saving = false }
    let detail = try await NotesStore.withCardTitle(title, body: body) { t throws(VersoError) in
      try await service.writeCard(from: input, title: t, body: body)
    }
    finishSelection()
    // 建好后切到笔记页的卡片分段，打开新卡片的编辑态，光标在正文末尾（N2-02）
    app?.openCardInNotes(detail.card.id, editing: true)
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

  /// 点已有高亮：打开高亮面板。mode / focusNote：右键菜单「写成卡片…」直接进写成卡片，「记想法…」把焦点放进想法框
  func highlightClicked(_ excerptId: Int64, rect: ReaderBridge.Rect, mode: HighlightMode = .main, focusNote: Bool = false) {
    dismissSelection()
    clickSeq += 1
    let seq = clickSeq
    let articleId = app?.reader.article?.id
    if highlight?.id == excerptId {
      // 再点一次同一条：只更新位置，不动正在写的想法
      highlightRect = rect
      applyOpening(mode, focusNote: focusNote)
      return
    }
    Task {
      // 本文笔记抽屉里刚改的想法可能还在防抖：先存掉、等写完再读，面板（和「写成卡片」预填的正文）拿到的才是最新的想法
      if let app { await app.settleThoughtSaves() } else { await noteSaver.flush() }
      guard let service, let e = try? await service.excerpt(excerptId) else { return }
      guard seq == clickSeq, app?.reader.article?.id == articleId, selection == nil else { return }
      resetHighlightFields()
      highlight = e
      highlightRect = rect
      highlightNote = e.note
      applyOpening(mode, focusNote: focusNote)
    }
  }

  private func applyOpening(_ mode: HighlightMode, focusNote: Bool) {
    if mode != .main { highlightModeChange(mode) }
    if focusNote { wantsNoteFocus = true }
  }

  // MARK: - 高亮右键菜单（N6-03）

  /// JS 报来在高亮上右键：先把各处排队的想法存掉（删除分级、分享要看到刚写的想法），读出这条摘录，在右键处弹原生菜单。
  /// 等待期间换了文章、正文重载、又右键了别处，这次作废
  func highlightContextMenu(_ excerptId: Int64, at point: CGPoint, rect: ReaderBridge.Rect) {
    dismissSelection()
    menuSeq += 1
    let seq = menuSeq
    let articleId = app?.reader.article?.id
    let gen = app?.reader.contentGen
    Task {
      if let app { await app.settleThoughtSaves() } else { await noteSaver.settle() }
      guard let service, let e = try? await service.excerpt(excerptId) else { return }
      guard seq == menuSeq, app?.reader.article?.id == articleId, app?.reader.contentGen == gen else { return }
      let req = HighlightMenuRequest(excerpt: e, point: point, rect: rect)
      lastHighlightMenu = req
      if let hook = highlightMenuHook {
        hook(req)
      } else if let webView = app?.reader.bridge.webView {
        HighlightContextMenu.present(req, in: webView) { [weak self] action in
          Task { await self?.performHighlightMenu(action, req) }
        }
      }
    }
  }

  /// 菜单项：颜色、记想法…、写成卡片…、分享为图片、拷贝原文、删除高亮（分级同 §4.5）。
  /// 都调用面板按钮的同一套方法；要看想法的（分享、删除）重读一次这条摘录，用最新的
  func performHighlightMenu(_ action: HighlightMenuAction, _ req: HighlightMenuRequest) async {
    let id = req.excerpt.id
    switch action {
    case .color(let c):
      guard c != req.excerpt.color else { return }
      await mutate { s throws(VersoError) in _ = try await s.updateExcerpt(id, ExcerptPatch(color: c)) }
    case .thought:
      highlightClicked(id, rect: req.rect, focusNote: true)
    case .writeCard:
      highlightClicked(id, rect: req.rect, mode: .writeCard)
    case .share:
      guard let e = await freshExcerpt(id) else { return }
      app?.share.present(.excerpt(e, thought: e.note))
    case .copyQuote:
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(req.excerpt.mainQuote, forType: .string)
    case .delete:
      guard let e = await freshExcerpt(id) else { return }
      await deleteExcerpt(e, confirmed: false)
    }
  }

  private func freshExcerpt(_ id: Int64) async -> Excerpt? {
    guard let service else { return nil }
    do throws(VersoError) {
      return try await service.excerpt(id)
    } catch {
      app?.show(error.message)
      return nil
    }
  }

  private func resetHighlightFields() {
    highlightMode = .main
    confirmDelete = false
    highlightPickerQuery = ""
    highlightCardTitle = ""
    highlightCardBody = ""
  }

  /// 面板内切换：主面板 / 「+ 关联卡片」/ 「+ 写成卡片」
  func highlightModeChange(_ m: HighlightMode) {
    if m == .main {
      highlightPickerQuery = ""
    }
    // 从已有高亮写成卡片：这条摘录的想法带过去当正文（卡片建成后摘录上的想法清空，§4.11）
    if m == .writeCard, highlightCardBody.isEmpty { highlightCardBody = NotesStore.cardBodySeed(highlightNote) }
    highlightMode = m
  }

  /// 高亮面板里的「分享为图片」：带上正在写的想法（可能还没存），收起面板后打开分享面板
  func shareHighlight() {
    guard let e = highlight else { return }
    let thought = highlightNote
    closeHighlightPanel()
    app?.share.present(.excerpt(e, thought: thought))
  }

  func closeHighlightPanel() {
    clickSeq += 1
    noteSaver.flushSoon()
    if app?.reader.clickedHighlight != nil { app?.reader.clickedHighlight = nil }
    highlight = nil
    highlightRect = nil
    resetHighlightFields()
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
    guard let e = highlight else { return }
    // 删回已保存的内容：丢掉排队的保存（有保存正在写时不算，库里马上就是那次写的内容）
    guard text != e.note || noteSaver.isRunning else { return noteSaver.cancel() }
    let id = e.id
    noteSaver.schedule { [weak self] in await self?.saveHighlightNote(id, text) }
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
    // 先等想法存完，再关联（否则晚到的保存结果会用旧的关联覆盖面板）
    await noteSaver.flush()
    let ok = await mutate { s throws(VersoError) in try await s.link(excerptId: e.id, cardId: card.id) }
    if ok {
      highlightMode = .main
      app?.show("已关联到『\(card.title)』")
    }
  }

  /// 「+ 写成卡片」：已有摘录挂进新卡片（没填标题按正文派生）。§4.11 搬家：正文框预填的是这条的想法，
  /// 建卡片、挂上、清空摘录的想法一个事务；之前先把排队的想法存掉、等正在写的写完，免得清空后又被旧内容写回去
  func writeCardFromHighlight(title: String, body: String) async throws(VersoError) {
    guard let e = highlight, let service else { return }
    if let app { await app.settleThoughtSaves() } else { await noteSaver.settle() }
    let card = try await NotesStore.withCardTitle(title, body: body) { t throws(VersoError) in
      try await service.writeCard(fromExcerpt: e.id, title: t, body: body)
    }
    if let app { app.thoughtMoved(e.id) } else { thoughtMoved(e.id) }
    // 写库期间面板可能已经换成了别的高亮（点外面收起、又点开另一条）：那块面板和它的表单不归这次管
    if highlight?.id == e.id {
      highlightMode = .main
      highlightCardTitle = ""
      highlightCardBody = ""
      closeHighlightPanel()
    }
    app?.openCardInNotes(card.id, editing: true)
  }

  /// 这条摘录的想法已经搬进卡片（§4.11，库里已清空）：面板开着就清空想法框，排队的保存作废
  func thoughtMoved(_ excerptId: Int64) {
    guard highlight?.id == excerptId else { return }
    noteSaver.cancel()
    highlight?.note = ""
    highlightNote = ""
  }

  func openHighlightCard(_ card: CardRef) {
    closeHighlightPanel()
    app?.openCardInNotes(card.id)
  }

  /// 删除：纯高亮直接删（可撤销），带想法或已关联卡片的先确认
  func deleteHighlight(confirmed: Bool = false) async {
    // 分级按面板里正在写的想法判断（可能还没存）
    guard let e = highlight.map({ var x = $0; x.note = highlightNote; return x }) else { return }
    await deleteExcerpt(e, confirmed: confirmed)
  }

  /// 确认框点了「删除」
  func confirmPendingDelete() async {
    guard let e = deleteTarget else { return }
    deleteTarget = nil
    await deleteExcerpt(e, confirmed: true)
  }

  /// 删除一条高亮（面板、右键菜单共用）：纯高亮直接删、Toast 可撤销；带想法或已关联卡片的先弹确认框
  func deleteExcerpt(_ e: Excerpt, confirmed: Bool) async {
    guard let service else { return }
    let level = NotesStore.deleteLevel(e)
    if level == .confirmExcerpt && !confirmed {
      deleteTarget = e
      confirmDelete = true
      return
    }
    // 要删了，面板里排队的想法不用再存
    if highlight?.id == e.id { noteSaver.cancel() }
    do throws(VersoError) {
      try await service.deleteExcerpt(e.id)
    } catch {
      app?.show(error.message)
      return
    }
    if highlight?.id == e.id { closeHighlightPanel() }
    await app?.reader.refreshHighlights()
    guard level == .immediate, let articleId = e.articleId else {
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
