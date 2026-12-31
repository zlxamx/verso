// 笔记库的 SQL 与双链规则（设计方案 §2、§5）。函数都在调用方给的 Database 上执行，事务由 LiveNoteService 划定。
// 标题比较不区分大小写：库里靠 cards.title 的 COLLATE NOCASE，Swift 里用 foldASCII —— 两边都只折叠 ASCII，结果一致。

import Foundation
import GRDB
import VersoModels

enum NoteRepository {
  // MARK: - 摘录

  static let excerptColumns = """
    e.id, e.article_id, e.source_title, e.source_url, e.feed_title, e.quote_text, e.quote_translated, e.note, e.color, e.status,
    e.prefix_text, e.suffix_text, e.start_block_hash, e.start_offset, e.end_block_hash, e.end_offset, e.created_at, e.updated_at,
    e.quote_side, e.mark_style, be.excerpt_id AS be_id, be.book_id AS be_book_id, be.chapter_id AS be_chapter_id, be.book_uid AS be_uid,
    be.book_title AS be_title, be.book_author AS be_author, be.chapter_title AS be_chapter_title, be.chapter_index AS be_chapter_index,
    be.block_index AS be_block_index
    """
  /// 书里的摘录多出来的几列；查摘录都要接上它
  static let bookJoin = "LEFT JOIN book_excerpts be ON be.excerpt_id = e.id"
  static let excerptJoin = "excerpts e \(bookJoin)"

  /// 摘录要存的来源：文章是标题、网址、订阅源名；书里的一章是章名、无、书名
  private static func snapshot(_ db: Database, _ source: ContentID) throws -> (title: String, url: String?, feedTitle: String, book: Row?) {
    switch source {
    case .article(let id):
      guard
        let src = try Row.fetchOne(
          db, sql: "SELECT a.title, a.url, f.title AS feed_title FROM articles a JOIN feeds f ON f.id = a.feed_id WHERE a.id = ?",
          arguments: [id])
      else { throw VersoError(.validation, "找不到这篇文章。", detail: "article id=\(id)") }
      return (src["title"], src["url"], src["feed_title"], nil)
    case .chapter(let id):
      guard
        let src = try Row.fetchOne(
          db,
          sql: "SELECT c.title AS chapter_title, c.idx, b.id, b.uid, b.title, b.author FROM book_chapters c JOIN books b ON b.id = c.book_id WHERE c.id = ?",
          arguments: [id])
      else { throw BookRepository.chapterNotFound(id) }
      return (src["chapter_title"], nil, src["title"], src)
    }
  }

