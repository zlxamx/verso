// NoteService 的实现（设计方案 §5）：每个写操作一个事务，任何一步出错整体回滚；SQL 与双链规则在 NoteRepository。

public import VersoModels
import Dispatch
import GRDB

public struct LiveNoteService: NoteService {
  let db: LibraryDatabase
  let clock: any VersoClock

  public init(_ db: LibraryDatabase, clock: any VersoClock = SystemClock()) {
    self.db = db
    self.clock = clock
  }

  // MARK: - 摘录

  public func createExcerpt(_ input: NewExcerpt) async throws(VersoError) -> Excerpt {
    try Self.validContent(input)
    let now = clock.now()
    return try wrap("保存摘录") {
      try db.writer.write { db in try NoteRepository.excerpt(db, NoteRepository.insertExcerpt(db, input, now: now)) }
    }
  }

  public func updateExcerpt(_ id: Int64, _ patch: ExcerptPatch) async throws(VersoError) -> Excerpt {
    let now = clock.now()
    return try wrap("修改摘录") {
      try db.writer.write { db in
        try NoteRepository.updateExcerpt(db, id, patch, now: now)
        return try NoteRepository.excerpt(db, id)
      }
    }
  }

  public func deleteExcerpt(_ id: Int64) async throws(VersoError) {
    try wrap("删除摘录") { try db.writer.write { try $0.execute(sql: "DELETE FROM excerpts WHERE id = ?", arguments: [id]) } }
  }

  public func excerpt(_ id: Int64) async throws(VersoError) -> Excerpt {
    try wrap("读取摘录") { try db.writer.read { try NoteRepository.excerpt($0, id) } }
  }

  public func excerpts(forArticle articleId: Int64) async throws(VersoError) -> [Excerpt] {
    try wrap("读取本文摘录") {
      try db.writer.read { try NoteRepository.excerpts($0, from: "\(NoteRepository.excerptJoin) WHERE e.article_id = ?", [articleId], order: "e.created_at, e.id") }
    }
  }

  public func excerpts(forChapter chapterId: Int64) async throws(VersoError) -> [Excerpt] {
    try wrap("读取本章摘录") {
      try db.writer.read {
        try NoteRepository.excerpts(
          $0, from: "\(NoteRepository.excerptJoin) WHERE be.chapter_id = ?", [chapterId], order: NoteRepository.chapterOrder)
      }
    }
  }

  public func excerpts(forBook uid: String) async throws(VersoError) -> [Excerpt] {
    try wrap("读取全书摘录") {
      try db.writer.read {
        try NoteRepository.excerpts(
          $0, from: "\(NoteRepository.excerptJoin) WHERE be.book_uid = ?", [uid], order: "be.chapter_index, \(NoteRepository.chapterOrder)")
      }
    }
  }

  public func excerpts(_ segment: NoteSegment) async throws(VersoError) -> [Excerpt] {
    guard segment != .cards else { return [] }
    return try await search(segment, "").compactMap { if case .excerpt(let e) = $0 { e } else { nil } }
  }

  // MARK: - 卡片

  public func createCard(title: String, body: String, excerptId: Int64?) async throws(VersoError) -> Card {
    let title = try NoteRepository.validTitle(title)
    let now = clock.now()
    return try wrap("新建卡片") {
      try db.writer.write { db in
        let id = try NoteRepository.insertCard(db, title: title, body: body, now: now)
        if let excerptId { try NoteRepository.link(db, excerptId: excerptId, cardId: id, now: now) }
        return try NoteRepository.card(db, id)
      }
    }
  }

  public func writeCard(from excerpt: NewExcerpt, title: String, body: String) async throws(VersoError) -> CardDetail {
    try Self.validContent(excerpt)
    let title = try NoteRepository.validTitle(title)
    let now = clock.now()
    return try wrap("升级为卡片") {
      try db.writer.write { db in
        let excerptId = try NoteRepository.insertExcerpt(db, excerpt, now: now)
        let cardId = try NoteRepository.insertCard(db, title: title, body: body, now: now)
        try NoteRepository.link(db, excerptId: excerptId, cardId: cardId, now: now)
        return try NoteRepository.detail(db, cardId)
      }
    }
  }

  public func writeCard(fromExcerpt excerptId: Int64, title: String, body: String) async throws(VersoError) -> Card {
    let title = try NoteRepository.validTitle(title)
    let now = clock.now()
    return try wrap("升级为卡片") {
      try db.writer.write { db in
        let cardId = try NoteRepository.insertCard(db, title: title, body: body, now: now)
        try NoteRepository.link(db, excerptId: excerptId, cardId: cardId, now: now)
        try NoteRepository.updateExcerpt(db, excerptId, ExcerptPatch(note: ""), now: now)
        return try NoteRepository.card(db, cardId)
      }
    }
  }

  public func saveCard(_ id: Int64, title: String, body: String) async throws(VersoError) -> Card {
    let title = try NoteRepository.validTitle(title)
    let now = clock.now()
    return try wrap("保存卡片") {
      try db.writer.write { db in
        try NoteRepository.updateCard(db, id, title: title, body: body, now: now)
        return try NoteRepository.card(db, id)
      }
    }
  }

