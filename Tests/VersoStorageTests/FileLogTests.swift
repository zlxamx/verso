// JSONL 文件日志轮转与脱敏测试（S4-19、S3-24；无对应 TS 文件，测试 VersoStorage/FileLog.swift）

import Foundation
import Testing
@testable import VersoStorage

@Suite("文件日志")
struct FileLogTests {
  private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "verso-log-test-\(UUID().uuidString)")
    return dir
  }

  private func readLines(_ url: URL) throws -> [String] {
    let text = try String(contentsOf: url, encoding: .utf8)
    return text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
  }

  private func listFileNames(_ dir: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
  }

  @Test("S4-19：单行输出合法 JSON，键为 cat/level/msg/ts，ts 符合含毫秒的 ISO 8601")
  func lineFormatJSON() throws {
    let date = Date(timeIntervalSince1970: 1_700_000_000.125)
    let raw = VersoLog.line(.warn, "refresh", "测试消息", date: date)

    let obj = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: String])
    #expect(Set(obj.keys) == Set(["cat", "level", "msg", "ts"]))
    #expect(obj["cat"] == "refresh")
    #expect(obj["level"] == "warn")
    #expect(obj["msg"] == "测试消息")
    #expect(obj["ts"] == "2023-11-14T22:13:20.125Z")

    // 键按字母序排列且不转义斜杠
    let expected = #"{"cat":"refresh","level":"warn","msg":"测试消息","ts":"2023-11-14T22:13:20.125Z"}"#
    #expect(raw == expected)
  }

  @Test("S3-24：脱敏把明文 Key、Bearer Key 与掩码 Key 换成 [key]，整行不含 sk-，非 Key 内容与特殊字符保留")
  func redactionAndEscaping() throws {
    #expect(VersoLog.redact("sk-abc123") == "[key]")
    #expect(VersoLog.redact("Bearer sk-ABC_def-456") == "Bearer [key]")
    #expect(VersoLog.redact("sk-••••••••8f2a") == "[key]")
    #expect(VersoLog.redact("混合 sk-abc123 和 Bearer sk-ABC_def-456 以及 sk-••••••••8f2a 结束") == "混合 [key] 和 Bearer [key] 以及 [key] 结束")

    let plain = "中文内容、\"双引号\"与\n换行 https://example.com/a/b"
    #expect(VersoLog.redact(plain) == plain)

    let date = Date(timeIntervalSince1970: 1_700_000_000.000)
    let lineWithKeys = VersoLog.line(.error, "translation", "请求失败：Bearer sk-ABC_def-456 / sk-abc123 / sk-••••••••8f2a", date: date)
    #expect(!lineWithKeys.contains("sk-"))
    let parsedKeys = try #require(JSONSerialization.jsonObject(with: Data(lineWithKeys.utf8)) as? [String: String])
    #expect(parsedKeys["msg"] == "请求失败：Bearer [key] / [key] / [key]")

    let linePlain = VersoLog.line(.info, "opml", plain, date: date)
    let parsedPlain = try #require(JSONSerialization.jsonObject(with: Data(linePlain.utf8)) as? [String: String])
    #expect(parsedPlain["msg"] == plain)
    #expect(linePlain.contains(#"\"双引号\""#))
    #expect(linePlain.contains(#"\n"#))
  }

  @Test("S4-19：超过 maxBytes 时轮转，最多保留 keep=3 个文件，旧文件在后、最早的行被淘汰且单文件不超限")
  func rotationKeepThree() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let logURL = dir.appending(path: "verso.log")
    let maxBytes = 200
    let file = JSONLLogFile(url: logURL, maxBytes: maxBytes, keep: 3)

    // 每行固定 45 字节（含换行），每 5 行达到 225 >= 200 触发一次轮转；写 18 行后：
    // 00..04 -> 被淘汰；05..09 -> verso.2.log；10..14 -> verso.1.log；15..17 -> verso.log
    let lineLen = 45
    let lines = (0..<18).map { i in
      let prefix = String(format: "seq=%02d ", i)
      return prefix + String(repeating: "x", count: lineLen - 1 - prefix.utf8.count)
    }
    for l in lines {
      #expect(l.utf8.count == lineLen - 1)
      file.append(l)
    }

    #expect(try listFileNames(dir) == ["verso.1.log", "verso.2.log", "verso.log"])

    let current = try readLines(logURL)
    let rot1 = try readLines(file.rotatedURL(1))
    let rot2 = try readLines(file.rotatedURL(2))

    #expect(rot2 == Array(lines[5..<10]))
    #expect(rot1 == Array(lines[10..<15]))
    #expect(current == Array(lines[15..<18]))

    // 验证 verso.2.log 内容比 verso.1.log 旧，且最早的行（seq=00..04）已被丢弃
    let allKept = rot2 + rot1 + current
    for dropped in lines[0..<5] {
      #expect(!allKept.contains(dropped))
    }

    for url in [logURL, file.rotatedURL(1), file.rotatedURL(2)] {
      let bytes = try Data(contentsOf: url).count
      #expect(bytes <= maxBytes + lineLen)
    }
  }

  @Test("S4-19：keep=1 时超过上限删掉旧内容，只保留 verso.log")
  func rotationKeepOne() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let logURL = dir.appending(path: "verso.log")
    let file = JSONLLogFile(url: logURL, maxBytes: 100, keep: 1)

    let old1 = "old-01-" + String(repeating: "a", count: 50)
    let old2 = "old-02-" + String(repeating: "b", count: 50)
    let fresh = "fresh-03"

    file.append(old1)
    file.append(old2)  // 累计 116 字节 >= 100，触发删除
    file.append(fresh) // 写入新的 verso.log

    #expect(try listFileNames(dir) == ["verso.log"])
    #expect(try readLines(logURL) == [fresh])
  }

  @Test("S4-19：目标目录不存在时 append 自动创建多级目录")
  func createsMissingDirectory() throws {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: root) }

    let nestedDir = root.appending(path: "nested/logs")
    #expect(!FileManager.default.fileExists(atPath: nestedDir.path))

    let logURL = nestedDir.appending(path: "verso.log")
    let file = JSONLLogFile(url: logURL, maxBytes: 1024, keep: 3)
    file.append("first-line")

    #expect(FileManager.default.fileExists(atPath: logURL.path))
    #expect(try readLines(logURL) == ["first-line"])
  }

  @Test("S4-19：重新创建指向同一文件的 JSONLLogFile 会追加而不覆盖，并按已有大小计算轮转")
  func reopenAppendsAndRotatesByExistingSize() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let logURL = dir.appending(path: "verso.log")
    let maxBytes = 120
    let firstLine = "part1-" + String(repeating: "a", count: 60)  // 67 字节（含换行）
    let secondLine = "part2-" + String(repeating: "b", count: 60) // 67 字节（含换行），合并 134 >= 120 触发轮转
    let thirdLine = "part3-after-rotate"

    do {
      let writer1 = JSONLLogFile(url: logURL, maxBytes: maxBytes, keep: 3)
      writer1.append(firstLine)
    }

    let writer2 = JSONLLogFile(url: logURL, maxBytes: maxBytes, keep: 3)
    writer2.append(secondLine)
    writer2.append(thirdLine)

    #expect(try listFileNames(dir) == ["verso.1.log", "verso.log"])
    #expect(try readLines(writer2.rotatedURL(1)) == [firstLine, secondLine])
    #expect(try readLines(logURL) == [thirdLine])
  }
}
