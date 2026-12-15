// 想法升级为卡片：写成卡片时把已写的想法带过去当正文（建成后摘录上的想法清空，见 ThoughtMoveTests）

import Foundation
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct ThoughtToCardTests {
  @Test func seedTakesFirstNonBlankTrimmed() {
    #expect(NotesStore.cardBodySeed("  ", "\n想法\n", "别的") == "想法")
    #expect(NotesStore.cardBodySeed("", " ") == "")
    #expect(NotesStore.cardBodySeed() == "")
  }

  @Test func selectionWriteCardCarriesTypedThought() {
    let rn = ReaderNotesStore(service: FakeNoteService())
    rn.open(.thought)
    rn.thought = "毕业那年是分岔口"
    rn.open(.writeCard)
    #expect(rn.panel == .writeCard)
    #expect(rn.cardBody == "毕业那年是分岔口")
  }

  @Test func selectionWriteCardKeepsBodyAlreadyTyped() {
    let rn = ReaderNotesStore(service: FakeNoteService())
    rn.cardBody = "已经写了"
    rn.thought = "想法"
    rn.open(.writeCard)
    #expect(rn.cardBody == "已经写了")
  }

  @Test func highlightWriteCardCarriesNote() {
    let rn = ReaderNotesStore(service: FakeNoteService())
    rn.highlightNote = "  当时的反应 "
    rn.highlightModeChange(.writeCard)
    #expect(rn.highlightMode == .writeCard)
    #expect(rn.highlightCardBody == "当时的反应")
    #expect(rn.highlightNote == "  当时的反应 ")
  }
}
