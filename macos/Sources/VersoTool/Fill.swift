import Foundation
import GRDB
import VersoStorage

/// S0-07：把库副本里的文章复制、打散发布时间，灌到目标篇数。只能用在副本上。
enum Fill {
  static func run(dbPath: String, target: Int) throws {
    guard dbPath.contains("/.local/") || dbPath.hasPrefix(".local/") else { fail("只允许灌 macos/.local/ 下的副本") }
    let db = try LibraryDatabase.open(path: dbPath)
    try db.writer.write { db in
      let current = try Int.fetchOne(db, sql: "SELECT count(*) FROM articles") ?? 0
      let sourceIds = try Int64.fetchAll(db, sql: "SELECT id FROM articles ORDER BY id")
      guard current < target, !sourceIds.isEmpty else { print("已有 \(current) 篇，不需要灌"); return }
      let maxPub = try Int64.fetchOne(db, sql: "SELECT max(published_at) FROM articles") ?? 0
      var added = 0
      while current + added < target {
        let src = sourceIds[added % sourceIds.count]
        // 每篇往前错开 37 分钟，保证列表上新旧交错；guid 加后缀避开 UNIQUE(feed_id, guid)
        try db.execute(sql: """
          INSERT INTO articles (feed_id, guid, title, title_zh, url, author, snippet, content_html, is_full_text, word_count,
                                published_at, fetched_at, is_read, is_starred, translation_state, audio_url, audio_duration, cover_url)
          SELECT feed_id, guid || '#fill' || ?, title, title_zh, url, author, snippet, '', is_full_text, word_count,
                 ? , fetched_at, (? % 3 = 0), 0, translation_state, audio_url, audio_duration, cover_url
          FROM articles WHERE id = ?
          """, arguments: [added, maxPub - Int64(added + 1) * 37 * 60_000, added, src])
        let newId = db.lastInsertedRowID
        try db.execute(sql: "INSERT INTO article_bodies (article_id, content_html) SELECT ?, content_html FROM article_bodies WHERE article_id = ?", arguments: [newId, src])
        added += 1
      }
      print("从 \(current) 篇灌到 \(current + added) 篇")
    }
  }
}
