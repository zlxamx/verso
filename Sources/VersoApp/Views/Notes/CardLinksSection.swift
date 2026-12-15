// 卡片底部的连接区（§4.3「卡片笔记法的灵魂」，N2-02 / N2-03；N4-01 按改版稿重排）：
// 「摘录 · N」按关联时间排列（竖线 + 衬线引文 + 译文 + 想法 + 来源，点来源跳回原文，悬停出现「解除关联」），标题右侧「+ 关联已有摘录」选择器，
// 0 条时一行引导（§4.6）；「被引用 · N」（原「反向链接」）0 条时整节隐藏，点击直达并进返回栈。

import SwiftUI
import VersoModels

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
      HStack {
        NoteSectionLabel("摘录 · \(detail.excerpts.count)")
        Spacer()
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
          .foregroundStyle(NoteColors.faint(dark))
          .padding(.top, 10)
      }
      ForEach(detail.excerpts) { e in
        CardExcerptRow(app: app, excerpt: e, card: CardRef(id: detail.card.id, title: detail.card.title)).padding(.top, 14)
      }
    }
  }
}

/// 卡片底部的一条摘录：竖线 + 衬线引文 + 译文 + 想法 + 来源（点击跳回原文），悬停时右侧出现「解除关联」
private struct CardExcerptRow: View {
  let app: AppStore
  let excerpt: Excerpt
  let card: CardRef
  @State private var hovered = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let jump = NotesStore.sourceJump(excerpt)
    ExcerptQuote(
      color: excerpt.color, quote: excerpt.mainQuote, translation: excerpt.secondaryTranslation,
      languageMode: app.notes.excerptLanguage, note: excerpt.note,
      source: excerpt.sourceText(),
      onSource: jump == .unavailable ? nil : { app.jumpToSource(excerpt) },
      sourceHelp: jump == .unavailable ? NotesStore.unavailableHelp : (jump.isBrowser ? "在浏览器打开原文" : "跳回原文")
    ) {
      // 悬停时才看得见、才能点；辅助功能里一直可用（VoiceOver / 键盘用户没有悬停）
      Button("解除关联") { Task { await app.notes.unlink(excerpt: excerpt, card: card) } }
        .buttonStyle(.plain)
        .opacity(hovered ? 1 : 0)
        .allowsHitTesting(hovered)
        .help("从这张卡片解除关联（摘录本身保留）")
    }
    .contentShape(Rectangle())
    .onHover { hovered = $0 }
  }
}

/// 已关联卡片 · N：展示这张卡片指向的所有卡片（点标题跳转；手动关联的带 × 可一键解除）
struct CardLinkedCardsSection: View {
  let notes: NotesStore
  let detail: CardDetail
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    let manualIds = Set(detail.manualLinks.map(\.id))
    VStack(alignment: .leading, spacing: 10) {
      NoteSectionLabel("已关联卡片 · \(detail.links.count)")
      FlowLayout(spacing: 6) {
        ForEach(detail.links) { card in
          let removable = manualIds.contains(card.id)
          HStack(spacing: 2) {
            Button(card.title) { Task { await notes.followLink(to: card.id) } }
              .buttonStyle(.plain)
              .foregroundStyle(accent.color(dark: dark))
              .lineLimit(1)
            if removable {
              Button { Task { await notes.unlinkCurrentCard(from: card) } } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 18, height: 18).contentShape(Circle())
              }
              .buttonStyle(.plain)
              .foregroundStyle(VersoPalette.muted(dark))
              .help("解除与这张卡片的关联")
            }
          }
          .font(.system(size: 12, weight: .medium))
          .padding(.leading, 10)
          .padding(.trailing, removable ? 4 : 10)
          .frame(height: 26)
          .background(accent.softColor(dark: dark), in: Capsule())
        }
      }
    }
  }
}

/// 被引用 · N（原「反向链接」）：来源卡片标题 + 提到本卡的句子，点击直达（进返回栈）；0 条时整节不显示（外面判断）
struct BacklinksSection: View {
  let notes: NotesStore
  let items: [BacklinkItem]
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 6) {
      NoteSectionLabel("被引用 · \(items.count)").padding(.bottom, 4)
      ForEach(items) { b in
        let plain = CardLinkSyntax.plainSnippet(b.snippet)
        Button { Task { await notes.followLink(to: b.sourceCardId) } } label: {
          (Text(b.sourceTitle).fontWeight(.medium).foregroundColor(accent.color(dark: dark))
            + Text(plain.isEmpty ? "" : "　" + plain).foregroundColor(NoteColors.secondary(dark)))
            .font(.system(size: 13.5))
            .lineSpacing(4)
            .lineLimit(3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
