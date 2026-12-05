import SwiftUI

struct ArticleListView: View {
  @Bindable var store: ArticleListStore

  var body: some View {
    List(selection: $store.selection) {
      ForEach(store.rows) { row in
        ArticleRow(row: row)
          .equatable()
          .tag(row.id)
          .onAppear { store.loadMoreIfNeeded(current: row.id) }
      }
    }
    .listStyle(.inset)
    .safeAreaInset(edge: .bottom) { footer }
    .toolbar { ToolbarItem { scopeMenu } }
  }

  private var scopeMenu: some View {
    Menu(store.scope.label) {
      ForEach(store.scopeOptions) { option in
        Button(option.label) { store.select(scope: option) }
      }
    }
    .help("切换范围（S0-07 记录耗时）")
  }

  private var footer: some View {
    Text(store.lastSwitch.isEmpty ? "已加载 \(store.rows.count) 篇" : "\(store.lastSwitch) · 已加载 \(store.rows.count) 篇")
      .font(.caption)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .background(.bar)
  }
}
