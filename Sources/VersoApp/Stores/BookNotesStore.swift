// 读书时的划线和笔记：划词浮层、高亮面板、右侧抽屉（本章 / 全书）。规则和文章一样（ReaderNotesStore、ArticleNotesStore）：
// 浮层弹出时留一份选区，草稿按「章 + 选区」留着；想法停顿 500ms 自动存；纯高亮直接删可撤销，带想法或挂了卡片的先确认。
// 一本书的摘录一次读齐：抽屉、本章高亮、条数都从这一份来。

import AppKit
import VersoModels

/// 一条摘录的编辑：高亮面板和抽屉各一个
@MainActor
@Observable
final class ExcerptEditor {
  private(set) var excerpt: Excerpt?
  private(set) var draft = ""
  @ObservationIgnored let saver = Debouncer()
  @ObservationIgnored var save: (Int64, String) async -> Void = { _, _ in }

  /// 换一条（nil = 收起）：上一条没存的先存
  func open(_ e: Excerpt?) {
    saver.flushSoon()
    excerpt = e
    draft = e?.note ?? ""
  }

  /// 库里变了。正在写的不动
  func refresh(_ e: Excerpt?) {
    guard excerpt != nil else { return }
    guard let e else { return open(nil) }
    excerpt = e
    if !saver.isBusy { draft = e.note }
  }

  func edited(_ text: String) {
    guard let e = excerpt, text != draft else { return }
    draft = text
    // 删回已保存的内容：丢掉排队的（正在写的不算，库里马上就是它）
    guard text != e.note || saver.isRunning else { return saver.cancel() }
    saver.schedule { [save] in await save(e.id, text) }
  }

  /// 带上正在写、可能还没存的想法
  var current: Excerpt? {
    var e = excerpt
    e?.note = draft
    return e
  }
}

@MainActor
@Observable
final class BookNotesStore {
  enum Scope: String, CaseIterable { case chapter, book }

  struct Group: Identifiable, Equatable {
    /// 章的序号
    var id: Int
    var title: String
    var rows: [ArticleNoteRowModel]
  }

  weak var book: BookReaderStore?
  @ObservationIgnored private let service: (any NoteService)?
  @ObservationIgnored private let page: any BookPage
  private var app: AppStore? { book?.app }

  /// 全书的摘录，按章、章内先后
  private(set) var excerpts: [Excerpt] = []
  private(set) var loaded = false
  /// 本章里找不到原句的
  private(set) var missing: Set<Int64> = []
  private(set) var chapterId: Int64?
  @ObservationIgnored private(set) var hashes = BlockHashMap()
  /// 换一章 +1：之前发起的重画、点高亮作废
  @ObservationIgnored private var gen = 0
  @ObservationIgnored private var seq = 0
  @ObservationIgnored private var watcher: Task<Void, Never>?

  // MARK: 划词浮层
  private(set) var selection: ReaderBridge.Selection?
  private(set) var thoughtOpen = false
  var thought = ""
  private(set) var saving = false
  @ObservationIgnored private var drafts: [ReaderNotesStore.DraftKey: String] = [:]
  /// 还没执行完的清选区：这期间到的选区是清除之前的，丢掉
  @ObservationIgnored private var pendingClears = 0

  // MARK: 高亮面板
  let panel = ExcerptEditor()
  private(set) var panelRect: ReaderBridge.Rect?
  /// 正文旁边放得下时，面板盖在那条旁注上，不挡正文
  private(set) var panelMargin: ReaderBridge.Rect?
  var wantsNoteFocus = false
  @ObservationIgnored private var clickSeq = 0
  /// 等确认删除的
  var confirming: Excerpt?

  // MARK: 抽屉
  private(set) var drawerOpen = false
  /// 连同左边那条线
  static let drawerWidth: CGFloat = 361
  var scope: Scope = .chapter
  let drawer = ExcerptEditor()

  init(service: (any NoteService)?, page: any BookPage) {
    self.service = service
    self.page = page
    for e in [panel, drawer] { e.save = { [weak self] id, text in await self?.saveNote(id, text) } }
  }

  var available: Bool { service != nil }
  /// 刚划的线：操作条原地换成一排颜色；nil = 不显示
  var marked: MarkedHighlight?

  var hasOverlay: Bool { selection != nil || panel.excerpt != nil || marked != nil }
  var hasPendingSaves: Bool { panel.saver.isBusy || drawer.saver.isBusy }

