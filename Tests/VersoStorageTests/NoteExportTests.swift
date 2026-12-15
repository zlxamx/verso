// N3-03：卡片导出 Markdown——文件名规则（不合法字符、截断、撞名）、[[双链]] 改写成 Obsidian 能跳转的写法、
// YAML frontmatter、摘录与出处、全库导出后每个双链都能找到对应文件。
import Foundation
import Testing
import VersoModels
@testable import VersoStorage

@Suite("卡片导出 Markdown")
struct NoteExportTests {
  private let tz = TimeZone(secondsFromGMT: 8 * 3600)!

  private func service() async throws -> (LiveNoteService, [Int64]) {
    let db = try LibraryDatabase.inMemory()
    let notes = LiveNoteService(db, clock: StepClock())
    _ = try seedFeed(db, url: "https://export.test/rss", count: 2)
    let ids = try await db.writer.read { try Int64.fetchAll($0, sql: "SELECT id FROM articles ORDER BY id") }
    return (notes, ids)
  }

  @Test("文件名：不合法字符换成全角、开头的点、换行、过长截断、空标题")
  func baseNames() {
    #expect(CardMarkdown.baseName("复述") == "复述")
    #expect(CardMarkdown.baseName("a/b:c\\d*e?f\"g<h>i|j#k^l") == "a／b：c＼d＊e？f＂g＜h＞i｜j＃k＾l")
    #expect(CardMarkdown.baseName(".hidden") == "．hidden")
    #expect(CardMarkdown.baseName("结尾.") == "结尾．")
    #expect(CardMarkdown.baseName("两行\n标题") == "两行 标题")
    let long = String(repeating: "长", count: 200)
    let name = CardMarkdown.baseName(long)
    #expect(name.utf8.count <= 240 && name.hasPrefix("长长"))
    #expect(CardMarkdown.baseName("   ") == "未命名卡片")
  }

  @Test("撞名（换字符后相同、只差大小写）按创建先后加序号")
  func collisions() {
    let names = CardMarkdown.fileNames([(1, "a/b", 10), (2, "a／b", 20), (3, "Élan", 5), (4, "élan", 30), (5, "x", 1)])
    #expect(names == [1: "a／b", 2: "a／b (2)", 3: "Élan", 4: "élan (2)", 5: "x"])
  }

