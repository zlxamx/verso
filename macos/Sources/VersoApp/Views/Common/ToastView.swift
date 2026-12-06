// 底部浮动提示条视图：承载反馈文案、可选操作按钮与关闭按钮（初稿出自 Gemini）。

import SwiftUI

struct ToastView: View {
  let toast: ToastModel
  let onAction: () -> Void
  let onDismiss: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      Text(toast.message)
        .font(.system(size: 13))
        .foregroundStyle(.primary)
        .lineLimit(2)
        .accessibilityAddTraits(.isStaticText)

      actionButton
      dismissButton
    }
    .padding(.leading, 14)
    .padding(.trailing, 10)
    .padding(.vertical, 9)
    .background(.regularMaterial, in: .rect(cornerRadius: 10))
    .overlay {
      RoundedRectangle(cornerRadius: 10)
        .strokeBorder(.quaternary, lineWidth: 0.5)
    }
    .shadow(radius: 8, y: 3)
    .frame(maxWidth: 480)
    .accessibilityElement(children: .contain)
    .transition(.move(edge: .bottom).combined(with: .opacity))
  }

  @ViewBuilder
  private var actionButton: some View {
    if let actionLabel = toast.actionLabel, !actionLabel.isEmpty {
      Button(action: onAction) {
        Text(actionLabel)
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.tint)
      }
      .buttonStyle(.plain)
      .fixedSize()
    }
  }

  private var dismissButton: some View {
    Button(action: onDismiss) {
      Image(systemName: "xmark")
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.secondary)
        .frame(width: 20, height: 20)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("关闭")
    .accessibilityLabel("关闭")
  }
}
