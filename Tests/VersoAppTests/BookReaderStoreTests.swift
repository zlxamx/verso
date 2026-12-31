// 读书的流转：打开回到原处、换章、章末存 100%、读完、跳走和返回、附属内容不改位置、进程被杀恢复、按章翻译、划线、目录、Esc、专注、进度小字。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct BookReaderStoreTests {
  let app = AppStore(env: AppEnvironment())
  let page = FakePage()
  let books = FakeBooks()
  let translation = FakeTranslation()
  let notes = FakeNoteService()
  let events = LocalEventBus()

  /// 章 1、2、3 是正文，4 是书末注释
  private func make(origin: BookOrigin = .shelf) -> BookReaderStore {
    let r = BookReaderStore(
      bookId: 7, page: page, books: books, positions: books, translation: translation, notes: notes, events: events,
      blockHashes: { _ in ["b0": "h0", "b1": "h1"] }, origin: origin)
    r.app = app
    return r
  }

  private func opened(at target: (Int64, Int64?)? = nil) async throws -> BookReaderStore {
    let r = make()
    r.open(at: target.map { (chapterId: $0.0, excerptId: $0.1) })
    try await settled(r)
    return r
  }

  private func wait(_ cond: () async -> Bool) async throws {
    for _ in 0..<400 {
      if await cond() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("等不到")
  }

  private func settled(_ r: BookReaderStore, chapter: Int64? = nil) async throws {
    try await wait { r.chapter != nil && !r.loading && (chapter == nil || r.chapter?.id == chapter) }
    try await Task.sleep(for: .milliseconds(20))
    await r.flush()
  }

  /// 用户滚到这儿停下
  private func scroll(_ r: BookReaderStore, _ percent: Double, end: Bool = false, settled: Bool? = nil) async {
    let p = ReaderBridge.Position(articleId: r.chapter!.id, end: end, percent: percent, blockHash: "h1", blockOffset: 0.5, settled: settled)
    page.here = p
    page.send(.scrollProgress(sticky: true, percent: Int(percent)))
    page.send(.readingPosition(p))
    await r.flush()
  }

  // MARK: - 打开、换章

  @Test func opensAtTheSavedPlace() async throws {
    await books.set(position: (2, ReadingProgress(percent: 40, blockHash: "h1", blockOffset: 0.2)))
    let r = try await opened()
    #expect(page.loads.map(\.articleId) == [2])
    #expect(page.loads[0].restore?.percent == 40 && page.loads[0].restore?.blockHash == "h1")
    #expect(page.loads[0].book == 7 && page.loads[0].track && page.loads[0].blockHashes["b0"] == "h0")
    #expect(await books.position?.progress.percent == 40, "打开不改位置")
    #expect(r.returnPoint == nil)
  }

  @Test func newBookStartsAtTheFirstChapter() async throws {
    let r = try await opened()
    #expect(r.chapter?.id == 1 && page.loads[0].restore == nil)
    #expect(await books.log == ["open 1"])
    #expect(page.loads[0].header?.title == "第一章", "正文开头没有章名：补画")
    #expect(page.loads[0].nav?.unit == "章" && page.loads[0].nav?.prev == nil && page.loads[0].nav?.next?.title == "第二章")
  }

  @Test func missingFileShowsTheReason() async throws {
    await books.set(failing: [1])
    let r = make()
    r.open()
    try await wait { r.error != nil }
    #expect(r.error == "找不到这本书的文件" && r.chapter == nil && !r.loading)
    await books.set(failing: [])
    r.open()
    try await settled(r, chapter: 1)
    #expect(r.error == nil, "文件放回来以后能再打开")
  }

  @Test func missingFileCanBeChosenAgain() async throws {
    await books.set(failing: [1])
    let r = make()
    r.open()
    try await wait { r.error != nil }
    #expect(r.fileMissing)
    await r.relink(to: URL(filePath: "/tmp/other.epub"))
    #expect(r.error != nil && r.chapter == nil, "不是原来那份：留在原处")
    await r.relink(to: URL(filePath: "/tmp/a.epub"))
    try await settled(r, chapter: 1)
    #expect(r.error == nil)
  }

  @Test func stopsAtTheEndUntilAsked() async throws {
    let r = try await opened()
    await scroll(r, 99, end: true)
    #expect(r.chapter?.id == 1, "滚到章末不自动换")
    #expect(await books.position?.progress == ReadingProgress(percent: 100, blockHash: "h1", blockOffset: 0.5), "章末存 100%，不清掉")
    page.send(.openNeighbor(articleId: 1, targetId: 2))
    try await settled(r, chapter: 2)
    #expect(await books.position?.chapterId == 2 && r.returnPoint == nil)
    // 上一章迟到的上报不能把位置拉回去
    page.send(.readingPosition(.init(articleId: 1, end: false, percent: 50, blockHash: nil, blockOffset: 0)))
    await r.flush()
    #expect(await books.position?.chapterId == 2)
  }

  @Test func leavingTakesTheUnreportedPlaceFirst() async throws {
    let r = try await opened()
    page.unreported = .init(articleId: 1, end: false, percent: 33, blockHash: nil, blockOffset: 0)
    page.send(.openNeighbor(articleId: 1, targetId: 2))
    try await settled(r, chapter: 2)
    #expect(await books.log == ["open 1", "save 1 33", "open 2"], "先存上一章的，再记读到新的一章")
  }

  @Test func spaceTurnsOnlyWhenTheNextButtonShows() async throws {
    let r = try await opened()
    r.space(up: false, turn: true)
    try await wait { page.calls.contains("scrollPage false") }
    #expect(r.chapter?.id == 1)
    page.atEnd = true
    r.space(up: false, turn: false)
    r.space(up: true, turn: true)
    try await wait { page.calls.contains("scrollPage true") }
    #expect(r.chapter?.id == 1, "按住不放、往回翻都不换章")
    r.space(up: false, turn: true)
    try await settled(r, chapter: 2)
  }

  @Test func shortcutsStepThroughChapters() async throws {
    let r = try await opened()
    r.step(-1)
    #expect(app.toast?.message == "已经是第一章")
    r.step(1)
    try await settled(r, chapter: 2)
    #expect(r.returnPoint == nil)
    await scroll(r, 50)
    r.step(1)
    try await settled(r, chapter: 3)
    #expect(r.returnPoint?.chapterId == 2 && r.returnPoint?.percent == 50, "读到一半按的：可以回来")
    r.step(1)
    #expect(app.toast?.message == "已经是最后一章")
  }

  // MARK: - 读完

  @Test func finishingTheLastChapterMarksTheBook() async throws {
    let r = try await opened(at: (3, nil))
    #expect(page.loads[0].nav?.finished?.title == "读完了" && page.loads[0].nav?.next == nil && page.loads[0].nav?.prev?.id == 2)
    await scroll(r, 60)
    #expect(await books.state != .finished)
    await scroll(r, 100, end: true)
    #expect(await books.state == .finished)
    #expect(await books.position?.progress.percent == 100)
  }

  @Test func peekingAtAOnePageLastChapterIsNotFinishing() async throws {
    await books.set(position: (1, ReadingProgress(percent: 40)))
    let r = try await opened()
    r.openToc(r.tocRows.last { $0.chapterId == 3 }!)
    try await settled(r, chapter: 3)
    await scroll(r, 100, end: true, settled: true)
    #expect(await books.state != .finished)
    r.stayHere()
    await scroll(r, 100, end: true, settled: true)
    #expect(await books.state == .finished)
  }

  // MARK: - 跳走和返回

  @Test func tocJumpThenBack() async throws {
    let r = try await opened()
    await scroll(r, 62)
    r.toggleToc()
    r.openToc(r.tocRows.first { $0.chapterId == 2 && $0.anchor == nil }!)
    #expect(!r.tocOpen)
    try await settled(r, chapter: 2)
    #expect(await books.position?.chapterId == 2, "从目录去的：马上算读到这儿")
    #expect(r.returnPoint == .init(chapterId: 1, title: "第一章", progress: ReadingProgress(percent: 62, blockHash: "h1", blockOffset: 0.5)))
    r.goBack()
    try await settled(r, chapter: 1)
    #expect(page.loads.last?.restore?.percent == 62 && r.returnPoint == nil)
    #expect(await books.position?.chapterId == 1)
    #expect(await books.position?.progress.percent == 62)
  }

  @Test func tocSectionLandsAndIsSaved() async throws {
    let r = try await opened()
    page.landing = .init(articleId: 2, end: false, percent: 45, blockHash: "h1", blockOffset: 0)
    r.openToc(r.tocRows.first { $0.anchor == "1:s" }!)
    try await settled(r, chapter: 2)
    #expect(page.calls.contains("anchor 1:s"))
    #expect(await books.position?.progress.percent == 45, "停在小节那儿，不是章的开头")
  }

  @Test func notesDoNotMoveTheReadingPlace() async throws {
    let r = try await opened()
    await scroll(r, 30)
    page.send(.openBookLink(BookLink(file: 3, fragment: "n9"), rect: .init(x: 0, y: 0, width: 0, height: 0)))
    try await settled(r, chapter: 4)
    #expect(r.chapterLeft == nil && page.loads.last?.nav == nil)
    #expect(await books.position?.chapterId == 1)
    r.goBack()
    try await settled(r, chapter: 1)
    #expect(await books.position?.progress.percent == 30)
  }

  @Test func notesListedInTheTocAreNotReading() async throws {
    let r = try await opened()
    await scroll(r, 30)
    r.openToc(r.tocRows.last!)
    try await settled(r, chapter: 4)
    #expect(r.returnPoint?.chapterId == 1 && r.currentTocRow?.title == "注释")
    #expect(await books.position?.chapterId == 1, "目录里列着的书末注释也不算读到那儿")
    #expect(await !books.log.contains("open 4"))
    #expect(r.tocReadBefore == 0, "前面几章不因此变成读过")
  }

  /// 正文里报的是整数，存的带小数：显示的要和书架一样，都往下取
  @Test func percentAgreesWithTheShelf() async throws {
    let r = try await opened()
    for p in [56.9, 99.9, 57.0] {
      await scroll(r, p)
      let stored = try #require(await books.position)
      let shelf = BookProgressMath.percent(before: 0, chapter: 1000, chapterPercent: stored.progress.percent, total: 3000)
      #expect(r.bookPercent == ShelfText.percent(shelf))
    }
    #expect(ShelfText.percent(28.999999999999996) == 29 && ShelfText.percent(99.99) == 99)
  }

  @Test func originDecidesWhereBackGoes() {
    #expect(BookOrigin(.shelf) == .shelf && BookOrigin(.notes) == .notes && BookOrigin(.feed(3)) == .subscriptions)
    #expect(make(origin: .notes).origin.title == "笔记")
  }

  @Test func followingALinkCountsOnlyAfterReadingThere() async throws {
    let r = try await opened()
    await scroll(r, 30)
    page.send(.openBookLink(BookLink(file: 1, fragment: "s"), rect: .init(x: 0, y: 0, width: 0, height: 0)))
    try await settled(r, chapter: 2)
    #expect(await books.position?.chapterId == 1, "只是跳过来看一眼")
    // 没读就再跳：要回的还是最早那个地方
    page.send(.openBookLink(BookLink(file: 3, fragment: "n9"), rect: .init(x: 0, y: 0, width: 0, height: 0)))
    try await settled(r, chapter: 4)
    #expect(r.returnPoint?.chapterId == 1)
    page.send(.openBookLink(BookLink(file: 1, fragment: "s"), rect: .init(x: 0, y: 0, width: 0, height: 0)))
    try await settled(r, chapter: 2)
    await scroll(r, 20)
    #expect(await books.position?.chapterId == 2 && r.returnPoint?.chapterId == 1)
  }

  @Test func jumpWithinTheChapterDoesNotReload() async throws {
    let r = try await opened(at: (2, nil))
    await scroll(r, 80)
    r.openToc(r.tocRows.first { $0.anchor == "1:s" }!)
    try await wait { page.calls.contains("anchor 1:s") }
    try await settled(r)
    #expect(page.loads.count == 1 && r.returnPoint?.percent == 80)
    r.goBack()
    try await wait { page.calls.contains("goTo 80") }
    #expect(page.loads.count == 1)
  }

  @Test func fromTheNotesPage() async throws {
    await books.set(position: (1, ReadingProgress(percent: 25)))
    await notes.seed(chapter: 2, "x")
    let id = await notes.excerptsById.keys.first!
    let r = try await opened(at: (2, id))
    #expect(page.calls.contains("highlight \(id)"))
    #expect(r.returnPoint?.chapterId == 1 && r.returnPoint?.percent == 25)
    #expect(await books.position?.chapterId == 1, "看一眼笔记的原文，不改读到哪")
    r.stayHere()
    try await Task.sleep(for: .milliseconds(20))
    await r.flush()
    #expect(await books.position?.chapterId == 2 && r.returnPoint == nil)
  }

  @Test func revealBeforeTheBookIsOpen() async throws {
    let r = make()
    r.open()
    r.reveal(chapterId: 3, excerptId: nil)
    try await settled(r, chapter: 3)
    #expect(r.outline != nil && !r.tocRows.isEmpty)
    events.emit(.translationStatus(.chapter(3), status: .running, counts: .init(total: 2, done: 1, failed: 0)))
    try await wait { r.translation.counts.done == 1 }
  }

  @Test func missingExcerptSaysSo() async throws {
    await notes.seed(chapter: 2, "x")
    let id = await notes.excerptsById.keys.first!
    page.missing = [id]
    _ = try await opened(at: (2, id))
    #expect(app.toast?.message == ArticleNotesStore.missingText && !page.calls.contains("highlight \(id)"))
  }

  @Test func quickJumpsLandOnTheLastOne() async throws {
    let r = try await opened()
    for id in [Int64(2), 3, 1, 3] { r.reveal(chapterId: id, excerptId: nil) }
    try await settled(r, chapter: 3)
    #expect(page.loads.last?.articleId == 3)
    #expect(await books.position?.chapterId == 3)
  }

  @Test func webProcessDeathReturnsToTheSamePlace() async throws {
    let r = try await opened()
    await scroll(r, 48)
    page.onProcessTerminated?()
    try await wait { page.loads.count == 2 }
    try await settled(r, chapter: 1)
    #expect(page.loads[1].restore?.percent == 48 && page.loads[1].restore?.blockHash == "h1")
    page.onProcessTerminated?()
    try await Task.sleep(for: .milliseconds(30))
    #expect(page.loads.count == 2, "马上又退出就不再重画")
  }

  @Test func closingSavesWhatWasNotReported() async throws {
    let r = try await opened()
    page.unreported = .init(articleId: 1, end: false, percent: 12, blockHash: nil, blockOffset: 0)
    page.send(.scrollProgress(sticky: true, percent: 12))
    #expect(r.hasUnsaved)
    await r.close()
    #expect(!r.hasUnsaved)
    #expect(await books.position?.progress.percent == 12)
  }

  // MARK: - 注释

  @Test func footnoteOpensInPlaceAndCanBeFollowed() async throws {
    let r = try await opened()
    page.send(.openBookLink(BookLink(file: 3, fragment: "n1", isNote: true), rect: .init(x: 0, y: 0, width: 0, height: 0)))
    try await wait { r.noteOpen }
    #expect(page.calls.last == "note <p>大干</p> 到书末注释里看" && r.chapter?.id == 1)
    #expect(r.escape() && !r.noteOpen)
    page.send(.openNote(BookLink(file: 3, fragment: "n1", isNote: true)))
    try await settled(r, chapter: 4)
    #expect(page.calls.contains("anchor 3:n1") && r.returnPoint?.chapterId == 1)
  }

  @Test func footnoteIsTranslatedOnlyForBilingualReaders() async throws {
    let r = try await opened()
    let tap = ReaderBridge.Message.openBookLink(BookLink(file: 3, fragment: "n1", isNote: true), rect: .init(x: 0, y: 0, width: 0, height: 0))
    page.send(tap)
    try await wait { r.noteOpen }
    try await Task.sleep(for: .milliseconds(50))
    #expect(!page.calls.contains { $0.hasPrefix("noteZh") }, "这一章没翻过：不花钱去翻注释")
    r.translation.handle(.translationStatus(.chapter(1), status: .running, counts: .init(total: 2, done: 1, failed: 0)))
    page.send(tap)
    try await wait { page.calls.contains("noteZh n1 译 4 <p>大干</p>") }
  }

  @Test func panelGoesBesideTheTextWhenThereIsRoom() async throws {
    let r = try await opened()
    await notes.seed(chapter: 1, "海走了", note: "一")
    await r.notes.reload()
    let id = r.notes.excerpts[0].id
    let mark = ReaderBridge.Rect(x: 400, y: 100, width: 80, height: 20), beside = ReaderBridge.Rect(x: 1000, y: 98, width: 250, height: 42)
    page.send(.highlightClicked(excerptId: id, rect: mark, margin: beside))
    try await wait { r.notes.panel.excerpt != nil }
    #expect(r.notes.panelMargin == beside && !r.notes.wantsNoteFocus)
    r.notes.closePanel()
    #expect(r.notes.panelMargin == nil)
    page.send(.highlightClicked(excerptId: id, rect: beside, margin: beside))
    try await wait { r.notes.panel.excerpt != nil }
    #expect(r.notes.wantsNoteFocus, "点旁边的想法：光标直接进去")
    page.send(.highlightClicked(excerptId: id, rect: mark, margin: nil))
    try await wait { r.notes.panelMargin == nil }

    let box = CGSize(width: 1280, height: 800), size = CGSize(width: 278, height: 200)
    #expect(BookNotesOverlay.place(mark.cgRect, margin: beside.cgRect, size: size, in: box) == CGSize(width: 986, height: 78))
    let low = CGRect(x: 1000, y: 780, width: 250, height: 21)
    #expect(BookNotesOverlay.place(mark.cgRect, margin: low, size: size, in: box).height == 588, "底下放不下就往上让")
  }

  @Test func drawerTellsThePageBeforeTheLayoutChanges() async throws {
    let r = try await opened()
    r.notes.openDrawer()
    r.notes.openDrawer()
    r.notes.closeDrawer()
    r.notes.closeDrawer()
    #expect(page.calls.filter { $0.hasPrefix("side") } == ["side 361 0", "side 0 361"])
    #expect(BookColumn.shift(1079, drawer: false) == 0)
    #expect(BookColumn.shift(1079, drawer: true) == 180.5, "1440 宽的窗口：正文一点不动")
    #expect(BookColumn.shift(919, drawer: true) == 109.5, "1280：往左让一些")
    #expect(BookColumn.shift(639, drawer: true) == 0)
  }

  @Test func noteWithoutTextJumpsAndDeadLinksSaySo() async throws {
    let r = try await opened()
    page.send(.openBookLink(BookLink(file: 3, fragment: "n9", isNote: true), rect: .init(x: 0, y: 0, width: 0, height: 0)))
    try await settled(r, chapter: 4)
    page.send(.openBookLink(BookLink(file: 99, fragment: nil), rect: .init(x: 0, y: 0, width: 0, height: 0)))
    try await wait { app.toast?.message == "书里找不到这个位置" }
    #expect(r.chapter?.id == 4)
  }

  // MARK: - 目录

  @Test func tocMarksGroupsNotesAndTheCurrentChapter() async throws {
    let r = try await opened(at: (2, nil))
    #expect(r.tocRows.map(\.title) == ["第一部", "第一章", "第二章", "第一节", "第三章", "注释"])
    #expect(r.tocRows.map(\.notes) == [0, 0, 3, 0, 0, 0], "笔记数只标在这一章的第一行")
    #expect(r.tocRows[0].isPart && r.currentTocRow?.title == "第二章")
    r.toggleToc()
    #expect(r.tocOpen && r.tocCursor == 2)
    r.moveTocCursor(-5)
    #expect(r.tocCursor == 0)
    r.moveTocCursor(1)
    r.openTocCursor()
    try await settled(r, chapter: 1)
    #expect(!r.tocOpen)
  }

  @Test func chaptersMissingFromTheTocUseTheRowBefore() async throws {
    await books.set(toc: [.init(id: 0, level: 0, title: "第一章", chapterId: 1), .init(id: 1, level: 0, title: "第三章", chapterId: 3)])
    let r = try await opened(at: (2, nil))
    #expect(r.currentTocRow?.title == "第一章")
    await books.set(toc: [])
    #expect(BookReaderStore.rows(try await books.outline(7)).map(\.title) == ["第一章", "第二章", "第三章"])
  }

  // MARK: - 进度小字

  @Test func progressShowsOnlyNearTheEdges() async throws {
    let r = try await opened()
    await scroll(r, 50)
    #expect(r.bookPercent == 16 && r.chapterLeft == "本章还有约 5 分钟")
    #expect(!r.progressVisible)
    for (top, bottom, shown) in [(400.0, 10.0, true), (360, 50, true), (300, 200, false), (5, 700, true), (nil, nil, false)] as [(CGFloat?, CGFloat?, Bool)] {
      r.mouseMoved(fromTop: top, fromBottom: bottom)
      #expect(r.progressVisible == shown, "\(String(describing: top)) \(String(describing: bottom))")
    }
    r.voiceOverChanged(true)
    #expect(r.progressVisible, "旁白打开时一直显示")
    r.mouseMoved(fromTop: nil, fromBottom: nil)
    #expect(r.progressVisible)
  }

  // MARK: - 双页

  private let spread = ReaderBridge.Pages(first: 5, last: 6, total: 14, left: 132, right: 132)

  @Test func pagesTurnAndCrossChapters() async throws {
    let r = try await opened(at: (2, nil))
    r.turnPage(up: false)
    #expect(page.calls.allSatisfy { !$0.hasPrefix("turnPage") }, "滚动版式不翻页")
    page.send(.pages(spread))
    r.space(up: false, turn: true)
    r.space(up: true, turn: false)
    try await wait { page.calls.filter { $0.hasPrefix("turnPage") } == ["turnPage false false", "turnPage true true"] }
    #expect(r.chapter?.id == 2 && !page.calls.contains { $0.hasPrefix("scrollPage") })
    page.send(.pageEdge(chapterId: 1, up: false))
    #expect(!r.loading, "上一章迟到的不算")
    page.send(.pageEdge(chapterId: 2, up: false))
    try await settled(r, chapter: 3)
    #expect(page.loads.last?.restore == nil && r.returnPoint == nil)
    page.send(.pageEdge(chapterId: 3, up: false))
    #expect(!r.loading, "最后一章翻不过去")
    page.send(.pageEdge(chapterId: 3, up: true))
    try await settled(r, chapter: 2)
    #expect(page.loads.last?.restore?.percent == 100, "往回翻到上一章的末页")
    try await Task.sleep(for: .milliseconds(50))
    #expect(await books.position?.chapterId == 3, "只是回看：读到哪不变")
    page.send(.readingPosition(.init(articleId: 2, end: false, percent: 80, blockHash: "h1", blockOffset: 0)))
    try await wait { !r.hasUnsaved }
    #expect(await books.position?.chapterId == 2, "接着往回翻：算读到那儿")
  }

  @Test func turningAPageClosesTheHighlightPanel() async throws {
    let r = try await opened()
    page.send(.pages(spread))
    await notes.seed(chapter: 1, "海走了", note: "一")
    await r.notes.reload()
    let rect = ReaderBridge.Rect(x: 400, y: 100, width: 80, height: 20)
    page.send(.highlightClicked(excerptId: r.notes.excerpts[0].id, rect: rect, margin: nil))
    try await wait { r.notes.panel.excerpt != nil }
    r.turnPage(up: false)
    #expect(r.notes.panel.excerpt == nil && r.notes.panelRect == nil)
  }

  @Test func aTurnThatKeepsThePercentIsStillSaved() async throws {
    let r = try await opened()
    page.send(.pages(spread))
    try await wait { !r.hasUnsaved }
    page.send(.pages(.init(first: 7, last: 8, total: 14, left: 132, right: 132)))
    #expect(r.hasUnsaved)
    page.unreported = .init(articleId: 1, end: false, percent: 3.4, blockHash: "h9", blockOffset: 0)
    await r.flush()
    #expect(await books.position?.progress.blockHash == "h9")
  }

  @Test func pageNumbersShowNearTheSides() async throws {
    let r = try await opened()
    r.mouseMoved(fromTop: 400, fromBottom: 400, fromSide: 10)
    #expect(!r.progressVisible, "滚动版式只看上下边")
    page.send(.pages(spread))
    #expect(r.pages?.text == "本章第 5–6 页，共 14 页")
    r.mouseMoved(fromTop: 400, fromBottom: 400, fromSide: 100)
    #expect(r.progressVisible)
    r.mouseMoved(fromTop: 400, fromBottom: 400, fromSide: 140)
    #expect(!r.progressVisible)
    page.send(.pages(.init(first: 7, last: 7, total: 7, left: 72, right: 72)))
    #expect(r.pages?.text == "本章第 7 页，共 7 页")
    page.send(.pages(nil))
    #expect(r.pages == nil)
    #expect(BookColumn.shift(1079, drawer: true, paged: true) == 0, "双页总是居中")
  }

  @Test func layoutIsPassedToThePage() async throws {
    let r = try await opened()
    var s = VersoModels.Settings()
    r.applyAppearance(s)
    s.bookLayout = .scroll
    s.bookFontSize = 22
    s.bookTheme = .sepia
    s.bookIndent = true
    r.applyAppearance(s)
    try await wait { page.looks.count == 2 }
    #expect(page.looks.map(\.paged) == [true, false], "默认双页")
    #expect(page.looks.map(\.fontSize) == [18, 22], "和文章的字号分开")
    #expect(page.looks.map(\.bookTheme) == ["auto", "sepia"] && page.looks.map(\.bookIndent) == [false, true], "首行缩进默认关")
    let article = ReaderBridge.Appearance(s)
    #expect(article.paged == nil && article.bookTheme == nil && article.bookIndent == nil && article.fontSize == 16, "文章不带这些")
  }

  // MARK: - 专注、Esc

  @Test func focusFollowsTheArticleRules() async throws {
    let r = make()
    r.focus.defaults = UserDefaults(suiteName: "book-focus-\(UUID().uuidString)")!
    r.focus.enter()
    #expect(!r.focus.isActive, "还没打开好")
    r.open()
    try await settled(r)
    r.focus.enter()
    #expect(r.focus.isActive && page.calls.last == "focus true" && !app.focus.isActive)
    r.notes.openDrawer()
    r.toggleToc()
    r.focus.pinBar()
    #expect(r.escape() && !r.tocOpen && r.notes.drawerOpen)
    #expect(r.escape() && !r.notes.drawerOpen && r.focus.barVisible)
    #expect(r.escape() && !r.focus.barVisible && r.focus.isActive)
    #expect(r.escape() && !r.focus.isActive && page.calls.last == "focus false")
    #expect(!r.escape(), "没有可收的了")
  }

  // MARK: - 翻译

  @Test func translatesTheChapterAndStopsOnLeaving() async throws {
    let r = try await opened()
    let t = r.translation
    #expect(t.translatable && !t.hasSome)
    t.translate()
    try await wait { await translation.log.contains("start 1") }
    events.emit(.translationStatus(.chapter(1), status: .running, counts: .init(total: 2, done: 0, failed: 0)))
    events.emit(.translationBlock(.article(1), blockId: "b0", block: BlockView(status: .done, html: "别的")))
    events.emit(.translationBlock(.chapter(1), blockId: "b0", block: BlockView(status: .done, html: "译")))
    events.emit(.translationStatus(.chapter(1), status: .running, counts: .init(total: 2, done: 1, failed: 0)))
    try await wait { t.counts.done == 1 && page.calls.contains("block b0") }
    #expect(page.calls.filter { $0 == "block b0" }.count == 1, "同号文章的事件不认")
    t.cycleMode()
    page.send(.openNeighbor(articleId: 1, targetId: 2))
    try await settled(r, chapter: 2)
    #expect(await translation.log.contains("stop 1"))
    #expect(app.toast?.message == "已停止翻译「第一章」，保留已译 1 段")
    #expect(t.mode == .zh && page.loads.last?.mode == "zh", "显示方式换章后保持")
    events.emit(.translationFatal(.chapter(2), error: VersoError(.balance, "余额不足")))
    try await wait { t.banner?.code == .balance }
    page.send(.retryBlock("b1"))
    try await wait { await translation.log.contains("retry 2 b1") }
    #expect(t.banner == nil)
  }

  // MARK: - 划线

  private func select(_ r: BookReaderStore, _ text: String = "海走了") {
    page.send(.selectionChanged(.init(rect: .init(x: 0, y: 0, width: 9, height: 9), quoteText: text, startBlockId: "b1", startOffset: 2, endBlockId: "b1", endOffset: 5, prefixText: "", suffixText: "", side: "original")))
  }

  @Test func highlightsAndThoughts() async throws {
    let r = try await opened()
    select(r)
    #expect(r.notes.newExcerpt(note: "")?.source == .chapter(1) && r.notes.newExcerpt(note: "")?.blockIndex == 1)
    #expect(r.notes.newExcerpt(note: "")?.anchor.startBlockHash == "h1")
    #expect(!r.escape(), "划词浮层自己接 Esc")
    r.notes.toggleThought()
    r.notes.thought = "写到一半"
    page.send(.selectionCleared)
    #expect(r.notes.selection != nil, "点进输入框时选区没了，面板不收")
    r.notes.dismissForOutsideAction()
    select(r)
    #expect(r.notes.thought == "写到一半" && r.notes.thoughtOpen, "再选同一段，草稿还在")
    await r.notes.saveSelection(withThought: true)
    #expect(r.notes.selection == nil && page.calls.contains("clearSelection"))
    #expect(await notes.excerptsById.values.map(\.note) == ["写到一半"])
    select(r)
    #expect(r.notes.thought.isEmpty)
    await r.notes.saveSelection(withThought: false, color: .blue)
    #expect(await notes.excerptsById.values.map(\.color).contains(.blue), "点哪个颜色存哪个")
    select(r)
    r.notes.shareSelection()
    guard case .excerpt(let e, let thought)? = app.share.source else { return #expect(Bool(false)) }
    #expect(e.id == 0 && e.book?.uid == r.book?.uid && e.book?.chapterId == 1 && thought.isEmpty && r.notes.selection == nil)
    #expect(await notes.excerptsById.count == 2, "分享不存成高亮")
    app.share.dismiss()
    // 划线：照上次的样子存，操作条留着；改样子马上生效、记住；取消划线；点别处收起
    let used = (MarkedHighlight.lastColor, MarkedHighlight.lastStyle)
    defer { (MarkedHighlight.lastColor, MarkedHighlight.lastStyle) = used }
    (MarkedHighlight.lastColor, MarkedHighlight.lastStyle) = (.green, .line)
    select(r)
    let area = r.notes.selection?.area
    await r.notes.markSelection()
    let mark = try #require(r.notes.marked)
    #expect(mark.excerpt.color == .green && mark.excerpt.style == .line && mark.area == area && r.notes.selection == nil && r.notes.hasOverlay)
    await r.notes.restyleMarked(ExcerptPatch(color: .pink))
    await r.notes.restyleMarked(ExcerptPatch(style: .wave))
    #expect(r.notes.marked?.excerpt.color == .pink && r.notes.marked?.excerpt.style == .wave)
    #expect(MarkedHighlight.lastColor == .pink && MarkedHighlight.lastStyle == .wave)
    let stored = await notes.excerptsById[mark.excerpt.id]
    #expect(stored?.color == .pink && stored?.style == .wave)
    await r.notes.deleteMarked()
    #expect(r.notes.marked == nil)
    #expect(await notes.excerptsById[mark.excerpt.id] == nil)
    select(r)
    await r.notes.markSelection()
    r.notes.dismissForOutsideAction()
    #expect(!r.notes.hasOverlay)
  }

  @Test func saysTheOriginalIsKeptThreeTimes() async throws {
    let suite = "hint-tests-\(UUID().uuidString)"
    let d = UserDefaults(suiteName: suite)!
    defer { d.removePersistentDomain(forName: suite) }
    app.hintDefaults = d
    let r = try await opened()
    func mark(_ side: String) async -> String? {
      app.dismissToast()
      page.send(.selectionChanged(.init(rect: .init(x: 0, y: 0, width: 9, height: 9), quoteText: "原文", quoteTranslated: "译文", startBlockId: "b1", startOffset: 0, endBlockId: "b1", endOffset: 2, prefixText: "", suffixText: "", side: side)))
      await r.notes.saveSelection(withThought: false)
      return app.toast?.message
    }
    #expect(await mark("original") == nil, "划原文不用说")
    for _ in 0..<3 { #expect(await mark("translation") == "已存进笔记，对应的原文也一起存下了") }
    #expect(await mark("translation") == nil, "说过三次就不说了")
  }

  @Test func drawerListsTheChapterOrTheBook() async throws {
    await notes.seed(chapter: 1, "甲")
    await notes.seed(chapter: 2, "乙", note: "想法")
    let r = try await opened()
    r.notes.openDrawer()
    try await wait { r.notes.excerpts.count == 2 }
    #expect(r.notes.groups.flatMap(\.rows).map(\.quote) == ["甲"])
    r.notes.scope = .book
    #expect(r.notes.groups.map(\.title) == ["章 1", "章 2"])
    let far = r.notes.groups[1].rows[0].id
    r.notes.select(far)
    try await settled(r, chapter: 2)
    #expect(page.calls.contains("highlight \(far)") && r.returnPoint?.chapterId == 1 && r.notes.drawerOpen)
    r.notes.drawer.edited("改了")
    #expect(r.hasUnsaved)
    await r.flush()
    #expect(await notes.excerptsById[far]?.note == "改了")
    await r.notes.requestDelete(r.notes.drawer.current!)
    #expect(r.notes.confirming?.id == far, "带想法的先确认")
  }
}

// MARK: - 假的网页和服务

final class FakePage: BookPage {
  var onMessage: ((ReaderBridge.Message) -> Void)?
  var onProcessTerminated: (() -> Void)?
  var loads: [ReaderBridge.LoadPayload] = []
  var calls: [String] = []
  /// 现在停在哪；没设时是当前章的开头
  var here: ReaderBridge.Position?
  /// 滚到小节、高亮后停在哪
  var landing: ReaderBridge.Position?
  /// 滚动过还没报的
  var unreported: ReaderBridge.Position?
  var atEnd = false
  var missing: [Int64] = []

  func send(_ m: ReaderBridge.Message) { onMessage?(m) }

  func loadArticle(_ p: ReaderBridge.LoadPayload) async {
    await Task.yield()
    loads.append(p)
    here = .init(articleId: p.articleId, end: false, percent: p.restore?.percent ?? 0, blockHash: p.restore?.blockHash, blockOffset: p.restore?.blockOffset ?? 0)
  }
  func applyBlock(_ id: String, _ block: BlockView, running: Bool) async { calls.append("block \(id)") }
  func setRunning(_ running: Bool) async {}
  func setMode(_ mode: String) async { calls.append("mode \(mode)") }
  var looks: [ReaderBridge.Appearance] = []
  func setAppearance(_ a: ReaderBridge.Appearance) async { looks.append(a) }
  func visibleBlockIds() async -> [String] { ["b0"] }
  func turnPage(up: Bool, held: Bool) async { calls.append("turnPage \(up) \(held)") }
  func scrollPage(up: Bool) async { calls.append("scrollPage \(up)") }
  func setFocus(_ on: Bool, nav: ReaderBridge.Nav?) { calls.append("focus \(on)") }
  func takePosition() async -> ReaderBridge.Position? {
    defer { unreported = nil }
    return unreported
  }
  func currentPosition() async -> ReaderBridge.Position? { here }
  func atChapterEnd() async -> Bool { atEnd }
  func goTo(_ place: ReaderBridge.Restore?) async { calls.append("goTo \(Int(place?.percent ?? 0))") }
  func scrollToAnchor(_ anchor: String) async -> Bool {
    calls.append("anchor \(anchor)")
    if let landing { here = landing }
    return true
  }
  func setHighlights(_ items: [ReaderBridge.Highlight]) async -> [Int64] { missing }
  func scrollToHighlight(_ excerptId: Int64) async -> Bool {
    calls.append("highlight \(excerptId)")
    return true
  }
  func clearSelection() async { calls.append("clearSelection") }
  func showNote(_ html: String, action: String, for link: BookLink) async { calls.append("note \(html) \(action)") }
  func hideNotes() async { calls.append("hideNote") }
  func setNoteTranslation(_ parts: [String], for link: BookLink) async { calls.append("noteZh \(link.fragment ?? "") \(parts.joined())") }
  func setSide(_ width: CGFloat, was old: CGFloat) { calls.append("side \(Int(width)) \(Int(old))") }
}

actor FakeBooks: BookService, ReadingProgressService {
  private(set) var position: (chapterId: Int64, progress: ReadingProgress)?
  private(set) var state = BookState.unread
  private(set) var log: [String] = []
  private var failing: Set<Int64> = []
  private let chapters = [
    BookChapter(id: 1, bookId: 7, index: 0, title: "第一章", charCount: 1000, wordCount: 2300),
    BookChapter(id: 2, bookId: 7, index: 1, title: "第二章", charCount: 1000, wordCount: 2300),
    BookChapter(id: 3, bookId: 7, index: 2, title: "第三章", charCount: 1000, wordCount: 2300),
    BookChapter(id: 4, bookId: 7, index: 3, title: "注释", charCount: 50, wordCount: 20, linear: false)
  ]
  private var toc: [BookTocEntry] = [
    .init(id: 0, level: 0, title: "第一部", chapterId: 1, isPart: true), .init(id: 1, level: 1, title: "第一章", chapterId: 1),
    .init(id: 2, level: 1, title: "第二章", chapterId: 2), .init(id: 3, level: 2, title: "第一节", chapterId: 2, anchor: "1:s"),
    .init(id: 4, level: 1, title: "第三章", chapterId: 3), .init(id: 5, level: 0, title: "注释", chapterId: 4)
  ]

  func set(position p: (Int64, ReadingProgress)) { position = (p.0, p.1) }
  func set(failing f: Set<Int64>) { failing = f }
  func set(toc t: [BookTocEntry]) { toc = t }

  func outline(_ bookId: Int64) throws(VersoError) -> BookOutline {
    let at = position.map { p in
      BookPosition(chapterId: p.chapterId, chapterIndex: Int(p.chapterId) - 1, chapterTitle: chapters[Int(p.chapterId) - 1].title, progress: p.progress, minutesLeft: 1)
    }
    let book = Book(id: 7, uid: "u", format: .epub, title: "潮汐表", author: "林舟", fileName: "a.epub", state: state, chapterCount: 3, charCount: 3000, position: at, addedAt: 0)
    return BookOutline(book: book, chapters: chapters, toc: toc, noteCounts: [2: 3])
  }
  nonisolated func observeOutline(_ bookId: Int64) -> AsyncStream<BookOutline> { AsyncStream { _ in } }
  func openChapter(_ id: Int64) throws(VersoError) {
    log.append("open \(id)")
    if state == .unread { state = .reading }
    if id != 4, position?.chapterId != id { position = (id, ReadingProgress(percent: 0)) }
  }
  func chapter(_ id: Int64) throws(VersoError) -> ChapterContent {
    if failing.contains(id) { throw VersoError(.validation, "找不到这本书的文件") }
    return ChapterContent(chapter: chapters[Int(id) - 1], bookTitle: "潮汐表", html: "", showsTitle: id == 2)
  }
  func resolve(_ link: BookLink, in bookId: Int64) throws(VersoError) -> BookLinkTarget? {
    link.file > 3 ? nil : BookLinkTarget(chapterId: Int64(link.file) + 1, anchor: link.fragment.map { BookLink.anchor(file: link.file, $0) })
  }
  func footnote(_ link: BookLink, in bookId: Int64) throws(VersoError) -> String? { link.fragment == "n1" ? "<p>大干</p>" : nil }
  func setState(_ id: Int64, _ s: BookState) throws(VersoError) { state = s }

  func progress(_ contents: [ContentID]) throws(VersoError) -> [ContentID: ReadingProgress] { [:] }
  func saveProgress(_ content: ContentID, _ p: ReadingProgress) throws(VersoError) {
    guard let id = content.chapterId, id != 4 else { return }
    log.append("save \(id) \(Int(p.percent))")
    position = (id, p)
  }
  func clearProgress(_ content: ContentID) throws(VersoError) { position = nil }

  func books() throws(VersoError) -> [Book] { [] }
  nonisolated func observeBooks() -> AsyncStream<[Book]> { AsyncStream { $0.finish() } }
  func book(_ id: Int64) throws(VersoError) -> Book { try outline(id).book }
  func restart(_ id: Int64) throws(VersoError) {}
  func hasFile(_ bookId: Int64) -> Bool { failing.isEmpty }
  func relink(_ bookId: Int64, to url: URL) throws(VersoError) {
    if url.lastPathComponent != "a.epub" { throw VersoError(.validation, "对不上") }
    failing = []
  }
  func delete(_ id: Int64) throws(VersoError) {}
  nonisolated func previewImport(_ urls: [URL]) -> AsyncStream<BookImportItem> { AsyncStream { $0.finish() } }
  func importBook(_ item: BookImportItem, keepBoth: Bool) throws(VersoError) -> BookImportResult { throw VersoError(.validation, "") }
  func image(bookId: Int64, path: String) throws(VersoError) -> BookImage { throw VersoError(.validation, "") }
}

actor FakeTranslation: TranslationService {
  private(set) var log: [String] = []
  private func id(_ c: ContentID) -> Int64 { c.chapterId ?? -1 }

  func view(_ c: ContentID) throws(VersoError) -> TranslationView {
    TranslationView(
      content: c, segmentedHtml: "<p data-block-id=\"b0\">a</p>", titleZh: nil, blocks: ["b0": BlockView(status: .pending)], status: .none,
      counts: .init(total: 2, done: 0, failed: 0))
  }
  func estimate(_ c: ContentID) throws(VersoError) -> Estimate { throw VersoError(.internal, "") }
  func start(_ c: ContentID, mode: TranslateMode, priorityBlockIds: [String]) throws(VersoError) { log.append("start \(id(c))") }
  func retryBlock(_ c: ContentID, _ blockId: String) throws(VersoError) { log.append("retry \(id(c)) \(blockId)") }
  func translateNote(_ html: String, of c: ContentID) -> [String] { ["译 \(id(c)) \(html)"] }
  func stop(_ c: ContentID) { log.append("stop \(id(c))") }
  func clear(_ c: ContentID) throws(VersoError) {}
  func translateTitles(_ ids: [Int64]) throws(VersoError) -> [Int64: String] { [:] }
  func testConnection() throws(VersoError) -> ConnectionTest { throw VersoError(.internal, "") }
  func listModels() throws(VersoError) -> [String] { [] }
}

extension FakeNoteService {
  func seed(chapter: Int64, _ quote: String, note: String = "") {
    let id = seedExcerpt(quote, note: note, articleId: nil)
    setBook(id, ExcerptBook(uid: "u", bookId: 7, chapterId: chapter, title: "潮汐表", author: "", chapterTitle: "章 \(chapter)", chapterIndex: Int(chapter) - 1))
  }
}
