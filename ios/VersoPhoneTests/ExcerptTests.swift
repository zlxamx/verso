// M4 摘录与笔记：选中 → 高亮 / 记想法（自动保存、空想法只留高亮）、点已有高亮 → 改色 / 改想法 / 删除（有想法先确认）、
// 存库字段与 Mac 相同（段落 hash、quote_side）、笔记列表的搜索 / 筛选 / 计数 / 删除规则，以及嵌套的译文侧高亮在手机上可点、有想法圆点。
import Foundation
import Testing
import VersoModels
import WebKit
@testable import VersoPhone

// MARK: - 阅读页摘录

@MainActor
struct ReaderExcerptStoreTests {
  static let rect = ReaderBridge.Rect(x: 0, y: 0, width: 10, height: 10)

  static func selection(side: QuoteSide = .original) -> ReaderBridge.Selection {
    side == .original
      ? .init(
        rect: rect, quoteText: "highlight", quoteTranslated: "我们划过的句子，大多不会再读第二遍。", startBlockId: "b1", startOffset: 16,
        endBlockId: "b1", endOffset: 25, prefixText: "Most of what we ", suffixText: " is never", side: "original")
      : .init(
        rect: rect, quoteText: "Most of what we highlight is never read again.", quoteTranslated: "划过", startBlockId: "b1",
        startOffset: 0, endBlockId: "b1", endOffset: 46, prefixText: "", suffixText: "", side: "translation")
  }

  /// 打开好文章（段落 hash：b1 → h1）的阅读页 + 摘录状态
  func make(_ notes: FakeNotes = FakeNotes()) async -> (ReaderStore, ReaderExcerptStore, FakeNotes) {
    let r = ReaderStore(
      articleId: 1,
      services: .init(
        articles: FakeArticles(), translation: FakeTranslation(), blockHashes: { _ in ["b0": "h0", "b1": "h1", "b2": "h2"] },
        notes: notes))
    r.setMode(.original)  // 不触发自动翻译
    await r.load(markRead: false)
    let x = ReaderExcerptStore(reader: r)
    x.saveDelay = .milliseconds(20)
    return (r, x, notes)
  }

  @Test func colorDotSavesHighlightWithHashAndSideThenClosesBar() async {
    let (r, x, notes) = await make()
    r.handle(.selectionChanged(Self.selection()))
    #expect(x.bar == .selection)
    await x.pickColor(.green)
    let saved = await notes.all
    #expect(saved.count == 1)
    let e = saved[0]
    #expect(e.color == .green)
    #expect(e.anchor.quoteText == "highlight")
    #expect(e.anchor.startBlockHash == "h1" && e.anchor.endBlockHash == "h1")
    #expect(e.anchor.startOffset == 16 && e.anchor.endOffset == 25)
    #expect(e.anchor.side == .original)
    #expect(e.quoteTranslated == "我们划过的句子，大多不会再读第二遍。")
    #expect(e.note.isEmpty)
    #expect(r.selection == nil)
    #expect(x.bar == nil)
  }

  @Test func thoughtOnTranslationSideAutosavesAndDoneCloses() async {
    let (r, x, notes) = await make()
    r.handle(.selectionChanged(Self.selection(side: .translation)))
    await x.openThought()
    // 先存成默认色高亮，再打开面板
    #expect(x.editing != nil)
    #expect(x.thought == "")
    var e = await notes.all[0]
    #expect(e.color == .default)
    #expect(e.anchor.side == .translation)
    #expect(e.quoteTranslated == "划过")
    #expect(x.editing?.phoneMainQuote == "划过")
    #expect(x.editing?.phoneSubQuote == "Most of what we highlight is never read again.")
    // 停顿后自动保存
    x.thought = "划线不等于读懂"
    x.thoughtEdited(x.thought)
    try? await Task.sleep(for: .milliseconds(200))
    e = await notes.all[0]
    #expect(e.note == "划线不等于读懂")
    // 「完成」立即存掉还在排队的
    x.thoughtEdited("划线不等于读懂。")
    x.finishThought()
    #expect(x.editing == nil)
    try? await Task.sleep(for: .milliseconds(100))
    e = await notes.all[0]
    #expect(e.note == "划线不等于读懂。")
  }

