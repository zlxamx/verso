// N1-01：笔记与卡片库存储层（设计方案 §2、§5、§6）——迁移 v4、摘录快照、事务回滚、标题规则、双链、搜索。
import Foundation
import GRDB
import Testing
import VersoModels
@testable import VersoStorage

/// 每次取时间加 1 秒，保证「按更新时间倒序」可断言
final class StepClock: VersoClock, @unchecked Sendable {
  private let lock = NSLock()
  private var t: EpochMillis = 1_800_000_000_000
  func now() -> EpochMillis { lock.withLock { t += 1_000; return t } }
}

private struct Env {
  let db: LibraryDatabase
  let notes: LiveNoteService
  let feed: Int64
  let articles: [Int64]

  init(articleCount: Int = 3) async throws {
    db = try LibraryDatabase.inMemory()
    notes = LiveNoteService(db, clock: StepClock())
    feed = try seedFeed(db, url: "https://notes.test/rss", count: articleCount)
    articles = try await db.writer.read { try Int64.fetchAll($0, sql: "SELECT id FROM articles ORDER BY id") }
  }

  func excerpt(_ quote: String, note: String = "", article: Int = 0) async throws -> Excerpt {
    try await notes.createExcerpt(NewExcerpt(articleId: articles[article], anchor: ExcerptAnchor(quoteText: quote), note: note))
  }

  func card(_ title: String, _ body: String = "", excerpt: Int64? = nil) async throws -> Card {
    try await notes.createCard(title: title, body: body, excerptId: excerpt)
  }

  func count(_ table: String) async throws -> Int {
    try await db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(table)") ?? 0 }
  }
}

private func expectError(_ code: ErrorCode, _ body: () async throws -> Void) async {
  do {
    try await body()
    Issue.record("应当抛出 \(code.rawValue)")
  } catch let e as VersoError {
    #expect(e.code == code, "\(e.message) \(e.detail ?? "")")
  } catch {
    Issue.record("不是 VersoError：\(error)")
  }
}

private func titles(_ hits: [NoteSearchHit]) -> [String] {
  hits.map {
    switch $0 {
    case .card(let c): c.title
    case .excerpt(let e): e.anchor.quoteText
    }
  }
}

@Suite("笔记与卡片库")
struct NoteServiceTests {
  // MARK: - 验收 1：迁移

  @Test("N1-01：v3 老库升级到 v4 只新增表和索引，已有表结构与数据不变")
  func upgradeFromV3() throws {
    let path = StoragePaths.tempDB()
    defer { try? FileManager.default.removeItem(atPath: path) }
    do {
      let q = try DatabaseQueue(path: path)
      try q.write { db in
        for (i, sql) in Migrations.all.prefix(3).enumerated() {
          try db.execute(sql: sql)
          try db.execute(sql: "PRAGMA user_version = \(i + 1)")
        }
        try db.execute(sql: "INSERT INTO feeds (id, title, feed_url, created_at) VALUES (1, 'F', 'https://a.test/rss', 0)")
        try db.execute(sql: "INSERT INTO articles (id, feed_id, guid, title, published_at, fetched_at) VALUES (1, 1, 'g', 'T', 0, 0)")
      }
    }
    let before = try schema(try LibraryDatabase.openReadOnly(path: path))
    let db = try LibraryDatabase.open(path: path)
    #expect(try db.userVersion() == Migrations.all.count)
    let after = try schema(db)
    #expect(after.filter { !MigrationTests.v4Objects.union(MigrationTests.v7Objects).union(MigrationTests.v8Objects).contains($0.name) } == before)
    #expect(Set(after.map(\.name)).subtracting(before.map(\.name)) == MigrationTests.v4Objects.union(MigrationTests.v7Objects).union(MigrationTests.v8Objects))
    #expect(try db.writer.read { try String.fetchOne($0, sql: "SELECT title FROM articles WHERE id = 1") } == "T")
  }

  @Test("N7-04：v5 老库升级到 v6：摘录加 quote_side，只有译文的旧摘录记为译文侧，其余为原文侧")
  func upgradeFromV5BackfillsQuoteSide() throws {
    let path = StoragePaths.tempDB()
    defer { try? FileManager.default.removeItem(atPath: path) }
    do {
      let q = try DatabaseQueue(path: path)
      try q.write { db in
        for (i, sql) in Migrations.all.prefix(5).enumerated() {
          try db.execute(sql: sql)
          try db.execute(sql: "PRAGMA user_version = \(i + 1)")
        }
        try db.execute(
          sql: """
            INSERT INTO excerpts (id, source_title, feed_title, quote_text, quote_translated, created_at, updated_at) VALUES
              (1, 'T', 'F', 'Hello', '你好', 0, 0), (2, 'T', 'F', '', '只有译文', 0, 0)
            """)
      }
    }
    let db = try LibraryDatabase.open(path: path)
    #expect(try db.userVersion() == Migrations.all.count)
    let sides = try db.writer.read { try String.fetchAll($0, sql: "SELECT quote_side FROM excerpts ORDER BY id") }
    #expect(sides == ["original", "translation"])
  }

