// 卡片只读预览（Phase 1，视觉稿 Notes.dc.html 的 card 场景去掉编辑 / 导出）：标题、正文纯文本、「摘录 · N」（跳回原文 / 解除关联）、
// 反向链接（0 条时整节隐藏）。编辑、[[ 补全、Markdown 预览、返回栈留给 Phase 2。

import SwiftUI
import VersoModels

struct CardPreviewView: View {
  let app: AppStore
  let detail: CardDetail
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    VStack(spacing: 0) {
      HStack {
        Spacer()
        VersoIconButton(systemImage: "trash", helpText: "删除卡片") { app.notes.requestDelete(detail) }
      }
      .padding(.horizontal, 14)
      .frame(height: 52)
      .background(WindowDragArea())
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 0) {
          Text(detail.card.title)
            .font(.system(size: 26, weight: .semibold))
            .foregroundStyle(VersoPalette.ink(dark))
            .textSelection(.enabled)
          Text("创建于 \(NoteDate.short(detail.card.createdAt)) · 更新于\(NoteDate.short(detail.card.updatedAt))")
            .font(.system(size: 12))
            .foregroundStyle(VersoPalette.faint(dark))
            .padding(.top, 6)
          if !detail.card.body.isEmpty {
            Text(detail.card.body)
              .font(.system(size: 15))
              .lineSpacing(9)
              .foregroundStyle(VersoPalette.ink(dark))
              .textSelection(.enabled)
              .padding(.top, 16)
          }
          CardExcerptsSection(app: app, detail: detail).padding(.top, 30)
          if !detail.backlinks.isEmpty { BacklinksSection(app: app, items: detail.backlinks).padding(.top, 26) }
        }
        .frame(maxWidth: 620, alignment: .leading)
        .padding(.horizontal, 28)
        .padding(.top, 20)
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity)
        .background(OverlayScrollEnforcer())
      }
    }
  }
}

/// 小节标题 + 底部分隔线
private struct SectionHeader: View {
  let title: String
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Text(title)
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(VersoPalette.muted(scheme == .dark))
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.bottom, 8)
      .overlay(alignment: .bottom) { Rectangle().fill(VersoPalette.line(scheme == .dark)).frame(height: 1) }
  }
}

/// 摘录 · N：按关联时间排列；0 条时仍显示标题和一行引导
private struct CardExcerptsSection: View {
  let app: AppStore
  let detail: CardDetail
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      SectionHeader(title: "摘录 · \(detail.excerpts.count)")
      if detail.excerpts.isEmpty {
        Text("读到能印证它的句子时，用「关联卡片」挂过来。")
          .font(.system(size: 13))
          .foregroundStyle(VersoPalette.faint(scheme == .dark))
          .padding(.vertical, 14)
      }
      ForEach(detail.excerpts) { e in
        CardExcerptRow(app: app, excerpt: e, card: CardRef(id: detail.card.id, title: detail.card.title))
      }
    }
  }
}

private struct CardExcerptRow: View {
  let app: AppStore
  let excerpt: Excerpt
  let card: CardRef
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    let jump = NotesStore.sourceJump(excerpt)
    let quote = excerpt.anchor.quoteText.isEmpty ? (excerpt.quoteTranslated ?? "") : excerpt.anchor.quoteText
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        ExcerptSourceLine(app: app, excerpt: excerpt, iconSize: 14, titleIsLink: false)
        Spacer(minLength: 8)
        Button(jump.isBrowser ? "在浏览器打开" : "跳回原文") { app.jumpToSource(excerpt) }
          .buttonStyle(.plain)
          .foregroundStyle(jump == .unavailable ? VersoPalette.faint(dark) : accent.color(dark: dark))
          .disabled(jump == .unavailable)
          .help(jump == .unavailable ? NotesStore.unavailableHelp : "")
        Button("解除关联") { Task { await app.notes.unlink(excerpt: excerpt, card: card) } }
          .buttonStyle(.plain)
          .foregroundStyle(VersoPalette.faint(dark))
      }
      .font(.system(size: 12))
      Text(quote)
        .font(.system(size: 15, design: NotePalette.prefersSerif(quote) ? .serif : .default))
        .lineSpacing(5)
        .foregroundStyle(VersoPalette.ink(dark))
        .padding(.horizontal, 2)
        .background(NotePalette.soft(excerpt.color, dark))
        .textSelection(.enabled)
        .padding(.top, 8)
      if !excerpt.note.isEmpty {
        Text("想法：" + excerpt.note).font(.system(size: 13)).lineSpacing(4).foregroundStyle(VersoPalette.muted(dark)).padding(.top, 6)
      }
    }
    .padding(.vertical, 14)
    .overlay(alignment: .bottom) { Rectangle().fill(VersoPalette.skel(dark)).frame(height: 1) }
  }
}

/// 反向链接 · N：来源卡片标题 + 匹配句子片段，点击直达（Phase 1 没有返回栈）
private struct BacklinksSection: View {
  let app: AppStore
  let items: [BacklinkItem]
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 0) {
      SectionHeader(title: "反向链接 · \(items.count)")
      ForEach(items) { b in
        Button { Task { await app.notes.showCard(b.sourceCardId) } } label: {
          VStack(alignment: .leading, spacing: 3) {
            Text(b.sourceTitle).font(.system(size: 14, weight: .semibold)).foregroundStyle(accent.color(dark: dark))
            Text(b.snippet).font(.system(size: 13)).foregroundStyle(VersoPalette.muted(dark)).lineLimit(3)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, 12)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { Rectangle().fill(VersoPalette.skel(dark)).frame(height: 1) }
      }
    }
  }
}
