// 底部浮动提示条视图（路线 A）：胶囊圆角浮层、语义色、柔和悬停关闭钮。

import SwiftUI
import VersoModels

struct ToastView: View {
  let toast: ToastModel
  let onAction: () -> Void
  let onDismiss: () -> Void

  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent
  @State private var closeHovered = false

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    HStack(spacing: 12) {
      Text(toast.message)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(VersoPalette.ink(isDark))
        .lineLimit(2)
        .accessibilityAddTraits(.isStaticText)

      if let actionLabel = toast.actionLabel, !actionLabel.isEmpty {
        Button(actionLabel, action: onAction)
          .buttonStyle(.verso(.soft, size: .sm))
          .fixedSize()
      }

      Button(action: onDismiss) {
        Image(systemName: "xmark")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(closeHovered ? VersoPalette.ink(isDark) : VersoPalette.faint(isDark))
          .frame(width: 22, height: 22)
          .background(Circle().fill(closeHovered ? VersoPalette.sel(isDark).opacity(0.7) : .clear))
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .onHover { closeHovered = $0 }
      .help("关闭")
      .accessibilityLabel("关闭")
    }
    .padding(.leading, 16)
    .padding(.trailing, 10)
    .padding(.vertical, 9)
    .background(VersoPalette.bg(isDark).opacity(0.96), in: Capsule())
    .overlay {
      Capsule()
        .strokeBorder(VersoPalette.line(isDark), lineWidth: 1)
    }
    .shadow(color: .black.opacity(isDark ? 0.4 : 0.14), radius: 16, y: 6)
    .frame(maxWidth: 500)
    .accessibilityElement(children: .contain)
    .transition(.move(edge: .bottom).combined(with: .opacity))
  }
}
