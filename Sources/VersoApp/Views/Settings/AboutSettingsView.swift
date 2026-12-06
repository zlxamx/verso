// 关于设置视图：原生 macOS 分组表单，只放应用信息和作者链接（快捷键在「快捷键」标签，数据目录在「通用 → 数据」）。

import SwiftUI

struct AboutSettingsView: View {
  let app: AppStore

  var body: some View {
    Form {
      appInfoSection
      UpdateSettingsSection(updater: app.updater)
    }
    .formStyle(.grouped)
    .scrollIndicators(.never)
  }

  private var appInfoSection: some View {
    Section("应用信息") {
      LabeledContent {
        Text(app.versionText)
          .font(.callout.monospaced())
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
      } label: {
        VStack(alignment: .leading, spacing: 2) {
          Text("Verso")
          Text("一个可以双语翻译的本地 RSS 阅读器")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
      linkRow("个人网站", "xiluluke.com", "https://xiluluke.com")
      linkRow("GitHub", "zlxamx/verso", "https://github.com/zlxamx/verso")
    }
  }

  private func linkRow(_ title: String, _ text: String, _ url: String) -> some View {
    LabeledContent(title) {
      Link(text, destination: URL(string: url)!)
    }
  }
}
