// 划线分享：选区分享不存高亮、已有高亮带上颜色和想法、出图尺寸与文件、长内容自动用长图、记住上次的选项。
import Foundation
import Testing
import UIKit
import VersoModels
@testable import VersoPhone

@MainActor
struct ExcerptShareTests {
  private func defaults() -> UserDefaults {
    let name = "share-test-\(UUID().uuidString)"
    return UserDefaults(suiteName: name)!
  }

  private func excerpt(quote: String = "Most of what we highlight is never read again.", note: String = "") -> Excerpt {
    Excerpt(
      id: 7, articleId: 1, sourceTitle: "Reading slowly", sourceUrl: nil, feedTitle: "Some Feed",
      anchor: ExcerptAnchor(
        quoteText: quote, prefixText: "", suffixText: "", startBlockHash: "h1", startOffset: 0, endBlockHash: "h1", endOffset: 5,
        side: .original),
      quoteTranslated: "我们划过的句子，大多不会再读第二遍。", note: note, color: .blue, status: .inbox, createdAt: 0, updatedAt: 0, cards: [])
  }

  @Test func sharingSelectionDoesNotSaveHighlight() async {
    let (r, x, notes) = await ReaderExcerptStoreTests().make()
    r.handle(.selectionChanged(ReaderExcerptStoreTests.selection()))
    x.openShare()
    #expect(x.sharing?.anchor.quoteText == "highlight")
    #expect(x.sharing?.quoteTranslated == "我们划过的句子，大多不会再读第二遍。")
    #expect(x.sharing?.sourceTitle == r.article?.item.title)
    #expect(await notes.all.isEmpty)
  }

  @Test func sharingHighlightKeepsColorAndThought() async {
    let notes = FakeNotes()
    let id = await notes.seed(note: "写过的", color: .green)
    let (r, x, _) = await ReaderExcerptStoreTests().make(notes)
    r.handle(.highlightClicked(excerptId: id, rect: ReaderExcerptStoreTests.rect))
    await x.highlightChanged(r.clickedHighlight)
    x.openShare()
    #expect(x.sharing?.id == id)
    #expect(x.sharing?.color == .green)
    #expect(x.sharing?.note == "写过的")
  }

  @Test func rendersPngAtEachFixedSize() throws {
    let s = ExcerptShareStore(excerpt: excerpt(note: "想法"), defaults: defaults())
    #expect(s.options.size == .portrait)
    for (size, height) in [(ShareSize.portrait, 1440), (.square, 1080)] {
      s.setSize(size)
      let file = try #require(s.file)
      let png = try #require(UIImage(data: Data(contentsOf: file)))
      #expect(png.cgImage?.width == 1080)
      #expect(png.cgImage?.height == height)
    }
    #expect(s.file?.pathExtension == "png")
  }

  @Test func longQuoteOpensAsLongImageWithoutChangingSavedSize() {
    let d = defaults()
    let long = ExcerptShareStore(excerpt: excerpt(quote: String(repeating: "A long sentence. ", count: 30)), defaults: d)
    #expect(long.options.size == .long)
    long.options.look = .night
    let next = ExcerptShareStore(excerpt: excerpt(), defaults: d)
    #expect(next.options.size == .portrait)
    #expect(next.options.look == .night)
  }
}
