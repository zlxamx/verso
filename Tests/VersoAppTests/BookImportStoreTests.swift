// 导入窗口：逐本解析、边解析边添加、重复怎么算、入库结果、失败留窗、取消。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct BookImportStoreTests {
  func url(_ name: String) -> URL { URL(filePath: "/tmp/verso-import/\(name)") }

  func until(_ what: String = "", _ cond: () async -> Bool) async {
    for _ in 0..<400 {
      if await cond() { return }
      try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("等不到：\(what)")
  }

  final class Finished { var list: [BookImportStore.Outcome] = [] }
  func make(_ s: FakeBookService) -> (BookImportStore, Finished) {
    let store = BookImportStore(service: s), done = Finished()
    store.onFinish = { done.list.append($0) }
    return (store, done)
  }

  @Test func parsesOneByOne() async {
    let s = FakeBookService(["a.epub": .book(title: "长夜行船", author: "顾南"), "b.epub": .bad("有 DRM 保护")], hold: ["b.epub"])
    let (store, _) = make(s)
    store.add([url("a.epub"), url("b.epub"), url("a.epub")])
    #expect(store.isOpen && store.rows.count == 2, "同一个文件只列一次")
    await until("第一本") { !store.rows[0].busy }
    #expect(store.rows[0].title == "长夜行船" && store.rows[0].detail == "顾南 · 3 章")
    #expect(store.rows[1].detail == "正在读取…" && store.parsing && !store.canImport, "没读完不能导入")
    store.add([url("c.pdf")])
    #expect(store.rows[2].detail == "等待读取")
    await s.release()
    await until("读完") { !store.parsing }
    #expect(store.rows[1].failed && store.rows[1].title == "b" && store.rows[1].detail == "有 DRM 保护")
    #expect(store.rows[2].detail == "只支持 EPUB 和 TXT。")
    #expect(store.importCount == 1 && store.canImport)
  }

  @Test func duplicatesAreSkippedUnlessKept() async {
    let old = makeBook(9, "潮汐表", .reading, percent: 38)
    let s = FakeBookService([
      "a.epub": .book(title: "潮汐表", author: "林舟", onShelf: old), "b.epub": .book(title: "Small Rooms", author: "E. Marlow"),
      "c.epub": .book(title: "small rooms", author: "e. marlow"), "d.txt": .book(title: "随笔", author: ""), "e.txt": .book(title: "随笔", author: "")
    ])
    let (store, done) = make(s)
    store.add([url("a.epub"), url("b.epub")])
    await until { !store.parsing }
    store.add([url("c.epub"), url("d.txt"), url("e.txt")])
    await until { !store.parsing }
    #expect(store.rows[0].detail == "书架上已经有这本，读到 38%")
    #expect(store.rows[2].detail == "和「b.epub」是同一本", "分两次添加的也认得")
    #expect(store.rows[4].duplicate == nil, "没写作者、只是书名相同，不算")
    #expect(store.importCount == 3)
    store.remove(store.rows[1].id)
    #expect(store.rows[1].duplicate == nil && store.importCount == 3, "前一本去掉了，后一本就不重复")
    store.setKeepBoth(store.rows[0].id, true)
    #expect(store.importCount == 4)
    store.confirm()
    await until { !store.isOpen }
    #expect(await s.imported.map(\.name) == ["a.epub", "c.epub", "d.txt", "e.txt"])
    #expect(await s.imported.map(\.keepBoth) == [true, false, false, false])
    #expect(done.list.count == 1 && done.list[0].added.count == 4)
    #expect(store.rows.isEmpty)
  }

  @Test func failureKeepsTheWindowOpen() async {
    let s = FakeBookService(["a.epub": .book(title: "a", author: ""), "b.epub": .book(title: "b", author: "")], failing: ["a.epub"])
    let (store, done) = make(s)
    store.add([url("a.epub"), url("b.epub")])
    await until { !store.parsing }
    store.confirm()
    #expect(!store.canImport && store.importing?.total == 2)
    await until { store.importing == nil }
    #expect(store.isOpen && store.rows.map(\.detail) == ["磁盘空间不够"], "进去了的不再列")
    #expect(done.list.isEmpty)
    store.cancel()
    #expect(!store.isOpen && done.list.map(\.added.count) == [1], "关窗时再说放进了几本")
  }

  @Test func addingAFailedFileAgainRetries() async {
    let (store, _) = make(FakeBookService(["a.epub": .bad("坏的"), "b.epub": .book(title: "b", author: "")]))
    store.add([url("a.epub"), url("b.epub")])
    await until { !store.parsing }
    store.add([url("a.epub"), url("b.epub")])
    #expect(store.rows.map(\.title) == ["b", "a"] && store.rows[1].busy, "坏的那本再读一次，好的不重复列")
    await until { !store.parsing }
    #expect(store.rows[1].failed)
  }

  @Test func toastAfterImport() {
    let app = AppStore(env: AppEnvironment())
    app.booksImported(.init(added: [makeBook(1, "长夜行船")]))
    #expect(app.toast?.message == "《长夜行船》已放进书架" && app.toast?.actionLabel == "开始读")
    app.booksImported(.init(added: [makeBook(1, "a"), makeBook(2, "b")]))
    #expect(app.toast?.message == "2 本书已放进书架" && app.toast?.actionLabel == nil, "没有订阅，会自己到书架")
    app.booksImported(.init(skipped: 1))
    #expect(app.toast?.message == "书架上已经有了，没有再加")
  }

  @Test func cancelWhileParsingImportsNothing() async {
    let s = FakeBookService(["a.epub": .book(title: "a", author: ""), "b.epub": .book(title: "b", author: "")], hold: ["a.epub"])
    let (store, done) = make(s)
    store.add([url("a.epub")])
    store.cancel()
    #expect(!store.isOpen && store.rows.isEmpty)
    // 马上再开一次，上一次的结果不会串进来
    store.add([url("b.epub")])
    await s.release()
    await until { !store.parsing }
    #expect(store.rows.map(\.title) == ["b"])
    #expect(done.list.isEmpty)
    #expect(await s.imported.isEmpty)
  }

  @Test func cancelWhileImportingKeepsWhatIsDone() async {
    let s = FakeBookService(["a.epub": .book(title: "a", author: ""), "b.epub": .book(title: "b", author: "")], hold: ["import:a.epub"])
    let (store, done) = make(s)
    store.add([url("a.epub"), url("b.epub")])
    await until { !store.parsing }
    store.confirm()
    store.add([url("c.epub")])
    store.remove(store.rows[1].id)
    #expect(store.rows.count == 2, "正在入库时不能改列表")
    await until("开始放第一本") { await s.isHolding }
    store.cancel()
    await s.release()
    await until { !store.isOpen }
    #expect(await s.imported.map(\.name) == ["a.epub"], "手上这本放完就停")
    #expect(done.list.map(\.added.count) == [1])
  }

  @Test func previewText() {
    func p(_ split: BookSplit, _ author: String = "") -> String {
      BookImportRow.describe(BookPreview(format: .txt, title: "t", author: author, chapterCount: 12, charCount: 1, split: split))
    }
    #expect(p(.toc, "顾南") == "顾南 · 12 章")
    #expect(p(.headings) == "按章节标题分成 12 章")
    #expect(p(.length) == "没有找到章节标题，已按长度分成 12 段")
    #expect(p(.files) == "没有目录，按文件分成 12 章")
  }
}
