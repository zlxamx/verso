// 读一本书：打开到上次的地方、换章、跳走和返回、注释、目录、进度、读完。每本书（每个窗口）一个，不是单例，
// 自己有一个网页（BookPage）、翻译（ChapterTranslation）、笔记（BookNotesStore）和专注状态。挂在哪个窗口由 AppStore+Book 管。
//
// 位置怎么存：全部排成一队写（enqueue），换章时先取走上一章的，再记「读到新的一章」，先后不会颠倒。
// 跳走以后算不算「读到这儿」：从目录、上一章 / 下一章去的，马上算；从书内链接、笔记去的只是看一眼，滚动了或点「留在这里」才算，
// 这样看完注释就退出，下次打开还在原来读的地方。

import AppKit
import VersoModels

/// 图书阅读页的网页。真的是 ReaderBridge(book:)；测试换成假的
@MainActor
protocol BookPage: AnyObject {
  var onMessage: ((ReaderBridge.Message) -> Void)? { get set }
  var onProcessTerminated: (() -> Void)? { get set }
  func loadArticle(_ p: ReaderBridge.LoadPayload) async
  func applyBlock(_ id: String, _ block: BlockView, running: Bool) async
  func setRunning(_ running: Bool) async
  func setMode(_ mode: String) async
  func setAppearance(_ a: ReaderBridge.Appearance) async
  func visibleBlockIds() async -> [String]
  func scrollPage(up: Bool) async
  func turnPage(up: Bool, held: Bool) async
  func setFocus(_ on: Bool, nav: ReaderBridge.Nav?)
  func takePosition() async -> ReaderBridge.Position?
  func currentPosition() async -> ReaderBridge.Position?
  func atChapterEnd() async -> Bool
  func goTo(_ place: ReaderBridge.Restore?) async
  func scrollToAnchor(_ anchor: String) async -> Bool
  func setHighlights(_ items: [ReaderBridge.Highlight]) async -> [Int64]
  func scrollToHighlight(_ excerptId: Int64) async -> Bool
  func clearSelection() async
  func showNote(_ html: String, action: String, for link: BookLink) async
  func hideNotes() async
  func setNoteTranslation(_ parts: [String], for link: BookLink) async
  func setSide(_ width: CGFloat, was old: CGFloat)
}

extension ReaderBridge: BookPage {}

/// 目录里的一行，画之前算好
struct BookTocRow: Identifiable, Equatable {
  var id: Int
  var level: Int
  var title: String
  var chapterId: Int64
  var chapterIndex: Int
  var anchor: String?
  var isPart: Bool
  /// 这一章的笔记数，只标在这一章的第一行
  var notes: Int
}

@MainActor
@Observable
final class BookReaderStore {
  /// 去一章的哪里
  enum Place: Equatable {
    case start
    case saved(ReadingProgress)
    case anchor(String)
    case excerpt(Int64)
  }

  /// 跳走之前读的地方
  struct ReturnPoint: Equatable {
    var chapterId: Int64
    var title: String
    var progress: ReadingProgress
    var percent: Int { ShelfText.percent(progress.percent) }
  }

  static let tocKey = "t"

  weak var app: AppStore? {
    didSet { translation.app = app }
  }
  let bookId: Int64
  @ObservationIgnored let page: any BookPage
  @ObservationIgnored private let books: any BookService
  @ObservationIgnored private let positions: any ReadingProgressService
  @ObservationIgnored private let content: any TranslationService
  @ObservationIgnored private let blockHashes: (Int64) async -> [String: String]?
  @ObservationIgnored private let events: any EventBus
  let translation: ChapterTranslation
  let notes: BookNotesStore
  let focus = FocusStore()
  /// 在这一章里查找（⌘F）；换章接着找
  @ObservationIgnored private(set) lazy var find = FindStore { [weak self] in self?.bridge }
  /// 顶栏最左边那个按钮回哪
  let origin: BookOrigin

