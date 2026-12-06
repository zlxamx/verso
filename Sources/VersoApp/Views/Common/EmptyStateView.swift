// 空状态与通用占位视图（路线 A）：统一 VersoPalette 与胶囊按钮。

import SwiftUI

struct NoFeedsView: View {
  let onAdd: () -> Void
  let onImportOPML: () -> Void

  @Environment(\.colorScheme) private var scheme
  private var isDark: Bool { scheme == .dark }

  var body: some View {
    VStack(spacing: 12) {
      Image(systemName: "dot.radiowaves.up.forward")
        .font(.system(size: 34, weight: .light))
        .foregroundStyle(VersoPalette.faint(isDark).opacity(0.7))
        .accessibilityHidden(true)

      Text("还没有订阅")
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(VersoPalette.ink(isDark))

      Text("添加一个网站，或者导入其他阅读器的 OPML。")
        .font(.system(size: 13))
        .foregroundStyle(VersoPalette.faint(isDark))
        .multilineTextAlignment(.center)

      HStack(spacing: 10) {
        Button(action: onAdd) {
          Label("添加订阅", systemImage: "plus")
        }
        .buttonStyle(.verso(.primary))

        Button("导入 OPML…", action: onImportOPML)
          .buttonStyle(.verso(.secondary))
      }
      .padding(.top, 4)
    }
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

struct PlaceholderView: View {
  let systemImage: String
  let text: String
  var actionTitle: String? = nil
  var action: (() -> Void)? = nil

  @Environment(\.colorScheme) private var scheme
  private var isDark: Bool { scheme == .dark }

  init(
    systemImage: String,
    text: String,
    actionTitle: String? = nil,
    action: (() -> Void)? = nil
  ) {
    self.systemImage = systemImage
    self.text = text
    self.actionTitle = actionTitle
    self.action = action
  }

  var body: some View {
    VStack(spacing: 12) {
      Image(systemName: systemImage)
        .font(.system(size: 28, weight: .light))
        .foregroundStyle(VersoPalette.faint(isDark).opacity(0.7))
        .accessibilityHidden(true)

      Text(text)
        .font(.system(size: 13))
        .foregroundStyle(VersoPalette.faint(isDark))
        .multilineTextAlignment(.center)

      if let actionTitle, !actionTitle.isEmpty, let action {
        Button(actionTitle, action: action)
          .buttonStyle(.verso(.secondary, size: .sm))
      }
    }
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
