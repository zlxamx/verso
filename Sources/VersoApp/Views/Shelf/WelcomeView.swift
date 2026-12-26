// 首次打开（没有订阅也没有书）：订阅文章、读电子书，选一个开始。

import SwiftUI

struct WelcomeView: View {
  let app: AppStore
  @Environment(\.colorScheme) private var scheme

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    VStack(spacing: 0) {
      Text("想先读什么？")
        .font(NoteType.serif(38, .semibold))
        .foregroundStyle(VersoPalette.ink(isDark))
        .accessibilityAddTraits(.isHeader)
      Text("选一个开始，另一个以后随时可以加。")
        .font(.system(size: 15))
        .padding(.top, 12)
        .padding(.bottom, 36)
      HStack(spacing: 20) {
        WelcomeCard(icon: "dot.radiowaves.up.forward", title: "订阅文章", detail: "粘贴网址，或在下面导入 OPML") { app.showAddFeed = true }
        WelcomeCard(icon: "book.closed", title: "读电子书", detail: "EPUB 或 TXT，也可以拖进来") { app.importBooks() }
      }
      Button("导入 OPML…") { app.importOPML() }
        .buttonStyle(.verso(.ghost))
        .padding(.top, 20)
      Text("所有内容都留在这台 Mac 上。")
        .font(.system(size: 13))
        .padding(.top, 16)
    }
    .foregroundStyle(VersoPalette.muted(isDark))
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .overlay(alignment: .top) { WindowDragArea().frame(height: 52) }
    .background(VersoPalette.bg(isDark))
  }
}

private struct WelcomeCard: View {
  let icon: String
  let title: String
  let detail: String
  let action: () -> Void

  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent
  @State private var hovered = false

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 0) {
        Image(systemName: icon)
          .font(.system(size: 20))
          .foregroundStyle(accent.color(dark: isDark))
          .frame(height: 24)
        Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(VersoPalette.ink(isDark)).padding(.top, 16)
        Text(detail).font(.system(size: 13)).foregroundStyle(VersoPalette.muted(isDark)).padding(.top, 6)
      }
      .padding(24)
      .frame(width: 260, alignment: .leading)
      .background(ShelfColors.card(isDark), in: .rect(cornerRadius: 14))
      .overlay {
        RoundedRectangle(cornerRadius: 14).strokeBorder(hovered ? accent.color(dark: isDark) : ShelfColors.edge(isDark), lineWidth: 1)
      }
      .contentShape(.rect(cornerRadius: 14))
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .accessibilityLabel("\(title)，\(detail)")
  }
}
