// 提示词与 DeepSeek 请求 body 逐字节基准测试（对应 S3-04，对照 src/main/services/translation/deepseek.ts 和 prompt.ts）。

import Foundation
import Testing
import VersoModels
@testable import VersoTranslation

@Suite("提示词与请求 body（S3-04）")
struct PromptGoldenTests {
  struct GoldenItem: Decodable {
    var id: String
    var text: String
  }

  struct GoldenInput: Decodable {
    var kind: String
    var style: String?
    var title: String?
    var prevContext: String?
    var items: [GoldenItem]
  }

  struct GoldenRequest: Decodable {
    var baseUrl: String
    var model: String
    var json: Bool
    var stream: Bool
    var maxTokens: Int?
    var messages: [ChatMessage]
  }

  struct GoldenEntry: Decodable {
    var name: String
    var input: GoldenInput
    var request: GoldenRequest
    var body: String
  }

  @Test("请求 body 与提示词与 TS 原版逐字节相同")
  func matchesTSBodies() throws {
    let url = URL(filePath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appending(path: "Golden/prompts/bodies.json")
    let entries = try JSONDecoder().decode([GoldenEntry].self, from: Data(contentsOf: url))
    #expect(entries.count >= 6)

    for entry in entries {
      let promptItems = entry.input.items.map { PromptItem(id: $0.id, text: $0.text) }
      let messages: [ChatMessage]
      switch entry.input.kind {
      case "body":
        let style = try #require(entry.input.style.flatMap(TranslationStyle.init(rawValue:)), "用例 \(entry.name) 缺少 style")
        let title = try #require(entry.input.title, "用例 \(entry.name) 缺少 title")
        messages = Prompt.messages(style: style, title: title, prevContext: entry.input.prevContext, items: promptItems)
      case "titles":
        let style = try #require(entry.input.style.flatMap(TranslationStyle.init(rawValue:)), "用例 \(entry.name) 缺少 style")
        messages = Prompt.titleMessages(style: style, items: promptItems)
      case "ping":
        messages = [ChatMessage(role: .user, content: "ping")]
      default:
        Issue.record("用例 \(entry.name) 未知 kind: \(entry.input.kind)")
        continue
      }

      #expect(messages == entry.request.messages, "用例 \(entry.name) 的 messages 与 TS 不一致")

      let req = ChatRequest(
        baseUrl: entry.request.baseUrl,
        apiKey: "sk-golden-dummy",
        model: entry.request.model,
        messages: messages,
        json: entry.request.json,
        stream: entry.request.stream,
        maxTokens: entry.request.maxTokens
      )
      let actual = String(decoding: DeepSeekClient.requestBody(req), as: UTF8.self)
      #expect(actual == entry.body, "用例 \(entry.name) 的请求 body 与 TS 不一致")
    }
  }
}