  @Test func emptyThoughtKeepsOnlyTheHighlight() async {
    let (r, x, notes) = await make()
    r.handle(.selectionChanged(Self.selection()))
    await x.openThought()
    x.thoughtEdited("   ")
    x.finishThought()
    try? await Task.sleep(for: .milliseconds(100))
    let all = await notes.all
    #expect(all.count == 1)
    #expect(all[0].note.isEmpty)
    #expect(!all[0].hasThought)
  }

  @Test func clickedHighlightRecolorsAndEditsThought() async {
    let notes = FakeNotes()
    let id = await notes.seed(note: "旧想法", color: .green)
    let (r, x, _) = await make(notes)
    r.handle(.highlightClicked(excerptId: id, rect: Self.rect))
    await x.highlightChanged(r.clickedHighlight)
    guard case .highlight(let e)? = x.bar else {
      Issue.record("没有出现高亮的摘录栏")
      return
    }
    #expect(e.color == .green)
    #expect(e.hasThought)
    await x.pickColor(.pink)
    #expect(await notes.all[0].color == .pink)
    #expect(x.bar == nil)
    #expect(r.clickedHighlight == nil)
    // 再点开 → 改想法
    r.handle(.highlightClicked(excerptId: id, rect: Self.rect))
    await x.highlightChanged(r.clickedHighlight)
    await x.openThought()
    #expect(x.thought == "旧想法")
    x.thoughtEdited("新想法")
    x.finishThought()
    try? await Task.sleep(for: .milliseconds(100))
    #expect(await notes.all[0].note == "新想法")
  }

  @Test func deleteWithoutThoughtIsImmediateWithThoughtAsksFirst() async {
    let notes = FakeNotes()
    let plain = await notes.seed(note: "")
    let withNote = await notes.seed(note: "写过的")
    let (r, x, _) = await make(notes)
    r.handle(.highlightClicked(excerptId: plain, rect: Self.rect))
    await x.highlightChanged(r.clickedHighlight)
    await x.requestDelete()
    #expect(x.confirmingDelete == nil)
    #expect(await notes.all.map(\.id) == [withNote])
    #expect(x.bar == nil)

    r.handle(.highlightClicked(excerptId: withNote, rect: Self.rect))
    await x.highlightChanged(r.clickedHighlight)
    await x.requestDelete()
    #expect(x.confirmingDelete?.id == withNote)
    #expect(await notes.all.count == 1)
    await x.confirmDelete(x.confirmingDelete!)
    #expect(await notes.all.isEmpty)
    #expect(x.bar == nil)
  }

  @Test func highlightBarClosesOnSameTapScrollAndNewSelection() async {
    let notes = FakeNotes()
    let id = await notes.seed(note: "")
    let (r, _, _) = await make(notes)
    r.scrolled(y: 0, userDriven: true)
    r.scrolled(y: 400, userDriven: true)
    #expect(r.barsHidden)
    r.handle(.highlightClicked(excerptId: id, rect: Self.rect))
    #expect(r.clickedHighlight?.excerptId == id)
    #expect(!r.barsHidden)  // 点开高亮时栏出来
    r.handle(.highlightClicked(excerptId: id, rect: Self.rect))
    #expect(r.clickedHighlight == nil)  // 再点同一条收起
    r.handle(.highlightClicked(excerptId: id, rect: Self.rect))
    r.scrolled(y: 500, userDriven: true)
    #expect(r.clickedHighlight == nil)  // 手指滚动收起
    r.handle(.highlightClicked(excerptId: id, rect: Self.rect))
    r.handle(.selectionChanged(Self.selection()))
    #expect(r.clickedHighlight == nil)  // 新选区收起
  }