  private(set) var outline: BookOutline?
  /// 网页上画着的一章
  private(set) var chapter: BookChapter?
  private(set) var loading = false
  private(set) var error: String?
  /// 打不开是因为书的文件不见了：可以重新选
  private(set) var fileMissing = false
  /// 本章读到百分之几（往下取整）
  private(set) var chapterPercent = 0
  /// 带小数的，和存进库的是同一个数：全书百分比用它算，才和书架上写的一样
  private var exactPercent = 0.0
  private(set) var returnPoint: ReturnPoint?

  private(set) var tocOpen = false
  private(set) var tocRows: [BookTocRow] = []
  /// 键盘选中的那一行
  private(set) var tocCursor: Int?
  /// 有注释开着（旁边的，或弹出的）
  private(set) var noteOpen = false

  /// 双页版式里眼前是哪几页；nil = 滚动版式
  private(set) var pages: ReaderBridge.Pages?
  @ObservationIgnored private var swipe = PageSwipe()

  /// 「本章还有约 N 分钟」「全书 N%」正显示着
  private(set) var progressVisible = false
  @ObservationIgnored private var nearEdge = false
  @ObservationIgnored private var voiceOver = false

  @ObservationIgnored private var loadTask: Task<Void, Never>?
  @ObservationIgnored private var watchers: [Task<Void, Never>] = []
  /// 已经算「读到这一章」（写进了书的位置）
  @ObservationIgnored private var committed = false
  /// 到这里以后自己滚动过
  @ObservationIgnored private var readHere = false
  /// 现在停的地方：网页进程退出后回到这里
  @ObservationIgnored private var place: Place = .start
  @ObservationIgnored private var lastCrash: ContinuousClock.Instant?
  @ObservationIgnored private var saveTask: Task<Void, Never>?
  @ObservationIgnored private var saves = 0
  /// 滚动过，网页还没报来停在哪
  @ObservationIgnored private var positionPending = false
  @ObservationIgnored private var closed = false

  init(
    bookId: Int64, page: any BookPage, books: any BookService, positions: any ReadingProgressService, translation: any TranslationService,
    notes: (any NoteService)?, events: any EventBus, blockHashes: @escaping (Int64) async -> [String: String]?, origin: BookOrigin = .shelf
  ) {
    self.bookId = bookId
    self.page = page
    self.books = books
    self.positions = positions
    self.content = translation
    self.events = events
    self.blockHashes = blockHashes
    self.origin = origin
    self.translation = ChapterTranslation(page: page, service: translation)
    self.notes = BookNotesStore(service: notes, page: page)
    self.notes.book = self
    focus.host = self
    page.onMessage = { [weak self] in self?.handle($0) }
    page.onProcessTerminated = { [weak self] in self?.recover() }
    (bridge?.webView as? ReaderWKWebView)?.onSwipe = { [weak self] in self?.swiped($0) ?? false }
  }

  /// 真的 WKWebView；测试里没有
  var bridge: ReaderBridge? { page as? ReaderBridge }
  var book: Book? { outline?.book }

  // MARK: - 打开、关掉

  /// target 为空就回到上次读的地方，没读过从第一章开始
  func open(at target: (chapterId: Int64, excerptId: Int64?)? = nil) {
    loadTask?.cancel()
    loading = true
    error = nil
    let bus = events.stream()
    loadTask = Task {
      do throws(VersoError) {
        let o = try await books.outline(bookId)
        guard !Task.isCancelled, !closed else { return }
        apply(o)
        if watchers.isEmpty { watch(bus) }
        let last = o.book.position
        if let target {
          if let last, last.chapterId != target.chapterId || last.progress.percent > 0 {
            returnPoint = ReturnPoint(chapterId: last.chapterId, title: last.chapterTitle, progress: last.progress)
          }
          await load(target.chapterId, target.excerptId.map(Place.excerpt) ?? .start, commit: target.excerptId == nil)
        } else if let last {
          await load(last.chapterId, .saved(last.progress), commit: true)
        } else if let first = o.chapters.first(where: \.linear) ?? o.chapters.first {
          await load(first.id, .start, commit: true)
        } else {
          throw VersoError(.validation, "这本书没有正文。")
        }
      } catch {
        guard !Task.isCancelled else { return }
        await fail(error)
      }
    }
  }

