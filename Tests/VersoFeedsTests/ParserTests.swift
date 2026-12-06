// S1-06 / S1-07 / S1-08：订阅源解析与 TS 版基准（Tests/Golden/parser）逐字段相同；V8 日期解析、网址规范化与 Node 相同。
import Foundation
import Testing
@testable import VersoFeeds
import VersoDOM
import VersoModels

private let shanghai = TimeZone(identifier: "Asia/Shanghai")!

private func golden<T: Decodable>(_ type: T.Type, _ path: String) throws -> T {
  try JSONDecoder().decode(T.self, from: Data(contentsOf: FeedsFixtures.golden.appending(path: path)))
}

struct ParserGolden: Decodable {
  struct Options: Decodable { var knownGuids: [String]?; var maxPodcastItems: Int? }
  struct Input: Decodable { var file: String?; var feedUrl: String; var contentType: String?; var now: Int64; var options: Options? }
  struct Err: Decodable { var code: String; var message: String }
  var input: Input
  var body: String?
  var output: ParsedFeed?
  var error: Err?
}

@Suite("订阅源解析（基准）")
struct ParserTests {
  static let names = ((try? FileManager.default.contentsOfDirectory(atPath: FeedsFixtures.golden.appending(path: "parser").path)) ?? [])
    .filter { $0.hasSuffix(".json") && $0 != "duration.json" }.sorted()

  @Test("S1-06：RSS 2.0 / RSS 1.0 / Atom / JSON Feed / 播客样本的每个字段与 TS 版相同", arguments: names)
  func matchesTS(_ name: String) async throws {
    let g = try golden(ParserGolden.self, "parser/\(name)")
    let body = try #require(g.input.file.map(FeedsFixtures.read) ?? g.body)
    let options = ParseFeedOptions(knownGuids: g.input.options?.knownGuids.map(Set.init), maxPodcastItems: g.input.options?.maxPodcastItems)
    let result: Result<ParsedFeed, VersoError>
    do {
      result = .success(
        try await FeedParser.parse(
          body: body, feedUrl: g.input.feedUrl, contentType: g.input.contentType, now: g.input.now, options: options, html: testWorker,
          timeZone: shanghai))
    } catch {
      result = .failure(error)
    }
    switch result {
    case .success(let out):
      let expected = try #require(g.output, "TS 版解析失败（\(g.error?.message ?? "")），Swift 版却成功了")
      #expect(out.title == expected.title)
      #expect(out.siteUrl == expected.siteUrl)
      #expect(out.iconUrl == expected.iconUrl)
      #expect(out.lastUpdatedAt == expected.lastUpdatedAt)
      #expect(out.items.count == expected.items.count)
      for (a, e) in zip(out.items, expected.items) { #expect(a == e, "条目 \(e.guid)") }
    case .failure(let error):
      let expected = try #require(g.error, "Swift 版解析失败：\(error.message) \(error.detail ?? "")")
      #expect(error.code.rawValue == expected.code)
      #expect(error.message == expected.message)
    }
  }

  struct DurationCase: Decodable { var input: String?; var output: Int? }

  @Test("parseDurationSeconds：秒、mm:ss、hh:mm:ss 与各种怪输入")
  func duration() throws {
    for c in try golden([DurationCase].self, "parser/duration.json") {
      #expect(FeedParser.parseDurationSeconds(c.input) == c.output, "\(c.input ?? "nil")")
    }
  }

  @Test("S1-07：没有 guid 和链接时，兜底 guid = sha256(标题 \\0 isoDate) 与 TS 版逐字相同")
  func fallbackGuid() async throws {
    let g = try golden(ParserGolden.self, "parser/sample-rss.json")
    let third = try #require(g.output?.items.first { $0.title == "Hash Fallback Guid Post" })
    // isoDate 是 new Date('Sat, 21 Nov 2026 08:00:00 GMT').toISOString()
    #expect(third.guid == FeedParser.computeFallbackGuid("Hash Fallback Guid Post", "2026-11-21T08:00:00.000Z"))
  }

  @Test("plainTextToHtml 与 TS 版相同")
  func plainTextToHtml() throws {
    struct C: Decodable { var input: String; var output: String }
    for c in try golden([C].self, "html/_plain-text-to-html.json") { #expect(FeedParser.plainTextToHtml(c.input) == c.output) }
  }
}

@Suite("V8 日期")
struct JSDateTests {
  struct ParseCase: Decodable { var input: String; var output: Int64?; var iso: String? }
  struct UTCCase: Decodable { var input: Int64; var output: String }

  @Test("Date.parse 与 Node（Asia/Shanghai）逐毫秒相同", arguments: try! golden([ParseCase].self, "date/parse.json"))
  func parse(_ c: ParseCase) {
    let ms = JSDate.parse(c.input, timeZone: shanghai)
    #expect(ms == c.output, "\(c.input)")
    #expect(ms.flatMap(JSDate.isoString) == c.iso)
  }

  @Test("toUTCString 与 Node 相同")
  func utcString() throws {
    for c in try golden([UTCCase].self, "date/utc-string.json") { #expect(JSDate.utcString(c.input) == c.output) }
  }
}

@Suite("网址规范化")
struct URLToolsTests {
  struct ResolveCase: Decodable { var input: String; var base: String?; var output: String? }
  struct NormalizeCase: Decodable {
    struct Err: Decodable { var code: String; var message: String }
    var input: String
    var output: String?
    var error: Err?
  }

  @Test("resolveAbsoluteUrl 与 TS 版相同")
  func resolve() throws {
    for c in try golden([ResolveCase].self, "url/resolve.json") {
      #expect(URLTools.resolveAbsoluteUrl(c.input, c.base) == c.output, "\(c.input) | \(c.base ?? "-")")
    }
  }

  @Test("normalizeHttpUrl 与 TS 版相同（含错误文案）")
  func normalize() throws {
    for c in try golden([NormalizeCase].self, "url/normalize.json") {
      do {
        let v = try URLTools.normalizeHttpUrl(c.input)
        #expect(v == c.output, "\(c.input)")
      } catch {
        #expect(error.code.rawValue == c.error?.code, "\(c.input)")
        #expect(error.message == c.error?.message, "\(c.input)")
      }
    }
  }
}
