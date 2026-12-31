// 笔记与阅读页之间的接线（N1-03 / N1-04）：阅读页按 NoteService 画高亮、摘录变更后重画、从笔记库跳回原文。

import AppKit
import VersoModels

extension AppStore {
  var noteService: (any NoteService)? { env.notes }

  /// 阅读页的高亮来源：本文全部摘录映射成 hash 版锚点
  func wireNotes() {
    articleNotes.blockOrder = { [weak reader] hash in
      reader?.blockHashMap.firstBlockId(ofHash: hash).flatMap { Int($0.dropFirst()) }
    }
    notes.bookService = env.books
    guard let svc = env.notes else { return }
    reader.highlightSource = { articleId in
      let list = (try? await svc.excerpts(forArticle: articleId)) ?? []
      return list.map(HighlightAnchor.init)
    }
  }

  /// 任何笔记写入后：笔记页更新总数并重读列表，阅读页重画高亮
  func observeNotes() async {
    guard let svc = env.notes else { return }
    if let t = try? await svc.totals() { notes.applyTotals(t) }
    for await t in svc.observe() {
      notes.applyTotals(t)
      if selection == .notes { await notes.reload() }
      await reader.refreshHighlights()
    }
  }

  /// 从笔记库「跳回原文」（§4.3）：文章在库里就回到文章范围打开它并滚到高亮处；已删除就用浏览器打开原文链接
  func jumpToSource(_ e: Excerpt) {
    switch NotesStore.sourceJump(e) {
    case .article(let articleId):
      select(lastArticleScope)
      if skimMode { skimMode = false }
      reader.reveal(e.id, inArticle: articleId)
      list.select(articleId)
    case .browser(let url):
      NSWorkspace.shared.open(url)
    case .unavailable:
      show(NotesStore.unavailableHelp)
    case .book(let bookId, let chapterId):
      openBook(bookId, chapterId: chapterId, excerptId: e.id)
    case .bookDeleted:
      show(OpenedBook.deletedText)
    }
  }

  /// 切到笔记页的卡片分段并打开它（摘录详情里的卡片胶囊）
  func openCardInNotes(_ id: Int64) {
    select(.notes)
    Task { await notes.showCard(id) }
  }

  /// 退出前：笔记页和阅读页高亮面板里还在 500ms 防抖中的保存都存掉，并等它们写完（AppDelegate.applicationShouldTerminate）
  var hasPendingSaves: Bool { notes.hasPendingSaves || readerNotes.hasPendingSaves || articleNotes.hasPendingSaves || reader.hasUnsavedPosition || bookHasUnsaved }

  func flushBeforeQuit() async {
    await notes.flushBeforeQuit()
    await readerNotes.flushBeforeQuit()
    await articleNotes.flushBeforeQuit()
    await reader.flushPosition()
    await flushBooks()
  }

  /// §4.11 升级为卡片 = 搬家：建卡片之前，笔记页、高亮面板、本文笔记抽屉三处排队的想法存掉，并等正在写的写完
  /// （之后清空想法，不会再有旧内容写回去）
  func settleThoughtSaves() async {
    await notes.noteSaver.settle()
    await readerNotes.noteSaver.settle()
    await articleNotes.noteSaver.settle()
    await settleBookThoughts()
  }

  /// 摘录的想法已经搬进卡片：三处的想法草稿 / 想法框跟着清空，阅读页重画高亮（去掉「有想法」小点）
  func thoughtMoved(_ excerptId: Int64) {
    notes.thoughtMoved(excerptId)
    readerNotes.thoughtMoved(excerptId)
    articleNotes.thoughtMoved(excerptId)
    Task { await reader.refreshHighlights() }
  }

  /// ⇧⌘N 新建卡片：任何页面都可用，切到笔记页并进入编辑态（§4.4）
  func newCard() {
    select(.notes)
    Task { await notes.newCard() }
  }
}

extension HighlightAnchor {
  init(_ e: Excerpt) {
    self.init(
      excerptId: e.id, color: e.color.rawValue, hasNote: !e.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      quoteText: e.anchor.quoteText, prefixText: e.anchor.prefixText, suffixText: e.anchor.suffixText,
      startBlockHash: e.anchor.startBlockHash, startOffset: e.anchor.startOffset,
      endBlockHash: e.anchor.endBlockHash, endOffset: e.anchor.endOffset, quoteTranslated: e.quoteTranslated, side: e.anchor.side,
      style: e.style.rawValue)
  }
}

// MARK: - 划在译文上

extension AppStore {
  static let originalKeptKey = "verso.originalKeptHintCount"

  /// 在译文上划线时，那一段原文也一起存了：头三次说一声
  func hintOriginalKept(_ e: NewExcerpt) {
    let shown = hintDefaults.integer(forKey: Self.originalKeptKey)
    guard e.anchor.side == .translation, !e.anchor.quoteText.isEmpty, shown < 3 else { return }
    hintDefaults.set(shown + 1, forKey: Self.originalKeptKey)
    show("已存进笔记，对应的原文也一起存下了")
  }
}
