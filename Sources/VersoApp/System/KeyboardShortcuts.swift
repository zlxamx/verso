// 单键快捷键（S2-14，默认与 Electron 版 App.tsx 的 useGlobalHotkeys 相同）：
// J/K 上下篇、M 已读、S 星标、V 浏览器打开、E 编辑当前源、R 刷新、[ 收起侧栏、L 速览、F 专注——这 10 个可在设置「快捷键」里改；
// 空格/⇧空格 翻页、Esc 退出速览或专注、专注时 Tab 叫出工具栏、Enter 速览里打开固定不变。
// 读书时另走一套（bookKey）：下一篇 / 上一篇换章，空格翻页、到章末换章，T 目录，F 专注，Esc 依次收起开着的东西；文章用的其余快捷键不起作用。
// 双页版式里 ← →、PageUp / PageDown 也是翻页（⇧← 照旧是改选区）。
// 用本地事件监视器拦截主窗口的按键：焦点在输入框（含输入法组字）、有面板或弹窗时不触发。⌘, 由 Settings 场景处理。
// ⇧⌘F 搜索文章，⌘F 正文查找，⌘V 存下剪贴板里的网址（findCommand）。
// 笔记的 ⇧⌘N（任何页面）、⌘S / ⌘E（笔记页的卡片）菜单栏里也有，但在这里先接住：SwiftUI 菜单项的可用状态要等菜单刷新
// （打开菜单时）才更新，没打开过菜单时按快捷键可能落在过期的「不可用」上（make smoke-cards 实测）。输入框里也生效。

import AppKit
import VersoModels

@MainActor
final class KeyboardShortcuts {
  static let shared = KeyboardShortcuts()
  weak var app: AppStore?
  weak var mainWindow: NSWindow?
  private var monitor: Any?

  /// 提示文字里的快捷键，如「（M）」；给拿不到 AppStore 的行视图用（AppStore 可观察，改键后会刷新）
  static func hint(_ action: ShortcutAction) -> String {
    (shared.app?.settings ?? Settings()).shortcutHint(action)
  }