  @Test func failedThoughtSaveRetainsPendingAndRetriesOnFinish() async {
    let notes = FakeNotes()
    let (r, x, _) = await make(notes)
    r.handle(.selectionChanged(Self.selection()))
    await x.openThought()
    await notes.setFailNextUpdate(VersoError(.internal, "写库失败"))
    x.thought = "不能丢的想法"
    x.thoughtEdited(x.thought)
    await x.flushThought()
    #expect(x.errorMessage == "写库失败")
    #expect(await notes.all[0].note.isEmpty)
    // 错误解除后点击「完成」会重试并写库成功
    x.finishThought()
    for _ in 0..<100 where await notes.all[0].note != "不能丢的想法" { await Task.yield() }
    #expect(await notes.all[0].note == "不能丢的想法")
  }

  @Test func autosaveAndFinishSerializeWritesWithoutOverwritingNewerText() async {
    let notes = FakeNotes()
    let (r, x, _) = await make(notes)
    r.handle(.selectionChanged(Self.selection()))
    await x.openThought()
    await notes.setHoldUpdates(true)
    x.thought = "旧版本"
    x.thoughtEdited(x.thought)
    let firstFlush = Task { await x.flushThought() }
    for _ in 0..<100 where await notes.heldUpdateCount == 0 { await Task.yield() }
    // 第一次写库尚未返回时继续修改并点「完成」
    x.thought = "新版本"
    x.thoughtEdited(x.thought)
    x.finishThought()
    for _ in 0..<10 { await Task.yield() }
    // 串行写库：同一时刻只有一个 updateExcerpt 在途
    #expect(await notes.heldUpdateCount == 1)
    await notes.setHoldUpdates(false)
    await notes.releaseAllUpdates()
    await firstFlush.value
    for _ in 0..<100 where await notes.all[0].note != "新版本" { await Task.yield() }
    #expect(await notes.updatedNotes == ["旧版本", "新版本"])
    #expect(await notes.all[0].note == "新版本")
  }

  @Test func recolorFailureKeepsBarOpenAndDeleteConfirmDistinguishesCards() async {
    let notes = FakeNotes()
    let id = await notes.seed(note: "", color: .yellow)
    let (r, x, _) = await make(notes)
    r.handle(.highlightClicked(excerptId: id, rect: Self.rect))
    await x.highlightChanged(r.clickedHighlight)
    await notes.setFailNextUpdate(VersoError(.internal, "改色失败"))
    await x.pickColor(.blue)
    #expect(x.errorMessage == "改色失败")
    // 改色失败时不收起摘录栏
    #expect(x.bar != nil)
    #expect(r.clickedHighlight?.excerptId == id)

    let card = CardRef(id: 10, title: "概念卡")
    let thoughtOnlyId = await notes.seed(note: "有想法")
    let cardsOnlyId = await notes.seed(note: "", cards: [card])
    let bothId = await notes.seed(note: "有想法", cards: [card])
    let all = await notes.all
    let thoughtOnly = all.first { $0.id == thoughtOnlyId }!
    let cardsOnly = all.first { $0.id == cardsOnlyId }!
    let both = all.first { $0.id == bothId }!
    #expect(ExcerptDeleteConfirm.message(for: thoughtOnly) == "写过的想法会一起删除。")
    #expect(ExcerptDeleteConfirm.message(for: cardsOnly) == "这条摘录已关联卡片，删除后所在卡片里也会去掉它。")
    #expect(ExcerptDeleteConfirm.message(for: both) == "写过的想法会一起删除，所在卡片里也会去掉它。")
  }
}

// MARK: - 笔记列表

