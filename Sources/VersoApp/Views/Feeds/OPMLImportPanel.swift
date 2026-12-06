// OPML 导入进度面板：主窗口 sheet，显示当前导入进度并支持中途取消（对应 src/renderer/src/features/settings/SettingsDialog.tsx 的 OPML 导入进度）

import SwiftUI

struct OPMLImportPanel: View {
  let app: AppStore

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("正在导入 OPML")
        .font(.headline)

      progressBar

      Text(statusText)
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .monospacedDigit()

      HStack {
        Spacer()
        Button("取消", role: .cancel, action: app.cancelOPMLImport)
          .buttonStyle(.verso(.secondary, size: .sm))
          .keyboardShortcut(.cancelAction)
      }
    }
    .padding(20)
    .frame(width: 320)
  }

  @ViewBuilder
  private var progressBar: some View {
    if let p = app.opmlProgress, p.total > 0 {
      ProgressView(value: Double(p.done), total: Double(p.total))
        .progressViewStyle(.linear)
    } else {
      ProgressView()
        .progressViewStyle(.linear)
    }
  }

  private var statusText: String {
    guard let p = app.opmlProgress, p.total > 0 else {
      return "正在读取文件…"
    }
    return "已处理 \(p.done) / \(p.total) 个订阅"
  }
}