  @Test("N7-04：划在哪一侧随摘录存取；没有原文文字的一定是译文侧，划译文却没有译文的按原文")
  func quoteSideRoundTrip() async throws {
    let env = try await Env()
    let a = env.articles[0]
    let zh = try await env.notes.createExcerpt(
      NewExcerpt(articleId: a, anchor: ExcerptAnchor(quoteText: "Whole paragraph.", side: .translation), quoteTranslated: "整段里的几个字"))
    #expect(try await env.notes.excerpt(zh.id).anchor.side == .translation)
    let en = try await env.notes.createExcerpt(NewExcerpt(articleId: a, anchor: ExcerptAnchor(quoteText: "Plain"), quoteTranslated: "普通"))
    #expect(en.anchor.side == .original)
    let onlyZh = try await env.notes.createExcerpt(NewExcerpt(articleId: a, anchor: ExcerptAnchor(quoteText: ""), quoteTranslated: "只有译文"))
    #expect(onlyZh.anchor.side == .translation)
    let noZh = try await env.notes.createExcerpt(NewExcerpt(articleId: a, anchor: ExcerptAnchor(quoteText: "No zh", side: .translation)))
    #expect(noZh.anchor.side == .original)
  }

  @Test("手动关联两张卡片独立于正文，编辑正文时不丢失，解除关联后移除")
  func manualCardLinksSurviveBodySaveAndUnlink() async throws {
    let env = try await Env()
    let a = try await env.notes.createCard(title: "甲", body: "纯正文", excerptId: nil)
    let b = try await env.notes.createCard(title: "乙", body: "另一张", excerptId: nil)
    try await env.notes.linkCards(from: a.id, to: b.id)
    _ = try await env.notes.saveCard(a.id, title: "甲", body: "修改后的纯正文")
    let detailA = try await env.notes.card(a.id)
    #expect(detailA.links.map(\.id) == [b.id])
    #expect(detailA.manualLinks.map(\.id) == [b.id])
    let detailB = try await env.notes.card(b.id)
    #expect(detailB.backlinks.map(\.sourceCardId) == [a.id])
    try await env.notes.unlinkCards(from: a.id, to: b.id)
    let after = try await env.notes.card(a.id)
    #expect(after.links.isEmpty)
    #expect(after.manualLinks.isEmpty)
  }

  // MARK: - 验收 2：快照

  @Test("N1-01：删除文章、删除订阅源后，摘录仍在，来源快照完整，article_id 为空")
  func excerptSurvivesDeletion() async throws {
    let env = try await Env(articleCount: 2)
    let first = try await env.excerpt("第一篇里的一句话")
    let second = try await env.excerpt("第二篇里的一句话", article: 1)
    #expect(first.sourceTitle == "Article 1")
    #expect(first.sourceUrl == "https://notes.test/rss/p/1")
    #expect(first.feedTitle == "https://notes.test/rss")
    #expect(first.articleId == env.articles[0])

    try await env.db.writer.write { try $0.execute(sql: "DELETE FROM articles WHERE id = ?", arguments: [env.articles[0]]) }
    let a = try await env.notes.excerpt(first.id)
    #expect(a.articleId == nil)
    #expect(a.sourceTitle == "Article 1" && a.sourceUrl == "https://notes.test/rss/p/1" && a.feedTitle == "https://notes.test/rss")
    #expect(try await env.notes.excerpt(second.id).articleId == env.articles[1])

    try FeedRepository(env.db).delete(env.feed)
    let b = try await env.notes.excerpt(second.id)
    #expect(b.articleId == nil)
    #expect(b.sourceTitle == "Article 2" && b.sourceUrl == "https://notes.test/rss/p/2" && b.feedTitle == "https://notes.test/rss")
    #expect(try await env.notes.totals() == NoteTotals(cards: 0, excerpts: 2))
  }