  /// 来源快照从库里读；文章或章不存在 → VALIDATION
  static func insertExcerpt(_ db: Database, _ input: NewExcerpt, now: EpochMillis) throws -> Int64 {
    let src = try snapshot(db, input.source)
    let a = input.anchor
    // 规范化后入库：全是空白的原文存成空串、空白译文存成 NULL，与 JS（normText 为空 = 只划在译文上）和 Swift 的 isEmpty 判断一致
    let quote = a.quoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : a.quoteText
    let translated = input.quoteTranslated.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    // 划译文却没有译文文字（不该发生）按原文；没有原文文字的一定是译文侧
    let side: QuoteSide = quote.isEmpty ? .translation : translated == nil ? .original : a.side
    try db.execute(
      sql: """
        INSERT INTO excerpts (article_id, source_title, source_url, feed_title, quote_text, quote_translated, note, color, status,
          prefix_text, suffix_text, start_block_hash, start_offset, end_block_hash, end_offset, created_at, updated_at, quote_side, mark_style)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'inbox', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """,
      arguments: [
        input.articleId, src.title, src.url, src.feedTitle,
        quote, translated, input.note, input.color.rawValue,
        a.prefixText, a.suffixText, a.startBlockHash, a.startOffset, a.endBlockHash, a.endOffset, now, now, side.rawValue, input.style.rawValue
      ])
    let id = db.lastInsertedRowID
    if let book = src.book {
      try db.execute(
        sql: """
          INSERT INTO book_excerpts (excerpt_id, book_id, chapter_id, book_uid, book_title, book_author, chapter_title, chapter_index, block_index)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          id, book["id"] as Int64, input.source.chapterId, book["uid"] as String, book["title"] as String, book["author"] as String,
          book["chapter_title"] as String, book["idx"] as Int, input.blockIndex
        ])
    }
    return id
  }

  /// 章内先后：先按段，再按段内位置；没记段落的放最后，按时间
  static let chapterOrder = "be.block_index IS NULL, be.block_index, e.start_offset, e.created_at, e.id"

  private static func book(_ r: Row) -> ExcerptBook? {
    guard (r["be_id"] as Int64?) != nil else { return nil }
    return ExcerptBook(
      uid: r["be_uid"], bookId: r["be_book_id"], chapterId: r["be_chapter_id"], title: r["be_title"], author: r["be_author"],
      chapterTitle: r["be_chapter_title"], chapterIndex: r["be_chapter_index"], blockIndex: r["be_block_index"])
  }

  /// from 是 FROM 之后的片段，摘录表别名必须是 e，并接上 bookJoin
  static func excerpts(_ db: Database, from: String, _ args: StatementArguments = [], order: String = "e.updated_at DESC, e.id DESC")
    throws -> [Excerpt]
  {
    let rows = try Row.fetchAll(db, sql: "SELECT \(excerptColumns) FROM \(from) ORDER BY \(order)", arguments: args)
    let refs = try cardRefs(db, rows.map { $0["id"] })
    return rows.map { r in
      let id: Int64 = r["id"]
      return Excerpt(
        id: id, articleId: r["article_id"], sourceTitle: r["source_title"], sourceUrl: r["source_url"], feedTitle: r["feed_title"],
        anchor: ExcerptAnchor(
          quoteText: r["quote_text"], prefixText: r["prefix_text"], suffixText: r["suffix_text"],
          startBlockHash: r["start_block_hash"], startOffset: r["start_offset"], endBlockHash: r["end_block_hash"], endOffset: r["end_offset"],
          side: QuoteSide(rawValue: r["quote_side"]) ?? .original),
        quoteTranslated: r["quote_translated"], note: r["note"],
        color: HighlightColor(rawValue: r["color"]) ?? .default, status: ExcerptStatus(rawValue: r["status"]) ?? .inbox,
        createdAt: r["created_at"], updatedAt: r["updated_at"], cards: refs[id] ?? [], book: book(r),
        style: HighlightStyle(rawValue: r["mark_style"]) ?? .default)
    }
  }

  static func excerpt(_ db: Database, _ id: Int64) throws -> Excerpt {
    guard let e = try excerpts(db, from: "\(excerptJoin) WHERE e.id = ?", [id]).first else { throw notFound("摘录", id) }
    return e
  }

  /// 每条摘录已关联的卡片，按关联时间排列（分批，避开 SQLite 参数个数上限）
  static func cardRefs(_ db: Database, _ excerptIds: [Int64]) throws -> [Int64: [CardRef]] {
    var out: [Int64: [CardRef]] = [:]
    for start in stride(from: 0, to: excerptIds.count, by: 5_000) {
      let chunk = Array(excerptIds[start..<min(start + 5_000, excerptIds.count)])
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT ce.excerpt_id, c.id, c.title FROM card_excerpts ce JOIN cards c ON c.id = ce.card_id
          WHERE ce.excerpt_id IN (\(databaseQuestionMarks(count: chunk.count))) ORDER BY ce.linked_at, c.id
          """,
        arguments: StatementArguments(chunk))
      for r in rows { out[r["excerpt_id"], default: []].append(CardRef(id: r["id"], title: r["title"])) }
    }
    return out
  }

  static func updateExcerpt(_ db: Database, _ id: Int64, _ patch: ExcerptPatch, now: EpochMillis) throws {
    try requireExcerpt(db, id)
    if let note = patch.note { try db.execute(sql: "UPDATE excerpts SET note = ? WHERE id = ?", arguments: [note, id]) }
    if let color = patch.color { try db.execute(sql: "UPDATE excerpts SET color = ? WHERE id = ?", arguments: [color.rawValue, id]) }
    if let style = patch.style { try db.execute(sql: "UPDATE excerpts SET mark_style = ? WHERE id = ?", arguments: [style.rawValue, id]) }
    if let status = patch.status { try db.execute(sql: "UPDATE excerpts SET status = ? WHERE id = ?", arguments: [status.rawValue, id]) }
    try db.execute(sql: "UPDATE excerpts SET updated_at = ? WHERE id = ?", arguments: [now, id])
  }

