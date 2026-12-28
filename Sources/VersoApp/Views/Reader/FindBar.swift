// 正文查找条：浮在正文右上角，不占正文的位置，出现、收起时正文不动。文章和书共用。

import SwiftUI

struct FindBar: View {
  let find: FindStore
  @Environment(\.colorScheme) private var scheme
  @FocusState private var focused: Bool

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(VersoPalette.faint(dark))
      TextField("在正文中查找", text: Binding(get: { find.text }, set: { find.type($0) }), prompt: Text("在正文中查找"))
        .labelsHidden()
        .textFieldStyle(.plain)
        .font(.system(size: 13))
        .focused($focused)
        .frame(width: 170)
      Text(count)
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(VersoPalette.faint(dark))
        .fixedSize()
      VersoIconButton(systemImage: "chevron.up", helpText: "上一处（⇧⌘G）", size: 24, iconSize: 12) { find.step(-1) }
        .disabled(find.result.total == 0)
      VersoIconButton(systemImage: "chevron.down", helpText: "下一处（⌘G）", size: 24, iconSize: 12) { find.step(1) }
        .disabled(find.result.total == 0)
      VersoIconButton(systemImage: "xmark", helpText: "关闭查找（Esc）", size: 24, iconSize: 11) { find.close() }
    }
    .padding(.leading, 12)
    .padding(.trailing, 6)
    .frame(height: 38)
    .background(VersoPalette.bg(dark), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(VersoPalette.line(dark), lineWidth: 1))
    .shadow(color: .black.opacity(dark ? 0.4 : 0.12), radius: 10, y: 3)
    .onAppear(perform: takeFocus)
    .onChange(of: find.focusSeq) { takeFocus() }
    .onChange(of: focused) { find.focused = focused }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("查找")
  }

  /// 等查找框真的挂进窗口再给焦点
  private func takeFocus() {
    guard find.focusSeq != find.shownSeq else { return }
    find.shownSeq = find.focusSeq
    Task { focused = true }
  }

  private var count: String {
    if find.text.trimmingCharacters(in: .whitespaces).isEmpty { return "" }
    return find.result.total == 0 ? "没有找到" : "\(find.result.at)/\(find.result.total)"
  }
}

/// 贴在正文右上角；专注时工具栏出来就让到它下面
struct FindBarOverlay: ViewModifier {
  let find: FindStore
  let focus: FocusStore

  func body(content: Content) -> some View {
    content.overlay(alignment: .topTrailing) {
      if find.isOpen {
        FindBar(find: find)
          .padding(.top, focus.barVisible ? 62 : 10)
          .padding(.trailing, 18)
      }
    }
  }
}