  private func fail(_ e: VersoError) async {
    let missing = await !books.hasFile(bookId)
    guard !Task.isCancelled, !closed else { return }
    loading = false
    fileMissing = missing
    error = e.message
  }

  /// 用户重新选了原文件：接上就打开
  func relink(to url: URL) async {
    do throws(VersoError) {
      try await books.relink(bookId, to: url)
      if !closed { open() }
    } catch {
      app?.show(error.message)
    }
  }

  private func watch(_ bus: AsyncStream<VersoEvent>) {
    watchers.append(Task { [weak self] in for await e in bus { self?.translation.handle(e) } })
    let changes = books.observeOutline(bookId)
    watchers.append(
      Task { [weak self] in
        for await o in changes { self?.apply(o) }
        // 书被删掉时这个流才结束
        guard !Task.isCancelled, let self, !self.closed else { return }
        self.app?.bookDeleted(self)
      })
    notes.watch()
  }

  private func apply(_ o: BookOutline) {
    let old = outline
    outline = o
    if old?.toc != o.toc || old?.chapters != o.chapters || old?.noteCounts != o.noteCounts { tocRows = Self.rows(o) }
  }

  /// 窗口里已经看不到了：停下翻译，把没存的存完。存完之前调用方要留着它
  func close() async {
    closed = true
    loadTask?.cancel()
    watchers.forEach { $0.cancel() }
    translation.leave()
    await flush()
    notes.stopWatching()
  }

  // MARK: - 换章

  /// 每次都先取走上一章还没报的位置，再动网页和库
  private func load(_ id: Int64, _ to: Place, commit: Bool) async {
    loading = true
    if chapter?.id != id { translation.leave() }
    if let p = await page.takePosition() { record(p) }
    positionPending = false
    do throws(VersoError) {
      let c = try await books.chapter(id)
      let v = try await content.view(.chapter(id))
      let hashes = await blockHashes(id) ?? [:]
      guard !Task.isCancelled, !closed else { return }
      var restore: ReadingProgress?
      if case .saved(let p) = to { restore = p }
      committed = commit
      readHere = false
      place = to
      if commit {
        enqueue { [books] () async throws(VersoError) in try await books.openChapter(id) }
        if let restore { save(id, restore) }
      }
      noteOpen = false
      notes.chapterChanged(c.chapter, hashes: hashes)
      translation.show(v, chapter: c.chapter)
      error = nil
      let first = chapter == nil
      // 从这里起网页上就是这一章：中途被别的跳转取消也不改回去
      chapter = c.chapter
      exactPercent = restore?.percent ?? 0
      // 「开头」是解析时给书名页、版权页起的名字，书里没有，不当标题画
      let title = c.showsTitle || ["", "开头"].contains(c.chapter.title) ? nil : c.chapter.title
      await page.loadArticle(
        ReaderBridge.LoadPayload(
          articleId: id, segmentedHtml: v.segmentedHtml, blocks: v.blocks, running: v.status == .running, mode: translation.mode.rawValue,
          lang: v.sourceIsChinese || v.counts.total == 0 ? "zh" : (book?.language ?? "en"),
          header: title.map { .init(title: $0, dateText: "", dateTitle: "", readingText: "", summaryOnly: false) },
          nav: nav(for: c.chapter), blockHashes: hashes, restore: restore.map(ReaderBridge.Restore.init), reload: false, book: bookId))
      if !Task.isCancelled { loading = false }
      if first, !closed { focusPage() }
      await notes.reload()
      guard !Task.isCancelled else { return }
      find.restore()
      await arrive(at: to)
      prefetch(after: id)
    } catch {
      guard !Task.isCancelled else { return }
      loading = false
      Log.error("打开一章失败 chapter=\(id)：\(error.detail ?? error.message)")
      // 已经在读别的一章：留在原处，说一声
      if chapter == nil { await fail(error) } else { app?.show(error.message) }
    }
  }