  static func requireExcerpt(_ db: Database, _ id: Int64) throws {
    guard try Bool.fetchOne(db, sql: "SELECT 1 FROM excerpts WHERE id = ?", arguments: [id]) == true else { throw notFound("摘录", id) }
  }

  // MARK: - 关联

  /// 摘录挂进卡片（status 记为 archived）；新挂上时卡片的更新时间也刷新（卡片多了一条印证）
  static func link(_ db: Database, excerptId: Int64, cardId: Int64, now: EpochMillis) throws {
    try requireExcerpt(db, excerptId)
    try requireCard(db, cardId)
    try db.execute(
      sql: "INSERT OR IGNORE INTO card_excerpts (card_id, excerpt_id, linked_at) VALUES (?, ?, ?)", arguments: [cardId, excerptId, now])
    if db.changesCount > 0 { try db.execute(sql: "UPDATE cards SET updated_at = ? WHERE id = ?", arguments: [now, cardId]) }
    try db.execute(sql: "UPDATE excerpts SET status = 'archived', updated_at = ? WHERE id = ?", arguments: [now, excerptId])
  }

  static func unlink(_ db: Database, excerptId: Int64, cardId: Int64, now: EpochMillis) throws {
    try db.execute(sql: "DELETE FROM card_excerpts WHERE card_id = ? AND excerpt_id = ?", arguments: [cardId, excerptId])
    if db.changesCount > 0 { try db.execute(sql: "UPDATE cards SET updated_at = ? WHERE id = ?", arguments: [now, cardId]) }
  }

  // MARK: - 卡片

  /// 去首尾空白后非空，不含 [ ]
  static func validTitle(_ title: String) throws(VersoError) -> String {
    let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { throw VersoError(.validation, "卡片标题不能为空。") }
    guard !t.contains("["), !t.contains("]") else { throw VersoError(.validation, "卡片标题不能包含 [ 或 ]。") }
    return t
  }

  /// 已有同名卡片（不区分大小写）→ DUPLICATE；detail 里带上那张卡片的 id 供排错，界面用 cardId(titled:) 打开它
  static func duplicate(_ id: Int64) -> VersoError { VersoError(.duplicate, "已有同名卡片。", detail: "card id=\(id)") }

  /// 标题的拥有者（cards.title 是 COLLATE NOCASE，= 比较不区分大小写）
  static func cardId(_ db: Database, titled title: String) throws -> Int64? {
    try Int64.fetchOne(db, sql: "SELECT id FROM cards WHERE title = ?", arguments: [title])
  }

  static func requireCard(_ db: Database, _ id: Int64) throws {
    guard try Bool.fetchOne(db, sql: "SELECT 1 FROM cards WHERE id = ?", arguments: [id]) == true else { throw notFound("卡片", id) }
  }

  static func card(_ db: Database, _ id: Int64) throws -> Card {
    guard let r = try Row.fetchOne(db, sql: "SELECT id, title, body, created_at, updated_at FROM cards WHERE id = ?", arguments: [id])
    else { throw notFound("卡片", id) }
    return Card(id: r["id"], title: r["title"], body: r["body"], createdAt: r["created_at"], updatedAt: r["updated_at"])
  }

  /// title 已经过 validTitle
  static func insertCard(_ db: Database, title: String, body: String, now: EpochMillis) throws -> Int64 {
    if let other = try cardId(db, titled: title) { throw duplicate(other) }
    try db.execute(
      sql: "INSERT INTO cards (title, body, created_at, updated_at) VALUES (?, ?, ?, ?)", arguments: [title, body, now, now])
    let id = db.lastInsertedRowID
    try resolveDangling(db, cardId: id, title: title)
    try rebuildLinks(db, cardId: id)
    return id
  }

  /// 保存标题与正文。改名时：引用它的卡片正文里 [[旧标题]]（不区分大小写）换成 [[新标题]] 并刷新更新时间；
  /// 正文含 [[新标题]] 的其他卡片补上链接。最后按本卡正文重写它自己的出链。
  static func updateCard(_ db: Database, _ id: Int64, title: String, body: String, now: EpochMillis) throws {
    let old = try card(db, id)
    if let other = try cardId(db, titled: title), other != id { throw duplicate(other) }
    try db.execute(sql: "UPDATE cards SET title = ?, body = ?, updated_at = ? WHERE id = ?", arguments: [title, body, now, id])
    if old.title != title {
      let sources = try Int64.fetchAll(db, sql: "SELECT source_card_id FROM card_links WHERE target_card_id = ?", arguments: [id])
      for source in sources {
        let text = try String.fetchOne(db, sql: "SELECT body FROM cards WHERE id = ?", arguments: [source]) ?? ""
        let renamed = renameLinks(in: text, from: old.title, to: title)
        guard renamed != text else { continue }
        try db.execute(sql: "UPDATE cards SET body = ?, updated_at = ? WHERE id = ?", arguments: [renamed, now, source])
      }
      try resolveDangling(db, cardId: id, title: title)
    }
    try rebuildLinks(db, cardId: id)
  }

