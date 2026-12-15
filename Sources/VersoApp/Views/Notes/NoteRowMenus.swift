// 笔记页列表行的右键菜单（N6-03，设计方案 §4.11）。菜单项调用的是顶栏按钮同一套方法（NotesStore+Menus.swift），不另写逻辑。
// 右键一行不改变当前选中；「写成卡片」「关联卡片…」要用顶栏的弹出框、「从这里连读」只从选中的卡片出发，这三项先选中那一行。

import SwiftUI
import VersoModels

/// 摘录行：写成卡片、关联卡片…、标为已整理 / 移回待整理、跳回原文（原文章已删除时「在浏览器打开」，都没有时禁用）、分享为图片、删除
struct ExcerptRowMenu: View {
  let app: AppStore
  let id: Int64

  private var notes: NotesStore { app.notes }

  var body: some View {
    if let e = notes.listedExcerpt(id) {
      let jump = NotesStore.sourceJump(e)
      Button("写成卡片") { notes.requestExcerptToolbar(.writeCard, for: id) }
      Button("关联卡片…") { notes.requestExcerptToolbar(.linkCard, for: id) }
      Button(e.status == .inbox ? "标为已整理" : "移回待整理") { Task { await notes.toggleProcessed(e) } }
      Divider()
      Button(jump.isBrowser ? "在浏览器打开" : "跳回原文") { app.jumpToSource(e) }
        .disabled(jump == .unavailable)
      Button("分享为图片") { notes.shareExcerpt(e) }
      Divider()
      Button("删除", role: .destructive) { Task { await notes.requestDelete(e) } }
    }
  }
}

/// 卡片行：从这里连读（能连读时）、分享为图片、导出 Markdown…、删除（确认）
struct CardRowMenu: View {
  let app: AppStore
  let id: Int64
  let chainable: Bool

  private var notes: NotesStore { app.notes }

  var body: some View {
    if chainable {
      Button("从这里连读") { Task { await notes.chainFromRow(id) } }
      Divider()
    }
    Button("分享为图片") { Task { await notes.shareCard(id) } }
    Button("导出 Markdown…") { Task { await app.exportCardMarkdown(id) } }
      .disabled(app.exportingMarkdown)
    Divider()
    Button("删除…", role: .destructive) { Task { await notes.requestDeleteCard(id) } }
  }
}