  @Test("建摘录：原文和译文都为空、文章不存在 → VALIDATION；只划在译文上可以保存")
  func excerptValidation() async throws {
    let env = try await Env()
    await expectError(.validation) { _ = try await env.excerpt("   ") }
    await expectError(.validation) {
      _ = try await env.notes.createExcerpt(NewExcerpt(articleId: 999_999, anchor: ExcerptAnchor(quoteText: "x")))
    }
    let zh = try await env.notes.createExcerpt(
      NewExcerpt(articleId: env.articles[0], anchor: ExcerptAnchor(quoteText: "", startBlockHash: "h1", endBlockHash: "h1"), quoteTranslated: "译文"))
    #expect(zh.quoteTranslated == "译文" && zh.anchor.quoteText.isEmpty && zh.anchor.startOffset == nil)
    #expect(zh.color == .yellow && zh.status == .inbox)
    #expect(try await env.count("excerpts") == 1)
  }

  @Test("锚点、颜色、想法、状态读写；按文章按创建时间列出")
  func excerptRoundTrip() async throws {
    let env = try await Env()
    let anchor = ExcerptAnchor(
      quoteText: "跨段的选区", prefixText: "前文", suffixText: "后文", startBlockHash: "aaa", startOffset: 3, endBlockHash: "bbb", endOffset: 7)
    let e = try await env.notes.createExcerpt(NewExcerpt(articleId: env.articles[0], anchor: anchor, note: "想法"))
    #expect(e.anchor == anchor && e.note == "想法")
    let changed = try await env.notes.updateExcerpt(e.id, ExcerptPatch(note: "新想法", color: .pink, status: .archived))
    #expect(changed.note == "新想法" && changed.color == .pink && changed.status == .archived && changed.updatedAt > e.updatedAt)
    let later = try await env.excerpt("同一篇第二条")
    _ = try await env.excerpt("另一篇", article: 1)
    #expect(try await env.notes.excerpts(forArticle: env.articles[0]).map(\.id) == [e.id, later.id])
    try await env.notes.deleteExcerpt(e.id)
    #expect(try await env.notes.excerpts(forArticle: env.articles[0]).map(\.id) == [later.id])
  }

  // MARK: - 验收 3：事务

  @Test("N1-01：「写成卡片」建摘录 + 建卡片 + 关联在一个事务里")
  func writeCardTransaction() async throws {
    let env = try await Env()
    let detail = try await env.notes.writeCard(
      from: NewExcerpt(articleId: env.articles[0], anchor: ExcerptAnchor(quoteText: "复利是世界第八大奇迹")), title: "复利", body: "长期主义")
    #expect(detail.card.title == "复利" && detail.card.body == "长期主义")
    #expect(detail.excerpts.map(\.anchor.quoteText) == ["复利是世界第八大奇迹"])
    #expect(detail.excerpts.first?.status == .archived)
    #expect(detail.excerpts.first?.cards == [CardRef(id: detail.card.id, title: "复利")])
    #expect(try await env.notes.totals() == NoteTotals(cards: 1, excerpts: 1))
  }

  @Test("N1-01：写成卡片中途出错（标题撞名、关联那一步失败）全部回滚")
  func writeCardRollback() async throws {
    let env = try await Env()
    _ = try await env.card("已有")
    let input = NewExcerpt(articleId: env.articles[0], anchor: ExcerptAnchor(quoteText: "一句话"))
    // 摘录先写进去，再发现撞名：摘录也要撤掉
    await expectError(.duplicate) { _ = try await env.notes.writeCard(from: input, title: "已有", body: "") }
    #expect(try await env.count("excerpts") == 0)

    // 最后一步（关联）失败：前面的摘录和卡片都要撤掉
    try await env.db.writer.write {
      try $0.execute(sql: "CREATE TEMP TRIGGER boom BEFORE INSERT ON card_excerpts BEGIN SELECT RAISE(ABORT, 'boom'); END")
    }
    await expectError(.internal) { _ = try await env.notes.writeCard(from: input, title: "新卡", body: "") }
    #expect(try await env.count("excerpts") == 0)
    #expect(try await env.count("cards") == 1)
    #expect(try await env.notes.cardId(titled: "新卡") == nil)

    // 新建卡片时挂的摘录不存在：卡片也不留
    await expectError(.validation) { _ = try await env.card("孤卡", excerpt: 424_242) }
    #expect(try await env.count("cards") == 1)
  }

  // MARK: - N6-02：已有摘录写成卡片 = 搬家

