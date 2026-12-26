// make smoke-reading：文末上一篇 / 下一篇跟着列表走；阅读位置停下就存，切走、去笔记、进速览、杀网页进程、退出前都不丢，
// 读到末尾和手动标为已读后清掉；关掉缩略图后列表不显示图片。

import AppKit
import VersoModels
import VersoStorage
import WebKit

enum SmokeReading {
  static func run(_ app: AppStore) async {
    guard let service = app.env.positions, let kit = app.env.kit else { return Smoke.fail("库没打开") }
    app.setUnreadOnly(false)
    guard let (feed, long) = await longArticle(app, kit.articles) else { return Smoke.fail("没有合适的长文") }
    app.select(.feed(feed))
    await Smoke.waitUntil { !app.list.loading && app.list.rows.count > 2 && app.list.rows[0].feedId == feed }
    await neighbors(app)
    await positions(app, service, id: long)
    await thumbnails(app)
    Smoke.exitIfFailed()
  }

  /// 源里至少 3 篇、第一页里有一篇 4000 字以上的
  private static func longArticle(_ app: AppStore, _ articles: any ArticleService) async -> (feed: Int64, id: Int64)? {
    for feed in app.tree.feeds {
      guard let page = try? await articles.list(ListQuery(scope: .feed(feed.id), unreadOnly: false)), page.items.count > 2 else { continue }
      for item in page.items.prefix(10) {
        if let a = try? await articles.get(item.id), a.wordCount > 4000 { return (feed.id, item.id) }
      }
    }
    return nil
  }

  private static func opened(_ app: AppStore, _ id: Int64) async {
    await Smoke.waitUntil { app.reader.article?.id == id && app.reader.loadingId == nil }
    try? await Task.sleep(for: .milliseconds(200))
  }

  private static func neighbors(_ app: AppStore) async {
    let bridge = app.reader.bridge
    let rows = Array(app.list.rows.prefix(3))
    func end() async -> String {
      await bridge.call("var e = document.getElementById('verso-end'); return e && !e.hidden ? e.textContent : ''") as? String ?? ""
    }
    app.list.select(rows[1].id)
    await opened(app, rows[1].id)
    let text = await end()
    Smoke.check(text.contains(rows[0].primaryTitle) && text.contains(rows[2].primaryTitle), "文末是上一行和下一行：\(text)")
    await bridge.call("document.querySelector('.verso-end-next').click()")
    await opened(app, rows[2].id)
    Smoke.check(app.reader.article?.id == rows[2].id && app.list.selectedId == rows[2].id, "点下一篇打开下一行")
    await bridge.call("document.querySelector('.verso-end-prev').click()")
    await opened(app, rows[1].id)
    Smoke.check(app.reader.article?.id == rows[1].id, "点上一篇回来")
    let scope = app.selection
    app.select(.all)
    await Smoke.waitUntil { !app.list.loading }
    try? await Task.sleep(for: .milliseconds(200))
    let gone = await end()
    Smoke.check(gone.isEmpty, "离开单个源后去掉")
    app.select(scope)
    await Smoke.waitUntil { !app.list.loading }
  }

