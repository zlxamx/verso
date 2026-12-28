// 正文查找的状态：没有命中、换了文章时，网页里的查找也要停掉，迟到的结果不算。

import Testing

@testable import VersoApp

@MainActor
struct FindStoreTests {
  private final class Page: FindPage {
    var asked: [String] = []
    var total = 3
    var held = false
    var waiting: CheckedContinuation<Void, Never>?
    func find(_ text: String, words: Bool, jump: String?) async -> ReaderBridge.FindResult? {
      asked.append(text)
      let n = text.isEmpty ? 0 : total
      if held, !text.isEmpty { await withCheckedContinuation { waiting = $0 } }
      return .init(at: min(n, 1), total: n)
    }
    func findStep(_ delta: Int) async -> ReaderBridge.FindResult? { .init(at: 2, total: total) }
  }
  private let page = Page()
  private let find: FindStore

  init() {
    let p = page
    find = FindStore { p }
  }

  private func wait(_ cond: () -> Bool) async throws {
    for _ in 0..<400 where !cond() { try await Task.sleep(for: .milliseconds(5)) }
    #expect(cond())
  }

  @Test func noHitsStopsThePage() async throws {
    page.total = 0
    await find.show("lovelace")
    #expect(!find.isOpen)
    try await wait { page.asked == ["lovelace", ""] }
  }

  @Test func lateResultDoesNotReopen() async throws {
    page.held = true
    let show = Task { await find.show("a") }
    try await wait { page.waiting != nil }
    // 换到别的文章
    find.close()
    page.waiting?.resume()
    await show.value
    #expect(!find.isOpen && find.result.total == 0)
    try await wait { page.asked == ["a", ""] }
  }

  @Test func showThenClose() async throws {
    await find.show("a")
    #expect(find.isOpen && find.result == .init(at: 1, total: 3))
    find.close()
    try await wait { page.asked == ["a", ""] }
    // 没在找：换文章不用再打扰网页
    find.close()
    try await Task.sleep(for: .milliseconds(20))
    #expect(page.asked.count == 2)
  }
}