  @Test("N6-02：已有摘录写成卡片：建卡片、挂上、标为已整理、清空想法，一个事务")
  func writeCardFromExcerptMovesThought() async throws {
    let env = try await Env()
    let e = try await env.excerpt("复利是世界第八大奇迹", note: "长期主义的底层")
    let card = try await env.notes.writeCard(fromExcerpt: e.id, title: "复利", body: "长期主义的底层")
    #expect(card.title == "复利" && card.body == "长期主义的底层")
    let after = try await env.notes.excerpt(e.id)
    #expect(after.note == "")
    #expect(after.status == .archived)
    #expect(after.cards == [CardRef(id: card.id, title: "复利")])
    #expect(after.updatedAt > e.updatedAt)
    let detail = try await env.notes.card(card.id)
    #expect(detail.excerpts.map(\.id) == [e.id])
    #expect(try await env.notes.totals() == NoteTotals(cards: 1, excerpts: 1))
    // 想法搬进了卡片：按想法搜摘录搜不到了，搜卡片能搜到
    #expect(titles(try await env.notes.search(.excerpts, "底层")).isEmpty)
    #expect(titles(try await env.notes.search(.cards, "底层")) == ["复利"])
  }

  @Test("N6-02：想法为空照常写成卡片；已整理的摘录也能写成卡片")
  func writeCardFromExcerptWithoutThought() async throws {
    let env = try await Env()
    let e = try await env.excerpt("一句话")
    _ = try await env.notes.updateExcerpt(e.id, ExcerptPatch(status: .archived))
    let card = try await env.notes.writeCard(fromExcerpt: e.id, title: "  一句  ", body: "")
    #expect(card.title == "一句")
    let after = try await env.notes.excerpt(e.id)
    #expect(after.note == "" && after.status == .archived && after.cards.map(\.id) == [card.id])
  }

  @Test("N6-02：撞名、摘录不存在、关联那一步失败都整体回滚：想法、状态、卡片都不变")
  func writeCardFromExcerptRollback() async throws {
    let env = try await Env()
    _ = try await env.card("已有")
    let e = try await env.excerpt("一句话", note: "我的想法")
    await expectError(.duplicate) { _ = try await env.notes.writeCard(fromExcerpt: e.id, title: "已有", body: "我的想法") }
    await expectError(.validation) { _ = try await env.notes.writeCard(fromExcerpt: e.id, title: "  ", body: "") }
    await expectError(.validation) { _ = try await env.notes.writeCard(fromExcerpt: 424_242, title: "孤卡", body: "") }
    try await env.db.writer.write {
      try $0.execute(sql: "CREATE TEMP TRIGGER boom BEFORE INSERT ON card_excerpts BEGIN SELECT RAISE(ABORT, 'boom'); END")
    }
    await expectError(.internal) { _ = try await env.notes.writeCard(fromExcerpt: e.id, title: "新卡", body: "我的想法") }
    let after = try await env.notes.excerpt(e.id)
    #expect(after.note == "我的想法" && after.status == .inbox && after.cards.isEmpty)
    #expect(try await env.count("cards") == 1)
    #expect(try await env.count("card_excerpts") == 0)
  }

  // MARK: - 验收 4：标题规则

  @Test("N1-01：同名卡片（含大小写不同、首尾空白）建不出来；标题含 [ 或 ]、为空被拒绝")
  func titleRules() async throws {
    let env = try await Env()
    let swift = try await env.card("  Swift  ")
    #expect(swift.title == "Swift")
    await expectError(.duplicate) { _ = try await env.card("swift") }
    await expectError(.duplicate) { _ = try await env.card(" SWIFT ") }
    await expectError(.validation) { _ = try await env.card("a[b") }
    await expectError(.validation) { _ = try await env.card("a]b") }
    await expectError(.validation) { _ = try await env.card(" \n ") }
    #expect(try await env.notes.cardId(titled: " sWiFt ") == swift.id)

    // 改名撞到别的卡片也不行；只改自己的大小写可以
    let other = try await env.card("Rust")
    await expectError(.duplicate) { _ = try await env.notes.saveCard(other.id, title: "SWIFT", body: "") }
    await expectError(.validation) { _ = try await env.notes.saveCard(other.id, title: "[[x]]", body: "") }
    #expect(try await env.notes.saveCard(swift.id, title: "SWIFT", body: "").title == "SWIFT")
    #expect(try await env.count("cards") == 2)
  }

  // MARK: - 双链

  @Test("[[标题]] 解析：去首尾空白，空的和含方括号的不算")
  func parseLinks() {
    #expect(NoteRepository.linkTitles(in: "见 [[ A ]]、[[b]]、[[]]、[[  ]]、[[x[y]]、[[中文 标题]]") == ["A", "b", "中文 标题"])
    #expect(NoteRepository.foldASCII("AbÄ中") == "abÄ中")
    #expect(NoteRepository.escapeLike(#"a%b_c\d"#) == #"a\%b\_c\\d"#)
  }

