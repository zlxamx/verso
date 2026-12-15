// N5-01 / N5-02 分享面板的流程（FakeNoteService + 独立的 UserDefaults 和剪贴板）：从笔记页各入口取出要分享的内容、
// 卡片先存掉正在编辑的正文、面板选项（卡片没有摘录色和想法 / 译文开关、不可用的开关不生效）、记住样式和尺寸、
// 按选项画出 1080 宽的图、拷贝写 PNG + TIFF 并提示、连读带上经由和创建时间。

import AppKit
import Foundation
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct ShareStoreTests {
  private func makeNotes() -> (NotesStore, FakeNoteService) {
    let svc = FakeNoteService()
    return (NotesStore(service: svc, defaults: UserDefaults(suiteName: "verso.tests.\(UUID().uuidString)")!), svc)
  }

  private func makeShare(_ defaults: UserDefaults? = nil) -> (ShareStore, NSPasteboard, UserDefaults) {
    let d = defaults ?? UserDefaults(suiteName: "verso.tests.\(UUID().uuidString)")!
    let pb = NSPasteboard(name: .init("verso.tests.\(UUID().uuidString)"))
    return (ShareStore(defaults: d, pasteboard: pb), pb, d)
  }

  private func translatedExcerpt(_ svc: FakeNoteService) async throws -> Excerpt {
    try await svc.createExcerpt(NewExcerpt(articleId: 7, anchor: ExcerptAnchor(quoteText: "Original"), quoteTranslated: "译文", note: ""))
  }

  @Test func cardSourceFlushesEditsAndCarriesExcerpts() async throws {
    let (notes, svc) = makeNotes()
    let c = await svc.seedCard("卡片", body: "旧正文")
    let x = await svc.seedExcerpt("挂着的摘录")
    try await svc.link(excerptId: x, cardId: c)
    await notes.setSegment(.cards)
    await notes.showCard(c, editing: true)
    notes.bodyEdited("刚写还没存的正文")
    let source = await notes.cardShareSource()
    guard case .card(let title, let body, let excerpts)? = source else { Issue.record("不是卡片"); return }
    #expect(title == "卡片")
    #expect(body == "刚写还没存的正文")
    #expect(excerpts.map(\.id) == [x])
    #expect(await svc.cardsById[c]?.body == "刚写还没存的正文")
  }

  @Test func excerptSourceUsesThoughtDraft() async throws {
    let (notes, svc) = makeNotes()
    let id = await svc.seedExcerpt("原文", note: "存过的想法")
    await notes.reload()
    notes.select(id)
    let e = try #require(notes.selectedExcerpt)
    notes.noteEdited("还没存的想法")
    #expect(notes.excerptShareSource(e) == .excerpt(e, thought: "还没存的想法"))
  }

  @Test func cardPanelHasNoTintNoThoughtDefaultsToLongAndRemembers() async throws {
    let (share, _, defaults) = makeShare()
    share.present(.card(title: "卡片", body: "正文 [[链接]]", excerpts: []))
    #expect(share.kind == .card)
    #expect(share.looks == [.paper, .night])
    #expect(share.toggles == [.source])
    #expect(share.options.size == .long)
    share.setLook(.tint)
    #expect(share.options.look == .paper)
    share.setLook(.night)
    share.setSize(.square)
    share.dismiss()
    #expect(share.source == nil)

    // 新开的面板记得上次的样式和尺寸；摘录和卡片的尺寸分开记
    let (again, _, _) = makeShare(defaults)
    again.present(.card(title: "卡片", body: "", excerpts: []))
    #expect(again.options.look == .night)
    #expect(again.options.size == .square)
    again.present(.excerpt(excerpt(), thought: ""))
    #expect(again.options.look == .night)
    #expect(again.options.size == .portrait)
    // 摘录上选了摘录色，再开无摘录卡片退回纸张；开附带摘录的卡片保留摘录色并沿用该摘录的高亮色
    again.setLook(.tint)
    again.present(.card(title: "卡片", body: "", excerpts: []))
    #expect(again.options.look == .paper)
    again.present(.card(title: "卡片", body: "", excerpts: [excerpt(tr: "译文")]))
    #expect(again.looks == [.paper, .night, .tint])
    #expect(again.tintColor == .pink)
    #expect(again.options.look == .tint)
    #expect(again.hasBilingual)
  }

  private func excerpt(note: String = "", tr: String? = nil) -> Excerpt {
    Excerpt(
      id: 1, articleId: 7, sourceTitle: "文章", sourceUrl: nil, feedTitle: "源", anchor: ExcerptAnchor(quoteText: "原文"), quoteTranslated: tr,
      note: note, color: .pink, status: .inbox, createdAt: 0, updatedAt: 0, cards: [])
  }

  @Test func unavailableTogglesAndBilingualLanguage() async throws {
    let (share, _, defaults) = makeShare()
    share.present(.excerpt(excerpt(), thought: ""))
    #expect(share.toggles == [.thought, .source])
    #expect(!share.isAvailable(.thought))
    #expect(!share.hasBilingual)
    #expect(!share.isOn(.thought))
    #expect(share.tintColor == .pink)
    share.present(.excerpt(excerpt(note: "想法", tr: "译文"), thought: "想法"))
    #expect(share.hasBilingual)
    #expect(share.options.language == .bilingual)
    share.setLanguage(.translation)
    #expect(share.options.language == .translation)
    #expect(share.fileName == "译文.png")
    #expect(share.isOn(.thought))
    // 记住语言偏好
    let (again, _, _) = makeShare(defaults)
    again.present(.excerpt(excerpt(tr: "译文"), thought: ""))
    #expect(again.options.language == .translation)
    // 多段长摘录自动优先长图
    let multi = Excerpt(
      id: 2, articleId: 7, sourceTitle: "文章", sourceUrl: nil, feedTitle: "源",
      anchor: ExcerptAnchor(quoteText: "Para 1\nPara 2"), quoteTranslated: "第一段\n第二段",
      note: "", color: .yellow, status: .inbox, createdAt: 0, updatedAt: 0, cards: [])
    again.present(.excerpt(multi, thought: ""))
    #expect(again.options.size == .long)
  }

  @Test func rendersAt1080WideAndCopiesPNGAndTIFF() async throws {
    let (share, pb, _) = makeShare()
    var toasts: [String] = []
    share.toast = { toasts.append($0) }
    share.present(.excerpt(excerpt(note: "想法"), thought: "想法"))
    share.setSize(.portrait)
    #expect(share.image?.width == 1080)
    #expect(share.image?.height == 1440)
    share.setSize(.square)
    #expect(share.image?.height == 1080)
    share.setSize(.long)
    #expect(share.image?.width == 1080)
    #expect(share.copy())
    #expect(pb.types?.contains(.png) == true)
    #expect(pb.types?.contains(.tiff) == true)
    #expect(NSImage(data: pb.data(forType: .png) ?? Data())?.representations.first?.pixelsWide == 1080)
    #expect(toasts == ["已拷贝图片"])
    #expect(share.fileName == "原文.png")
  }

  @Test func chainSourceCarriesViaAndDatesAndPanelRemembersBody() async throws {
    let (notes, svc) = makeNotes()
    let a = await svc.seedCard("A", body: "[[B]] [[C]]")
    let b = await svc.seedCard("B", body: "末端")
    let c = await svc.seedCard("C", body: "末端")
    await notes.setSegment(.cards)
    await notes.showCard(a)
    #expect(notes.chainShareSource() == nil)
    await notes.openChain()
    guard case .chain(let cards)? = notes.chainShareSource() else { Issue.record("没有连读"); return }
    #expect(cards.map(\.id) == [a, b, c])
    #expect(cards.map(\.viaId) == [nil, a, a])
    #expect(cards.allSatisfy { $0.createdAt > 0 })

    let (share, _, defaults) = makeShare()
    share.present(.chain(cards))
    #expect(share.isChain)
    #expect(share.chainCount == 3)
    #expect(share.looks == [.paper, .night])
    #expect(share.toggles.isEmpty)
    #expect(share.chainOptions.body == .brief)
    #expect(share.chainOptions.showExcerpts)
    share.setChainBody(.full)
    share.setLook(.night)
    #expect(share.image?.width == 1080)
    let content = ShareContent.chain(cards, options: share.chainOptions) { _ in 1 }
    #expect(content.tiles.map(\.join) == [nil, .arrow, .resume("A")])
    let (again, _, _) = makeShare(defaults)
    again.present(.chain(cards))
    #expect(again.chainOptions.body == .full)
    #expect(again.chainOptions.look == .night)
    #expect(share.fileName == "A.png")
  }
}