  func settle() async {
    await panel.saver.settle()
    await drawer.saver.settle()
  }

  func isMissing(_ id: Int64) -> Bool { missing.contains(id) || !excerpts.contains { $0.id == id && $0.book?.chapterId == chapterId } }

  // MARK: - 读取

  /// 别处（笔记页）改了也跟着变
  func watch() {
    guard let service else { return }
    watcher = Task { [weak self] in for await _ in service.observe() { await self?.reload() } }
  }

  func stopWatching() { watcher?.cancel() }

  /// 马上要画这一章
  func chapterChanged(_ c: BookChapter, hashes: [String: String]) {
    dismissForOutsideAction()
    gen += 1
    chapterId = c.id
    self.hashes = BlockHashMap(hashes)
    missing = []
  }

  /// 重读并重画本章的高亮
  func reload() async {
    guard let service, let uid = book?.book?.uid else { return }
    seq += 1
    let (mySeq, myGen) = (seq, gen)
    guard let list = try? await service.excerpts(forBook: uid), mySeq == seq else { return }
    excerpts = list
    loaded = true
    for e in [panel, drawer] where e.excerpt != nil { e.refresh(list.first { $0.id == e.excerpt?.id }) }
    guard myGen == gen else { return }
    let items = list.filter { $0.book?.chapterId == chapterId }.map { e in
      var h = hashes.highlight(HighlightAnchor(e))
      h.note = e.note
      return h
    }
    let lost = await page.setHighlights(items)
    if mySeq == seq, myGen == gen { missing = Set(lost) }
  }

  // MARK: - 划词浮层

  private var draftKey: ReaderNotesStore.DraftKey? {
    guard let selection, let chapterId else { return nil }
    return ReaderNotesStore.draftKey(selection, articleId: chapterId)
  }

  func selectionChanged(_ s: ReaderBridge.Selection) {
    guard let chapterId, service != nil, pendingClears == 0 else { return }
    marked = nil
    closePanel()
    let key = ReaderNotesStore.draftKey(s, articleId: chapterId)
    if key != draftKey {
      stashDraft()
      thought = drafts[key] ?? ""
      thoughtOpen = !thought.isEmpty
    }
    selection = s
  }

  /// 面板展开时不理会：点进输入框会让网页失焦、选区可能消失
  func selectionCleared() {
    if !thoughtOpen { selection = nil }
  }

  func toggleThought() { thoughtOpen.toggle() }

  private func stashDraft() {
    guard let draftKey else { return }
    let empty = thought.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    drafts[draftKey] = empty ? nil : thought
  }

  /// 点别处、滚动：收起，草稿留着
  func dismissForOutsideAction() {
    marked = nil
    stashDraft()
    selection = nil
    thoughtOpen = false
    closePanel()
  }

  /// Esc、存好以后：草稿也不要了
  func cancelSelection() {
    if let draftKey { drafts[draftKey] = nil }
    selection = nil
    thoughtOpen = false
    thought = ""
  }

  func newExcerpt(note: String) -> NewExcerpt? {
    guard let s = selection, let chapterId else { return nil }
    let e = ReaderNotesStore.newExcerpt(s, articleId: chapterId, hashes: hashes, note: note)
    return NewExcerpt(
      source: .chapter(chapterId), anchor: e.anchor, quoteTranslated: e.quoteTranslated, note: note, color: e.color,
      blockIndex: s.startBlockId.flatMap { Int($0.dropFirst()) })
  }

  /// 高亮；带 thought 时存成有想法的摘录
  @discardableResult
  func saveSelection(withThought: Bool, color: HighlightColor = .default, style: HighlightStyle = .default) async -> Excerpt? {
    let note = withThought ? thought.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    guard let service, !saving, !withThought || !note.isEmpty, var input = newExcerpt(note: note) else { return nil }
    input.color = color
    input.style = style
    saving = true
    defer { saving = false }
    let made: Excerpt
    do throws(VersoError) { made = try await service.createExcerpt(input) } catch {
      show(error)
      return nil
    }
    cancelSelection()
    app?.hintOriginalKept(input)
    await clearPageSelection()
    await reload()
    return made
  }

  /// 「划线」：照上次的样子存下，操作条留着、多出样式和颜色
  func markSelection() async {
    guard let area = selection?.area else { return }
    let e = await saveSelection(withThought: false, color: MarkedHighlight.lastColor, style: MarkedHighlight.lastStyle)
    if let e, selection == nil { marked = MarkedHighlight(excerpt: e, area: area) }
  }

