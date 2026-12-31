// 内存里的 NoteService：只实现 NotesStore 流转测试用到的语义（分段、按更新时间倒序、关联变已整理、搜索都包含）。

import Foundation
import VersoModels

actor FakeNoteService: NoteService {
  private var tick: EpochMillis = 1_000
  private var nextId: Int64 = 1
  private(set) var excerptsById: [Int64: Excerpt] = [:]
  private(set) var cardsById: [Int64: Card] = [:]
  /// cardId → 按关联先后的摘录 id
  private var links: [Int64: [Int64]] = [:]
  /// 记录调用，断言用
  private(set) var calls: [String] = []
  /// 写想法、存卡片前先等这么久（模拟慢的写入：退出前要等它写完）
  var writeDelay: Duration?

  func setWriteDelay(_ d: Duration?) { writeDelay = d }
  /// 删卡片时报错（模拟底层存储出错）
  var failDeletes = false
  func setFailDeletes(_ on: Bool) { failDeletes = on }

  private func slowWrite() async {
    if let writeDelay { try? await Task.sleep(for: writeDelay) }
  }

  private func now() -> EpochMillis {
    tick += 1
    return tick
  }

  private func newId() -> Int64 {
    defer { nextId += 1 }
    return nextId
  }

  // MARK: - 造数据

  @discardableResult
  func seedExcerpt(_ quote: String, note: String = "", status: ExcerptStatus = .inbox, articleId: Int64? = 7, url: String? = nil) -> Int64 {
    let id = newId()
    let t = now()
    excerptsById[id] = Excerpt(
      id: id, articleId: articleId, sourceTitle: "文章 \(id)", sourceUrl: url, feedTitle: "源", anchor: ExcerptAnchor(quoteText: quote),
      quoteTranslated: nil, note: note, color: .yellow, status: status, createdAt: t, updatedAt: t, cards: [])
    return id
  }

  func setBook(_ id: Int64, _ b: ExcerptBook) { excerptsById[id]?.book = b }

  /// 书里的摘录。chapter 是章的序号，章 id 固定为 序号 + 100
  @discardableResult
  func seedBookExcerpt(
    _ quote: String, book uid: String = "tide", title: String = "潮汐表", author: String = "林舟", chapter: Int, chapterTitle: String,
    block: Int? = nil, note: String = "", deleted: Bool = false
  ) -> Int64 {
    let id = seedExcerpt(quote, note: note, articleId: nil)
    excerptsById[id]?.sourceTitle = chapterTitle
    excerptsById[id]?.feedTitle = title
    excerptsById[id]?.book = ExcerptBook(
      uid: uid, bookId: deleted ? nil : 5, chapterId: deleted ? nil : Int64(chapter + 100), title: title, author: author,
      chapterTitle: chapterTitle, chapterIndex: chapter, blockIndex: block)
    return id
  }

  @discardableResult
  func seedCard(_ title: String, body: String = "") -> Int64 {
    let id = newId()
    let t = now()
    cardsById[id] = Card(id: id, title: title, body: body, createdAt: t, updatedAt: t)
    return id
  }

  // MARK: - 摘录

  func createExcerpt(_ input: NewExcerpt) async throws(VersoError) -> Excerpt {
    calls.append("createExcerpt")
    let id = newId()
    let t = now()
    let e = Excerpt(
      id: id, articleId: input.articleId, sourceTitle: "文章", sourceUrl: nil, feedTitle: "源", anchor: input.anchor,
      quoteTranslated: input.quoteTranslated, note: input.note, color: input.color, status: .inbox, createdAt: t, updatedAt: t, cards: [],
      book: input.source.chapterId.map {
        ExcerptBook(uid: "tide", bookId: 5, chapterId: $0, title: "潮汐表", author: "林舟", chapterTitle: "重建的章", chapterIndex: Int($0) - 100, blockIndex: input.blockIndex)
      }, style: input.style)
    excerptsById[id] = e
    return e
  }

  func updateExcerpt(_ id: Int64, _ patch: ExcerptPatch) async throws(VersoError) -> Excerpt {
    calls.append("updateExcerpt")
    await slowWrite()
    guard var e = excerptsById[id] else { throw VersoError(.validation, "摘录不存在") }
    if let n = patch.note { e.note = n }
    if let c = patch.color { e.color = c }
    if let s = patch.style { e.style = s }
    if let s = patch.status { e.status = s }
    e.updatedAt = now()
    excerptsById[id] = e
    return withCards(e)
  }

  func deleteExcerpt(_ id: Int64) async throws(VersoError) {
    calls.append("deleteExcerpt")
    excerptsById[id] = nil
    for k in links.keys { links[k]?.removeAll { $0 == id } }
  }

  func excerpt(_ id: Int64) async throws(VersoError) -> Excerpt {
    guard let e = excerptsById[id] else { throw VersoError(.validation, "摘录不存在") }
    return withCards(e)
  }

  func excerpts(forArticle articleId: Int64) async throws(VersoError) -> [Excerpt] {
    excerptsById.values.filter { $0.articleId == articleId }.sorted { $0.createdAt < $1.createdAt }.map(withCards)
  }

  func excerpts(forChapter chapterId: Int64) async throws(VersoError) -> [Excerpt] { excerptsById.values.filter { $0.book?.chapterId == chapterId } }
  func excerpts(forBook uid: String) async throws(VersoError) -> [Excerpt] {
    excerptsById.values.filter { $0.book?.uid == uid }
      .sorted { ($0.book!.chapterIndex, $0.book!.blockIndex ?? .max, $0.id) < ($1.book!.chapterIndex, $1.book!.blockIndex ?? .max, $1.id) }
      .map(withCards)
  }

  func excerpts(_ segment: NoteSegment) async throws(VersoError) -> [Excerpt] {
    try await search(segment, "").compactMap { if case .excerpt(let e) = $0 { e } else { nil } }
  }

  private func withCards(_ e: Excerpt) -> Excerpt {
    var e = e
    e.cards = links.filter { $0.value.contains(e.id) }.compactMap { cardsById[$0.key] }.map { CardRef(id: $0.id, title: $0.title) }
    return e
  }

  // MARK: - 卡片

  func createCard(title: String, body: String, excerptId: Int64?) async throws(VersoError) -> Card {
    calls.append("createCard")
    let t = title.trimmingCharacters(in: .whitespaces)
    if cardsById.values.contains(where: { $0.title.lowercased() == t.lowercased() }) { throw VersoError(.duplicate, "已有同名卡片。") }
    let id = seedCard(t, body: body)
    if let excerptId { try await link(excerptId: excerptId, cardId: id) }
    return cardsById[id]!
  }

  func writeCard(from excerpt: NewExcerpt, title: String, body: String) async throws(VersoError) -> CardDetail {
    let e = try await createExcerpt(excerpt)
    let c = try await createCard(title: title, body: body, excerptId: e.id)
    return try await card(c.id)
  }

  func writeCard(fromExcerpt excerptId: Int64, title: String, body: String) async throws(VersoError) -> Card {
    calls.append("writeCard(fromExcerpt:) 开始")
    await slowWrite()
    guard excerptsById[excerptId] != nil else { throw VersoError(.validation, "摘录不存在") }
    let c = try await createCard(title: title, body: body, excerptId: excerptId)
    calls.append("writeCard(fromExcerpt:)")
    excerptsById[excerptId]?.note = ""
    return c
  }

  func saveCard(_ id: Int64, title: String, body: String) async throws(VersoError) -> Card {
    calls.append("saveCard")
    await slowWrite()
    let t = title.trimmingCharacters(in: .whitespaces)
    guard cardsById[id] != nil else { throw VersoError(.validation, "找不到这张卡片。") }
    if t.isEmpty { throw VersoError(.validation, "卡片标题不能为空。") }
    if t.contains("[") || t.contains("]") { throw VersoError(.validation, "卡片标题不能包含 [ 或 ]。") }
    if cardsById.values.contains(where: { $0.id != id && $0.title.lowercased() == t.lowercased() }) {
      throw VersoError(.duplicate, "已有同名卡片。")
    }
    cardsById[id]!.title = t
    cardsById[id]!.body = body
    cardsById[id]!.updatedAt = now()
    return cardsById[id]!
  }

  func deleteCard(_ id: Int64) async throws(VersoError) {
    calls.append("deleteCard")
    if failDeletes { throw VersoError(.internal, "删不掉") }
    cardsById[id] = nil
    links[id] = nil
  }

  /// 读单张卡片详情时停住，直到 releaseCardReads()（测试在停住期间换分段、再点一次）
  private var holdingCardReads = false
  private var heldCardReads: [CheckedContinuation<Void, Never>] = []
  var heldCardReadCount: Int { heldCardReads.count }
  func holdCardReads() { holdingCardReads = true }
  func releaseCardReads() {
    holdingCardReads = false
    for c in heldCardReads { c.resume() }
    heldCardReads = []
  }
  /// 只放行最后停住的那次读取（其余仍停着）：让后发的请求先回来
  func releaseLatestCardRead() {
    heldCardReads.popLast()?.resume()
  }

  func card(_ id: Int64) async throws(VersoError) -> CardDetail {
    if holdingCardReads { await withCheckedContinuation { heldCardReads.append($0) } }
    guard let c = cardsById[id] else { throw VersoError(.validation, "卡片不存在") }
    let ex = (links[id] ?? []).compactMap { excerptsById[$0] }.map(withCards)
    let manual = (manualCardLinks[id] ?? []).compactMap { cardsById[$0] }.map { CardRef(id: $0.id, title: $0.title) }
    return CardDetail(card: c, excerpts: ex, links: manual, manualLinks: manual, backlinks: [])
  }

  var manualCardLinks: [Int64: [Int64]] = [:]

  func linkCards(from sourceId: Int64, to targetId: Int64) async throws(VersoError) {
    if !(manualCardLinks[sourceId] ?? []).contains(targetId) { manualCardLinks[sourceId, default: []].append(targetId) }
  }

  func unlinkCards(from sourceId: Int64, to targetId: Int64) async throws(VersoError) {
    manualCardLinks[sourceId]?.removeAll { $0 == targetId }
  }

  func allManualCardLinks() async throws(VersoError) -> [Int64: [Int64]] {
    manualCardLinks
  }

  func cards() async throws(VersoError) -> [CardSummary] {
    cardsById.values.sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }.map(summary)
  }

  /// 读全部卡片前先等这么久（模拟慢的读取：等待期间退出连读、再点一次）
  var readDelay: Duration?
  func setReadDelay(_ d: Duration?) { readDelay = d }

  /// 读全部卡片时在取完快照后停住，直到放行（测试并发 loadTagPool 乱序返回旧快照）
  private var holdingAllCards = false
  private var heldAllCards: [CheckedContinuation<Void, Never>] = []
  var heldAllCardsCount: Int { heldAllCards.count }
  func holdAllCards() { holdingAllCards = true }
  func releaseAllCards() {
    holdingAllCards = false
    for c in heldAllCards { c.resume() }
    heldAllCards = []
  }
  func releaseLatestAllCards() {
    heldAllCards.popLast()?.resume()
  }

  func allCards() async throws(VersoError) -> [Card] {
    calls.append("allCards")
    if holdingAllCards {
      let snapshot = cardsById.values.sorted { $0.id < $1.id }
      await withCheckedContinuation { heldAllCards.append($0) }
      return snapshot
    }
    if let readDelay { try? await Task.sleep(for: readDelay) }
    return cardsById.values.sorted { $0.id < $1.id }
  }

  func cards(ids: [Int64]) async throws(VersoError) -> [CardDetail] {
    calls.append("cards(ids:)")
    var out: [CardDetail] = []
    for id in ids where cardsById[id] != nil { out.append(try await card(id)) }
    return out
  }

  /// 打开后卡片摘要的「链接 N」按正文里的 [[标题]] 数出来（与它有双链往来的其他卡片数）；默认不数，一律 0
  var countsLinks = false
  func setCountsLinks(_ on: Bool) { countsLinks = on }

  private func summary(_ c: Card) -> CardSummary {
    let linked = countsLinks
      ? cardsById.values.filter { o in o.id != c.id && (c.body.contains("[[\(o.title)]]") || o.body.contains("[[\(c.title)]]")) }.count : 0
    return CardSummary(
      id: c.id, title: c.title, bodyPreview: c.body, excerptCount: links[c.id]?.count ?? 0, linkCount: linked, createdAt: c.createdAt,
      updatedAt: c.updatedAt)
  }

  func cardId(titled title: String) async throws(VersoError) -> Int64? {
    cardsById.values.first { $0.title.lowercased() == title.trimmingCharacters(in: .whitespaces).lowercased() }?.id
  }

  func randomCardId(excluding: Int64?) async throws(VersoError) -> Int64? {
    cardsById.keys.first { $0 != excluding }
  }

  // MARK: - 关联

  func link(excerptId: Int64, cardId: Int64) async throws(VersoError) {
    calls.append("link")
    if !(links[cardId] ?? []).contains(excerptId) { links[cardId, default: []].append(excerptId) }
    excerptsById[excerptId]?.status = .archived
    excerptsById[excerptId]?.updatedAt = now()
  }

  func unlink(excerptId: Int64, cardId: Int64) async throws(VersoError) {
    calls.append("unlink")
    links[cardId]?.removeAll { $0 == excerptId }
  }

  // MARK: - 搜索与计数

  /// 搜索时停住，直到放行（测试并发标签筛选乱序返回）
  private var holdingSearches = false
  private var heldSearches: [CheckedContinuation<Void, Never>] = []
  var heldSearchCount: Int { heldSearches.count }
  func holdSearches() { holdingSearches = true }
  func releaseSearches() {
    holdingSearches = false
    for c in heldSearches { c.resume() }
    heldSearches = []
  }
  func releaseLatestSearch() {
    heldSearches.popLast()?.resume()
  }

  func search(_ segment: NoteSegment, _ query: String) async throws(VersoError) -> [NoteSearchHit] {
    if holdingSearches { await withCheckedContinuation { heldSearches.append($0) } }
    let words = query.split(separator: " ").map { $0.lowercased() }
    func hit(_ fields: [String]) -> Bool {
      let text = fields.joined(separator: "\n").lowercased()
      return words.allSatisfy { text.contains($0) }
    }
    switch segment {
    case .cards:
      // 整个词是 #标签 的按标签筛选（规则同 LiveNoteService）
      let q = CardTagSyntax.parseQuery(query)
      let textWords = q.text.split(separator: " ").map { $0.lowercased() }
      return try await cards().filter { c in
        let text = [c.title, c.bodyPreview].joined(separator: "\n").lowercased()
        return textWords.allSatisfy { text.contains($0) } && CardTagSyntax.matchesAll(cardsById[c.id]?.body ?? "", filters: q.tags)
      }.map { .card($0) }
    case .excerpts:
      return excerptsById.values
        .filter { hit([$0.anchor.quoteText, $0.quoteTranslated ?? "", $0.note, $0.sourceTitle, $0.book?.title ?? "", $0.book?.author ?? ""]) }
        .sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
        .map { .excerpt(withCards($0)) }
    }
  }

  func totals() async throws(VersoError) -> NoteTotals {
    NoteTotals(cards: cardsById.count, excerpts: excerptsById.count)
  }

  nonisolated func observe() -> AsyncStream<NoteTotals> {
    AsyncStream { $0.finish() }
  }
}