  /// 按正文重写本卡自动解析的出链（保留 manual = 1 的手动关联）；解析不到卡片的 [[标题]] 不存
  static func rebuildLinks(_ db: Database, cardId: Int64) throws {
    let body = try String.fetchOne(db, sql: "SELECT body FROM cards WHERE id = ?", arguments: [cardId]) ?? ""
    try db.execute(sql: "DELETE FROM card_links WHERE source_card_id = ? AND manual = 0", arguments: [cardId])
    for title in Set(linkTitles(in: body).map(foldASCII)) {
      guard let target = try Self.cardId(db, titled: title) else { continue }
      try db.execute(sql: "INSERT OR IGNORE INTO card_links (source_card_id, target_card_id, manual) VALUES (?, ?, 0)", arguments: [cardId, target])
    }
  }

  /// 手动关联两张卡片（不改动正文）
  static func linkCards(_ db: Database, from sourceId: Int64, to targetId: Int64) throws {
    guard sourceId != targetId else { return }
    _ = try card(db, sourceId)
    _ = try card(db, targetId)
    try db.execute(
      sql: """
        INSERT INTO card_links (source_card_id, target_card_id, manual) VALUES (?, ?, 1)
        ON CONFLICT(source_card_id, target_card_id) DO UPDATE SET manual = 1
        """,
      arguments: [sourceId, targetId])
  }

  /// 解除手动关联；若正文中仍有 [[…]] 引用则降级为自动出链保留
  static func unlinkCards(_ db: Database, from sourceId: Int64, to targetId: Int64) throws {
    try db.execute(sql: "DELETE FROM card_links WHERE source_card_id = ? AND target_card_id = ? AND manual = 1", arguments: [sourceId, targetId])
    try rebuildLinks(db, cardId: sourceId)
  }