  /// 正文画好后滚到要去的地方（.saved 由网页在画的时候恢复）
  private func arrive(at to: Place) async {
    switch to {
    case .start, .saved: return
    case .anchor(let a): _ = await page.scrollToAnchor(a)
    case .excerpt(let id):
      if notes.isMissing(id) { app?.show(ArticleNotesStore.missingText) } else { _ = await page.scrollToHighlight(id) }
    }
    if committed { await saveCurrent() }
  }

  /// 停在哪就存哪（程序滚过去的，网页自己不会报）
  private func saveCurrent() async {
    guard let c = chapter, let p = await page.currentPosition(), p.articleId == c.id else { return }
    let progress = Self.progress(from: p)
    place = .saved(progress)
    save(c.id, progress)
  }

  private func prefetch(after id: Int64) {
    guard let next = outline?.next(after: id) else { return }
    Task { [content] in _ = try? await content.view(.chapter(next.id)) }
  }

  func nav(for c: BookChapter) -> ReaderBridge.Nav? {
    guard c.linear, let outline else { return nil }
    func link(_ c: BookChapter?) -> ReaderBridge.Nav.Link? { c.map { .init(id: $0.id, title: $0.title, time: "") } }
    let next = outline.next(after: c.id)
    return ReaderBridge.Nav(
      prev: link(outline.previous(before: c.id)), next: link(next), unit: "章",
      finished: next == nil
        ? .init(title: "读完了", text: "《\(outline.book.title)》到这里就结束了。", action: "回到\(origin.title)") : nil)
  }

  /// 从头换到这一章：接着往下读，不留「回到刚才读的地方」
  private func turn(to id: Int64) {
    returnPoint = nil
    run { await $0.load(id, .start, commit: true) }
  }

  /// 跳走：记下现在的地方，可以回来
  private func jump(to id: Int64, _ to: Place, commit: Bool) {
    run { s in
      await s.rememberPlace()
      guard !Task.isCancelled else { return }
      if s.chapter?.id == id { await s.move(to, commit: commit) } else { await s.load(id, to, commit: commit) }
    }
  }

  private func run(_ work: @escaping (BookReaderStore) async -> Void) {
    loadTask?.cancel()
    tocOpen = false
    updateBarHold()
    loadTask = Task { [weak self] in if let self, !self.closed { await work(self) } }
  }

  /// 就在这一章里：不重画
  private func move(_ to: Place, commit: Bool) async {
    // 刚被取消的那次换章可能停在半路
    loading = false
    if let p = await page.takePosition() { record(p) }
    readHere = false
    place = to
    if commit { commitHere() }
    switch to {
    case .start: await page.goTo(nil)
    case .saved(let p): await page.goTo(.init(p))
    case .anchor, .excerpt: break
    }
    if case .saved(let p) = to, committed, let c = chapter { save(c.id, p) } else if to == .start, committed { await saveCurrent() }
    await arrive(at: to)
  }

  private func rememberPlace() async {
    guard let c = chapter else { return }
    // 跳过来还没读就又跳：要回的还是最早那个地方。在注释里翻看也不算读
    if returnPoint != nil, !readHere || !c.linear { return }
    guard let p = await page.currentPosition(), p.articleId == c.id else { return }
    returnPoint = ReturnPoint(chapterId: c.id, title: c.title, progress: Self.progress(from: p))
  }

  func goBack() {
    guard let r = returnPoint else { return }
    returnPoint = nil
    run { s in
      if s.chapter?.id == r.chapterId { await s.move(.saved(r.progress), commit: true) } else { await s.load(r.chapterId, .saved(r.progress), commit: true) }
    }
  }

  /// 「留在这里」：从现在起算读到这儿
  func stayHere() {
    returnPoint = nil
    commitHere()
    Task { await saveCurrent() }
  }