  @Test("保存卡片重写出链，解析不到的不存；反链带句子片段，自己链自己不算反链")
  func linksAndBacklinks() async throws {
    let env = try await Env()
    let b = try await env.card("B")
    let c = try await env.card("c")
    let a = try await env.card("A", "开头一句。这里提到 [[ b ]] 和 [[C]]！还有 [[不存在]] 与 [[A]]")
    let detailA = try await env.notes.card(a.id)
    #expect(Set(detailA.links.map(\.id)) == [a.id, b.id, c.id])
    let detailB = try await env.notes.card(b.id)
    #expect(detailB.backlinks.map(\.sourceCardId) == [a.id])
    #expect(detailB.backlinks.first?.snippet == "这里提到 [[ b ]] 和 [[C]]！")
    #expect(detailA.backlinks.isEmpty)

    // 再保存：去掉 [[C]]，C 的反链随之消失
    _ = try await env.notes.saveCard(a.id, title: "A", body: "只剩 [[B]]")
    #expect(try await env.notes.card(c.id).backlinks.isEmpty)
    #expect(try await env.notes.card(a.id).links.map(\.id) == [b.id])
    let summaries = try await env.notes.cards()
    #expect(summaries.first(where: { $0.id == b.id })?.linkCount == 1)
    #expect(summaries.first(where: { $0.id == c.id })?.linkCount == 0)
  }

  @Test("改名：所有引用处的 [[旧标题]]（含大小写不同、带空白的写法）都换成新标题，反链不丢，不相关的卡片不动")
  func renameSyncsReferences() async throws {
    let env = try await Env()
    let target = try await env.card("Old Name")
    let a = try await env.card("A", "[[Old Name]] 与 [[old name]] 与 [[ OLD NAME ]]，以及 [[Other]]")
    let b = try await env.card("B", "引用：[[old NAME]]")
    let untouched = try await env.card("C", "没有链接")
    _ = try await env.card("Other")
    let beforeB = try await env.notes.card(b.id).card.updatedAt

    let renamed = try await env.notes.saveCard(target.id, title: "  新名字 ", body: "正文")
    #expect(renamed.title == "新名字")
    let afterA = try await env.notes.card(a.id).card
    #expect(afterA.body == "[[新名字]] 与 [[新名字]] 与 [[新名字]]，以及 [[Other]]")
    let afterB = try await env.notes.card(b.id).card
    #expect(afterB.body == "引用：[[新名字]]")
    #expect(afterB.updatedAt > beforeB)
    #expect(try await env.notes.card(untouched.id).card == untouched)
    #expect(Set(try await env.notes.card(target.id).backlinks.map(\.sourceCardId)) == [a.id, b.id])
    // A 的其他出链不受影响
    #expect(try await env.notes.card(a.id).links.map(\.title).sorted() == ["Other", "新名字"])
  }

  @Test("悬空链接：先写 [[还没有的卡]]，建卡或改名成这个标题后反链立刻出现")
  func danglingBecomesLive() async throws {
    let env = try await Env()
    let a = try await env.card("A", "以后要写 [[还没有的卡]] 和 [[later]]")
    #expect(try await env.notes.card(a.id).links.isEmpty)
    let created = try await env.card("还没有的卡")
    #expect(try await env.notes.card(created.id).backlinks.map(\.sourceCardId) == [a.id])
    let renamed = try await env.card("草稿")
    _ = try await env.notes.saveCard(renamed.id, title: "Later", body: "")
    #expect(try await env.notes.card(renamed.id).backlinks.map(\.sourceCardId) == [a.id])
    #expect(try await env.notes.card(a.id).card.body == "以后要写 [[还没有的卡]] 和 [[later]]")
  }

  @Test("删卡片：引用它的卡片正文不变、链接变悬空；挂在它下面的摘录保留；重建同名卡片后链接恢复")
  func deleteCardKeepsReferences() async throws {
    let env = try await Env()
    let e = try await env.excerpt("一条摘录")
    let b = try await env.card("B", "", excerpt: e.id)
    let a = try await env.card("A", "指向 [[B]]")
    try await env.notes.deleteCard(b.id)
    let detailA = try await env.notes.card(a.id)
    #expect(detailA.card == a)
    #expect(detailA.links.isEmpty)
    let kept = try await env.notes.excerpt(e.id)
    #expect(kept.cards.isEmpty && kept.status == .archived)
    let again = try await env.card("b")
    #expect(try await env.notes.card(again.id).backlinks.map(\.sourceCardId) == [a.id])
  }

  // MARK: - N2-03 验收（§6）

