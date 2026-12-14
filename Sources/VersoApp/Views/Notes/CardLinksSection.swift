// 卡片底部的连接区（§4.3「卡片笔记法的灵魂」，N2-02 / N2-03）：
// 「摘录 · N」按关联时间排列（来源与日期、原文（有译文可展开）、想法、跳回原文、解除关联），标题右侧「+ 关联已有摘录」选择器，
// 0 条时一行引导（§4.6）；「反向链接 · N」0 条时整节隐藏，点击直达并进返回栈。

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

/// 摘录 · N：按关联时间排列；0 条时仍显示标题、「+ 关联已有摘录」和一行引导
struct CardExcerptsSection: View {
  let app: AppStore
  let detail: CardDetail
  @State private var picking = false
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 0) {
      SectionHeader(title: "摘录 · \(detail.excerpts.count)") {
        Button("+ 关联已有摘录") { picking = true }
          .buttonStyle(.plain)
          .font(.system(size: 12))
          .foregroundStyle(accent.color(dark: dark))
          .popover(isPresented: $picking, arrowEdge: .bottom) {
            ExcerptPickerPanel(search: app.notes.searchExcerptsForCard, onPick: { e in
              picking = false
              Task { await app.notes.linkExcerptToCurrentCard(e) }
            }, onCancel: { picking = false })
            .padding(4)
          }
      }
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
  @State private var showsTranslation = false
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  /// 原文和译文都有时可以展开译文
  private var translation: String? {
    guard !excerpt.anchor.quoteText.isEmpty, let t = excerpt.quoteTranslated, !t.isEmpty else { return nil }
    return t
  }

  var body: some View {
    let dark = scheme == .dark
    let jump = NotesStore.sourceJump(excerpt)
    let quote = excerpt.anchor.quoteText.isEmpty ? (excerpt.quoteTranslated ?? "") : excerpt.anchor.quoteText
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        ExcerptSourceLine(app: app, excerpt: excerpt, iconSize: 14, titleIsLink: false)
        Spacer(minLength: 8)
        if translation != nil {
          Button(showsTranslation ? "收起译文" : "译文") { showsTranslation.toggle() }
            .buttonStyle(.plain)
            .foregroundStyle(VersoPalette.faint(dark))
        }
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
      if showsTranslation, let translation {
        Text(translation).font(.system(size: 14)).lineSpacing(4).foregroundStyle(VersoPalette.muted(dark)).textSelection(.enabled).padding(.top, 6)
      }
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

/// 「+ 关联已有摘录」：搜全部摘录（不含已挂在这张卡片下的），↑↓ 选择 · ↩ 关联 · Esc 取消
struct ExcerptPickerPanel: View {
  let search: (String) async -> [Excerpt]
  let onPick: (Excerpt) -> Void
  let onCancel: () -> Void
  @State private var query = ""
  @State private var results: [Excerpt] = []
  @State private var loaded = false
  @State private var highlighted = 0
  @FocusState private var focused: Bool
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(VersoPalette.faint(dark))
        TextField("搜索摘录", text: $query, prompt: Text("搜索摘录原文、想法或来源"))
          .labelsHidden()
          .textFieldStyle(.plain)
          .font(.system(size: 14))
          .focused($focused)
      }
      .padding(.horizontal, 12)
      .frame(height: 40)
      Rectangle().fill(VersoPalette.line(dark)).frame(height: 1)
      ExcerptPickerList(results: results, loaded: loaded, query: query, highlighted: $highlighted, onPick: onPick)
      Text("↑↓ 选择 · ↩ 关联 · Esc 取消")
        .font(.system(size: 11))
        .foregroundStyle(VersoPalette.faint(dark))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(alignment: .top) { Rectangle().fill(VersoPalette.line(dark)).frame(height: 1) }
    }
    .frame(width: 400)
    .notePanel(padding: 0)
    .panelKeys(handleKey)
    .task(id: query) {
      try? await Task.sleep(for: .milliseconds(80))
      guard !Task.isCancelled else { return }
      let found = Array(await search(query).prefix(8))
      guard !Task.isCancelled else { return }
      results = found
      loaded = true
      highlighted = min(highlighted, max(0, found.count - 1))
    }
    .onChange(of: query) { _, _ in highlighted = 0 }
    .onAppear { DispatchQueue.main.async { focused = true } }
  }

  private func handleKey(_ key: PanelKey) -> Bool {
    switch key {
    case .up, .down:
      guard !results.isEmpty else { return true }
      highlighted = (highlighted + (key == .down ? 1 : -1) + results.count) % results.count
      return true
    case .enter:
      if results.indices.contains(highlighted) { onPick(results[highlighted]) }
      return true
    case .escape:
      onCancel()
      return true
    case .tab, .commandEnter:
      return false
    }
  }
}

private struct ExcerptPickerList: View {
  let results: [Excerpt]
  let loaded: Bool
  let query: String
  @Binding var highlighted: Int
  let onPick: (Excerpt) -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    VStack(spacing: 0) {
      if loaded && results.isEmpty {
        Text(q.isEmpty ? "没有可以关联的摘录。" : "没有找到「\(q)」。")
          .font(.system(size: 12))
          .foregroundStyle(VersoPalette.faint(dark))
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 10)
          .padding(.vertical, 8)
      }
      ForEach(Array(results.enumerated()), id: \.element.id) { i, e in
        HStack(alignment: .top, spacing: 8) {
          RoundedRectangle(cornerRadius: 1.5).fill(NotePalette.bar(e.color, dark)).frame(width: 3)
          VStack(alignment: .leading, spacing: 3) {
            Text(e.anchor.quoteText.isEmpty ? (e.quoteTranslated ?? "") : e.anchor.quoteText)
              .font(.system(size: 13))
              .foregroundStyle(VersoPalette.ink(dark))
              .lineLimit(2)
            Text(Self.meta(e)).font(.system(size: 11)).foregroundStyle(VersoPalette.faint(dark)).lineLimit(1)
          }
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(i == highlighted ? accent.softColor(dark: dark) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { onPick(e) }
        .onHover { if $0 { highlighted = i } }
      }
    }
    .padding(6)
  }

  static func meta(_ e: Excerpt) -> String {
    var parts = [e.sourceTitle.isEmpty ? "未命名文章" : e.sourceTitle, NoteDate.short(e.createdAt)]
    if !e.cards.isEmpty { parts.append("已在 \(e.cards.count) 张卡片里") }
    return parts.joined(separator: " · ")
  }
}