  func install(_ app: AppStore) {
    self.app = app
    guard monitor == nil else { return }
    // 本地事件监视器总在主线程回调
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      nonisolated(unsafe) let e = event
      return MainActor.assumeIsolated { KeyboardShortcuts.shared.handle(e) } ? nil : event
    }
  }

  /// 返回 true = 已处理（吞掉这个按键）
  private func handle(_ e: NSEvent) -> Bool {
    guard let app, let window = e.window, window === mainWindow, window.attachedSheet == nil else { return false }
    if noteCommand(e, app, in: window) || sideCommand(e, app) || findCommand(e, app, in: window) { return true }
    let mods = e.modifierFlags.intersection([.command, .control, .option])
    guard mods.isEmpty else { return false }
    if app.image != nil {
      if e.keyCode == 53 { app.image = nil }   // Esc
      return e.keyCode == 53
    }
    if let book = app.bookReader { return bookKey(e, book, app, in: window) }
    // 在「本文笔记」抽屉里打字时 Esc 也先关抽屉；输入法正在组字时归输入法
    if e.keyCode == 53, app.focus.isActive, !IMEState.composing {
      if e.isARepeat { return true }
      if app.focus.escape() { return true }
    }
    // 一本书的笔记里写想法时 Esc 离开输入框（↑↓ 又能移动了）；输入法正在组字时归输入法
    if e.keyCode == 53, app.selection == .notes, app.notes.openedBook != nil, window.firstResponder is CardTextView, !IMEState.composing {
      window.makeFirstResponder(nil)
      return true
    }
    if isTyping(in: window) { return false }
    return dispatch(e, app)
  }

  private func bookKey(_ e: NSEvent, _ book: BookReaderStore, _ app: AppStore, in window: NSWindow) -> Bool {
    if e.keyCode == 53, !IMEState.composing {
      if e.isARepeat { return true }
      return book.escape()
    }
    if isTyping(in: window) { return false }
    if book.tocOpen {
      switch e.keyCode {
      case 125, 126:
        book.moveTocCursor(e.keyCode == 125 ? 1 : -1)
        return true
      case 36, 76:
        book.openTocCursor()
        return true
      default: break
      }
    }
    switch e.keyCode {
    case 48 where book.focus.isActive && !book.focus.barVisible:
      book.focus.pinBar()
      return true
    case 49:
      if book.focus.barPinned || book.tocOpen { return false }
      // 按住不放只翻页，不会一章接一章翻过去
      book.space(up: e.modifierFlags.contains(.shift), turn: !e.isARepeat)
      return true
    // ← → PageUp PageDown
    case 123, 124, 116, 121:
      if book.pages == nil || book.tocOpen || e.modifierFlags.contains(.shift) { return false }
      book.turnPage(up: e.keyCode == 123 || e.keyCode == 116, held: e.isARepeat)
      return true
    default: break
    }
    guard let key = e.charactersIgnoringModifiers?.lowercased() else { return false }
    let run: () -> Void
    if key == app.settings.shortcutKey(.next) {
      run = { book.step(1) }
    } else if key == app.settings.shortcutKey(.previous) {
      run = { book.step(-1) }
    } else if key == app.settings.shortcutKey(.toggleFocus) {
      run = { book.focus.toggle() }
    } else if key == BookReaderStore.tocKey {
      run = { book.toggleToc() }
    } else {
      return false
    }
    if !e.isARepeat { run() }
    return true
  }

  /// ⇧⌘N 新建卡片；笔记页卡片上 ⌘S 立即保存、⌘E 切换编辑 / 预览（§4.4）。按住不放时的自动重复只吞掉、不再执行
  /// （否则会连建空白卡片、并发切换模式）
  private func noteCommand(_ e: NSEvent, _ app: AppStore, in window: NSWindow) -> Bool {
    guard (window.firstResponder as? any NSTextInputClient)?.hasMarkedText() != true else { return false }
    let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
    let run: () -> Void
    switch (mods, e.charactersIgnoringModifiers?.lowercased()) {
    case ([.command, .shift], "n"):
      run = { app.newCard() }
    case ([.command], "s") where app.selection == .notes && app.notes.isEditingCard && app.bookReader == nil:
      run = { Task { await app.notes.saveCardNow() } }
    case ([.command], "e") where app.selection == .notes && app.notes.hasOpenCard && app.bookReader == nil:
      run = { Task { await app.notes.toggleCardMode() } }
    default:
      return false
    }
    if !e.isARepeat { run() }
    return true
  }

  /// ⇧⌘F 搜索文章；⌘F 在正文里查找，⌘G / ⇧⌘G（焦点在查找框里时还有回车 / ⇧回车）下一处、上一处，Esc 收起
  private func findCommand(_ e: NSEvent, _ app: AppStore, in window: NSWindow) -> Bool {
    guard app.image == nil, !IMEState.composing else { return false }
    let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
    let key = e.charactersIgnoringModifiers?.lowercased()
    if mods == [.command, .shift], key == "f" {
      if !e.isARepeat { app.searchArticles() }
      return true
    }
    // 列表、正文里粘贴一个网址 = 存下这个网页
    if mods == .command, key == "v", !e.isARepeat, !isTyping(in: window) { return app.pasteLink() }
    guard let find = app.currentFind else { return false }
    if mods == .command, key == "f" {
      find.open()
      return true
    }
    guard find.isOpen else { return false }
    if key == "g", mods == .command || mods == [.command, .shift] {
      find.step(mods.contains(.shift) ? -1 : 1)
      return true
    }
    if find.focused, [36, 76].contains(e.keyCode), mods.subtracting(.shift).isEmpty {
      find.step(mods.contains(.shift) ? -1 : 1)
      return true
    }
    // 正在别的框里打字时 Esc 归那个框；划词浮层自己接 Esc
    let overlay = app.bookReader?.notes.hasOverlay ?? app.readerNotes.hasOverlay
    guard e.keyCode == 53, mods.isEmpty, !overlay, find.focused || !isTyping(in: window) else { return false }
    if !e.isARepeat {
      find.close()
      let web = app.bookReader?.bridge?.webView ?? app.reader.bridge.webView
      window.makeFirstResponder(web)
    }
    return true
  }

  /// ⌘1 订阅、⌘2 书架：两边都有内容才有得切；各自停在原处
  private func sideCommand(_ e: NSEvent, _ app: AppStore) -> Bool {
    guard e.modifierFlags.intersection([.command, .control, .option, .shift]) == .command, app.hasBooks, app.hasSubscriptions else { return false }
    switch e.charactersIgnoringModifiers {
    case "1": app.showSubscriptions()
    case "2": app.switchToShelf()
    default: return false
    }
    return true
  }

  /// 焦点在文本输入（NSTextView 是输入框的字段编辑器，含输入法组字）时不拦截
  private func isTyping(in window: NSWindow) -> Bool {
    let r = window.firstResponder
    return r is NSText || r is NSTextField || (r as? any NSTextInputClient)?.hasMarkedText() == true
  }

  private func noteNavigation(_ e: NSEvent, _ notes: NotesStore) -> Bool {
    guard notes.isExcerptSegment, notes.hasBookExcerpts || notes.openedBook != nil, !e.modifierFlags.contains(.shift) else { return false }
    switch e.keyCode {
    case 125: notes.moveSelection(1)
    case 126: notes.moveSelection(-1)
    case 36, 76: return !e.isARepeat && notes.activateSelection()
    case 53 where notes.openedBook != nil: if !e.isARepeat { notes.escapeBook() }
    default: return false
    }
    return true
  }

  private func dispatch(_ e: NSEvent, _ app: AppStore) -> Bool {
    // 笔记页、书架没有文章列表和正文：只留收起侧栏；笔记页有书的摘录时 ↑↓ 移动、↩ 打开、Esc 返回
    if app.selection.scope == nil {
      if app.selection == .notes, noteNavigation(e, app.notes) { return true }
      guard app.settings.shortcutKey(.toggleSidebar) == e.charactersIgnoringModifiers?.lowercased() else { return false }
      app.toggleSidebar()
      return true
    }
    let list = app.list
    let current = list.selectedId
    switch e.keyCode {
    case 53:   // Esc：退出速览
      guard app.skimMode else { return false }
      app.toggleSkim()
      return true
    case 36, 76:   // Enter：速览里打开选中的文章
      guard app.skimMode, current != nil else { return false }
      app.skimMode = false
      return true
    case 48 where app.focus.isActive && !app.focus.barVisible:   // Tab：键盘用户叫出工具栏
      app.focus.pinBar()
      return true
    case 49:   // 空格 / ⇧空格：正文翻页（键盘焦点在专注工具栏的按钮上时，是按下按钮）
      if app.focus.barPinned { return false }
      guard current != nil, !app.skimMode else { return false }
      app.reader.scrollPage(up: e.modifierFlags.contains(.shift))
      return true
    default: break
    }
    let key = e.charactersIgnoringModifiers?.lowercased()
    guard let action = ShortcutAction.allCases.first(where: { app.settings.shortcutKey($0) == key }) else { return false }
    switch action {
    case .next: list.navigate(1)
    case .previous: list.navigate(-1)
    case .toggleRead: if let id = current { list.toggleRead(id) } else { return false }
    case .toggleStar: if let id = current { list.toggleStar(id) } else { return false }
    case .openInBrowser: if let id = current { app.openArticleExternal(id) } else { return false }
    case .editFeed: app.editCurrentFeed()
    case .refresh: app.refresh()
    case .toggleSidebar: app.toggleSidebar()
    case .toggleSkim: app.toggleSkim()
    case .toggleFocus: if !e.isARepeat { app.focus.toggle() }
    }
    return true
  }
}
