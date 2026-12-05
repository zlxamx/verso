// 关于设置视图：应用信息与版本号、快捷键一览、本地数据目录（对应 src/renderer/src/features/settings/SettingsDialog.tsx 的 About）

import SwiftUI

struct AboutSettingsView: View {
  let app: AppStore

  private static let shortcuts: [(key: String, label: String)] = [
    ("J / K", "下一篇 / 上一篇"),
    ("M", "标为已读 / 未读"),
    ("S", "添加 / 取消星标"),
    ("V", "在浏览器中打开"),
    ("R", "刷新当前范围"),
    ("L", "速览模式"),
    ("Return", "速览模式中打开文章"),
    ("Esc", "退出速览模式 / 关闭图片"),
    ("E", "编辑当前订阅"),
    ("Space", "正文向下翻页（Shift 向上）"),
    ("[", "收起 / 展开侧栏"),
    ("⌘ N", "添加订阅"),
    ("⇧ ⌘ E", "导出 PDF"),
    ("⇧ ⌘ D", "生成诊断快照"),
    ("⌘ ,", "打开设置")
  ]

  var body: some View {
    Form {
      appInfoSection
      shortcutsSection
      storageSection
    }
    .formStyle(.grouped)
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
          Text("本地优先的 RSS 阅读器，使用你自己的 DeepSeek API Key 进行双语对照阅读。所有数据仅保存在本机。")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
    }
  }

  private var shortcutsSection: some View {
    Section("快捷键") {
      ForEach(Self.shortcuts, id: \.label) { item in
        LabeledContent(item.label) {
          Text(item.key)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
        }
      }
    }
  }

  private var storageSection: some View {
    Section("本地存储") {
      LabeledContent {
        Button("打开数据目录", action: app.openDataDir)
      } label: {
        VStack(alignment: .leading, spacing: 2) {
          Text("数据目录")
          Text("订阅、文章和译文缓存都保存在数据目录的 rss.db 文件中，直接备份该文件即可。")
            .font(.subheadline)
            .foregroundStyle(.secondary)
          if let path = app.env.dataDir?.path {
            Text(path)
              .font(.caption.monospaced())
              .foregroundStyle(.tertiary)
              .textSelection(.enabled)
          }
        }
      }
    }
  }
}
