// 笔记按书整理（EB2C）：一本书合成一行、与文章混排、筛选、按章分组、书删掉以后、来源怎么写、撤销和升级后回到书里。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct BookNotesTests {
  private struct Lib {
    let store: NotesStore
    let svc: FakeNoteService
    var id: [String: Int64] = [:]
  }

  /// 从旧到新：文章 a、潮汐表 第 2 章 t1、文章 b、Small Rooms s1、潮汐表 第 0 章 t2、文章 c
  private func make(deleted: Bool = false) async -> Lib {
    let svc = FakeNoteService()
    var l = Lib(store: NotesStore(service: svc), svc: svc)
    l.id["a"] = await svc.seedExcerpt("alpha")
    l.id["t1"] = await svc.seedBookExcerpt("海走了，但没有全走。", chapter: 2, chapterTitle: "退潮之后", block: 9, note: "全书的意思", deleted: deleted)
    l.id["b"] = await svc.seedExcerpt("bravo")
    l.id["s1"] = await svc.seedBookExcerpt("You live in the hours", book: "rooms", title: "Small Rooms", author: "", chapter: 0, chapterTitle: "One")
    l.id["t2"] = await svc.seedBookExcerpt("一年只有几回", chapter: 0, chapterTitle: "渡口", block: 3, deleted: deleted)
    l.id["c"] = await svc.seedExcerpt("charlie")
    await l.store.reload()
    return l
  }

  private func ids(_ s: NotesStore) -> [NoteListItem.ID] { s.listItems.map(\.id) }
  private func bookRow(_ s: NotesStore, _ uid: String) -> BookRowModel? {
    for case .book(let r) in s.listItems where r.uid == uid { return r }
    return nil
  }

  @Test("没有书的摘录：不出现筛选，列表就是原来的逐条摘录")
  func noBooks() async {
    let svc = FakeNoteService()
    let a = await svc.seedExcerpt("alpha")
    let b = await svc.seedExcerpt("bravo")
    let store = NotesStore(service: svc)
    await store.reload()
    #expect(!store.hasBookExcerpts)
    #expect(store.listItems == store.excerptRows.map(NoteListItem.excerpt))
    #expect(ids(store) == [.excerpt(b), .excerpt(a)] && store.selectedId == b)
  }

  @Test("一本书一行，按最近一条的时间和文章混排")
  func grouping() async throws {
    let l = await make()
    #expect(l.store.hasBookExcerpts)
    #expect(ids(l.store) == [.excerpt(l.id["c"]!), .book("tide"), .book("rooms"), .excerpt(l.id["b"]!), .excerpt(l.id["a"]!)])
    let tide = try #require(bookRow(l.store, "tide"))
    #expect(tide.title == "潮汐表" && tide.count == "2 条摘录" && tide.latest == "一年只有几回" && !tide.isDeleted)
    #expect(l.store.selectedId == l.id["c"])
    #expect(tide.accessibilityText.hasPrefix("潮汐表，林舟，2 条摘录，"))

    // 改了 Small Rooms 里的一条：那本书排到最前
    _ = try await l.svc.updateExcerpt(l.id["s1"]!, ExcerptPatch(note: "新想法"))
    await l.store.reload()
    #expect(ids(l.store).first == .book("rooms"))
  }

  @Test("筛选：全部 / 文章 / 书；最后一条书摘录删掉后筛选收起")
  func filter() async throws {
    let l = await make()
    await l.store.setSourceFilter(.articles)
    #expect(ids(l.store) == [.excerpt(l.id["c"]!), .excerpt(l.id["b"]!), .excerpt(l.id["a"]!)])
    await l.store.setSourceFilter(.books)
    #expect(ids(l.store) == [.book("tide"), .book("rooms")])
    #expect(l.store.selectedId == nil && l.store.selectedExcerpt == nil)
    // 搜索没有命中书：筛选仍在
    l.store.query = "alpha"
    await l.store.reload()
    #expect(l.store.hasBookExcerpts && l.store.emptyText == "没有找到「alpha」。")
    l.store.query = ""
    for k in ["t1", "t2", "s1"] { try await l.svc.deleteExcerpt(l.id[k]!) }
    await l.store.reload()
    #expect(!l.store.hasBookExcerpts && l.store.sourceFilter == .all && l.store.listItems.count == 3)
    #expect(l.store.selectedId == l.id["c"])
  }

  @Test("只有书的摘录时筛选到文章：说清楚是没有文章的摘录")
  func onlyBooks() async {
    let svc = FakeNoteService()
    await svc.seedBookExcerpt("一句", chapter: 0, chapterTitle: "渡口")
    let store = NotesStore(service: svc)
    await store.reload()
    #expect(store.selectedId == nil && store.emptyText == nil)
    await store.setSourceFilter(.articles)
    #expect(store.emptyText == NotesStore.noArticleExcerptsText)
  }

  @Test("搜书名、作者、章名都能找到；带着搜索词进书，回来时恢复")
  func search() async throws {
    let l = await make()
    for q in ["潮汐表", "林舟", "渡口"] {
      l.store.query = q
      await l.store.reload()
      #expect(ids(l.store) == [.book("tide")], "\(q)")
    }
    #expect(bookRow(l.store, "tide")?.count == "1 条符合")
    await l.store.openListedBook("tide")
    #expect(l.store.query == "渡口" && l.store.excerpts.map(\.id) == [l.id["t2"]!])
    #expect(l.store.openedBook?.countText == "2 条摘录 · 2 章", "页头是全书的数")
    #expect(l.store.placeholder == "在这本书的笔记中搜索")
    l.store.query = ""
    await l.store.reload()
    #expect(l.store.excerpts.count == 2)
    await l.store.closeBook()
    #expect(l.store.query == "渡口" && l.store.openedBook == nil && ids(l.store) == [.book("tide")])
    #expect(l.store.focusedBook == "tide" && l.store.selectedId == nil)
  }

  @Test("一本书的笔记：按章、章内先后；没点之前什么都不选；回列表恢复原来的选中")
  func openBook() async throws {
    let l = await make()
    await l.store.openListedBook("tide")
    let b = try #require(l.store.openedBook)
    #expect(b.chapters.map(\.title) == ["渡口", "退潮之后"] && b.chapters.map(\.index) == [0, 2])
    #expect(b.items.map(\.id) == [.chapter(0), .excerpt(l.id["t2"]!), .chapter(2), .excerpt(l.id["t1"]!)])
    #expect(b.byline == "林舟" && b.bookId == 5 && !b.isDeleted)
    #expect(l.store.selectedId == nil && l.store.activeChapter == 0)

    // 滚动后标出最上面那一行所在的章；点章滚过去，连点两次也再滚。点了之后那一下的滚动上报不算
    l.store.bookJumpedAt = .now - .seconds(1)
    l.store.bookScrolled(to: 2)
    #expect(l.store.activeChapter == 2)
    l.store.jumpToChapter(0)
    let first = l.store.bookScroll
    l.store.jumpToChapter(0)
    #expect(first?.id == .chapter(0) && l.store.bookScroll != first)
    l.store.bookScrolled(to: 2)
    #expect(l.store.activeChapter == 0)

    await l.store.closeBook()
    #expect(l.store.selectedId == l.id["c"])
  }

  @Test("书里的一条：改颜色、写想法、关联；删除能撤销，还在原来的章和段")
  func actions() async throws {
    let l = await make()
    let t1 = l.id["t1"]!, t2 = l.id["t2"]!
    await l.store.openListedBook("tide")
    l.store.select(t2)
    #expect(l.store.noteDraft == "")
    await l.store.setColor(try #require(l.store.selectedExcerpt), .blue)
    l.store.noteEdited("回一句")
    await l.store.noteSaver.settle()
    let card = await l.svc.seedCard("潮汐")
    await l.store.link(try #require(l.store.selectedExcerpt), to: CardRef(id: card, title: "潮汐"))
    let e = try #require(l.store.selectedExcerpt)
    #expect(e.color == .blue && e.note == "回一句" && e.cards.map(\.id) == [card])
    #expect(l.store.openedBook?.chapters.first?.excerpts == [e], "右栏跟着变")
    await l.store.undo()
    #expect(l.store.selectedExcerpt?.cards.isEmpty == true && l.store.selectedId == t2)

    _ = try await l.svc.updateExcerpt(t2, ExcerptPatch(note: ""))
    await l.store.reload()
    await l.store.deleteExcerpt(try #require(l.store.selectedExcerpt))
    #expect(l.store.excerpts.map(\.id) == [t1] && l.store.selectedId == t1)
    #expect(l.store.pendingUndo?.message == "已删除高亮")
    await l.store.undo()
    let back = try #require(l.store.selectedExcerpt)
    #expect(back.anchor.quoteText == "一年只有几回" && back.color == .blue)
    #expect(back.book?.chapterId == 100 && back.book?.blockIndex == 3)
    #expect(l.store.excerpts.map(\.id) == [back.id, t1])
  }

  @Test("升级为卡片后「回到摘录」、撤销，都回到这本书的笔记里那一条")
  func upgrade() async throws {
    let l = await make()
    let t1 = l.id["t1"]!
    await l.store.openListedBook("tide")
    l.store.select(t1)
    await l.store.upgradeToCard(try #require(l.store.selectedExcerpt))
    #expect(l.store.segment == .cards && l.store.openedBook == nil && l.store.bodyDraft == "全书的意思")
    await l.store.returnToExcerpt()
    #expect(l.store.openedBook?.uid == "tide" && l.store.selectedId == t1 && l.store.activeChapter == 2)

    await l.store.undo()
    #expect(l.store.openedBook?.uid == "tide" && l.store.selectedExcerpt?.note == "全书的意思")

    // 还停在卡片上时撤销
    await l.store.upgradeToCard(try #require(l.store.selectedExcerpt))
    await l.store.undo()
    #expect(l.store.openedBook?.uid == "tide" && l.store.selectedId == t1 && l.store.selectedExcerpt?.note == "全书的意思")
  }

  @Test("撤销的是别处的摘录时，不动这本书里的选中")
  func undoElsewhere() async throws {
    let l = await make()
    await l.store.deleteExcerpt(try #require(l.store.selectedExcerpt))
    await l.store.openListedBook("tide")
    await l.store.undo()
    #expect(l.store.selectedId == nil, "什么都没选时也不会冒出一条选中的")
    await l.store.closeBook()
    await l.store.deleteExcerpt(try #require(l.store.listedExcerpt(l.id["b"]!)))
    await l.store.openListedBook("tide")
    l.store.select(l.id["t1"])
    await l.store.undo()
    #expect(l.store.selectedId == l.id["t1"] && l.store.excerpts.count == 2)
  }

  @Test("书已删除：笔记完整，不能回到书里，删除不给撤销；来源写明")
  func deletedBook() async throws {
    let l = await make(deleted: true)
    #expect(bookRow(l.store, "tide")?.isDeleted == true)
    await l.store.openBook("tide")
    let b = try #require(l.store.openedBook)
    #expect(b.isDeleted && b.bookId == nil && b.byline == "林舟 · 这本书已删除" && b.chapters.count == 2)
    let e = l.store.excerpts[0]
    #expect(NotesStore.sourceJump(e) == .bookDeleted && !NotesStore.sourceJump(e).available)
    #expect(e.sourceText().hasPrefix("潮汐表 · 林舟 · 渡口 · ") && e.sourceText().hasSuffix("这本书已删除"))
    await l.store.deleteExcerpt(e)
    #expect(l.store.pendingUndo == nil && l.store.excerpts.count == 1)
  }

  @Test("书还在：不会被当成原文已删")
  func liveBookSource() async throws {
    let l = await make()
    let e = try await l.svc.excerpt(l.id["t1"]!)
    #expect(NotesStore.sourceJump(e) == .book(5, chapterId: 102))
    #expect(NotesStore.sourceJump(e).title == "回到书里")
    #expect(!e.sourceText().contains("已删除"))
    #expect(ExcerptRowModel(e, now: 0).source == "潮汐表")
    let share = ShareContent.excerptSource(e)
    #expect(share.title == "潮汐表" && share.feed == "林舟 · 退潮之后")
    #expect(ShareContent.source(e, withFeed: false) == "潮汐表")
  }

  @Test("一本书的最后一条删掉：停在这本书上说明没有笔记，回列表后没有这一行")
  func lastOne() async throws {
    let l = await make()
    await l.store.openListedBook("rooms")
    l.store.select(l.id["s1"])
    await l.store.deleteExcerpt(try #require(l.store.selectedExcerpt))
    #expect(l.store.openedBook?.title == "Small Rooms" && l.store.emptyText == NotesStore.emptyBookText)
    #expect(l.store.openedBook?.countText == "还没有笔记" && l.store.selectedId == nil)
    await l.store.closeBook()
    #expect(!ids(l.store).contains(.book("rooms")) && l.store.selectedId == l.id["c"])
  }

  @Test("键盘：列表里能停在书上再打开，书里逐条移动，Esc 先取消选中再返回")
  func keyboard() async throws {
    let l = await make()
    l.store.moveSelection(1)
    #expect(l.store.focusedBook == "tide" && l.store.selectedId == nil && l.store.listScroll == .book("tide"))
    // 重读列表时仍停在这本书上
    await l.store.reload()
    #expect(l.store.focusedBook == "tide")
    l.store.moveSelection(1)
    l.store.moveSelection(1)
    #expect(l.store.focusedBook == nil && l.store.selectedId == l.id["b"])
    #expect(!l.store.activateSelection(), "文章摘录上按 ↩ 没有动作")
    l.store.moveSelection(-1)
    l.store.moveSelection(-1)
    #expect(l.store.activateSelection())
    while l.store.openedBook?.loaded != true { await Task.yield() }

    l.store.moveSelection(1)
    #expect(l.store.selectedId == l.id["t2"])
    l.store.moveSelection(1)
    l.store.moveSelection(1)
    #expect(l.store.selectedId == l.id["t1"] && l.store.bookScroll?.id == .excerpt(l.id["t1"]!))
    #expect(l.store.activateSelection() && l.store.focusThought)
    l.store.escapeBook()
    #expect(l.store.selectedId == nil && l.store.openedBook != nil)
    l.store.escapeBook()
    while l.store.openedBook != nil || !l.store.loadedOnce { await Task.yield() }
    #expect(l.store.focusedBook == "tide")
  }

  @Test("从卡片分段也能直接打开一本书；切到卡片再回来是摘录列表")
  func fromCards() async {
    let l = await make()
    await l.store.setSegment(.cards)
    await l.store.openBook("tide")
    #expect(l.store.segment == .excerpts && l.store.excerpts.count == 2)
    await l.store.setSegment(.cards)
    #expect(l.store.openedBook == nil)
    await l.store.setSegment(.excerpts)
    #expect(l.store.listItems.count == 5)
  }

  @Test("目录里的「第一部」标在它下面的第一章前面；同级的后记不算它的")
  func parts() {
    let book = Book(id: 1, uid: "u", format: .epub, title: "t", author: "", fileName: "f", state: .reading, chapterCount: 4, charCount: 1, percent: 38.9, addedAt: 0)
    let chapters = (0..<4).map { BookChapter(id: Int64($0 + 10), bookId: 1, index: $0, title: "\($0)", charCount: 1, wordCount: 1) }
    let toc: [BookTocEntry] = [
      .init(id: 0, level: 0, title: "序", chapterId: 10), .init(id: 1, level: 0, title: "第一部", chapterId: 11, isPart: true),
      .init(id: 2, level: 1, title: "1", chapterId: 11), .init(id: 3, level: 2, title: "小节", chapterId: 11, anchor: "a"),
      .init(id: 4, level: 1, title: "2", chapterId: 12), .init(id: 5, level: 0, title: "后记", chapterId: 13),
    ]
    #expect(OpenedBook.parts(BookOutline(book: book, chapters: chapters, toc: toc)) == [1: "第一部", 2: "第一部"])
    var o = OpenedBook(uid: "u")
    o.parts = [1: "第一部", 2: "第一部"]
    o.chapters = [0, 2, 3].map { BookNotesChapter(index: $0, title: "", excerpts: []) }
    #expect((0..<3).map(o.partHeading(before:)) == [nil, "第一部", nil])
    #expect(OpenedBook.progress(of: book) == nil)
  }

  @Test("500 条摘录：分组和展开成行很快")
  func manyExcerpts() async {
    let svc = FakeNoteService()
    for i in 0..<500 { await svc.seedBookExcerpt("第 \(i) 句", chapter: i / 10, chapterTitle: "第 \(i / 10) 章", block: i % 10) }
    let store = NotesStore(service: svc)
    await store.reload()
    #expect(store.listItems.count == 1)
    await store.openListedBook("tide")
    #expect(store.openedBook?.chapters.count == 50 && store.openedBook?.items.count == 550)
  }
}