  func restyleMarked(_ p: ExcerptPatch) async {
    guard let id = marked?.excerpt.id else { return }
    guard await restyle(id, p), marked?.excerpt.id == id else { return }
    marked?.apply(p)
  }

  func deleteMarked() async {
    guard let e = marked?.excerpt else { return }
    marked = nil
    await requestDelete(e)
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

  private func clearPageSelection() async {
    pendingClears += 1
    await page.clearSelection()
    pendingClears -= 1
  }

  func copySelection() async {
    guard let s = selection, let bridge = book?.bridge else { return }
    await bridge.copySelection(fallback: s.pickedText)
    dismissForOutsideAction()
    await clearPageSelection()
    app?.show("已拷贝")
  }

  /// 「分享」：只拿来画图，不存成高亮；带上正在写的想法
  func shareSelection() {
    guard let input = newExcerpt(note: ""), let store = book, let b = store.book, let c = store.chapter else { return }
    let from = ExcerptBook(
      uid: b.uid, bookId: b.id, chapterId: c.id, title: b.title, author: b.author, chapterTitle: c.title, chapterIndex: c.index, blockIndex: input.blockIndex)
    let e = Excerpt(unsaved: input, sourceTitle: c.title, feedTitle: b.title, book: from)
    let thought = thought
    dismissForOutsideAction()
    app?.share.present(.excerpt(e, thought: thought))
  }

  // MARK: - 高亮面板、右键菜单

  /// 点了正文里的一条高亮：没写想法的出操作条（换样子、取消划线），写了的打开面板直接改
  func highlightTapped(_ id: Int64, rect: ReaderBridge.Rect, margin: ReaderBridge.Rect?, bounds: ReaderBridge.Rect?) {
    guard let e = excerpts.first(where: { $0.id == id }), e.note.isEmpty, panel.excerpt?.id != id else {
      return highlightClicked(id, rect: rect, margin: margin)
    }
    dismissForOutsideAction()
    withFresh(id) { s, e in s.marked = MarkedHighlight(excerpt: e, area: (bounds ?? rect).cgRect) }
  }

  /// 打开一条高亮的面板；focusNote：光标直接放进想法框
  func highlightClicked(_ id: Int64, rect: ReaderBridge.Rect, margin: ReaderBridge.Rect? = nil, focusNote: Bool = false) {
    // 点的就是旁边的想法：直接改
    let focusNote = focusNote || margin == rect
    if panel.excerpt?.id == id {
      panelRect = rect
      panelMargin = margin
      if focusNote { wantsNoteFocus = true }
      return
    }
    dismissForOutsideAction()
    withFresh(id) { s, e in
      s.panel.open(e)
      s.panelRect = rect
      s.panelMargin = margin
      if focusNote { s.wantsNoteFocus = true }
    }
  }

  func highlightContextMenu(_ id: Int64, at point: CGPoint, rect: ReaderBridge.Rect) {
    dismissForOutsideAction()
    withFresh(id) { s, e in
      guard let web = s.book?.bridge?.webView else { return }
      let req = ReaderNotesStore.HighlightMenuRequest(excerpt: e, point: point, rect: rect)
      HighlightContextMenu.present(req, in: web) { [weak s] action in Task { await s?.perform(action, req) } }
    }
  }

  /// 排队的想法先存掉再读，拿到的才是最新的。期间换了章、又点了别处就作废
  private func withFresh(_ id: Int64, _ then: @escaping (BookNotesStore, Excerpt) -> Void) {
    guard let service else { return }
    clickSeq += 1
    let (mySeq, myGen) = (clickSeq, gen)
    Task {
      await settle()
      guard let e = try? await service.excerpt(id), mySeq == clickSeq, myGen == gen, selection == nil else { return }
      then(self, e)
    }
  }

  func perform(_ action: ReaderNotesStore.HighlightMenuAction, _ req: ReaderNotesStore.HighlightMenuRequest) async {
    let e = req.excerpt
    switch action {
    case .color(let c): await setColor(e, c)
    case .thought: highlightClicked(e.id, rect: req.rect, focusNote: true)
    case .share: withFresh(e.id) { s, e in s.app?.share.present(.excerpt(e, thought: e.note)) }
    case .copyQuote:
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(e.anchor.quoteText.isEmpty ? (e.quoteTranslated ?? "") : e.anchor.quoteText, forType: .string)
    case .delete:
      if let fresh = try? await service?.excerpt(e.id) { await requestDelete(fresh) }
    }
  }

  func sharePanel() {
    guard let e = panel.current else { return }
    closePanel()
    app?.share.present(.excerpt(e, thought: e.note))
  }

  func closePanel() {
    clickSeq += 1
    if panel.excerpt != nil { panel.open(nil) }
    panelRect = nil
    panelMargin = nil
  }

  // MARK: - 改、删

  private func saveNote(_ id: Int64, _ text: String) async {
    guard let service else { return }
    do throws(VersoError) { _ = try await service.updateExcerpt(id, ExcerptPatch(note: text)) } catch { return show(error) }
    await reload()
  }

  func setColor(_ e: Excerpt, _ c: HighlightColor) async {
    if e.color != c { await restyle(e.id, ExcerptPatch(color: c)) }
  }

  @discardableResult
  func restyle(_ id: Int64, _ p: ExcerptPatch) async -> Bool {
    guard let service else { return false }
    do throws(VersoError) { _ = try await service.updateExcerpt(id, p) } catch {
      show(error)
      return false
    }
    await reload()
    return true
  }

  func requestDelete(_ e: Excerpt) async {
    if NotesStore.deleteLevel(e) == .confirmExcerpt { confirming = e } else { await delete(e) }
  }

  func confirmDelete() {
    guard let e = confirming else { return }
    confirming = nil
    Task { await delete(e) }
  }

  private func delete(_ e: Excerpt) async {
    guard let service else { return }
    for x in [panel, drawer] where x.excerpt?.id == e.id {
      x.saver.cancel()
      x.open(nil)
    }
    do throws(VersoError) { try await service.deleteExcerpt(e.id) } catch { return show(error) }
    await reload()
    guard NotesStore.deleteLevel(e) == .immediate, let chapter = e.book?.chapterId else {
      app?.show("已删除摘录")
      return
    }
    let input = NewExcerpt(
      source: .chapter(chapter), anchor: e.anchor, quoteTranslated: e.quoteTranslated, note: "", color: e.color, blockIndex: e.book?.blockIndex,
      style: e.style)
    app?.show("已删除高亮", action: "撤销", duration: .seconds(8)) { [weak self] in
      Task {
        if let back = try? await service.createExcerpt(input), e.status == .archived {
          _ = try? await service.updateExcerpt(back.id, ExcerptPatch(status: .archived))
        }
        await self?.reload()
      }
    }
  }

  private func show(_ e: VersoError) { app?.show(e.message) }

  // MARK: - 抽屉

  var chapterExcerpts: [Excerpt] { excerpts.filter { $0.book?.chapterId == chapterId } }

  func toggleDrawer() { drawerOpen ? closeDrawer() : openDrawer() }

  func openDrawer() {
    guard service != nil, !drawerOpen else { return }
    page.setSide(Self.drawerWidth, was: 0)
    drawerOpen = true
    Task { await reload() }
  }

  func closeDrawer() {
    guard drawerOpen else { return }
    drawer.open(nil)
    page.setSide(0, was: Self.drawerWidth)
    drawerOpen = false
  }

  /// 一章一组；只看本章时就一组
  var groups: [Group] {
    let list = scope == .book ? excerpts : chapterExcerpts
    return Dictionary(grouping: list) { $0.book?.chapterIndex ?? 0 }.sorted { $0.key < $1.key }.map { index, items in
      Group(id: index, title: items[0].book?.chapterTitle ?? "", rows: items.map { ArticleNoteRowModel($0, missing: missing.contains($0.id)) })
    }
  }

  /// 点一条：展开它，正文滚到那里；在别的章就跳过去（可以回来）
  func select(_ id: Int64) {
    guard let e = excerpts.first(where: { $0.id == id }) else { return }
    if drawer.excerpt?.id != id { drawer.open(e) }
    if missing.contains(id) {
      app?.show(ArticleNotesStore.missingText)
    } else if let chapter = e.book?.chapterId {
      book?.reveal(chapterId: chapter, excerptId: id)
    }
  }

  /// 阅读页不出现卡片（2026-12-17 定的）：升级、查看都到笔记页
  func writeCard(_ e: Excerpt) {
    guard let app else { return }
    app.select(.notes)
    Task { await app.notes.upgradeToCard(e) }
  }
}
