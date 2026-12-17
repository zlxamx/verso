// 关联卡片选择器（§3.2，视觉稿 Main.dc.html 的 picker 场景）：实时搜卡片（命中的字标出来）+ 这条摘录的想法（可选）。
// 键盘：焦点默认在搜索框；↑↓ 切换（焦点在想法框时不切换）；Tab 在搜索框与想法框之间切换；↩ 关联当前选中的卡片（想法框里也一样）；
// 最后一行「以「词」为标题升级为卡片」切到升级为卡片面板。阅读页浮层和笔记页「关联卡片」共用。

import SwiftUI
import VersoModels

struct CardPickerPanel: View {
  let search: (String) async -> [CardSummary]
  @Binding var query: String
  @Binding var note: String
  var showNote: Bool = true
  var writeRowVerb: String = "升级为卡片"
  let onLink: (CardRef) -> Void
  let onWriteCard: (String) -> Void
  let onCancel: () -> Void

  @State private var results: [CardSummary] = []
  @State private var highlighted = 0
  @FocusState private var searchFocused: Bool
  @FocusState private var noteFocused: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
  /// 没有同名卡片时，最后一行是「以「词」为标题升级为卡片」
  private var showsWriteRow: Bool {
    !trimmedQuery.isEmpty && !results.contains { $0.title.lowercased() == trimmedQuery.lowercased() }
  }
  private var rowCount: Int { results.count + (showsWriteRow ? 1 : 0) }

  var body: some View {
    let dark = scheme == .dark
    VStack(spacing: 0) {
      searchBar
      Rectangle().fill(VersoPalette.line(dark)).frame(height: 1)
      resultList
      Rectangle().fill(VersoPalette.line(dark)).frame(height: 1)
      if showNote {
        noteArea
      } else {
        Text("↑↓ 选择 · ↩ 关联 · Esc 取消")
          .font(.system(size: 11))
          .foregroundStyle(VersoPalette.faint(dark))
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
      }
    }
    .frame(width: 380)
    .notePanel(padding: 0)
    .panelKeys(handleKey)
    .task(id: query) {
      try? await Task.sleep(for: .milliseconds(80))
      guard !Task.isCancelled else { return }
      let found = Array(await search(query).prefix(8))
      // 慢查询回来时用户已经接着输入了：丢掉
      guard !Task.isCancelled else { return }
      results = found
      highlighted = min(highlighted, max(0, rowCount - 1))
    }
    .onChange(of: query) { _, _ in highlighted = 0 }
    .onAppear { DispatchQueue.main.async { searchFocused = true } }
  }

