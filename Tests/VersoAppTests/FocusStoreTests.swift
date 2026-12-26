// 专注模式：什么时候能进、怎么退、Esc 的先后、侧栏不变、工具栏何时出现、提示只出现前 3 次、后台提示不打扰。

import Foundation
import Testing
import VersoModels

@testable import VersoApp

@MainActor
struct FocusStoreTests {
  let app = AppStore(env: AppEnvironment())
  var focus: FocusStore { app.focus }

  init() {
    let suite = "focus-tests-\(UUID().uuidString)"
    app.focus.defaults = UserDefaults(suiteName: suite)!
    app.focus.defaults.removePersistentDomain(forName: suite)
  }

  /// 正在打开一篇（没有库，停在载入中）
  private func enter() {
    app.reader.open(1)
    focus.enter()
  }

  @Test func needsAnArticle() {
    focus.enter()
    #expect(!focus.isActive)
    #expect(app.toast?.message == "先打开一篇文章，再进入专注阅读")
    enter()
    #expect(focus.isActive && app.toast == nil, "进去了就不再说")
    focus.toggle()
    #expect(!focus.isActive)
    focus.toggle()
    #expect(focus.isActive)
  }

  @Test func ignoredOnTheNotesPage() {
    app.reader.open(1)
    app.select(.notes)
    focus.toggle()
    #expect(!focus.isActive && app.toast == nil)
  }

  @Test func fromSkimOpensTheSelectedArticle() {
    app.toggleSkim()
    focus.enter()
    #expect(!focus.isActive && app.skimMode, "速览里没有选中的文章：留在速览")
    app.list.select(1)
    focus.enter()
    #expect(focus.isActive && !app.skimMode)
  }

  @Test func goingElsewhereLeavesFocus() {
    let leave: [(String, () -> Void)] = [
      ("换范围", { app.select(.starred) }), ("去笔记", { app.newCard() }), ("进速览", { app.toggleSkim() }), ("关掉文章", { app.reader.open(nil) })
    ]
    for (name, action) in leave {
      app.select(.all)
      app.skimMode = false
      enter()
      #expect(focus.isActive)
      action()
      #expect(!focus.isActive, "\(name)")
    }
  }

  @Test func sidebarComesBackAsItWas() {
    let before = app.columnVisibility
    defer { app.columnVisibility = before }
    for collapsed in [false, true] {
      app.columnVisibility = collapsed ? .doubleColumn : .all
      enter()
      app.toggleSidebar()
      focus.exit()
      #expect(app.sidebarCollapsed == collapsed)
    }
  }

  @Test func escapeClosesThingsFirst() async {
    #expect(!focus.escape(), "没在专注：不归这里管")
    enter()
    await app.articleNotes.open()
    focus.pinBar()
    app.readerNotes.selectionChanged(
      .init(rect: .init(x: 0, y: 0, width: 10, height: 10), quoteText: "a", prefixText: "", suffixText: ""), articleId: 1)
    #expect(app.readerNotes.hasOverlay)
    #expect(!focus.escape() && focus.isActive && app.articleNotes.isOpen, "划词浮层自己接 Esc")
    app.readerNotes.cancelSelection()
    #expect(focus.escape() && !app.articleNotes.isOpen && focus.barVisible && focus.isActive)
    #expect(focus.escape() && !focus.barVisible && focus.isActive)
    #expect(focus.escape() && !focus.isActive)
    #expect(!focus.escape())
  }

  @Test func barFollowsTheMouse() {
    focus.mouseMoved(fromTop: 5)
    #expect(!focus.barVisible, "没在专注时不出现")
    enter()
    focus.mouseMoved(fromTop: 40)
    #expect(!focus.barVisible)
    focus.mouseMoved(fromTop: 10)
    #expect(focus.barVisible)
    focus.mouseMoved(fromTop: 50)
    #expect(focus.barVisible, "还在工具栏上")
    focus.mouseMoved(fromTop: 61)
    #expect(!focus.barVisible)
    focus.mouseMoved(fromTop: 10)
    focus.mouseMoved(fromTop: nil)
    #expect(!focus.barVisible, "移出窗口")
    focus.mouseMoved(fromTop: 10)
    focus.exit()
    enter()
    #expect(!focus.barVisible, "重新进入时不带着上次的")
  }

  @Test func barStaysWhileAPopupIsOpen() {
    enter()
    focus.popupChanged(open: true)
    #expect(!focus.barVisible, "正文上的右键菜单不把工具栏叫出来")
    focus.popupChanged(open: false)
    focus.mouseMoved(fromTop: 10)
    focus.popupChanged(open: true)
    focus.mouseMoved(fromTop: 300)
    #expect(focus.barVisible)
    focus.popupChanged(open: false)
    #expect(!focus.barVisible)
  }

  @Test func popoversCloseWhenTheTextMoves() {
    app.reader.open(1)
    let sel = ReaderBridge.Selection(rect: .init(x: 0, y: 0, width: 10, height: 10), quoteText: "a", prefixText: "", suffixText: "")
    app.readerNotes.selectionChanged(sel, articleId: 1)
    #expect(app.readerNotes.hasOverlay)
    focus.enter()
    #expect(focus.isActive && !app.readerNotes.hasOverlay)
  }

  @Test func exitingWithAPopupOpenDoesNotStickTheBar() {
    enter()
    focus.mouseMoved(fromTop: 10)
    focus.popupChanged(open: true)
    focus.exit()   // 面板关掉的通知要等退出之后，那时已经没人听了
    enter()
    focus.mouseMoved(fromTop: 10)
    focus.mouseMoved(fromTop: 300)
    #expect(!focus.barVisible)
  }

  @Test func keyboardAndVoiceOverCanReachTheBar() {
    enter()
    focus.pinBar()
    #expect(focus.barVisible && focus.barPinned)
    focus.mouseMoved(fromTop: 300)
    #expect(!focus.barVisible && !focus.barPinned)
    focus.voiceOverChanged(true)
    #expect(focus.barVisible)
    focus.mouseMoved(fromTop: 300)
    #expect(focus.barVisible)
    focus.exit()
    #expect(!focus.barVisible)
  }

  @Test func hintShowsThreeTimes() {
    var shown: [Bool] = []
    for _ in 0..<5 {
      enter()
      shown.append(focus.hintVisible)
      focus.exit()
      #expect(!focus.hintVisible)
    }
    #expect(shown == [true, true, true, false, false])
  }
}