  @Test("双链改写：文件名与标题不同才写成 [[文件名|标题]]；悬空的同样换字符；代码里的不动")
  func rewrite() {
    let names = [CardLinkSyntax.key("a/b"): "a／b", CardLinkSyntax.key("复述"): "复述", CardLinkSyntax.key("Abc"): "Abc"]
    let body = """
      见 [[复述]] 和 [[a/b]]，大小写 [[abc]]，悬空 [[x:y]] 与 [[还没有]]。
      行内 `[[a/b]]` 不动，[[ 复述 ]] 去空白。
      ```
      [[a/b]]
      ```
      """
    let out = CardMarkdown.rewriteLinks(body, names: names)
    #expect(out == """
      见 [[复述]] 和 [[a／b|a/b]]，大小写 [[Abc|abc]]，悬空 [[x：y|x:y]] 与 [[还没有]]。
      行内 `[[a/b]]` 不动，[[复述]] 去空白。
      ```
      [[a/b]]
      ```
      """)
  }

  @Test("一张卡片：frontmatter、正文、摘录（原文、译文、想法、出处链接）")
  func renderCard() async throws {
    let (notes, articles) = try await service()
    let e = try await notes.createExcerpt(NewExcerpt(
      articleId: articles[0], anchor: ExcerptAnchor(quoteText: "Hello world"), quoteTranslated: "你好世界", note: "第一行想法\n第二行"))
    let card = try await notes.createCard(title: "引号\"与/斜杠", body: "用自己的话。\n\n链到 [[另一张]]。", excerptId: e.id)
    _ = try await notes.createCard(title: "另一张", body: "", excerptId: nil)
    let md = try await NoteExporter.markdown(cardId: card.id, service: notes, timeZone: tz)
    let lines = md.components(separatedBy: "\n")
    #expect(lines[0] == "---")
    #expect(lines[1] == #"title: "引号\"与/斜杠""#)
    #expect(lines[2] == #"aliases: ["引号\"与/斜杠"]"#, "文件名与标题不同：原标题放进别名")
    #expect(lines[3].range(of: #"^created: \d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\+08:00$"#, options: .regularExpression) != nil, "\(lines[3])")
    #expect(lines[4].hasPrefix("updated: "))
    #expect(lines[5] == "excerpts: 1")
    #expect(lines[6] == "source: Verso")
    #expect(lines[7] == "---")
    #expect(md.contains("\n\n用自己的话。\n\n链到 [[另一张]]。\n\n## 摘录\n\n> Hello world\n>\n> 你好世界\n\n第一行想法\n第二行\n\n— [Article 1](https://export.test/rss/p/1) · https://export.test/rss · "))
    #expect(md.hasSuffix("\n") && !md.hasSuffix("\n\n"))
    #expect(try await NoteExporter.suggestedFileName(cardId: card.id, service: notes) == "引号＂与／斜杠.md")
  }

  @Test("没有摘录、没有正文：只有 frontmatter；文件名与标题相同时不加 aliases")
  func renderEmptyCard() async throws {
    let (notes, _) = try await service()
    let card = try await notes.createCard(title: "空卡", body: "", excerptId: nil)
    let md = try await NoteExporter.markdown(cardId: card.id, service: notes, timeZone: tz)
    #expect(!md.contains("aliases"))
    #expect(!md.contains("## 摘录"))
    #expect(md.hasSuffix("source: Verso\n---\n"))
  }

  @Test("全库导出：每张卡片一个文件，文件名就是标题（不合法的按规则换），每个 [[双链]] 都有对应文件")
  func exportAllResolvesEveryLink() async throws {
    let (notes, articles) = try await service()
    let e = try await notes.createExcerpt(NewExcerpt(articleId: articles[1], anchor: ExcerptAnchor(quoteText: "q")))
    _ = try await notes.createCard(title: "复述", body: "链到 [[A/B]] 和 [[问：答]]", excerptId: e.id)
    _ = try await notes.createCard(title: "a/b", body: "回到 [[复述]]", excerptId: nil)
    _ = try await notes.createCard(title: "问：答", body: "", excerptId: nil)
    let dir = FileManager.default.temporaryDirectory.appending(path: "verso-export-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let n = try await NoteExporter.exportAll(to: dir, service: notes, timeZone: tz)
    #expect(n == 3)
    let files = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false)))
    #expect(files == ["复述.md", "a／b.md", "问：答.md"])
    // Obsidian 按文件名找：[[目标]] 或 [[目标|显示]] 的「目标」都要有 目标.md
    for f in files {
      let text = try String(contentsOf: dir.appending(path: f), encoding: .utf8)
      for m in text.matches(of: #/\[\[([^\[\]|]+)(?:\|[^\[\]]+)?\]\]/#) {
        #expect(files.contains(String(m.1) + ".md"), "\(f) 里的 [[\(m.1)]] 找不到文件")
      }
    }
    let first = try String(contentsOf: dir.appending(path: "复述.md"), encoding: .utf8)
    #expect(first.contains("链到 [[a／b|A/B]] 和 [[问：答]]"))
    // 单张导出用的文件名与全库导出一致
    let id = try #require(try await notes.cardId(titled: "a/b"))
    #expect(try await NoteExporter.suggestedFileName(cardId: id, service: notes) == "a／b.md")
    // 再导一次：同名文件覆盖，文件夹里别的文件不动
    try Data("keep".utf8).write(to: dir.appending(path: "别的.md"))
    try await NoteExporter.exportAll(to: dir, service: notes, timeZone: tz)
    #expect(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false))).count == 4)
  }

  @Test("N6-01：正文里的 #标签 写进 frontmatter 的 tags（不带 #、去重、第一次出现的写法），正文原样保留；没有标签不写")
  func renderTags() async throws {
    let (notes, _) = try await service()
    let body = "读完 #读书/认知科学 和 #AI。\n\n又提到 #ai，`#代码` 不算，# 标题也不算。"
    let card = try await notes.createCard(title: "带标签", body: body, excerptId: nil)
    let md = try await NoteExporter.markdown(cardId: card.id, service: notes, timeZone: tz)
    let lines = md.components(separatedBy: "\n")
    #expect(lines[1] == #"title: "带标签""#)
    #expect(lines[2] == #"tags: ["读书/认知科学", "AI"]"#)
    #expect(lines[3].hasPrefix("created: "))
    #expect(md.contains("\n\n" + body + "\n"), "正文里的 #标签 原样保留")
    let plain = try await notes.createCard(title: "无标签", body: "C# 和 #1", excerptId: nil)
    #expect(!(try await NoteExporter.markdown(cardId: plain.id, service: notes, timeZone: tz)).contains("tags:"))
  }

  @Test("时间写成带时区的 ISO 8601")
  func isoTime() {
    #expect(CardMarkdown.isoTime(1_800_000_000_000, tz) == "2027-01-15T16:00:00+08:00")
  }
}
