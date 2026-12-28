// 开发用命令行工具（没有界面，可以 swift run）。
//   verso-tool reconcile <rss.db>                 S0-05 缓存对账：只读打开库副本，重新切段，比对 translations.para_hash
//   verso-tool compare-db <rss.db> <golden.json>  用 TS 版对整库切段的结果（make-golden.mjs --db）逐篇比对
//   verso-tool fill <work.db> <目标篇数>          把库副本灌到指定文章数（S0-07 列表性能）
//   verso-tool fulltext <url>                     S0-06 全文抽取试跑
//   verso-tool readability-file <html>            对本地网页文件跑 Readability，输出 JSON
//   verso-tool open-db <.local/副本>               S1-02：原生版打开老库并读写一次
//   verso-tool refresh <.local/副本>               S1-07：在副本上真实刷新全部订阅，统计新增的重复文章
//   verso-tool s4-fulltext <.local/副本>           S4-03/04：selfh.st 默认抓全文、Nature 付费失败、抓全文后降为 partial
//   verso-tool s4-opml <.local/副本> <.local/空库>  S4-01：导出 → 导入空库结构一致、进度事件、中途取消
//   verso-tool book <epub/txt/目录>… [--quiet]     解析书：章目录、字数、耗时、警告；目录会找里面全部的 EPUB / TXT。只读，不入库
//   verso-tool book-perf <epub/txt>               在临时库里导入一本书，量导入和打开各章的时间
//   verso-tool page <网址或本地 html> [原网址]      存网页试跑：标题、作者、日期、字数、正文开头；不入库
//   verso-tool search <rss.db 副本> <词>…          文章搜索：每个词搜到多少篇、第一页和全部翻完各用多久。只读
import Foundation
import VersoDOM
import VersoFeeds
import VersoModels
import VersoStorage

let workerPath = ProcessInfo.processInfo.environment["VERSO_DOM_WORKER"] ?? "Sources/VersoDOM/Resources/dom-worker.js"

func makeWorker() throws -> DOMWorker {
  try DOMWorker(scriptSource: String(contentsOfFile: workerPath, encoding: .utf8))
}

func elapsedMs(since start: ContinuousClock.Instant) -> Double {
  let d = ContinuousClock.now - start
  return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
}

func fail(_ msg: String) -> Never {
  FileHandle.standardError.write(Data((msg + "\n").utf8))
  exit(2)
}

