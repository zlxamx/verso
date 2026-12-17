// 想法升级为卡片：升级为卡片时把已写的想法带过去当正文（建成后摘录上的想法清空，见 ThoughtMoveTests）。
// 2026-12-17 起阅读页不能升级为卡片，入口只在笔记页的摘录里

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
}