  @Test("N2-03：改名后所有引用处的 [[旧标题]]（含大小写不同）都变成新标题，反链不丢，预览里仍解析到这张卡片")
  func n203RenameKeepsLinks() async throws {
    let env = try await Env()
    let target = try await env.card("Spaced Repetition")
    let a = try await env.card("A", "先看 [[Spaced Repetition]]，再看 [[spaced repetition]]。")
    let b = try await env.card("B", "[[SPACED REPETITION]]")
    _ = try await env.notes.saveCard(target.id, title: "间隔重复", body: "")
    for id in [a.id, b.id] {
      let d = try await env.notes.card(id)
      #expect(!d.card.body.localizedCaseInsensitiveContains("spaced"))
      #expect(d.links == [CardRef(id: target.id, title: "间隔重复")])
      #expect(CardLinkSyntax.previewInline(d.card.body, links: d.links).contains("(verso-card://\(target.id))"))
    }
    #expect(try await env.notes.card(a.id).card.body == "先看 [[间隔重复]]，再看 [[间隔重复]]。")
    #expect(Set(try await env.notes.card(target.id).backlinks.map(\.sourceCardId)) == [a.id, b.id])
  }

  @Test("N2-03：先写 [[还没有的卡]]、再建这张卡，反链里立刻出现，写链接的那张预览也解析到它")
  func n203DanglingThenCreate() async throws {
    let env = try await Env()
    let a = try await env.card("A", "以后展开：[[还没有的卡]]")
    let before = try await env.notes.card(a.id)
    #expect(CardLinkSyntax.previewInline(before.card.body, links: before.links).contains("verso-card-new:"), "建卡前是悬空链接")
    let created = try await env.card("还没有的卡")
    #expect(try await env.notes.card(created.id).backlinks.map(\.sourceCardId) == [a.id])
    let after = try await env.notes.card(a.id)
    #expect(after.links.map(\.id) == [created.id])
    #expect(CardLinkSyntax.previewInline(after.card.body, links: after.links).contains("(verso-card://\(created.id))"))
  }

  @Test("N2-03：删除卡片后，引用它的卡片正文不变，预览里显示为悬空链接")
  func n203DeleteLeavesDangling() async throws {
    let env = try await Env()
    let target = try await env.card("要删的卡")
    let a = try await env.card("A", "参见 [[要删的卡]]。")
    try await env.notes.deleteCard(target.id)
    let d = try await env.notes.card(a.id)
    #expect(d.card.body == "参见 [[要删的卡]]。")
    #expect(d.links.isEmpty)
    let md = CardLinkSyntax.previewInline(d.card.body, links: d.links)
    #expect(md == "参见 [要删的卡](\(CardLinkSyntax.url(.newCard("要删的卡")).absoluteString))。")
  }

  // MARK: - 关联

  @Test("关联：摘录变已整理、离开待整理；解除关联不改状态；卡片详情按关联时间排列；摘录上看得到所属卡片")
  func linkAndUnlink() async throws {
    let env = try await Env()
    let card = try await env.card("卡")
    let e1 = try await env.excerpt("后关联的", article: 0)
    let e2 = try await env.excerpt("先关联的", article: 1)
    try await env.notes.link(excerptId: e2.id, cardId: card.id)
    try await env.notes.link(excerptId: e1.id, cardId: card.id)
    try await env.notes.link(excerptId: e1.id, cardId: card.id)
    let detail = try await env.notes.card(card.id)
    #expect(detail.excerpts.map(\.id) == [e2.id, e1.id])
    #expect(try await env.notes.excerpt(e1.id).cards == [CardRef(id: card.id, title: "卡")])
    #expect(try await env.notes.cards().first?.excerptCount == 2)

    try await env.notes.unlink(excerptId: e1.id, cardId: card.id)
    let after = try await env.notes.excerpt(e1.id)
    #expect(after.cards.isEmpty && after.status == .archived)
    await expectError(.validation) { try await env.notes.link(excerptId: e1.id, cardId: 9_999) }
    await expectError(.validation) { try await env.notes.link(excerptId: 9_999, cardId: card.id) }
  }

  @Test("随机重温：没有卡片时为 nil，可排除当前这张")
  func randomCard() async throws {
    let env = try await Env()
    #expect(try await env.notes.randomCardId(excluding: nil) == nil)
    let only = try await env.card("唯一")
    #expect(try await env.notes.randomCardId(excluding: nil) == only.id)
    #expect(try await env.notes.randomCardId(excluding: only.id) == nil)
    let second = try await env.card("第二张")
    #expect(try await env.notes.randomCardId(excluding: only.id) == second.id)
  }

