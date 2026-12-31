// 阅读页划词浮层与高亮面板（N1-03，设计方案 §3.2）的状态与操作。阅读页只产生摘录（高亮、记想法），不出现卡片（2026-12-17）。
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
  enum Panel: Equatable { case none, thought }

  /// 浮层收起时还留着的草稿（只留有内容的）
  struct Draft: Equatable {
    var panel: Panel
    var thought = ""

    var isEmpty: Bool { thought.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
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
  @ObservationIgnored private var drafts: [DraftKey: Draft] = [:]
  private(set) var saving = false

  // MARK: 高亮面板
  /// 点开的已有高亮；nil = 面板不显示
  private(set) var highlight: Excerpt?
  private(set) var highlightRect: ReaderBridge.Rect?
  var highlightNote = ""
  /// 带想法或已关联卡片的高亮，删除前确认（§4.5）
  var confirmDelete = false
  /// 等确认的那条（面板里的删除、右键菜单的删除共用一个确认框）
  @ObservationIgnored private var deleteTarget: Excerpt?
  /// 面板打开后想法框要拿焦点（右键菜单「记想法…」）；视图拿到焦点后置回 false
  var wantsNoteFocus = false

  // MARK: 高亮右键菜单（N6-03）
  enum HighlightMenuAction: Equatable { case color(HighlightColor), thought, share, copyQuote, delete }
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

  /// 刚划的线：操作条原地换成一排颜色；nil = 不显示
  var marked: MarkedHighlight?

  var hasOverlay: Bool { selection != nil || highlight != nil || marked != nil }

  var hasPendingSaves: Bool { noteSaver.isBusy }

  /// 退出前（⌘Q）：高亮面板里排队的想法存掉，并等正在存的写完
  func flushBeforeQuit() async {
    await noteSaver.settle()
  }

  private var key: DraftKey? {
    guard let s = selection, let articleId else { return nil }
    return Self.draftKey(s, articleId: articleId)
  }

  /// 选区的草稿键。划在译文上时原文是整段（同一段里划不同的几个字原文都一样），按选中的译文区分
  static func draftKey(_ s: ReaderBridge.Selection, articleId: Int64) -> DraftKey {
    let quote = s.side == QuoteSide.translation.rawValue || s.quoteText.isEmpty ? (s.quoteTranslated ?? "") : s.quoteText
    return DraftKey(articleId: articleId, quote: quote, startBlockId: s.startBlockId, startOffset: s.startOffset, endOffset: s.endOffset)
  }

  // MARK: - 阅读页消息（ReaderStore 转过来）

  func selectionChanged(_ sel: ReaderBridge.Selection, articleId: Int64?) {
    guard let articleId else { return }
    marked = nil
    closeHighlightPanel()
    let newKey = Self.draftKey(sel, articleId: articleId)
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
    marked = nil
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

  private func stashDraft() {
    guard let key else { return }
    let d = Draft(panel: panel, thought: thought)
    drafts[key] = d.isEmpty ? nil : d
  }

  private func restore(_ d: Draft) {
    panel = d.isEmpty ? .none : d.panel
    thought = d.thought
  }

  private func clearFields() {
    restore(Draft(panel: .none))
  }

  // MARK: - 划词浮层的两个操作

  /// 选区 → 新摘录（块 id 换成段落 hash）
  func newExcerpt(note: String = "") -> NewExcerpt? {
    guard let s = selection, let articleId, let reader = app?.reader else { return nil }
    return Self.newExcerpt(s, articleId: articleId, hashes: reader.blockHashMap, note: note)
  }

  static func newExcerpt(_ s: ReaderBridge.Selection, articleId: Int64, hashes: BlockHashMap, note: String) -> NewExcerpt {
    let anchor = ExcerptAnchor(
      quoteText: s.quoteText, prefixText: s.prefixText, suffixText: s.suffixText,
      startBlockHash: hashes.hash(ofBlock: s.startBlockId), startOffset: s.startOffset,
      endBlockHash: hashes.hash(ofBlock: s.endBlockId), endOffset: s.endOffset,
      side: s.side.flatMap(QuoteSide.init) ?? .original)
    let translated = s.quoteTranslated.flatMap { $0.isEmpty ? nil : $0 }
    return NewExcerpt(articleId: articleId, anchor: anchor, quoteTranslated: translated, note: note, color: .default)
  }

  /// 「划线」：照上次的样子存下，操作条留着、多出样式和颜色
  func markSelection() async {
    guard let area = selection?.area else { return }
    let e = await highlightSelection(color: MarkedHighlight.lastColor, style: MarkedHighlight.lastStyle)
    if let e, selection == nil { marked = MarkedHighlight(excerpt: e, area: area) }
  }

  func restyleMarked(_ p: ExcerptPatch) async {
    guard let id = marked?.excerpt.id else { return }
    guard await mutate({ s throws(VersoError) in _ = try await s.updateExcerpt(id, p) }), marked?.excerpt.id == id else { return }
    marked?.apply(p)
  }

  func deleteMarked() async {
    guard let e = marked?.excerpt else { return }
    marked = nil
    await deleteExcerpt(e, confirmed: false)
  }

  func copyMarked() {
    guard let e = marked?.excerpt else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(e.pickedText, forType: .string)
    marked = nil
    app?.show("已拷贝")
  }

  /// 写想法：打开这条划线的面板，光标放进想法框
  func thoughtOnMarked() {
    guard let m = marked else { return }
    highlightClicked(m.excerpt.id, rect: m.rect, focusNote: true)
  }

  func shareMarked() {
    guard let e = marked?.excerpt else { return }
    marked = nil
    app?.share.present(.excerpt(e, thought: e.note))
  }

  @discardableResult
  func highlightSelection(color: HighlightColor = .default, style: HighlightStyle = .default) async -> Excerpt? {
    guard var input = newExcerpt() else { return nil }
    input.color = color
    input.style = style
    let e = await save(input)
    if selection == nil { app?.hintOriginalKept(input) }
    return e
  }

  func copySelection() async {
    guard let s = selection, let reader = app?.reader else { return }
    await reader.bridge.copySelection(fallback: s.pickedText)
    dismissSelection()
    reader.clearSelection()
    app?.show("已拷贝")
  }

  /// 「分享」：只拿来画图，不存成高亮；带上正在写的想法
  func shareSelection() {
    guard let input = newExcerpt(), let reader = app?.reader else { return }
    let feed = reader.article.flatMap { a in app?.tree.feeds.first { $0.id == a.item.feedId } }
    let e = Excerpt(
      unsaved: input, sourceTitle: reader.article?.item.title ?? "", sourceUrl: reader.article?.url, feedTitle: feed?.title ?? "")
    let thought = thought
    dismissSelection()
    app?.share.present(.excerpt(e, thought: thought))
  }

  /// 「写想法」：存为带想法的摘录
  func saveThought() async {
    let note = thought.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !note.isEmpty, let input = newExcerpt(note: note) else { return }
    await save(input)
    if selection == nil { app?.hintOriginalKept(input) }
  }

  /// 保存成功后：清掉草稿、浮层和网页里的选区，重画高亮
  @discardableResult
  private func save(_ input: NewExcerpt) async -> Excerpt? {
    guard let service, !saving else { return nil }
    saving = true
    defer { saving = false }
    do throws(VersoError) {
      let e = try await service.createExcerpt(input)
      finishSelection()
      return e
    } catch {
      app?.show(error.message)
      return nil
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

  // MARK: - 高亮面板（点已有高亮）

  /// 点了正文里的一条高亮：没写想法的出操作条（换样子、取消划线），写了的打开面板直接改
  func highlightTapped(_ excerptId: Int64, rect: ReaderBridge.Rect, bounds: ReaderBridge.Rect?) {
    guard highlight?.id != excerptId else { return highlightClicked(excerptId, rect: rect) }
    dismissForOutsideAction()
    clickSeq += 1
    let seq = clickSeq
    let articleId = app?.reader.article?.id
    Task {
      if let app { await app.settleThoughtSaves() } else { await noteSaver.flush() }
      guard let e = try? await service?.excerpt(excerptId), seq == clickSeq, app?.reader.article?.id == articleId, selection == nil else { return }
      guard e.note.isEmpty else { return highlightClicked(excerptId, rect: rect) }
      marked = MarkedHighlight(excerpt: e, area: (bounds ?? rect).cgRect)
    }
  }

  /// 打开高亮面板。focusNote：右键菜单「记想法…」把焦点放进想法框
  func highlightClicked(_ excerptId: Int64, rect: ReaderBridge.Rect, focusNote: Bool = false) {
    dismissSelection()
    clickSeq += 1
    let seq = clickSeq
    let articleId = app?.reader.article?.id
    if highlight?.id == excerptId {
      // 再点一次同一条：只更新位置，不动正在写的想法
      highlightRect = rect
      if focusNote { wantsNoteFocus = true }
      return
    }
    Task {
      // 本文笔记抽屉里刚改的想法可能还在防抖：先存掉、等写完再读，面板拿到的才是最新的想法
      if let app { await app.settleThoughtSaves() } else { await noteSaver.flush() }
      guard let service, let e = try? await service.excerpt(excerptId) else { return }
      guard seq == clickSeq, app?.reader.article?.id == articleId, selection == nil else { return }
      resetHighlightFields()
      highlight = e
      highlightRect = rect
      highlightNote = e.note
      if focusNote { wantsNoteFocus = true }
    }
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

  /// 菜单项：颜色、记想法…、分享为图片、拷贝原文、删除高亮（分级同 §4.5）。
  /// 都调用面板按钮的同一套方法；要看想法的（分享、删除）重读一次这条摘录，用最新的
  func performHighlightMenu(_ action: HighlightMenuAction, _ req: HighlightMenuRequest) async {
    let id = req.excerpt.id
    switch action {
    case .color(let c):
      guard c != req.excerpt.color else { return }
      await mutate { s throws(VersoError) in _ = try await s.updateExcerpt(id, ExcerptPatch(color: c)) }
    case .thought:
      highlightClicked(id, rect: req.rect, focusNote: true)
    case .share:
      guard let e = await freshExcerpt(id) else { return }
      app?.share.present(.excerpt(e, thought: e.note))
    case .copyQuote:
      NSPasteboard.general.clearContents()
      // 「拷贝原文」拷原文（划在译文上的摘录也是）；没有原文文字时拷译文
      let e = req.excerpt
      NSPasteboard.general.setString(e.anchor.quoteText.isEmpty ? (e.quoteTranslated ?? "") : e.anchor.quoteText, forType: .string)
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
    confirmDelete = false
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

  /// 面板里换了内容后重读这条摘录（颜色、想法）
  private func reloadHighlight() async {
    guard let id = highlight?.id, let service else { return }
    if let e = try? await service.excerpt(id), highlight?.id == id { highlight = e }
  }

  func setHighlightStyle(_ st: HighlightStyle) async {
    guard let e = highlight, e.style != st else { return }
    await mutate { s throws(VersoError) in _ = try await s.updateExcerpt(e.id, ExcerptPatch(style: st)) }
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

  /// 这条摘录的想法已经搬进卡片（§4.11，库里已清空）：面板开着就清空想法框，排队的保存作废
  func thoughtMoved(_ excerptId: Int64) {
    guard highlight?.id == excerptId else { return }
    noteSaver.cancel()
    highlight?.note = ""
    highlightNote = ""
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
    let input = NewExcerpt(articleId: articleId, anchor: e.anchor, quoteTranslated: e.quoteTranslated, note: "", color: e.color, style: e.style)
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