  /// 全部手动关联的出链（按目标卡片标题排序）
  static func allManualCardLinks(_ db: Database) throws -> [Int64: [Int64]] {
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT l.source_card_id, l.target_card_id FROM card_links l
        JOIN cards c ON c.id = l.target_card_id
        WHERE l.manual = 1
        ORDER BY l.source_card_id, c.title, c.id
        """)
    var out: [Int64: [Int64]] = [:]
    for r in rows { out[r["source_card_id"], default: []].append(r["target_card_id"]) }
    return out
  }

  /// 让其他卡片里悬空的 [[title]] 生效（LIKE 先粗筛，再按解析规则精确比对）
  static func resolveDangling(_ db: Database, cardId: Int64, title: String) throws {
    let rows = try Row.fetchAll(
      db, sql: "SELECT id, body FROM cards WHERE id != ? AND body LIKE ? ESCAPE '\\'",
      arguments: [cardId, "%" + escapeLike(title) + "%"])
    let key = foldASCII(title)
    for r in rows where linkTitles(in: r["body"]).contains(where: { foldASCII($0) == key }) {
      try db.execute(
        sql: "INSERT OR IGNORE INTO card_links (source_card_id, target_card_id) VALUES (?, ?)", arguments: [r["id"] as Int64, cardId])
    }
  }

  static func detail(_ db: Database, _ id: Int64) throws -> CardDetail {
    let card = try card(db, id)
    let excerpts = try excerpts(
      db, from: "card_excerpts ce JOIN excerpts e ON e.id = ce.excerpt_id \(bookJoin) WHERE ce.card_id = ?", [id], order: "ce.linked_at, e.id")
    let links = try Row.fetchAll(
      db,
      sql: "SELECT c.id, c.title FROM card_links l JOIN cards c ON c.id = l.target_card_id WHERE l.source_card_id = ? ORDER BY c.title, c.id",
      arguments: [id]
    ).map { CardRef(id: $0["id"], title: $0["title"]) }
    let manualLinks = try Row.fetchAll(
      db,
      sql: "SELECT c.id, c.title FROM card_links l JOIN cards c ON c.id = l.target_card_id WHERE l.source_card_id = ? AND l.manual = 1 ORDER BY c.title, c.id",
      arguments: [id]
    ).map { CardRef(id: $0["id"], title: $0["title"]) }
    let backlinks = try Row.fetchAll(
      db,
      sql: """
        SELECT c.id, c.title, c.body, c.updated_at FROM card_links l JOIN cards c ON c.id = l.source_card_id
        WHERE l.target_card_id = ? AND l.source_card_id != l.target_card_id ORDER BY c.updated_at DESC, c.id DESC
        """,
      arguments: [id]
    ).map { r in
      BacklinkItem(sourceCardId: r["id"], sourceTitle: r["title"], snippet: snippet(in: r["body"], linkingTo: card.title), updatedAt: r["updated_at"])
    }
    return CardDetail(card: card, excerpts: excerpts, links: links, manualLinks: manualLinks, backlinks: backlinks)
  }

  /// where 是 WHERE 之后的条件片段，卡片表别名必须是 c。tags 不为空时只留正文标签满足全部条件的（CardTagSyntax.matchesAll）
  static func summaries(_ db: Database, where clause: String, _ args: StatementArguments = [], tags: [String] = []) throws -> [CardSummary] {
    try Row.fetchAll(
      db,
      sql: """
        SELECT c.id, c.title, substr(c.body, 1, 600) AS head, \(tags.isEmpty ? "" : "c.body,") c.created_at, c.updated_at,
          (SELECT COUNT(*) FROM card_excerpts WHERE card_id = c.id) AS excerpt_count,
          (SELECT COUNT(DISTINCT CASE WHEN source_card_id = c.id THEN target_card_id ELSE source_card_id END) FROM card_links
            WHERE (source_card_id = c.id OR target_card_id = c.id) AND source_card_id != target_card_id) AS link_count
        FROM cards c WHERE \(clause) ORDER BY c.updated_at DESC, c.id DESC
        """,
      arguments: args
    ).compactMap { r in
      if !tags.isEmpty, !CardTagSyntax.matchesAll(r["body"], filters: tags) { return nil }
      return CardSummary(
        id: r["id"], title: r["title"], bodyPreview: preview(r["head"]), excerptCount: r["excerpt_count"], linkCount: r["link_count"],
        createdAt: r["created_at"], updatedAt: r["updated_at"])
    }
  }

  // MARK: - 搜索（§2.3）

  /// 每个词一组条件（fragment 里的每个 ? 都绑这个词），词与词之间 AND；没有词时条件恒真
  static func matchAll(_ query: String, _ fragment: String) -> (sql: String, args: StatementArguments) {
    let terms = query.split(whereSeparator: \.isWhitespace).map { "%" + escapeLike(String($0)) + "%" }
    guard !terms.isEmpty else { return ("1", []) }
    let slots = fragment.filter { $0 == "?" }.count
    let sql = Array(repeating: "(\(fragment))", count: terms.count).joined(separator: " AND ")
    return (sql, StatementArguments(terms.flatMap { Array(repeating: $0, count: slots) }))
  }

  static let excerptMatch = #"""
    e.quote_text LIKE ? ESCAPE '\' OR e.quote_translated LIKE ? ESCAPE '\' OR e.note LIKE ? ESCAPE '\' OR e.source_title LIKE ? ESCAPE '\'
      OR be.book_title LIKE ? ESCAPE '\' OR be.book_author LIKE ? ESCAPE '\'
    """#

  /// 卡片分段连带搜挂在卡片下的摘录原文（含译文）和想法
  static let cardMatch = #"""
    c.title LIKE ? ESCAPE '\' OR c.body LIKE ? ESCAPE '\' OR EXISTS (
      SELECT 1 FROM card_excerpts ce JOIN excerpts e ON e.id = ce.excerpt_id WHERE ce.card_id = c.id
        AND (e.quote_text LIKE ? ESCAPE '\' OR e.quote_translated LIKE ? ESCAPE '\' OR e.note LIKE ? ESCAPE '\'))
    """#

  static func search(_ db: Database, _ segment: NoteSegment, _ query: String) throws -> [NoteSearchHit] {
    switch segment {
    case .cards:
      // 整个词是 #标签 的按标签筛选（含下级）：先用 LIKE '%#标签%' 粗筛，再按标签规则精确比对；其余词照常搜（AND）
      let q = CardTagSyntax.parseQuery(query)
      let m = matchAll(q.text, cardMatch)
      let like = q.tags.map { "%#" + escapeLike($0) + "%" }
      let sql = ([m.sql] + like.map { _ in #"c.body LIKE ? ESCAPE '\'"# }).joined(separator: " AND ")
      return try summaries(db, where: sql, m.args + StatementArguments(like), tags: q.tags).map(NoteSearchHit.card)
    case .excerpts:
      let m = matchAll(query, excerptMatch)
      return try excerpts(db, from: "\(excerptJoin) WHERE \(m.sql)", m.args).map(NoteSearchHit.excerpt)
    }
  }

  static func totals(_ db: Database) throws -> NoteTotals {
    let r = try Row.fetchOne(
      db, sql: "SELECT (SELECT COUNT(*) FROM cards), (SELECT COUNT(*) FROM excerpts)")
    return NoteTotals(cards: r?[0] ?? 0, excerpts: r?[1] ?? 0)
  }

  // MARK: - 文本规则

  /// 正文里的 [[标题]]：规则见 CardLinkSyntax.linkRegex（不跨行），去首尾空白，空的不算
  static func linkTitles(in body: String) -> [String] { CardLinkSyntax.titles(in: body) }

  /// 把指向 old 的 [[…]]（去空白后不区分大小写相同）换成 [[new]]，其他链接原样保留
  static func renameLinks(in body: String, from old: String, to new: String) -> String {
    let key = foldASCII(old)
    return body.replacing(CardLinkSyntax.linkRegex()) { m in
      foldASCII(m.1.trimmingCharacters(in: .whitespacesAndNewlines)) == key ? "[[\(new)]]" : String(m.0)
    }
  }

  /// 反链的句子片段：第一处指向 title 的 [[…]] 所在的句子（按换行和中英文句末标点切），过长时取它前后各约 50 字
  static func snippet(in body: String, linkingTo title: String) -> String {
    let key = foldASCII(title)
    guard
      let m = body.matches(of: CardLinkSyntax.linkRegex()).first(where: {
        foldASCII($0.1.trimmingCharacters(in: .whitespacesAndNewlines)) == key
      })
    else { return "" }
    // 换行用 isNewline 判断：Swift 里 "\r\n" 是一个字符，和 "\n" 不相等
    let stops: Set<Character> = ["。", "！", "？", "!", "?", "；", ";"]
    func isStop(_ ch: Character) -> Bool { ch.isNewline || stops.contains(ch) }
    var start = m.range.lowerBound
    while start > body.startIndex, !isStop(body[body.index(before: start)]) { start = body.index(before: start) }
    var end = m.range.upperBound
    while end < body.endIndex, !isStop(body[end]) { end = body.index(after: end) }
    if end < body.endIndex, !body[end].isNewline { end = body.index(after: end) }
    let sentence = body[start..<end]
    guard sentence.count > 120 else { return sentence.trimmingCharacters(in: .whitespacesAndNewlines) }
    let lo = body.index(m.range.lowerBound, offsetBy: -50, limitedBy: start) ?? start
    let hi = body.index(m.range.upperBound, offsetBy: 50, limitedBy: end) ?? end
    return (lo > start ? "…" : "") + body[lo..<hi].trimmingCharacters(in: .whitespacesAndNewlines) + (hi < end ? "…" : "")
  }

  /// 卡片列表摘要：前两个非空行，最多 200 字符
  static func preview(_ head: String) -> String {
    String(head.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
      .prefix(2).joined(separator: "\n").prefix(200))
  }

  /// 只把 A–Z 变成 a–z（与 SQLite NOCASE、LIKE 的大小写规则相同）
  static func foldASCII(_ s: String) -> String { CardLinkSyntax.fold(s) }

  /// LIKE 的通配符按字面匹配（配合 ESCAPE '\'）
  static func escapeLike(_ s: String) -> String {
    s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
  }

  static func notFound(_ what: String, _ id: Int64) -> VersoError {
    VersoError(.validation, what == "卡片" ? "找不到这张卡片。" : "找不到这条摘录。", detail: "\(what) id=\(id)")
  }
}
