// 设置窗口（⌘,）：恢复 macOS 原生 TabView + 分组表单样式（通用、外观、翻译、用量、快捷键、关于）。

import SwiftUI
import VersoModels

struct SettingsView: View {
  @Bindable var app: AppStore
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    TabView(selection: $app.settingsTab) {
      Tab("通用", systemImage: "gearshape", value: "general") {
        GeneralSettingsView(app: app)
      }
      Tab("外观", systemImage: "paintpalette", value: "appearance") {
        AppearanceSettingsView(settings: app.settings, update: app.updateSettings)
      }
      Tab("翻译", systemImage: "translate", value: "translation") {
        TranslationSettingsView(app: app)
      }
      Tab("用量", systemImage: "chart.bar", value: "usage") {
        UsageSettingsView(app: app)
      }
      Tab("快捷键", systemImage: "keyboard", value: "shortcuts") {
        ShortcutSettingsView(app: app)
      }
      Tab("关于", systemImage: "info.circle", value: "about") {
        AboutSettingsView(app: app)
      }
    }
    .frame(width: 540)
    .frame(minHeight: 440)
    .tint(app.settings.accentColor.color(dark: scheme == .dark))
    .environment(\.versoAccent, app.settings.accentColor)
    .environment(\.versoReduceMotion, app.settings.reduceMotion)
  }
}
