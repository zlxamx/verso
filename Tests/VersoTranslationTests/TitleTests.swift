// 列表批量翻译标题与中文标题判断测试（逐条移植自 tests/translation/titles.test.ts，对应 S3-23）。

import Foundation
import GRDB
import Testing
import VersoModels
import VersoStorage
@testable import VersoTranslation

private func makeTitlesEnv(_ titles: [String], key: Bool = true, timeout: TimeInterval = 0.03) throws -> TestEnv {
  let c = try TestEnv(key: key, html: "", title: titles[0], concurrency: 1, timeout: timeout)
  for i in 1..<titles.count {
    try c.insertArticle(id: Int64(i + 1), title: titles[i], html: "")
  }
  return c
}

private func titleZh(_ c: TestEnv, _ id: Int64) async throws -> String? {
  try await c.db.writer.read { db in
    try Row.fetchOne(db, sql: "SELECT title_zh FROM articles WHERE id = ?", arguments: [id])?["title_zh"]
  }
}

@Suite("列表批量翻译标题")
struct TitleTranslationTests {
  @Test("一次请求翻多条，写入 title_zh 并返回；跳过中文、无标题、已有译文")
  func batchTranslateSkipsUnneeded() async throws {
    let c = try makeTitlesEnv(["Hello World", "这是中文标题", "(无标题)", "Already done", "Rust 2026 roadmap"])
    try await c.db.writer.write { db in
      try db.execute(sql: "UPDATE articles SET title_zh = '已译' WHERE id = 4")
    }
    let res = try await c.t.translateTitles([1, 2, 3, 4, 5])
    #expect(c.ds.calls == [["1", "5"]])
    #expect(res == [1: "译:Hello World", 5: "译:Rust 2026 roadmap"])
    // 存库即发事件，界面靠它更新；跳过的（中文、无标题、已有译文）不发
    #expect(c.bus.titles == [1: "译:Hello World", 5: "译:Rust 2026 roadmap"])
    #expect(try await titleZh(c, 1) == "译:Hello World")
    #expect(try await titleZh(c, 2) == nil)
    #expect(try await titleZh(c, 4) == "已译")

    let usage = try await c.db.writer.read { try Int64?.fetchAll($0, sql: "SELECT article_id FROM usage_log") }
    #expect(usage == [nil])
  }

  @Test("全是不需要翻的标题时不发请求")
  func allSkippedMakesNoRequest() async throws {
    let c = try makeTitlesEnv(["中文标题"])
    let res = try await c.t.translateTitles([1, 99])
    #expect(res.isEmpty)
    #expect(c.ds.calls.isEmpty)
  }

  @Test("一页标题一次请求；超过 100 条按顺序再发一次")
  func splitsOver100() async throws {
    let titles = (0..<130).map { "Title \($0)" }
    let c = try makeTitlesEnv(titles, timeout: 5)
    let ids = (1...130).map(Int64.init)
    let res = try await c.t.translateTitles(ids)
    #expect(c.ds.calls.map(\.count) == [100, 30])
    #expect(res.count == 130)
  }

  @Test("按入参顺序（列表从上到下）请求，逐条发 titleTranslated")
  func keepsListOrder() async throws {
    let c = try makeTitlesEnv(["One", "Two", "Three", "Four"])
    let res = try await c.t.translateTitles([3, 1, 4, 2])
    #expect(c.ds.calls == [["3", "1", "4", "2"]])
    #expect(res.count == 4)
    let order = c.bus.events.compactMap { if case .titleTranslated(let id, _) = $0 { id } else { nil } }
    #expect(order == [3, 1, 4, 2])
  }

  @Test("可重试的错误会重试；模型漏掉的条目不写入")
  func retriesAndSkipsDropped() async throws {
    let c = try makeTitlesEnv(["One", "Two"])
    c.ds.queue = [.status(429), .drop(["2"])]
    let res = try await c.t.translateTitles([1, 2])
    #expect(c.ds.calls.count == 2)
    #expect(res == [1: "译:One"])
    #expect(c.bus.titles == [1: "译:One"])
    #expect(try await titleZh(c, 2) == nil)
  }

  @Test("没有 API Key / Key 无效时抛错")
  func throwsOnNoKeyAndAuth() async throws {
    let noKeyEnv = try makeTitlesEnv(["One"], key: false)
    do throws(VersoError) {
      _ = try await noKeyEnv.t.translateTitles([1])
      Issue.record("预期缺少 API Key 时应抛出 NO_KEY")
    } catch {
      #expect(error.code == .noKey)
    }

    let authEnv = try makeTitlesEnv(["One"])
    authEnv.ds.queue = [.status(401)]
    do throws(VersoError) {
      _ = try await authEnv.t.translateTitles([1])
      Issue.record("预期 401 时应抛出 AUTH")
    } catch {
      #expect(error.code == .auth)
    }
  }

  @Test("同一批正在翻时重复请求直接跳过")
  func deduplicatesInFlight() async throws {
    let c = try makeTitlesEnv(["One"], timeout: 5)
    c.ds.delayMs = 20
    async let first = c.t.translateTitles([1])
    async let second = c.t.translateTitles([1])
    let (a, b) = try await (first, second)
    #expect(c.ds.calls.count == 1)
    let merged = a.merging(b) { x, _ in x }
    #expect(merged == [1: "译:One"])
  }
}

@Suite("isMostlyChinese")
struct TitleFilterTests {
  struct Case: Sendable, CustomTestStringConvertible {
    let text: String
    let expected: Bool
    var testDescription: String { "\(text) → \(expected)" }
  }

  @Test(
    "判断标题是否主要为中文",
    arguments: [
      Case(text: "这是中文标题", expected: true),
      Case(text: "GPT-5 发布了新的推理模型", expected: true),
      Case(text: "How Rust handles 内存", expected: false),
      Case(text: "Hello World", expected: false),
      Case(text: "日本語のタイトル", expected: false),
      Case(text: "", expected: false)
    ]
  )
  func checksIsMostlyChinese(_ c: Case) {
    #expect(TitleFilter.isMostlyChinese(c.text) == c.expected)
  }
}
