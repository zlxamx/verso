// 设置窗口（⌘,）：通用、外观、翻译、用量。改动立即写回 SettingsService，界面经 observe() 即时生效。

import SwiftUI
import VersoModels

struct SettingsView: View {
  @Bindable var app: AppStore
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    TabView(selection: $app.settingsTab) {
      Tab("通用", systemImage: "gearshape", value: "general") {
        GeneralSettingsView(
          settings: app.settings, update: app.updateSettings,
          onImportOPML: app.importOPML, onExportOPML: app.exportOPML, importing: app.importingOPML)
      }
      Tab("外观", systemImage: "paintpalette", value: "appearance") {
        AppearanceSettingsView(settings: app.settings, update: app.updateSettings)
      }
      Tab("翻译", systemImage: "character.book.closed", value: "translation") {
        TranslationSettingsView(app: app)
      }
      Tab("用量", systemImage: "chart.bar", value: "usage") {
        UsageSettingsView(app: app)
      }
    }
    .frame(width: 520)
    .frame(minHeight: 420)
    .tint(app.settings.accentColor.color(dark: scheme == .dark))
  }
}