  /// 从外面（笔记页）指定去哪
  func reveal(chapterId: Int64, excerptId: Int64?) {
    // 还没打开好（或没打开成）：从头打开到那里
    guard outline != nil else { return open(at: (chapterId, excerptId)) }
    jump(to: chapterId, excerptId.map(Place.excerpt) ?? .start, commit: excerptId == nil)
  }

  /// 下一篇 / 上一篇快捷键。读到一半按的，当作跳走，免得误按一下就找不回来
  func step(_ delta: Int) {
    guard !loading, let c = chapter, let outline else { return }
    guard c.linear else { return }
    guard let target = delta > 0 ? outline.next(after: c.id) : outline.previous(before: c.id) else {
      app?.show(delta > 0 ? "已经是最后一章" : "已经是第一章")
      return
    }
    let midway = chapterPercent > 3 && chapterPercent < 97
    if midway { jump(to: target.id, .start, commit: true) } else { turn(to: target.id) }
  }

  /// 双页：翻一页。到章末（章首）还翻就换章；held = 按住不放，到头就停
  func turnPage(up: Bool, held: Bool = false) {
    guard pages != nil, !loading else { return }
    // 高亮面板指着的那句翻走了
    notes.dismissForOutsideAction()
    Task { await page.turnPage(up: up, held: held) }
  }

  /// 往回翻过了章首：去上一章的末页，只算回看；在那里接着翻了才算读到那儿
  private func turnPastEdge(up: Bool) {
    guard let c = chapter, c.linear, let outline else { return }
    if up, let previous = outline.previous(before: c.id) {
      run { await $0.load(previous.id, .saved(ReadingProgress(percent: 100)), commit: false) }
    } else if !up, let next = outline.next(after: c.id) {
      turn(to: next.id)
    }
  }

  /// 返回 false = 不归翻页管（滚动版式；注释开着时上下滚是看注释）
  private func swiped(_ e: NSEvent) -> Bool {
    guard pages != nil else { return false }
    let d = CGVector(dx: e.scrollingDeltaX, dy: e.scrollingDeltaY)
    if noteOpen, abs(d.dy) >= abs(d.dx) { return false }
    if let up = swipe.add(d, phase: e.phase, momentum: e.momentumPhase, time: e.timestamp) { turnPage(up: up, held: swipe.held) }
    return true
  }

  /// 空格：翻页；章末的「下一章」已经整个露出来时换章
  func space(up: Bool, turn: Bool) {
    guard pages == nil else { return turnPage(up: up, held: !turn) }
    guard !loading, let c = chapter else { return }
    Task {
      if !up, turn, let next = outline?.next(after: c.id), await page.atChapterEnd() {
        guard chapter?.id == c.id, !loading else { return }
        self.turn(to: next.id)
      } else {
        await page.scrollPage(up: up)
      }
    }
  }

  /// 网页进程退出后重新画，停在原处
  private func recover() {
    guard let c = chapter, !loading, !closed else { return }
    if let lastCrash, lastCrash.duration(to: .now) < .seconds(10) {
      Log.error("图书阅读页内容进程短时间内又退出，不再自动重画 chapter=\(c.id)")
      return
    }
    lastCrash = .now
    let (to, was, read) = (place, committed, readHere)
    run { s in
      await s.load(c.id, to, commit: was)
      s.readHere = read
    }
  }

  // MARK: - 位置

  /// 读到章末存 100%，不清掉，否则全书进度会丢
  static func progress(from p: ReaderBridge.Position) -> ReadingProgress {
    ReadingProgress(percent: p.end ? 100 : p.percent, blockHash: p.blockHash, blockOffset: p.blockOffset)
  }

