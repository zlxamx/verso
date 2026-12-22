// 通用设置视图：原生 macOS 分组表单（启动项、Dock 角标、自动刷新间隔、侧栏偏好、数据（OPML 导入导出、数据目录））。

import SwiftUI
import VersoModels

struct GeneralSettingsView: View {
  let app: AppStore

  private static let presetIntervals = [0, 15, 30, 60]

  var body: some View {
    Form {
      startupSection
      refreshSection
      sidebarSection
      dataSection
    }
    .formStyle(.grouped)
    .scrollIndicators(.never)
  }

  private var startupSection: some View {
    Section("启动") {
      Toggle(
        isOn: Binding(
          get: { app.settings.launchAtLogin },
          set: { app.setLaunchAtLogin($0) }
        )
      ) {
        settingLabel("登录时启动", description: "登录 macOS 时自动打开 Verso。")
      }

      Toggle(
        isOn: Binding(
          get: { app.settings.showDockBadge },
          set: { v in app.updateSettings { $0.showDockBadge = v } }
        )
      ) {
        settingLabel("Dock 图标显示未读数", description: "在 macOS 程序坞图标上以红色徽章显示未读文章总数。")
      }
    }
  }

  private var refreshSection: some View {
    let current = app.settings.refreshIntervalMin
    return Section("订阅与刷新") {
      Picker(
        selection: Binding(
          get: { app.settings.refreshIntervalMin },
          set: { v in app.updateSettings { $0.refreshIntervalMin = v } }
        )
      ) {
        Text("只手动刷新").tag(0)
        Text("每 15 分钟").tag(15)
        Text("每 30 分钟").tag(30)
        Text("每 60 分钟").tag(60)
        if !Self.presetIntervals.contains(current) {
          Text("每 \(current) 分钟").tag(current)
        }
      } label: {
        settingLabel("自动刷新间隔", description: "App 打开时按这个间隔刷新全部订阅。刷新不会自动翻译。")
      }
    }
  }

  private var sidebarSection: some View {
    Section("侧栏") {
      Toggle(
        isOn: Binding(
          get: { app.settings.sidebarShowUnreadCount },
          set: { v in app.updateSettings { $0.sidebarShowUnreadCount = v } }
        )
      ) {
        settingLabel("侧栏显示未读数", description: "关闭后只用小圆点提示有未读。")
      }

      Toggle(
        isOn: Binding(
          get: { app.settings.hideReadFeeds },
          set: { v in app.updateSettings { $0.hideReadFeeds = v } }
        )
      ) {
        settingLabel("隐藏已读订阅源", description: "开启「只看未读」时，在侧栏隐藏没有未读文章的订阅源和空文件夹。")
      }
    }
  }

  private var dataSection: some View {
    Section("数据") {
      LabeledContent {
        HStack(spacing: 8) {
          if app.importingOPML {
            Button("取消", action: app.cancelOPMLImport)
          }
          Button("选择 OPML 文件…", action: app.importOPML)
            .disabled(app.importingOPML)
        }
      } label: {
        settingLabel("导入 OPML", description: importDescription)
      }

      LabeledContent {
        Button("导出…", action: app.exportOPML)
          .disabled(app.tree.feeds.isEmpty)
      } label: {
        settingLabel("导出 OPML", description: "把全部订阅和文件夹导出成标准 OPML 文件，便于备份或迁移到其他阅读器。")
      }

      LabeledContent {
        Button("打开数据目录", action: app.openDataDir)
      } label: {
        VStack(alignment: .leading, spacing: 2) {
          settingLabel("数据目录", description: "订阅、文章、笔记和译文都保存在数据目录的 rss.db 文件中。每天自动备份到 backups 文件夹，保留最近 7 份。")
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

  private var importDescription: String {
    guard let progress = app.opmlProgress else {
      return "从其他阅读器导出的 OPML 文件里导入订阅和文件夹，已订阅过的会自动跳过。"
    }
    return progress.total == 0 ? "正在读取文件…" : "正在导入 \(progress.done) / \(progress.total)"
  }

  private func settingLabel(_ title: String, description: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
      Text(description)
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
  }
}
