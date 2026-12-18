// 设置页外壳（M0）。各块分在自己的文件里，避免并行会话改同一个文件：
// - SubscriptionSettingsSection.swift（M1：导入 / 导出 OPML 等）
// - TranslationSettingsSection.swift（M3：DeepSeek Key、翻译风格等）
import SwiftUI

struct SettingsView: View {
  @State private var subscription = SubscriptionSettingsState()

  var body: some View {
    Form {
      SubscriptionSettingsSection(state: subscription)
      TranslationSettingsSection()
      Section("关于") {
        LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-")
      }
    }
    .navigationTitle("设置")
    .modifier(SubscriptionSettingsModifiers(state: subscription))
  }
}