let args = CommandLine.arguments.dropFirst()
do {
  switch args.first {
  case "reconcile":
    guard args.count == 2 else { fail("用法：verso-tool reconcile <rss.db>") }
    try await Reconcile.run(dbPath: args[args.startIndex + 1])
  case "compare-db":
    guard args.count == 3 else { fail("用法：verso-tool compare-db <rss.db> <golden.json>") }
    try await CompareDB.run(dbPath: args[args.startIndex + 1], goldenPath: args[args.startIndex + 2])
  case "fill":
    guard args.count == 3, let n = Int(args[args.startIndex + 2]) else { fail("用法：verso-tool fill <work.db> <目标篇数>") }
    try Fill.run(dbPath: args[args.startIndex + 1], target: n)
  case "fulltext":
    guard args.count == 2 else { fail("用法：verso-tool fulltext <url>") }
    try await FullTextProbe.run(url: args[args.startIndex + 1])
  case "readability-file":
    guard args.count == 2 else { fail("用法：verso-tool readability-file <html 文件>") }
    let html = try String(contentsOfFile: args[args.startIndex + 1], encoding: .utf8)
    let r = try await makeWorker().readability(html, url: "https://example.com/")
    let out = try JSONSerialization.data(withJSONObject: r.map { ["title": $0.title as Any, "contentHtml": $0.contentHtml] } ?? NSNull(), options: [.fragmentsAllowed])
    FileHandle.standardOutput.write(out)
  case "open-db":
    guard args.count == 2 else { fail("用法：verso-tool open-db <.local/副本>") }
    try await S1Checks.openDB(args[args.startIndex + 1])
  case "refresh":
    guard args.count == 2 else { fail("用法：verso-tool refresh <.local/副本>") }
    try await S1Checks.refresh(args[args.startIndex + 1])
  case "s4-fulltext":
    guard args.count == 2 else { fail("用法：verso-tool s4-fulltext <.local/副本>") }
    try await S4Checks.fullText(args[args.startIndex + 1])
  case "s4-opml":
    guard args.count == 3 else { fail("用法：verso-tool s4-opml <.local/副本> <.local/空库>") }
    try await S4Checks.opml(args[args.startIndex + 1], args[args.startIndex + 2])
  case "fetch-corpus":
    guard args.count == 3 else { fail("用法：verso-tool fetch-corpus <.local/副本库> <.local/目录>") }
    try await ParseCorpus.fetch(args[args.startIndex + 1], args[args.startIndex + 2])
  case "parse-corpus":
    guard args.count == 3, let now = Int64(args[args.startIndex + 2]) else { fail("用法：verso-tool parse-corpus <目录> <now 毫秒>") }
    try await ParseCorpus.parse(args[args.startIndex + 1], now: now)
  case "page":
    guard args.count >= 2 else { fail("用法：verso-tool page <网址或本地 html> [原网址]") }
    let input = args[args.startIndex + 1]
    let kit = FeedsKit(db: try .inMemory(), http: URLSessionHTTPClient(), worker: try makeWorker(), events: LocalEventBus())
    let t0 = ContinuousClock.now
    if args.count == 3 {
      let p = try await makeWorker().extractPage(String(contentsOfFile: input, encoding: .utf8), url: args[args.startIndex + 2])
      print("\(p.status) 「\(p.title)」 \(p.site) / \(p.author) \(Int64(p.publishedAt)) 正文 \(p.contentHtml.utf8.count) 字节，\(Int(elapsedMs(since: t0))) ms\n\(p.contentHtml.prefix(1500))")
    } else {
      let r = try await kit.pages.save(input)
      let a = try await kit.articles.get(r.articleId)
      print("「\(a.item.title)」 \(a.author ?? "-") \(a.wordCount) 词 封面 \(a.item.imageUrl != nil) \(Int(elapsedMs(since: t0))) ms\n\(a.item.snippet.prefix(150))")
    }
  case "search":
    guard args.count >= 3 else { fail("用法：verso-tool search <rss.db 副本> <词>…") }
    let repo = ArticleRepository(try LibraryDatabase.openReadOnly(path: args[args.startIndex + 1]))
    for word in args.dropFirst(2) {
      let t0 = ContinuousClock.now
      var page = try repo.list(ListQuery(scope: .all, unreadOnly: false, search: word))
      let first = elapsedMs(since: t0)
      var n = page.items.count
      while let c = page.nextCursor {
        page = try repo.list(ListQuery(scope: .all, unreadOnly: false, cursor: c, search: word))
        n += page.items.count
      }
      print(String(format: "%@：%d 篇，第一页 %.0f ms，全部 %.0f ms；%@", word, n, first, elapsedMs(since: t0), page.items.first?.snippet.prefix(40).description ?? ""))
    }
  case "book":
    guard args.count >= 2 else { fail("用法：verso-tool book <epub/txt/目录>… [--quiet]") }
    BookChecks.inspect(args.dropFirst().filter { $0 != "--quiet" }, quiet: args.contains("--quiet"))
  case "book-perf":
    guard args.count == 2 else { fail("用法：verso-tool book-perf <epub/txt>") }
    try await BookChecks.perf(args[args.startIndex + 1])
  default:
    fail("命令：book | book-perf | fetch-corpus | parse-corpus | reconcile | compare-db | fill | fulltext | readability-file | open-db | refresh")
  }
} catch {
  fail("失败：\(error)")
}