@MainActor
struct NotesListStoreTests {
  @Test func summaryFilterSearchAndRows() async {
    let notes = FakeNotes()
    _ = await notes.seed(note: "", quote: "Small teams ship faster.", translated: "小团队交付更快。")
    _ = await notes.seed(note: "可以合成一张卡片", quote: "Reading slowly is not reading less.")
    _ = await notes.seed(note: "", quote: "Doc", translated: "选中的译文", side: .translation)
    let s = NotesListStore(service: notes)
    await s.reload()
    #expect(s.summary == "3 条摘录，1 条有想法")
    s.onlyThoughts = true
    #expect(s.rows.count == 1)
    #expect(s.summary == "1 条有想法")
    #expect(s.rows[0].thought == "可以合成一张卡片")
    s.onlyThoughts = false
    // 划在译文上的：主引文是译文，下面是原文
    let tr = s.rows.first { $0.quote == "选中的译文" }
    #expect(tr?.sub == "Doc")
    #expect(tr?.source == "Field Notes · The Notes We Never Return To")
    #expect(tr?.articleId == 1)
    s.query = "卡片"
    await s.reload()
    #expect(s.excerpts.count == 1)
    #expect(await notes.lastQuery == "卡片")
  }

  @Test func swipeDeleteFollowsTheSameConfirmRule() async {
    let notes = FakeNotes()
    let plain = await notes.seed(note: "")
    let withNote = await notes.seed(note: "想法")
    let s = NotesListStore(service: notes)
    await s.reload()
    await s.requestDelete(plain)
    #expect(s.confirmingDelete == nil)
    #expect(s.excerpts.map(\.id) == [withNote])
    await s.requestDelete(withNote)
    #expect(s.confirmingDelete?.id == withNote)
    await s.confirmDelete(s.confirmingDelete!)
    #expect(s.excerpts.isEmpty)
    #expect(await notes.all.isEmpty)
  }

  @Test func relativeTimeMatchesMac() {
    let now: EpochMillis = 1_766_000_000_000
    #expect(PhoneTime.relative(now - 30_000, now: now) == "刚刚")
    #expect(PhoneTime.relative(now - 5 * 60_000, now: now) == "5 分钟前")
    #expect(PhoneTime.relative(now - 3 * 86_400_000, now: now) == "3 天前")
  }

  @Test func observeSkipsInitialEmissionAndErrorMarksLoaded() async {
    let notes = FakeNotes()
    _ = await notes.seed(note: "一条想法")
    let s = NotesListStore(service: notes)
    // 订阅推送首次初始值时跳过，不重复查库
    let obs = Task { await s.observe() }
    for _ in 0..<100 where !(await notes.hasObserver) { await Task.yield() }
    await notes.emitTotals()
    for _ in 0..<20 { await Task.yield() }
    #expect(await notes.searchCount == 0)
    // 后续变更才触发重读
    await notes.emitTotals()
    for _ in 0..<100 where await notes.searchCount == 0 { await Task.yield() }
    #expect(await notes.searchCount == 1)
    #expect(s.rows.count == 1)
    obs.cancel()
    await obs.value

    // 查库出错时也置 loaded = true 并记录错误
    let failing = FakeNotes()
    await failing.setFailNextSearch(VersoError(.internal, "查询失败"))
    let s2 = NotesListStore(service: failing)
    await s2.reload()
    #expect(s2.loaded)
    #expect(s2.errorMessage == "查询失败")
  }
}

// MARK: - 真 WKWebView：嵌套的译文侧高亮