  /// 外键级联：双链和摘录关联随卡片删除；摘录本身和别的卡片正文不动
  public func deleteCard(_ id: Int64) async throws(VersoError) {
    try wrap("删除卡片") { try db.writer.write { try $0.execute(sql: "DELETE FROM cards WHERE id = ?", arguments: [id]) } }
  }

  public func card(_ id: Int64) async throws(VersoError) -> CardDetail {
    try wrap("读取卡片") { try db.writer.read { try NoteRepository.detail($0, id) } }
  }

  public func cards() async throws(VersoError) -> [CardSummary] {
    try wrap("读取卡片列表") { try db.writer.read { try NoteRepository.summaries($0, where: "1") } }
  }

  public func allCards() async throws(VersoError) -> [Card] {
    try wrap("读取全部卡片") {
      try db.writer.read { db in
        try Row.fetchAll(db, sql: "SELECT id, title, body, created_at, updated_at FROM cards ORDER BY id").map { r in
          Card(id: r["id"], title: r["title"], body: r["body"], createdAt: r["created_at"], updatedAt: r["updated_at"])
        }
      }
    }
  }

  public func cards(ids: [Int64]) async throws(VersoError) -> [CardDetail] {
    try wrap("读取卡片") {
      try db.writer.read { db in
        try ids.compactMap { id in
          try Int64.fetchOne(db, sql: "SELECT id FROM cards WHERE id = ?", arguments: [id]) == nil ? nil : try NoteRepository.detail(db, id)
        }
      }
    }
  }

  public func cardId(titled title: String) async throws(VersoError) -> Int64? {
    let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return nil }
    return try wrap("查找卡片") { try db.writer.read { try NoteRepository.cardId($0, titled: t) } }
  }

  public func randomCardId(excluding: Int64?) async throws(VersoError) -> Int64? {
    try wrap("随机卡片") {
      try db.writer.read { try Int64.fetchOne($0, sql: "SELECT id FROM cards WHERE id IS NOT ? ORDER BY RANDOM() LIMIT 1", arguments: [excluding]) }
    }
  }

  // MARK: - 关联

  public func link(excerptId: Int64, cardId: Int64) async throws(VersoError) {
    let now = clock.now()
    try wrap("关联卡片") { try db.writer.write { try NoteRepository.link($0, excerptId: excerptId, cardId: cardId, now: now) } }
  }

  public func unlink(excerptId: Int64, cardId: Int64) async throws(VersoError) {
    let now = clock.now()
    try wrap("解除关联") { try db.writer.write { try NoteRepository.unlink($0, excerptId: excerptId, cardId: cardId, now: now) } }
  }

  public func linkCards(from sourceId: Int64, to targetId: Int64) async throws(VersoError) {
    try wrap("关联卡片") { try db.writer.write { try NoteRepository.linkCards($0, from: sourceId, to: targetId) } }
  }

  public func unlinkCards(from sourceId: Int64, to targetId: Int64) async throws(VersoError) {
    try wrap("解除关联") { try db.writer.write { try NoteRepository.unlinkCards($0, from: sourceId, to: targetId) } }
  }

  public func allManualCardLinks() async throws(VersoError) -> [Int64: [Int64]] {
    try wrap("读取卡片关联") { try db.writer.read(NoteRepository.allManualCardLinks) }
  }

  // MARK: - 搜索与计数

  public func search(_ segment: NoteSegment, _ query: String) async throws(VersoError) -> [NoteSearchHit] {
    try wrap("搜索笔记") { try db.writer.read { try NoteRepository.search($0, segment, query) } }
  }

  public func totals() async throws(VersoError) -> NoteTotals {
    try wrap("读取笔记总数") { try db.writer.read(NoteRepository.totals) }
  }

  /// 不去重：改想法、改正文不改变总数，界面也要收到通知去重读列表
  public func observe() -> AsyncStream<NoteTotals> {
    let observation = ValueObservation.tracking(
      regions: [Table("excerpts"), Table("cards"), Table("card_excerpts"), Table("card_links"), Table("book_excerpts")], fetch: NoteRepository.totals)
    let writer = db.writer
    // GRDB 要求 .async(onQueue:) 用串行队列：并发队列上回调会乱序，旧总数可能晚于新总数推出去
    let queue = DispatchQueue(label: "verso.notes.observe", qos: .userInitiated)
    return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let cancellable = observation.start(
        in: writer, scheduling: .async(onQueue: queue),
        onError: { _ in continuation.finish() },
        onChange: { continuation.yield($0) })
      continuation.onTermination = { _ in cancellable.cancel() }
    }
  }

  /// 原文或译文至少一个非空（表上的 CHECK 兜底，这里给能显示的提示）
  static func validContent(_ input: NewExcerpt) throws(VersoError) {
    let quote = input.anchor.quoteText.trimmingCharacters(in: .whitespacesAndNewlines)
    let translated = (input.quoteTranslated ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !quote.isEmpty || !translated.isEmpty else { throw VersoError(.validation, "摘录内容不能为空。") }
  }
}
