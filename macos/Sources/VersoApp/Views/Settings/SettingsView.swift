// 设置窗口（⌘,）：S2 只有「通用」「外观」两页，翻译设置在 S3 加入。改动立即写回 SettingsService，界面经 observe() 即时生效。

import SwiftUI
import VersoModels

struct SettingsView: View {
  let app: AppStore
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    TabView {
      Tab("通用", systemImage: "gearshape") {
        GeneralSettingsView(
          settings: app.settings, update: app.updateSettings,
          onImportOPML: app.importOPML, onExportOPML: app.exportOPML, importing: app.importingOPML)
      }
      Tab("外观", systemImage: "paintpalette") {
        AppearanceSettingsView(settings: app.settings, update: app.updateSettings)
      }
    }
    .frame(width: 520)
    .frame(minHeight: 420)
    .tint(app.settings.accentColor.color(dark: scheme == .dark))
  }
}
