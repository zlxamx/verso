// 整理订阅：分组、排序、逐个退订；计数在库里核对。
import Foundation
import Testing
import VersoModels
@testable import VersoApp
import VersoStorage

@MainActor
@Suite("整理订阅")
struct FeedReviewTests {
  private let day: EpochMillis = 86_400_000
  private var now: EpochMillis { 100 * day }

  private func feed(_ id: Int64, url: String? = nil) -> Feed {
    Feed(
      id: id, folderId: nil, title: "F\(id)", feedUrl: url ?? "https://f\(id).test/rss", siteUrl: nil, iconUrl: nil, alwaysFullText: false,
      lastFetchedAt: nil, lastError: nil, unread: 0)
  }
  private func stat(_ arrived: Int, _ opened: Int = 0, last: EpochMillis? = nil, starred: Int = 0, added: EpochMillis = 0) -> FeedReview {
    FeedReview(total: arrived, arrived: arrived, opened: opened, lastOpenedAt: last, starred: starred, excerpts: 0, addedAt: added)
  }

  @Test("从没打开过的在最前、发得多的先列；刚订阅的、没新文章的、加过星标的不算；存下的网页不列")
  func groups() {
    let feeds = [feed(1), feed(2), feed(3), feed(4), feed(5), feed(6), feed(7, url: SavedPages.feedUrl)]
    let rows = FeedReviewStore.rows(
      feeds, [1: stat(5, 3, last: now - day), 2: stat(9), 3: stat(4, added: now - day), 4: stat(30), 5: stat(0), 6: stat(8, starred: 1)], since: now - 60 * day, now: now)
    #expect(rows.map(\.id) == [4, 2, 6, 1, 3, 5])
    #expect(rows.map(\.group) == [.neverOpened, .neverOpened, .read, .read, .tooEarly, .tooEarly])
    #expect(rows[3].detail == "新文章 5 篇 · 打开 3 篇 · 上次打开 1 天前")
  }

  @Test("退订选中的；中途失败就停，已退的算数")
  func unsubscribe() async {
    var removed: [Int64] = []
    let store = FeedReviewStore(firstOpen: { 0 }, load: { _ in [1: stat(1), 2: stat(2), 3: stat(3)] }, remove: { id throws(VersoError) in
      if id == 1 { throw VersoError(.internal, "坏了") }
      removed.append(id)
    })
    store.refresh([feed(1), feed(2), feed(3)], now: now)
    store.toggleAll(in: .neverOpened)
    #expect(store.selected == [1, 2, 3])
    #expect(await store.unsubscribeSelected() == 2)
    #expect(removed == [3, 2])
    #expect(store.rows.map(\.id) == [1] && store.selected == [1] && store.error == "坏了")
  }

  @Test("阅读记录不满 60 天：从有记录那天算起；不到两周时谁都不算没打开过")
  func shortRecords() {
    var asked: [EpochMillis] = []
    func store(_ first: EpochMillis?) -> FeedReviewStore {
      let s = FeedReviewStore(firstOpen: { first }, load: { since in asked.append(since); return [1: stat(5)] }, remove: { _ in })
      s.refresh([feed(1)], now: now)
      return s
    }
    let enough = store(now - 90 * day), short = store(now - 20 * day), recent = store(now - 5 * day), none = store(nil)
    #expect(asked == [now - 60 * day, now - 20 * day, now - 5 * day, now])
    #expect([enough, short, recent, none].map(\.recordsShort) == [false, true, true, true])
    #expect([enough, short, recent, none].map { $0.rows[0].group } == [.neverOpened, .neverOpened, .tooEarly, .tooEarly])
  }
}