  private func record(_ p: ReaderBridge.Position) {
    guard let c = chapter, p.articleId == c.id else { return }
    positionPending = false
    if p.settled == true {
      // 没滚动过，只是停在一屏放得下的一章：只是跳来看一眼的不算
      guard committed else { return }
    } else {
      readHere = true
      commitHere()
    }
    let progress = Self.progress(from: p)
    exactPercent = progress.percent
    place = .saved(progress)
    save(c.id, progress)
    // 从目录跳到最后一页看看，也不算读完
    if p.end, c.linear, outline?.next(after: c.id) == nil, !(p.settled == true && returnPoint != nil) { markFinished() }
  }

  private func commitHere() {
    guard let id = chapter?.id, !committed else { return }
    committed = true
    enqueue { [books] () async throws(VersoError) in try await books.openChapter(id) }
  }

  func markFinished() {
    guard book?.state != .finished else { return }
    enqueue { [books, bookId] () async throws(VersoError) in try await books.setState(bookId, .finished) }
  }

  private func save(_ id: Int64, _ p: ReadingProgress) {
    enqueue { [positions] () async throws(VersoError) in try await positions.saveProgress(.chapter(id), p) }
  }

  private func enqueue(_ work: @escaping () async throws(VersoError) -> Void) {
    saves += 1
    let previous = saveTask
    saveTask = Task {
      await previous?.value
      do throws(VersoError) { try await work() } catch { Log.error("保存读书位置失败：\(error.detail ?? error.message)") }
      saves -= 1
    }
  }

  var hasUnsaved: Bool { positionPending || saves > 0 || notes.hasPendingSaves }

  /// 退出 App、关掉这本书之前
  func flush() async {
    if positionPending, let p = await page.takePosition() { record(p) }
    positionPending = false
    await saveTask?.value
    await notes.settle()
  }

  // MARK: - 进度

  /// 全书百分比。看注释这类附属内容时，仍是正文读到的地方
  var bookPercent: Int {
    guard let outline else { return 0 }
    let p = chapter.map { $0.linear ? outline.percent(chapterId: $0.id, chapterPercent: exactPercent) : outline.book.percent } ?? outline.book.percent
    return ShelfText.percent(p)
  }

  /// 「本章还有约 7 分钟」
  var chapterLeft: String? {
    guard let outline, let c = chapter, c.linear else { return nil }
    return chapterPercent >= 100 ? "本章读完了" : "本章还有约 \(outline.minutesLeft(chapterId: c.id, chapterPercent: Double(chapterPercent))) 分钟"
  }

  /// 鼠标离窗口顶、底和左右两边（近的那边）多远；nil = 移出去了。双页时靠近左右边也出现，连同翻页按钮
  func mouseMoved(fromTop: CGFloat?, fromBottom: CGFloat?, fromSide: CGFloat? = nil) {
    focus.mouseMoved(fromTop: fromTop)
    let zone = progressVisible ? FocusStore.keepZone : FocusStore.revealZone
    nearEdge = [fromTop, fromBottom].contains { $0.map { $0 <= zone } ?? false }
    if let pages, let fromSide, fromSide <= max(Self.sideZone, min(pages.left, pages.right) - 12) { nearEdge = true }
    updateProgress()
  }

  static let sideZone: CGFloat = 72

  func voiceOverChanged(_ on: Bool) {
    voiceOver = on
    focus.voiceOverChanged(on)
    updateProgress()
  }

  private func updateProgress() {
    let show = nearEdge || voiceOver
    if progressVisible != show { progressVisible = show }
  }

  // MARK: - 目录

  static func rows(_ o: BookOutline) -> [BookTocRow] {
    let index = Dictionary(uniqueKeysWithValues: o.chapters.map { ($0.id, $0.index) })
    var counted = Set<Int64>()
    // 没有目录的书按章列
    let toc = o.toc.isEmpty
      ? o.chapters.filter(\.linear).enumerated().map { BookTocEntry(id: $0.offset, level: 0, title: $0.element.title, chapterId: $0.element.id) } : o.toc
    return toc.map { t in
      let first = !t.isPart && counted.insert(t.chapterId).inserted
      return BookTocRow(
        id: t.id, level: t.level, title: t.title, chapterId: t.chapterId, chapterIndex: index[t.chapterId] ?? 0, anchor: t.anchor, isPart: t.isPart,
        notes: first ? o.noteCounts[t.chapterId] ?? 0 : 0)
    }
  }

