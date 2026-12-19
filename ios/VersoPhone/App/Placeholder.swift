// M0 的占位页面用；各页面做完后不再引用它，全部替换完可以删掉。
import SwiftUI

struct PlaceholderPage<Links: View>: View {
  let title: String
  let detail: String
  @ViewBuilder let links: Links

  var body: some View {
    List {
      Section { Text(detail).foregroundStyle(.secondary) }
      Section { links }
    }
    .navigationTitle(title)
  }
}