@MainActor
struct ExcerptWebTests {
  /// 划原文的摘录在译文侧画一层整段（对照下不上色、不可点），划在译文上的摘录嵌在里面：手机上它自己仍可点、想法圆点显示
  @Test func nestedTranslationSideHighlightStaysTappableWithDot() async {
    let b = ReaderBridge()
    await b.setAppearance(ReaderStore.appearance(VersoModels.Settings(), systemReduceMotion: false))
    await b.loadArticle(
      .init(
        articleId: 1, segmentedHtml: sampleHTML, blocks: ReaderWebTests.blocks, running: false, mode: "bilingual", lang: "en",
        header: nil))
    let orig = ReaderBridge.Highlight(
      excerptId: 8, color: "pink", hasNote: false, quoteText: "highlight", prefixText: "Most of what we ", suffixText: " is never",
      startBlockId: "b1", startOffset: 16, endBlockId: "b1", endOffset: 25, quoteTranslated: "我们划过的句子，大多不会再读第二遍。", side: "original")
    let solo = ReaderBridge.Highlight(
      excerptId: 9, color: "yellow", hasNote: true, quoteText: "Most of what we highlight is never read again.", prefixText: "",
      suffixText: "", startBlockId: "b1", startOffset: 0, endBlockId: "b1", endOffset: 46, quoteTranslated: "划过", side: "translation")
    #expect(await b.setHighlights([orig, solo]).isEmpty)
    var got: (String, String)?
    for _ in 0..<40 {
      let r = try? await b.webView.callAsyncJavaScript(
        """
        var m = document.querySelector('mark.verso-hl-solo'); if (!m) return null;
        var n = m.querySelector('.verso-hl-note');
        return [getComputedStyle(m).pointerEvents, n ? getComputedStyle(n).display : 'none', m.parentNode.getAttribute('data-excerpt-id')];
        """, contentWorld: .page) as? [Any]
      if let r, r[2] as? String == "8" {  // 确实嵌在划原文那条里；等手机样式表加载完
        got = (r[0] as? String ?? "", r[1] as? String ?? "")
        if got?.0 == "auto" { break }
      }
      try? await Task.sleep(for: .milliseconds(50))
    }
    #expect(got?.0 == "auto")
    #expect(got?.1 == "inline-block")
  }
}

// MARK: - 假笔记服务

