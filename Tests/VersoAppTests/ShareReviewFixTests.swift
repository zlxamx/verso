// N5 Gemini 审查修复（.local/gemini/N5-review.md）：固定尺寸装不下时出处和页脚留在画布内（#1 #2）、
// 连读节选的行数测量（#3）、卡片分享入口的序号与分段核对（#4）、共享临时文件不互相覆盖（#8）、面板高度（#9）。
// 等并发顺序用 yield 循环等状态出现，不用固定睡眠。

import AppKit
import Foundation
import SwiftUI
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct ShareReviewFixTests {
  private func makeNotes() -> (NotesStore, FakeNoteService) {
    let svc = FakeNoteService()
    return (NotesStore(service: svc, defaults: UserDefaults(suiteName: "verso.tests.\(UUID().uuidString)")!), svc)
  }

  private func makeShare() -> ShareStore {
    ShareStore(defaults: UserDefaults(suiteName: "verso.tests.\(UUID().uuidString)")!, pasteboard: NSPasteboard(name: .init("verso.tests.\(UUID().uuidString)")))
  }

  private func excerpt(quote: String, tr: String?) -> Excerpt {
    Excerpt(
      id: 1, articleId: 7, sourceTitle: "为什么重读没有用", sourceUrl: nil, feedTitle: "慢读周刊", anchor: ExcerptAnchor(quoteText: quote),
      quoteTranslated: tr, note: "", color: .yellow, status: .inbox, createdAt: 0, updatedAt: 0, cards: [])
  }

  private static let longQuote = String(repeating: "每一次回想都是一次重建：我们并不是把记忆原样取出来，而是按当下的线索把它重新拼起来。", count: 6)
  private static let longThought = String(repeating: "所以复述不只是检查自己记住没有，它本身就在改写记忆；讲得越多，路径越牢。", count: 6)
  private static let longTr = String(repeating: "Every act of recall is a reconstruction, rebuilt from the cues at hand. ", count: 8)

  // MARK: - #1 #2

  @Test("超长摘录 + 想法 + 译文：竖版、方形都把出处和页脚完整留在画布内")
  func longExcerptKeepsFooter() {
    let share = makeShare()
    share.present(.excerpt(excerpt(quote: Self.longQuote, tr: Self.longTr), thought: Self.longThought))
    share.setToggle(.translation, true)
    for size in [ShareSize.portrait, .square] {
      share.setSize(size)
      #expect(share.image?.height == Int((size.height ?? 0) * ShareLayout.scale))
      #expect(SmokeShare.footerIntact(share.image), "\(size)")
    }
  }

  @Test("超长卡片（附超长摘录）：竖版、方形的页脚完整")
  func longCardKeepsFooter() {
    let share = makeShare()
    let body = (1...8).map { "## 第 \($0) 节\n\n" + String(repeating: "合上原文，用自己的话把它讲一遍。讲不出来的部分，就是还没懂的部分。", count: 4) }
      .joined(separator: "\n\n")
    share.present(.card(title: String(repeating: "很长的标题", count: 12), body: body, excerpts: [excerpt(quote: Self.longQuote, tr: nil)]))
    for size in [ShareSize.portrait, .square] {
      share.setSize(size)
      #expect(SmokeShare.footerIntact(share.image), "\(size)")
    }
  }

  @Test("放得下的内容不受影响：短摘录竖版也有页脚")
  func shortExcerptStillHasFooter() {
    let share = makeShare()
    share.present(.excerpt(excerpt(quote: "短短一句。", tr: nil), thought: "想法"))
    share.setSize(.square)
    #expect(SmokeShare.footerIntact(share.image))
  }

  // MARK: - #3

  /// 一行正好排满（全宽）时的字数
  private func fullLine() -> String {
    var n = 1
    while ShareMeasure.lines(String(repeating: "字", count: n + 1), width: ShareMeasure.chainBodyWidth) == 1 { n += 1 }
    return String(repeating: "字", count: n)
  }

  @Test("行数测量：普通链接的 URL 不算；列表符号、引用竖线、标题字号会让刚好一行的文字折成两行；嵌套极深时宽度不为 0")
  func measureMatchesRendering() {
    let line = fullLine()
    #expect(ShareMeasure.lines(ShareContent.paragraphs(line)) == 1)
    #expect(ShareMeasure.lines(ShareContent.paragraphs("短 [链接](https://example.com/" + String(repeating: "x", count: 200) + ")")) == 1)
    #expect(ShareMeasure.lines(ShareContent.paragraphs("- " + line)) == 2)
    #expect(ShareMeasure.lines(ShareContent.paragraphs("> " + line)) == 2)
    #expect(ShareMeasure.lines(ShareContent.paragraphs("## " + line)) == 2)
    let deep = ShareParagraph(style: .body, text: "十个字十个字十个字十", indent: 30)
    #expect(ShareMeasure.lines(deep, width: ShareMeasure.chainBodyWidth) > 1)
  }

  // MARK: - #4

  @Test("连点两次卡片的「分享为图片」：只有最后一次给出内容")
  func doubleClickKeepsLast() async throws {
    let (notes, svc) = makeNotes()
    let c = await svc.seedCard("卡片", body: "正文")
    await notes.setSegment(.cards)
    await notes.showCard(c)
    await svc.holdCardReads()
    let first = Task { await notes.cardShareSource() }
    while await svc.heldCardReadCount < 1 { await Task.yield() }
    let second = Task { await notes.cardShareSource() }
    while await svc.heldCardReadCount < 2 { await Task.yield() }
    await svc.releaseCardReads()
    #expect(await first.value == nil)
    #expect(await second.value == .card(title: "卡片", body: "正文", excerpts: []))
  }

  @Test("读卡片期间换到待整理、选中同一个数字 id：不弹卡片的分享面板")
  func segmentSwitchCancels() async throws {
    let (notes, svc) = makeNotes()
    let c = await svc.seedCard("卡片", body: "正文")
    await notes.setSegment(.cards)
    await notes.showCard(c)
    await svc.holdCardReads()
    let pending = Task { await notes.cardShareSource() }
    while await svc.heldCardReadCount < 1 { await Task.yield() }
    await notes.setSegment(.inbox)
    notes.select(c)  // 摘录和卡片的 id 是两套，模拟撞上同一个数字
    await svc.releaseCardReads()
    #expect(await pending.value == nil)
  }

  // MARK: - #8

  @Test("共享的临时文件每次在新目录里、文件名不变；一小时前的旧目录删掉")
  func shareFilesDoNotOverwrite() throws {
    let share = makeShare()
    share.present(.card(title: "卡片", body: "正文", excerpts: []))
    let root = FileManager.default.temporaryDirectory.appending(path: "verso-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let stale = root.appending(path: "stale", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: stale.path)
    let a = try share.writeShareFile(root: root)
    let b = try share.writeShareFile(root: root)
    #expect(a != b)
    #expect(a.lastPathComponent == "卡片.png")
    #expect(b.lastPathComponent == "卡片.png")
    #expect(FileManager.default.fileExists(atPath: a.path))
    #expect(FileManager.default.fileExists(atPath: b.path))
    #expect(!FileManager.default.fileExists(atPath: stale.path))
  }

  // MARK: - #9

  @Test("面板高度：屏幕够高时 760，矮屏缩到屏幕里，最少 560")
  func panelHeightFitsScreen() {
    #expect(SharePanel.height(screen: nil) == 760)
    #expect(SharePanel.height(screen: 1000) == 760)
    #expect(SharePanel.height(screen: 740) == 680)
    #expect(SharePanel.height(screen: 500) == 560)
  }
}