  private var searchBar: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(VersoPalette.faint(scheme == .dark))
      TextField("搜索卡片", text: $query, prompt: Text("搜索卡片标题或正文"))
        .labelsHidden()
        .textFieldStyle(.plain)
        .font(.system(size: 14))
        .focused($searchFocused)
    }
    .padding(.horizontal, 12)
    .frame(height: 40)
  }

  private var resultList: some View {
    VStack(spacing: 0) {
      if results.isEmpty && !showsWriteRow {
        Text(trimmedQuery.isEmpty ? "还没有卡片。输入标题，直接写成一张。" : "没有找到「\(trimmedQuery)」。")
          .font(.system(size: 12))
          .foregroundStyle(VersoPalette.faint(scheme == .dark))
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 10)
          .padding(.vertical, 8)
      }
      ForEach(Array(results.enumerated()), id: \.element.id) { i, card in
        PickerCardRow(card: card, terms: terms, highlighted: i == highlighted)
          .onTapGesture { onLink(CardRef(id: card.id, title: card.title)) }
          .onHover { if $0 { highlighted = i } }
      }
      if showsWriteRow { writeRow }
    }
    .padding(6)
  }

  private var writeRow: some View {
    let dark = scheme == .dark
    let on = highlighted == results.count
    return HStack(spacing: 8) {
      Image(systemName: "plus").font(.system(size: 12, weight: .medium))
      Text("以「\(trimmedQuery)」为标题\(writeRowVerb)").font(.system(size: 13)).lineLimit(1)
      Spacer(minLength: 0)
    }
    .foregroundStyle(VersoPalette.muted(dark))
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background(on ? accent.softColor(dark: dark) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .contentShape(Rectangle())
    .onTapGesture { onWriteCard(trimmedQuery) }
    .onHover { if $0 { highlighted = results.count } }
  }

  private var noteArea: some View {
    VStack(alignment: .leading, spacing: 6) {
      PanelLabel(text: "这条摘录的想法（可选）")
      TextField("这条摘录的想法", text: $note, prompt: Text("为什么它属于这张卡片？"))
        .labelsHidden()
        .textFieldStyle(.plain)
        .font(.system(size: 13))
        .focused($noteFocused)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .noteField(focused: noteFocused)
      Text("↑↓ 选择 · Tab 写想法 · ↩ 关联 · Esc 取消")
        .font(.system(size: 11))
        .foregroundStyle(VersoPalette.faint(scheme == .dark))
        .padding(.top, 2)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
  }

  private var terms: [String] { trimmedQuery.split(separator: " ").map(String.init) }

  private func handleKey(_ key: PanelKey) -> Bool {
    switch key {
    case .up, .down:
      guard !noteFocused, rowCount > 0 else { return noteFocused ? false : true }
      highlighted = (highlighted + (key == .down ? 1 : -1) + rowCount) % rowCount
      return true
    case .tab:
      guard showNote else { return false }
      if noteFocused { searchFocused = true } else { noteFocused = true }
      return true
    case .enter:
      activate()
      return true
    case .escape:
      onCancel()
      return true
    case .commandEnter:
      return false
    }
  }

  private func activate() {
    if highlighted < results.count {
      let c = results[highlighted]
      onLink(CardRef(id: c.id, title: c.title))
    } else if showsWriteRow {
      onWriteCard(trimmedQuery)
    }
  }
}

/// 选择器里的一张卡片：标题命中的字标成强调色；标题没命中时第二行显示正文里命中处附近的片段
private struct PickerCardRow: View {
  let card: CardSummary
  let terms: [String]
  let highlighted: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 2) {
      Text(Self.marked(card.title, terms, accent.color(dark: dark)))
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(VersoPalette.ink(dark))
        .lineLimit(1)
      Text(subtitle(dark))
        .font(.system(size: 11))
        .foregroundStyle(VersoPalette.muted(dark))
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background(highlighted ? accent.softColor(dark: dark) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .contentShape(Rectangle())
  }

  private func subtitle(_ dark: Bool) -> AttributedString {
    let lowerTitle = card.title.lowercased()
    let titleHit = !terms.isEmpty && terms.allSatisfy { lowerTitle.contains($0.lowercased()) }
    // 片段取第一个在正文里命中的词（多词搜索时首词可能只命中标题）
    if !titleHit, let r = terms.lazy.compactMap({ card.bodyPreview.range(of: $0, options: .caseInsensitive) }).first {
      let start = card.bodyPreview.index(r.lowerBound, offsetBy: -12, limitedBy: card.bodyPreview.startIndex) ?? card.bodyPreview.startIndex
      let snippet = (start > card.bodyPreview.startIndex ? "……" : "") + card.bodyPreview[start...].replacingOccurrences(of: "\n", with: " ")
      return Self.marked(snippet, terms, accent.color(dark: dark))
    }
    return AttributedString("\(card.excerptCount) 条摘录 · 更新于 \(TimeText.relative(card.updatedAt))")
  }

  /// 把命中的词（不区分大小写）标成强调色
  static func marked(_ s: String, _ terms: [String], _ color: Color) -> AttributedString {
    var a = AttributedString(s)
    for t in terms where !t.isEmpty {
      var from = a.startIndex
      while from < a.endIndex, let r = a[from...].range(of: t, options: .caseInsensitive) {
        a[r].foregroundColor = color
        from = r.upperBound
      }
    }
    return a
  }
}