actor FakeNotes: NoteService {
  private(set) var all: [Excerpt] = []
  private(set) var lastQuery: String?
  private(set) var searchCount = 0
  private(set) var updatedNotes: [String] = []
  private var nextId: Int64 = 1
  private var failNextUpdate: VersoError?
  private var failNextSearch: VersoError?
  private var holdUpdates = false
  private var updateWaiters: [CheckedContinuation<Void, Never>] = []
  private var observerContinuation: AsyncStream<NoteTotals>.Continuation?

  var heldUpdateCount: Int { updateWaiters.count }
  var hasObserver: Bool { observerContinuation != nil }

  func setFailNextUpdate(_ e: VersoError?) { failNextUpdate = e }
  func setFailNextSearch(_ e: VersoError?) { failNextSearch = e }
  func setHoldUpdates(_ on: Bool) { holdUpdates = on }

  func releaseAllUpdates() {
    let waiters = updateWaiters
    updateWaiters.removeAll()
    for w in waiters { w.resume() }
  }

  func emitTotals() {
    observerContinuation?.yield(NoteTotals(cards: 0, excerpts: all.count))
  }

  private func registerObserver(_ c: AsyncStream<NoteTotals>.Continuation) {
    observerContinuation = c
  }

  private func clearObserver() {
    observerContinuation = nil
  }

  func seed(
    note: String, color: HighlightColor = .yellow, quote: String = "highlight", translated: String? = nil, side: QuoteSide = .original,
    cards: [CardRef] = []
  ) -> Int64 {
    var e = make(
      NewExcerpt(
        articleId: 1, anchor: ExcerptAnchor(quoteText: quote, startBlockHash: "h1", side: side), quoteTranslated: translated, note: note,
        color: color))
    e.cards = cards
    all.append(e)
    return e.id
  }

  private func make(_ input: NewExcerpt) -> Excerpt {
    defer { nextId += 1 }
    let now = EpochMillis(Date().timeIntervalSince1970 * 1000)
    return Excerpt(
      id: nextId, articleId: input.articleId, sourceTitle: "The Notes We Never Return To", sourceUrl: nil, feedTitle: "Field Notes",
      anchor: input.anchor, quoteTranslated: input.quoteTranslated, note: input.note, color: input.color, status: .inbox,
      createdAt: now, updatedAt: now, cards: [])
  }

  private func find(_ id: Int64) throws(VersoError) -> Int {
    guard let i = all.firstIndex(where: { $0.id == id }) else { throw VersoError(.validation, "没有这条摘录") }
    return i
  }

  func createExcerpt(_ input: NewExcerpt) async throws(VersoError) -> Excerpt {
    let e = make(input)
    all.append(e)
    return e
  }
  func updateExcerpt(_ id: Int64, _ patch: ExcerptPatch) async throws(VersoError) -> Excerpt {
    if holdUpdates {
      await withCheckedContinuation { updateWaiters.append($0) }
    }
    if let err = failNextUpdate {
      failNextUpdate = nil
      throw err
    }
    let i = try find(id)
    if let n = patch.note {
      all[i].note = n
      updatedNotes.append(n)
    }
    if let c = patch.color { all[i].color = c }
    if let s = patch.status { all[i].status = s }
    return all[i]
  }
  func deleteExcerpt(_ id: Int64) async throws(VersoError) { all.remove(at: try find(id)) }
  func excerpt(_ id: Int64) async throws(VersoError) -> Excerpt { all[try find(id)] }
  func excerpts(forArticle articleId: Int64) async throws(VersoError) -> [Excerpt] { all.filter { $0.articleId == articleId } }
  func excerpts(forChapter chapterId: Int64) async throws(VersoError) -> [Excerpt] { all.filter { $0.book?.chapterId == chapterId } }
  func excerpts(forBook uid: String) async throws(VersoError) -> [Excerpt] { all.filter { $0.book?.uid == uid } }
  func excerpts(_ segment: NoteSegment) async throws(VersoError) -> [Excerpt] { all }
  func search(_ segment: NoteSegment, _ query: String) async throws(VersoError) -> [NoteSearchHit] {
    searchCount += 1
    if let err = failNextSearch {
      failNextSearch = nil
      throw err
    }
    lastQuery = query
    let words = query.split(separator: " ").map(String.init)
    return all.reversed().filter { e in
      words.allSatisfy { w in [e.anchor.quoteText, e.quoteTranslated ?? "", e.note, e.sourceTitle].contains { $0.contains(w) } }
    }.map(NoteSearchHit.excerpt)
  }
  func totals() async throws(VersoError) -> NoteTotals { NoteTotals(cards: 0, excerpts: all.count) }
  nonisolated func observe() -> AsyncStream<NoteTotals> {
    AsyncStream { c in
      c.onTermination = { _ in Task { await self.clearObserver() } }
      Task { await self.registerObserver(c) }
    }
  }

  // 卡片：手机第一版不用
  func createCard(title: String, body: String, excerptId: Int64?) async throws(VersoError) -> Card { throw Self.unused }
  func writeCard(from excerpt: NewExcerpt, title: String, body: String) async throws(VersoError) -> CardDetail { throw Self.unused }
  func writeCard(fromExcerpt excerptId: Int64, title: String, body: String) async throws(VersoError) -> Card { throw Self.unused }
  func saveCard(_ id: Int64, title: String, body: String) async throws(VersoError) -> Card { throw Self.unused }
  func deleteCard(_ id: Int64) async throws(VersoError) {}
  func card(_ id: Int64) async throws(VersoError) -> CardDetail { throw Self.unused }
  func cards() async throws(VersoError) -> [CardSummary] { [] }
  func allCards() async throws(VersoError) -> [Card] { [] }
  func cards(ids: [Int64]) async throws(VersoError) -> [CardDetail] { [] }
  func cardId(titled title: String) async throws(VersoError) -> Int64? { nil }
  func randomCardId(excluding: Int64?) async throws(VersoError) -> Int64? { nil }
  func link(excerptId: Int64, cardId: Int64) async throws(VersoError) {}
  func unlink(excerptId: Int64, cardId: Int64) async throws(VersoError) {}
  func linkCards(from sourceId: Int64, to targetId: Int64) async throws(VersoError) {}
  func unlinkCards(from sourceId: Int64, to targetId: Int64) async throws(VersoError) {}
  func allManualCardLinks() async throws(VersoError) -> [Int64: [Int64]] { [:] }

  static let unused = VersoError(.internal, "测试里没用到")
}
