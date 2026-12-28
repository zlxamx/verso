// 列表里的搜索框（⇧⌘F 或顶栏的放大镜）：平时不显示。

import SwiftUI
import VersoModels

struct ArticleSearchField: View {
  let list: ArticleListStore
  let place: String
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent
  @FocusState private var focused: Bool

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(VersoPalette.faint(dark))
      TextField("搜索文章", text: Binding(get: { list.searchText }, set: { list.typeSearch($0) }), prompt: Text(place))
        .labelsHidden()
        .textFieldStyle(.plain)
        .font(.system(size: 13))
        .focused($focused)
        .onSubmit { list.submitSearch() }
        .onExitCommand { list.endSearch() }
      Button { list.endSearch() } label: {
        Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(VersoPalette.faint(dark))
      }
      .buttonStyle(.plain)
      .help("结束搜索（Esc）")
      .accessibilityLabel("结束搜索")
    }
    .padding(.horizontal, 10)
    .frame(height: 32)
    .background(NoteColors.search(dark), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(focused ? accent.color(dark: dark) : .clear, lineWidth: 1))
    // 等搜索框真的挂进窗口再给焦点
    .onChange(of: list.searchFocusSeq, initial: true) { Task { focused = true } }
  }
}
