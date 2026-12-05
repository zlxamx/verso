// 空状态与通用占位视图：提供无订阅引导页及列表和正文空白占位（初稿出自 Gemini）。

import SwiftUI

struct NoFeedsView: View {
  let onAdd: () -> Void
  let onImportOPML: () -> Void

  var body: some View {
    VStack(spacing: 12) {
      Image(systemName: "dot.radiowaves.up.forward")
        .font(.system(size: 36, weight: .light))
        .foregroundStyle(.tertiary)
        .accessibilityHidden(true)

      Text("还没有订阅")
        .font(.system(size: 16, weight: .semibold))
        .foregroundStyle(.primary)

      Text("添加一个网站，或者导入其他阅读器的 OPML。")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)

      HStack(spacing: 10) {
        Button(action: onAdd) {
          Label("添加订阅", systemImage: "plus")
        }
        .buttonStyle(.borderedProminent)

        Button("导入 OPML…", action: onImportOPML)
          .buttonStyle(.bordered)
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
        .font(.system(size: 28))
        .foregroundStyle(.tertiary)
        .accessibilityHidden(true)

      Text(text)
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)

      if let actionTitle, !actionTitle.isEmpty, let action {
        Button(actionTitle, action: action)
          .buttonStyle(.bordered)
          .controlSize(.small)
      }
    }
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