  // MARK: - 搜索

  @Test("搜索：% _ \\ 按字面匹配；中文句子中间的两个字能搜到；空格分词都要包含；按更新时间倒序")
  func searchExcerpts() async throws {
    let env = try await Env()
    _ = try await env.excerpt("增长了 100% 以上")
    _ = try await env.excerpt("增长了 100 倍")
    _ = try await env.excerpt("变量名 a_b")
    _ = try await env.excerpt("变量名 axb")
    _ = try await env.excerpt(#"路径 C:\temp"#)
    _ = try await env.excerpt("我们今天讨论知识管理的方法")
    _ = try await env.excerpt("知识就是力量", note: "培根的方法论")
    #expect(titles(try await env.notes.search(.excerpts, "100%")) == ["增长了 100% 以上"])
    #expect(titles(try await env.notes.search(.excerpts, "a_b")) == ["变量名 a_b"])
    #expect(titles(try await env.notes.search(.excerpts, #"C:\t"#)) == [#"路径 C:\temp"#])
    #expect(titles(try await env.notes.search(.excerpts, "管理")) == ["我们今天讨论知识管理的方法"])
    // 原文 + 想法都算；按更新时间倒序
    #expect(titles(try await env.notes.search(.excerpts, "知识　方法")) == ["知识就是力量", "我们今天讨论知识管理的方法"])
    #expect(try await env.notes.search(.excerpts, "知识 苹果").isEmpty)
    // 来源文章标题也算
    #expect(try await env.notes.search(.excerpts, "article 1").count == 7)
    #expect(try await env.notes.search(.excerpts, "  ").count == 7)
  }

  @Test("搜索只搜当前分段：待整理不含已整理的；卡片分段经摘录原文、想法命中，按卡片去重")
  func searchSegments() async throws {
    let env = try await Env()
    let e1 = try await env.excerpt("复利效应需要时间", note: "长期主义")
    let e2 = try await env.excerpt("复利来自持续投入", article: 1)
    _ = try await env.excerpt("复利还在待整理里", article: 2)
    let card = try await env.card("耐心", "正文里没有那个词")
    _ = try await env.card("无关", "也没有")
    try await env.notes.link(excerptId: e1.id, cardId: card.id)
    try await env.notes.link(excerptId: e2.id, cardId: card.id)

    #expect(try await env.notes.search(.excerpts, "复利").count == 3)
    #expect(try await env.notes.search(.cards, "复利") == [.card(try await env.notes.cards().first { $0.id == card.id }!)])
    #expect(titles(try await env.notes.search(.cards, "长期")) == ["耐心"])
    // 关联摘录刷新了「耐心」的更新时间，排在前面
    #expect(titles(try await env.notes.search(.cards, "没有")) == ["耐心", "无关"])
    #expect(try await env.notes.excerpts(.cards).isEmpty)
  }

  @Test("N6-01 标签搜索：#标签 按标签筛选（含下级、不区分 ASCII 大小写），代码与普通文字里的不算，可与普通词 AND")
  func searchTags() async throws {
    let env = try await Env()
    let a = try await env.card("甲", "复述 #读书/认知科学")
    let b = try await env.card("乙", "#读书 #AI")
    _ = try await env.card("丙", "#读书会 不是下级")
    _ = try await env.card("丁", "`#读书` 在代码里\n```\n#AI\n```")
    _ = try await env.card("戊", "读完#读书 前面没有空格")
    let e = try await env.excerpt("挂着的摘录")
    let f = try await env.card("己", "#ai", excerpt: e.id)
    func ids(_ q: String) async throws -> Set<Int64> {
      Set(try await env.notes.search(.cards, q).compactMap { if case .card(let c) = $0 { c.id } else { nil } })
    }
    #expect(try await ids("#读书") == [a.id, b.id])
    #expect(try await ids("#读书/认知科学") == [a.id])
    #expect(try await ids("#AI") == [b.id, f.id], "不区分 ASCII 大小写，代码块里的不算")
    #expect(try await ids("#读书 #ai") == [b.id], "多个标签 AND")
    #expect(try await ids("#读书 复述") == [a.id], "和普通词 AND")
    #expect(try await ids("#AI 摘录") == [f.id], "普通词照常经挂着的摘录命中")
    #expect(try await ids("#不存在").isEmpty)
    #expect(try await ids("#1").isEmpty, "纯数字按普通文字搜")
    #expect(try await ids("#").count == 6, "只有 # 按普通文字搜：正文里有 # 的都算")
    // 卡片分段以外：#词 按普通文字搜
    _ = try await env.notes.updateExcerpt(e.id, ExcerptPatch(note: "想法里写 #读书"))
    #expect(titles(try await env.notes.search(.excerpts, "#读书")) == ["挂着的摘录"])
    // 改正文后立即按新正文筛选（标签不另外存）
    _ = try await env.notes.saveCard(b.id, title: "乙", body: "去掉了标签")
    #expect(try await ids("#读书") == [a.id])
  }

  @Test("入库前规范化：全是空白的原文存成空串，空白译文存成 NULL")
  func excerptNormalization() async throws {
    let env = try await Env()
    let zh = try await env.notes.createExcerpt(
      NewExcerpt(articleId: env.articles[0], anchor: ExcerptAnchor(quoteText: "  \n "), quoteTranslated: "译文"))
    #expect(zh.anchor.quoteText == "" && zh.quoteTranslated == "译文")
    let en = try await env.notes.createExcerpt(NewExcerpt(articleId: env.articles[0], anchor: ExcerptAnchor(quoteText: "a quote"), quoteTranslated: "  "))
    #expect(en.quoteTranslated == nil)
    #expect(try await env.db.writer.read { try Bool.fetchOne($0, sql: "SELECT quote_translated IS NULL FROM excerpts WHERE id = ?", arguments: [en.id]) } == true)
  }

  @Test("反链片段在 \\r\\n 换行处截断，不带换行符")
  func backlinkSnippetCRLF() async throws {
    let env = try await Env()
    let b = try await env.card("B")
    _ = try await env.card("A", "第一行\r\n这里提到 [[B]] 的一行\r\n第三行")
    #expect(try await env.notes.card(b.id).backlinks.first?.snippet == "这里提到 [[B]] 的一行")
  }

  @Test("卡片列表摘要取前两个非空行")
  func cardPreview() async throws {
    let env = try await Env()
    _ = try await env.card("T", "\n\n第一行\n\n  第二行  \n第三行")
    #expect(try await env.notes.cards().first?.bodyPreview == "第一行\n第二行")
  }

  // MARK: - 连读（N4-02）

  @Test("allCards 给出全部卡片的完整正文，按 id 先后")
  func allCardsFullBodies() async throws {
    let env = try await Env()
    let long = String(repeating: "很长的正文。", count: 200) + "[[B]]"
    let a = try await env.card("A", long)
    let b = try await env.card("B", "第二张")
    let all = try await env.notes.allCards()
    #expect(all.map(\.id) == [a.id, b.id])
    #expect(all.first?.body == long)
    #expect(all.map(\.title) == ["A", "B"])
  }

  @Test("cards(ids:) 按给定顺序返回详情（含摘录、出链），不存在的跳过")
  func cardsByIds() async throws {
    let env = try await Env()
    let e = try await env.excerpt("一句话")
    let a = try await env.card("A", "[[B]]", excerpt: e.id)
    let b = try await env.card("B")
    let got = try await env.notes.cards(ids: [b.id, 9_999, a.id])
    #expect(got.map(\.id) == [b.id, a.id])
    #expect(got.last?.excerpts.map(\.id) == [e.id])
    #expect(got.last?.links.map(\.title) == ["B"])
    #expect(try await env.notes.cards(ids: []).isEmpty)
  }

  @Test("按库里的正文展开连读：顺序与 CardChain 一致，悬空链接跳过")
  func chainFromStorage() async throws {
    let env = try await Env()
    let a = try await env.card("A", "先 [[B]]，再 [[还没有]]，最后 [[c]]")
    let b = try await env.card("B", "[[A]] 和 [[C]]")
    let c = try await env.card("C")
    let walk = CardChain.start(a.id, links: CardChain.links(of: try await env.notes.allCards()))
    #expect(walk.steps.map(\.cardId) == [a.id, b.id, c.id])
    #expect(walk.steps.map(\.via) == [nil, a.id, b.id])
  }

  // MARK: - 观察

  @Test("任何笔记写入提交后都推送一次（改想法这类不改变总数的也推）")
  func observeChanges() async throws {
    let env = try await Env()
    let e = try await env.excerpt("一句话")
    var it = env.notes.observe().makeAsyncIterator()
    #expect(await it.next() == NoteTotals(cards: 0, excerpts: 1))
    _ = try await env.notes.updateExcerpt(e.id, ExcerptPatch(note: "改了想法"))
    #expect(await it.next() == NoteTotals(cards: 0, excerpts: 1))
    _ = try await env.card("卡", excerpt: e.id)
    #expect(await it.next() == NoteTotals(cards: 1, excerpts: 1))
  }
}
