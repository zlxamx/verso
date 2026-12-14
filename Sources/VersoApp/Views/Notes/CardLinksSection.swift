// 卡片底部的连接区（§4.3「卡片笔记法的灵魂」，N2-02 / N2-03）：
// 「摘录 · N」按关联时间排列（来源与日期、原文、想法、跳回原文、解除关联），0 条时一行引导（§4.6）；「反向链接 · N」0 条时整节隐藏，点击直达并进返回栈。

import SwiftUI
import VersoModels

/// 小节标题 + 底部分隔线（右侧可放一个按钮）
private struct SectionHeader<Trailing: View>: View {
  let title: String
  @ViewBuilder var trailing: Trailing
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    HStack {
      Text(title)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(VersoPalette.muted(scheme == .dark))
      Spacer()
      trailing
    }
    .padding(.bottom, 8)
    .overlay(alignment: .bottom) { Rectangle().fill(VersoPalette.line(scheme == .dark)).frame(height: 1) }
  }
}

/// 摘录 · N：按关联时间排列；0 条时仍显示标题和一行引导
struct CardExcerptsSection: View {
  let app: AppStore
  let detail: CardDetail
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 0) {
      SectionHeader(title: "摘录 · \(detail.excerpts.count)") { EmptyView() }
      if detail.excerpts.isEmpty {
        Text("读到能印证它的句子时，用「关联卡片」挂过来。")
          .font(.system(size: 13))
          .foregroundStyle(VersoPalette.faint(dark))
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

/// 反向链接 · N：来源卡片标题 + 匹配句子片段，点击直达（进返回栈）
struct BacklinksSection: View {
  let notes: NotesStore
  let items: [BacklinkItem]
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 0) {
      SectionHeader(title: "反向链接 · \(items.count)") { EmptyView() }
      ForEach(items) { b in
        Button { Task { await notes.followLink(to: b.sourceCardId) } } label: {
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
