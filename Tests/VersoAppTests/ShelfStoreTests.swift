// 书架：文案、筛选、「上次读到」、侧栏列哪几本、方向键、记住停在哪边、和订阅之间切换。

import Foundation
import SwiftUI
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct ShelfStoreTests {
  let shelf = ShelfStore(service: nil, defaults: nil)

  @Test func statusText() {
    #expect(ShelfText.status(makeBook(1, "a")) == "还没开始")
    #expect(ShelfText.status(makeBook(1, "a", percent: 40)) == "停在 40%", "暂时不读：位置还在，但不算在读")
    #expect(ShelfText.status(makeBook(1, "a", .finished, percent: 98)) == "读完")
    #expect(ShelfText.status(makeBook(1, "a", .reading, percent: 38.9)) == "读到 38%")
    #expect(ShelfText.status(makeBook(1, "a", .reading, percent: 99.9)) == "读到 99%", "没读完不显示 100%")
    #expect(ShelfText.status(makeBook(1, "a", .reading, percent: 0.4)) == "刚开始读")
    #expect(ShelfBookModel(makeBook(1, "潮汐表", .reading, percent: 38, author: "林舟")).accessibilityLabel == "潮汐表，林舟，读到 38%")
    #expect(ShelfBookModel(makeBook(1, "潮汐表")).accessibilityLabel == "潮汐表，还没开始", "没有作者时不留空")
  }

  @Test func filtersAndCounts() {
    shelf.apply([makeBook(1, "a", .reading), makeBook(2, "b"), makeBook(3, "c", .finished), makeBook(4, "d")])
    #expect(shelf.counts == [.all: 4, .reading: 1, .unread: 2, .finished: 1])
    #expect(shelf.visible.map(\.id) == [1, 2, 3, 4])
    shelf.filter = .unread
    #expect(shelf.visible.map(\.id) == [2, 4])
    shelf.apply([makeBook(1, "a", .reading), makeBook(2, "b", .reading), makeBook(4, "d")])
    #expect(shelf.visible.map(\.id) == [4], "书变了，筛选还在")
  }

  @Test func resumeIsTheLastReadBookInProgress() {
    shelf.apply([makeBook(1, "a", .finished, read: 9), makeBook(2, "潮汐表", .reading, percent: 38, chapter: "退潮之后", read: 5), makeBook(3, "c", .reading, read: 1)])
    #expect(shelf.resume?.id == 2)
    #expect(shelf.resume?.detail == "退潮之后 · 本章还有约 7 分钟")
    #expect(shelf.resume?.fraction == 0.38)
    shelf.apply([makeBook(1, "a", .reading, read: 9)])
    #expect(shelf.resume?.detail == "从头开始", "从头开始读之后没有位置")
    shelf.apply([makeBook(1, "a", .reading), makeBook(2, "b")])
    #expect(shelf.resume == nil, "只是手动改成在读，没打开过")
  }

  @Test func sidebarListsBooksInProgress() {
    let rows = ShelfStore.sidebarRows([makeBook(1, "a", .reading, percent: 38), makeBook(2, "b"), makeBook(3, "c", .reading, percent: 0.5), makeBook(4, "d", .finished)])
    #expect(rows.map(\.id) == [1, 3])
    #expect(rows.map(\.percent) == ["38%", "0%"])
    let first = ShelfStore.sidebarRows([makeBook(1, "a", added: 1), makeBook(2, "b", added: 5), makeBook(3, "c", .finished, added: 9)])
    #expect(first.map(\.id) == [2] && first[0].percent == nil, "还没有在读的：列刚放进来的那本，不写百分比")
    #expect(ShelfStore.sidebarRows([makeBook(1, "a", .finished)]).isEmpty)
  }

  // MARK: 网格

  @Test func columnsFillTheWidth() {
    let wide = ShelfGrid(width: 1104, resume: nil, books: [])
    #expect(wide.columns == 6 && wide.gap == 43, "设计稿 1440 宽的样子")
    #expect(ShelfGrid(width: 664, resume: nil, books: []).columns == 4, "最窄的窗口")
    #expect(ShelfGrid(width: 100, resume: nil, books: []).columns == 1)
  }

  @Test func arrowKeys() {
    // 3 列：上次读到 + [1 2 3] [4 5 6] [7]
    let g = ShelfGrid(width: 492, resume: 2, books: [1, 2, 3, 4, 5, 6, 7])
    #expect(g.columns == 3)
    #expect(g.move(from: nil, .down) == .resume(2), "第一次按落在最上面")
    #expect(g.move(from: .book(99), .left) == .resume(2), "那本已经不在了")
    #expect(g.move(from: .resume(2), .down) == .book(1))
    #expect(g.move(from: .resume(2), .up) == .resume(2))
    #expect(g.move(from: .book(3), .right) == .book(4), "接到下一行")
    #expect(g.move(from: .book(1), .left) == .resume(2))
    #expect(g.move(from: .book(2), .up) == .resume(2))
    #expect(g.move(from: .book(5), .up) == .book(2))
    #expect(g.move(from: .book(2), .down) == .book(5))
    #expect(g.move(from: .book(6), .down) == .book(7), "下一行没那么长")
    #expect(g.move(from: .book(7), .down) == .book(7))
    #expect(g.move(from: .book(7), .right) == .book(7))
    let bare = ShelfGrid(width: 492, resume: nil, books: [1])
    #expect(bare.move(from: nil, .up) == .book(1))
    #expect(bare.move(from: .book(1), .up) == .book(1))
    #expect(ShelfGrid(width: 492, resume: nil, books: []).move(from: nil, .down) == nil)
    #expect(ShelfGrid(width: 492, resume: 2, books: []).move(from: .resume(2), .down) == .resume(2))
  }

  // MARK: 和订阅之间

  @Test func remembersTheSide() {
    let suite = "shelf-tests-\(UUID().uuidString)"
    let d = UserDefaults(suiteName: suite)!
    defer { d.removePersistentDomain(forName: suite) }
    let s = ShelfStore(service: nil, defaults: d)
    #expect(!s.startsOnShelf, "第一次还是订阅")
    s.rememberSide(.shelf)
    #expect(ShelfStore(service: nil, defaults: d).startsOnShelf)
    s.rememberSide(.notes)
    #expect(s.startsOnShelf, "去看笔记不算换边")
    s.rememberSide(.unread)
    #expect(!s.startsOnShelf)
  }

  @Test func switchingKeepsTheFeedScope() {
    let app = AppStore(env: AppEnvironment())
    app.select(.starred)
    app.showShelf()
    #expect(app.selection == .shelf && app.selection.scope == nil)
    #expect(app.lastArticleScope == .starred)
    app.reader.open(1)
    app.focus.enter()
    #expect(!app.focus.isActive, "书架上没有正文可以专注")
    app.select(.notes)
    app.showSubscriptions()
    #expect(app.selection == .starred)
  }

  @Test func noWelcomeBeforeEverythingIsLoaded() {
    let app = AppStore(env: AppEnvironment())
    app.shelf.apply([])
    #expect(!app.treeLoaded && !app.showsWelcome && app.showsSidebar && app.showsSubscriptions, "订阅还没读出来：先照平时的样子")
  }

  @Test func dropAcceptsBooksOnly() {
    func u(_ n: String) -> URL { URL(filePath: "/tmp/\(n)") }
    #expect(BookImportStore.acceptsDrop([u("a.EPUB")]))
    #expect(BookImportStore.acceptsDrop([u("a.pdf"), u("b.txt")]), "混着别的也收，在窗口里说明")
    #expect(!BookImportStore.acceptsDrop([u("feeds.opml"), u("a.png")]))
    #expect(!BookImportStore.acceptsDrop([]))
  }
}