  private static func positions(_ app: AppStore, _ service: LiveReadingProgressService, id: Int64) async {
    let reader = app.reader
    guard let other = app.list.rows.first(where: { $0.id != id })?.id else { return }
    func saved() async -> Double { ((try? await service.progress([id]))?[id])?.percent ?? 0 }
    /// 按正文长度的比例滚
    func scroll(_ part: Double) async {
      await reader.bridge.call(
        "window.dispatchEvent(new Event('wheel')); window.scrollBy(0, p * document.getElementById('verso-article').offsetHeight)", ["p": part])
    }
    func anchor() async -> (id: String, top: Double) {
      let a = await reader.bridge.call("return VersoReader.anchor()") as? [String: Any]
      return (a?["id"] as? String ?? "-", (a?["top"] as? NSNumber)?.doubleValue ?? .nan)
    }
    func same(_ a: (id: String, top: Double), _ b: (id: String, top: Double)) -> Bool { a.id == b.id && abs(a.top - b.top) < 4 }

    app.list.select(id)
    await opened(app, id)
    // 等自动抓全文（有的话）结束，正文不再换；再滚两次，让上方的图片先载入
    try? await Task.sleep(for: .milliseconds(800))
    await Smoke.waitUntil { !reader.fetchingFullText }
    await scroll(0.3)
    try? await Task.sleep(for: .milliseconds(1500))
    // 停到某一段中间，前后才好精确比较
    await reader.bridge.call("""
      var b = Array.from(document.querySelectorAll('[data-block-id]')).find(function (e) {
        var r = e.getBoundingClientRect()
        return r.top > 0 && r.height > 50
      })
      if (b) window.scrollBy(0, b.getBoundingClientRect().top + 20)
      """)
    try? await Task.sleep(for: .milliseconds(800))
    let before = await anchor()
    let p = await saved()
    Smoke.check(p > 15 && p < 80, String(format: "滚动停下后存了位置：%.0f%%", p))
    Smoke.check(app.list.rows.first { $0.id == id }?.progressText == ReadingProgress(percent: p).shownPercent.map { "读到 \($0)%" }, "列表里同步标出")

    app.list.select(other)
    await opened(app, other)
    app.list.select(id)
    await opened(app, id)
    try? await Task.sleep(for: .milliseconds(1000))
    let back = await anchor()
    Smoke.check(same(before, back), "切走再回来停在原处：\(before) → \(back)")

    if let pid = (reader.bridge.webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, pid > 0 {
      kill(pid, SIGKILL)
      try? await Task.sleep(for: .seconds(3))
      let recovered = await anchor()
      Smoke.check(same(before, recovered), "网页进程恢复后停在原处：\(recovered)")
    }

    // 滚完不等停稳：去笔记、进速览（正文栏马上拆掉）、退出，都要存上
    var last = await saved()
    let scope = app.selection
    let leave: [(String, () async -> Void)] = [
      ("去笔记", { app.select(.notes) }), ("进速览", { app.toggleSkim() }), ("退出", { await app.flushBeforeQuit() })
    ]
    for (name, action) in leave {
      await scroll(0.04)
      await Smoke.waitUntil { reader.hasUnsavedPosition }
      await action()
      if name != "退出" { try? await Task.sleep(for: .milliseconds(300)) }
      let now = await saved()
      Smoke.check(now > last, String(format: "滚完立刻%@也存上了：%.1f%% → %.1f%%", name, last, now))
      last = now
      app.skimMode = false
      app.select(scope)
      await Smoke.waitUntil { !app.list.loading }
      try? await Task.sleep(for: .milliseconds(500))
    }

    // 打开着的文章已读：第一次标为未读，第二次标为已读
    app.list.toggleRead(id)
    let unread = await saved()
    app.list.toggleRead(id)
    // 网页在作废之前刚好发出的上报（图片载入撑开正文时会有），不能把位置又存回去
    reader.bridge.onMessage?(.readingPosition(.init(articleId: id, end: false, percent: 40, blockHash: nil, blockOffset: 0)))
    await Smoke.waitUntil { !reader.hasUnsavedPosition }
    let read = await saved()
    Smoke.check(unread > 0 && read == 0, "手动标为已读后清掉（标为未读时还在）")

    await scroll(-0.04)
    try? await Task.sleep(for: .milliseconds(800))
    let again = await saved()
    // 底部的图片滚到跟前才载入，正文会再变长：滚到真的到底
    var ended = again
    for _ in 0..<6 where ended > 0 {
      await reader.bridge.call("window.scrollTo(0, document.documentElement.scrollHeight)")
      try? await Task.sleep(for: .milliseconds(800))
      ended = await saved()
    }
    Smoke.check(again > 0 && ended == 0, "接着滚又会存，读到末尾清掉")
  }

  private static func thumbnails(_ app: AppStore) async {
    app.select(.all)
    await Smoke.waitUntil { !app.list.loading && app.list.rows.contains { $0.thumbnailURL != nil } }
    Smoke.check(app.list.rows.contains { $0.thumbnailURL != nil }, "默认显示缩略图")
    app.updateSettings { $0.showThumbnails = false }
    await Smoke.waitUntil { !app.settings.showThumbnails }
    Smoke.check(app.list.rows.allSatisfy { $0.thumbnailURL == nil }, "关掉后列表没有缩略图")
    app.updateSettings { $0.showThumbnails = true }
    await Smoke.waitUntil { app.settings.showThumbnails }
  }
}
