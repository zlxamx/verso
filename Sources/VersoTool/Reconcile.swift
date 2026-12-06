import Foundation
import VersoDOM
import VersoFeeds
import VersoStorage

/// S0-05：对所有有译文的文章重新切段，看 translations 表里的每个 para_hash 能不能在新切段结果里找到。
enum Reconcile {
  static func run(dbPath: String) async throws {
    let db = try LibraryDatabase.openReadOnly(path: dbPath)
    let repo = ArticleRepository(db)
    let worker = try makeWorker()
    let ids = try repo.translatedArticleIds()
    var rowsTotal = 0, hits = 0, blocksTotal = 0, translatable = 0, covered = 0
    var segMs: [Double] = []
    var misses: [(Int64, String)] = []
    for id in ids {
      let article = try repo.get(id)
      let cached = try repo.translations(articleId: id)
      let t0 = ContinuousClock.now
      let seg = try await worker.segment(article.contentHtml)
      segMs.append(elapsedMs(since: t0))
      let hashes = Set(seg.blocks.map(\.hash))
      blocksTotal += seg.blocks.count
      let todo = seg.blocks.filter { !$0.skipped }
      translatable += todo.count
      covered += todo.filter { cached[$0.hash] != nil }.count
      rowsTotal += cached.count
      for h in cached.keys {
        if hashes.contains(h) { hits += 1 } else { misses.append((id, h)) }
      }
    }
    let rate = rowsTotal == 0 ? 0 : Double(hits) / Double(rowsTotal) * 100
    print("""
      缓存对账（只读：\(dbPath)）
        有译文的文章：\(ids.count) 篇
        重新切段：\(blocksTotal) 段（需翻译 \(translatable) 段，其中有缓存译文 \(covered) 段）
        translations 行：\(rowsTotal)
        命中：\(hits) / \(rowsTotal) = \(String(format: "%.2f", rate))%
        切段耗时：合计 \(String(format: "%.0f", segMs.reduce(0, +))) ms，单篇最长 \(String(format: "%.1f", segMs.max() ?? 0)) ms
      """)
    for (id, h) in misses.prefix(20) { print("  未命中：article \(id) para_hash \(h)") }
    if hits != rowsTotal { exit(1) }
  }
}

/// 用 TS 版对整库每篇文章切段的结果逐篇比对（segmentedHtml、每段的全部字段和 hash）。
enum CompareDB {
  struct GoldenArticle: Decodable { var id: Int64; var segmentedHtml: String; var blocks: [SegBlock] }

  static func run(dbPath: String, goldenPath: String) async throws {
    let golden = try JSONDecoder().decode([GoldenArticle].self, from: Data(contentsOf: URL(filePath: goldenPath)))
    let repo = ArticleRepository(try LibraryDatabase.openReadOnly(path: dbPath))
    let worker = try makeWorker()
    var diffArticles: [Int64] = []
    var blocks = 0
    let t0 = ContinuousClock.now
    for g in golden {
      let seg = try await worker.segment(try repo.get(g.id).contentHtml)
      blocks += seg.blocks.count
      if seg.segmentedHtml != g.segmentedHtml || seg.blocks != g.blocks { diffArticles.append(g.id) }
    }
    let ms = elapsedMs(since: t0)
    print("整库比对：\(golden.count) 篇、\(blocks) 段，不一致 \(diffArticles.count) 篇；Swift 侧切段总耗时 \(String(format: "%.0f", ms)) ms（平均 \(String(format: "%.1f", ms / Double(max(golden.count, 1)))) ms/篇）")
    if !diffArticles.isEmpty {
      print("  不一致的文章：\(diffArticles.prefix(20).map(String.init).joined(separator: ", "))")
      exit(1)
    }
  }
}

enum FullTextProbe {
  static func run(url: String) async throws {
    let r = try await FullTextExtractor(worker: try makeWorker()).extract(url)
    let text = r.contentHtml.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
    let words = text.split(whereSeparator: \.isWhitespace).count
    let paragraphs = r.contentHtml.components(separatedBy: "<p").count - 1
    let images = r.contentHtml.components(separatedBy: "<img").count - 1
    print("全文抽取：\(r.finalURL)\n  标题：\(r.title ?? "-")\n  正文 HTML \(r.contentHtml.utf8.count) 字节，约 \(words) 词，\(paragraphs) 个 <p>，\(images) 张图\n  抓取 \(r.fetchMs) ms，抽取 \(r.extractMs) ms")
    let plain = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    print("  开头：\(plain.prefix(200))…\n  结尾：…\(plain.suffix(200))")
  }
}
