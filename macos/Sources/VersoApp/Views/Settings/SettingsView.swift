// 设置窗口（⌘,）：恢复 macOS 原生 TabView + 分组表单样式（通用、外观、翻译、用量、快捷键、关于）。

import SwiftUI
import VersoModels

struct SettingsView: View {
  @Bindable var app: AppStore
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    tabs
      .frame(width: 540)
      .frame(minHeight: 440)
      .tint(app.settings.accentColor.color(dark: scheme == .dark))
      .environment(\.versoAccent, app.settings.accentColor)
      .environment(\.versoReduceMotion, app.settings.reduceMotion)
  }

  @ViewBuilder
  private var tabs: some View {
    if #available(macOS 15, *) {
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
    } else {
      TabView(selection: $app.settingsTab) {
        GeneralSettingsView(app: app)
          .tabItem { Label("通用", systemImage: "gearshape") }
          .tag("general")
        AppearanceSettingsView(settings: app.settings, update: app.updateSettings)
          .tabItem { Label("外观", systemImage: "paintpalette") }
          .tag("appearance")
        TranslationSettingsView(app: app)
          .tabItem { Label("翻译", systemImage: VersoSymbols.translate) }
          .tag("translation")
        UsageSettingsView(app: app)
          .tabItem { Label("用量", systemImage: "chart.bar") }
          .tag("usage")
        ShortcutSettingsView(app: app)
          .tabItem { Label("快捷键", systemImage: "keyboard") }
          .tag("shortcuts")
        AboutSettingsView(app: app)
          .tabItem { Label("关于", systemImage: "info.circle") }
          .tag("about")
      }
    }
  }
}