  /// 正在读的一章在目录里的那一行；目录里没有它（书名页等）时是它前面最近的一行
  var currentTocRow: BookTocRow? {
    guard let c = chapter else { return nil }
    let rows = tocRows.filter { !$0.isPart }
    return rows.first { $0.chapterId == c.id } ?? rows.last { $0.chapterIndex < c.index }
  }

  /// 这一章之前的算读过。书末注释排在最后，翻看它时仍按正文读到的地方算
  var tocReadBefore: Int {
    guard let c = chapter else { return 0 }
    return c.linear ? currentTocRow?.chapterIndex ?? 0 : book?.position?.chapterIndex ?? 0
  }

  func toggleToc() { tocOpen ? closeToc() : openToc() }

  private func openToc() {
    guard outline != nil else { return }
    notes.dismissForOutsideAction()
    tocCursor = currentTocRow?.id ?? tocRows.first?.id
    tocOpen = true
    updateBarHold()
  }

  func closeToc() {
    tocOpen = false
    updateBarHold()
  }

  /// 目录开着时专注的工具栏先不收
  private func updateBarHold() { focus.popupChanged(open: tocOpen) }

  func moveTocCursor(_ delta: Int) {
    guard let i = tocRows.firstIndex(where: { $0.id == tocCursor }) else {
      tocCursor = tocRows.first?.id
      return
    }
    tocCursor = tocRows[min(tocRows.count - 1, max(0, i + delta))].id
  }

  func openTocCursor() {
    if let row = tocRows.first(where: { $0.id == tocCursor }) { openToc(row) }
  }

  func openToc(_ row: BookTocRow) {
    // 书末注释不算读到那儿
    let linear = outline?.chapter(row.chapterId)?.linear ?? true
    jump(to: row.chapterId, row.anchor.map(Place.anchor) ?? .start, commit: linear)
  }

  // MARK: - 注释和书内链接

  private func open(_ link: BookLink) {
    let id = chapter?.id
    Task {
      let target = try? await books.resolve(link, in: bookId)
      let note = link.isNote ? try? await books.footnote(link, in: bookId) : nil
      guard chapter?.id == id, !loading else { return }
      if let note {
        noteOpen = true
        let atEnd = target.map { $0.chapterId != id }
        await page.showNote(note, action: atEnd.map { $0 ? "到书末注释里看" : "到注释原处看" } ?? "", for: link)
        // 在看双语的人，注释也给译文。译不出来就只有原文，不打扰
        guard let target, translation.hasSome, translation.mode != .original,
          let zh = try? await content.translateNote(note, of: .chapter(target.chapterId)), !zh.isEmpty, chapter?.id == id
        else { return }
        await page.setNoteTranslation(zh, for: link)
      } else if let target {
        jump(to: target.chapterId, target.anchor.map(Place.anchor) ?? .start, commit: false)
      } else {
        app?.show("书里找不到这个位置")
      }
    }
  }

  private func openNotePage(_ link: BookLink) {
    Task {
      guard let t = try? await books.resolve(link, in: bookId) else { return }
      jump(to: t.chapterId, t.anchor.map(Place.anchor) ?? .start, commit: false)
    }
  }

  private func openImage(_ src: String) {
    guard let url = URL(string: src), let target = BookImageURL.parse(src), target.bookId == bookId else { return }
    Task {
      do throws(VersoError) {
        let image = try await books.image(bookId: bookId, path: target.path)
        guard !closed else { return }
        app?.image = ImageViewerItem(src: url, fallback: nil, data: image.data)
      } catch {
        app?.show(error.message)
      }
    }
  }

  // MARK: - 其他

  /// Esc：依次收起开着的东西。返回 false = 没有归这里管的
  func escape() -> Bool {
    switch closeTopmost() {
    case .closed: true
    case .leaveIt: false
    case .nothingOpen: focus.escape()
    }
  }

  /// 划词浮层、高亮面板自己接 Esc
  private func closeTopmost() -> FocusEscape {
    if notes.hasOverlay { return .leaveIt }
    if noteOpen {
      noteOpen = false
      Task { await page.hideNotes() }
    } else if tocOpen {
      closeToc()
    } else {
      return .nothingOpen
    }
    return .closed
  }

  func applyAppearance(_ s: VersoModels.Settings) {
    var a = ReaderBridge.Appearance(s)
    a.paged = s.bookLayout == .spread
    a.fontSize = s.bookFontSize
    a.bookTheme = s.bookTheme.rawValue
    a.bookIndent = s.bookIndent
    // 网页里的深浅色跟着视图的外观走
    bridge?.webView.appearance = s.bookTheme.isDark.flatMap { NSAppearance(named: $0 ? .darkAqua : .aqua) }
    Task { await page.setAppearance(a) }
  }

  private func handle(_ msg: ReaderBridge.Message) {
    switch msg {
    case .readingPosition(let p):
      // 换章途中到的是上一章的，已经取走过了
      if !loading { record(p) }
    case .scrollProgress(_, let percent):
      guard chapterPercent != percent else { return }
      chapterPercent = percent
      // 停下来报的更准：差不到 1 就是同一处
      if !(0...1).contains(exactPercent - Double(percent)) { exactPercent = Double(percent) }
      positionPending = true
    case .openNeighbor(let from, let target):
      if chapter?.id == from, !loading { turn(to: target) }
    case .backToList: app?.leaveBook()
    case .openBookLink(let link, _): open(link)
    case .openNote(let link): openNotePage(link)
    case .noteClosed: noteOpen = false
    case .noteOpened: noteOpen = true
    case .find(let r): find.changed(r)
    case .pages(let p):
      // 很长的一章翻一页不到 1%，不能只靠百分比知道位置变了
      if let p, let old = pages, p.first != old.first { positionPending = true }
      pages = p
    case .pageEdge(let id, let up):
      if chapter?.id == id, !loading { turnPastEdge(up: up) }
    case .openImage(let src, _, _): openImage(src)
    case .retryBlock(let id): translation.retry(id)
    case .selectionChanged(let s): notes.selectionChanged(s)
    case .selectionCleared: notes.selectionCleared()
    case .highlightClicked(let id, let rect, let margin, let bounds): notes.highlightTapped(id, rect: rect, margin: margin, bounds: bounds)
    case .highlightContextMenu(let id, let point, let rect): notes.highlightContextMenu(id, at: point, rect: rect)
    case .openFeed, .fetchFullText, .openAudio: break
    }
  }
}

// MARK: - 专注

extension BookReaderStore: FocusHost {
  func canEnterFocus() -> Bool { chapter != nil }

  func focusChanged(_ on: Bool) {
    // 正文要移动，浮层按老位置摆着就对不上了
    notes.dismissForOutsideAction()
    page.setFocus(on, nav: chapter.flatMap(nav(for:)))
    if on { focusPage() }
  }

  func escapeInFocus() -> FocusEscape {
    let r = closeTopmost()
    guard case .nothingOpen = r, notes.drawerOpen else { return r }
    notes.closeDrawer()
    return .closed
  }

  /// 键盘焦点给正文，方向键、PageDown 才能滚
  func focusPage() {
    if let web = bridge?.webView { web.window?.makeFirstResponder(web) }
  }
}

extension ReaderBridge.Appearance {
  init(_ s: VersoModels.Settings) {
    self.init(
      font: s.readerFont.rawValue, fontSize: s.readerFontSize, lineHeight: s.readerLineHeight.rawValue,
      accent: s.accentColor.rawValue, quoteStyle: s.translationQuoteStyle, scheme: s.theme.rawValue, reduceMotion: s.reduceMotion)
  }
}
