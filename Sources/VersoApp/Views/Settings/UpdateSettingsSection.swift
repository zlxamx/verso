// 设置 → 关于里的「软件更新」分区：检查、下载、安装重启三步完全分开。

import Foundation
import SwiftUI
import VersoModels

struct UpdateSettingsSection: View {
  @Bindable var updater: AppUpdater

  var body: some View {
    Section("软件更新") {
      UpdateStatusRow(updater: updater)
      if let release = updater.state.release {
        UpdateReleaseNotesRow(release: release)
      } else if let notes = WhatsNew.current {
        WhatsNewRow(notes: notes)
      }
      Toggle("启动时自动检查更新", isOn: $updater.autoCheckOnLaunch)
    }
  }
}

private struct UpdateStatusRow: View {
  let updater: AppUpdater

  var body: some View {
    switch updater.state {
    case .idle:
      idleRow(subtitle: "当前版本 \(AppInfo.shortVersion)")
    case .checking:
      checkingRow
    case .upToDate(let date):
      idleRow(subtitle: "已是最新版本（\(Self.timeText(date)) 检查）")
    case .available(let release):
      availableRow(release)
    case .downloading(let release, let received, let total):
      downloadingRow(release, received: received, total: total)
    case .readyToInstall(let release, _):
      readyRow(release)
    case .installing(let release):
      installingRow(release)
    case .failed(let stage, let message, let release):
      failedRow(stage: stage, message: message, release: release)
    }
  }

  private func idleRow(subtitle: String) -> some View {
    LabeledContent {
      Button("检查更新") { updater.check(manual: true) }
    } label: {
      VStack(alignment: .leading, spacing: 2) {
        Text("版本检查")
        Text(subtitle)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
    }
  }

  private var checkingRow: some View {
    LabeledContent {
      ProgressView().controlSize(.small)
    } label: {
      Text("正在检查更新…")
        .foregroundStyle(.secondary)
    }
  }

  private func availableRow(_ release: AppReleaseInfo) -> some View {
    LabeledContent {
      HStack(spacing: 8) {
        Button("重新检查") { updater.check(manual: true) }
        Button("下载更新") { updater.download() }
          .buttonStyle(.borderedProminent)
      }
    } label: {
      VStack(alignment: .leading, spacing: 2) {
        Text("发现新版本 \(release.tagName)")
        Text(Self.assetMeta(release))
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
    }
  }

  private func downloadingRow(_ release: AppReleaseInfo, received: Int64, total: Int64) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("正在下载 \(release.tagName)")
        Spacer()
        Text(Self.progressText(received: received, total: total))
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
        Button("取消") { updater.cancelDownload() }
          .controlSize(.small)
      }
      if total > 0 {
        ProgressView(value: Double(received), total: Double(total))
      } else {
        ProgressView()
          .progressViewStyle(.linear)
      }
    }
    .padding(.vertical, 2)
  }

  private func readyRow(_ release: AppReleaseInfo) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      LabeledContent {
        Button("立即更新并重启") { updater.installAndRelaunch() }
          .buttonStyle(.borderedProminent)
      } label: {
        VStack(alignment: .leading, spacing: 2) {
          Text("\(release.tagName) 已下载完成")
          Text("安装完成后会自动清理下载的安装包")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
      HStack(spacing: 12) {
        Button("在访达中显示") { updater.revealDownloadedInFinder() }
          .buttonStyle(.link)
          .font(.caption)
        Button("清除已下载") { updater.discardDownloaded() }
          .buttonStyle(.link)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 2)
  }

  private func installingRow(_ release: AppReleaseInfo) -> some View {
    LabeledContent {
      ProgressView().controlSize(.small)
    } label: {
      Text("正在准备安装 \(release.tagName) 并重启…")
        .foregroundStyle(.secondary)
    }
  }

  private func failedRow(stage: UpdateStage, message: String, release: AppReleaseInfo?) -> some View {
    LabeledContent {
      HStack(spacing: 8) {
        if stage == .download, release != nil {
          Button("重试下载") { updater.download() }
            .buttonStyle(.borderedProminent)
        } else if stage == .install, let release {
          Button("在 GitHub 打开") { NSWorkspace.shared.open(release.htmlURL) }
          Button("重新检查") { updater.check(manual: true) }
        } else {
          Button("重试检查") { updater.check(manual: true) }
        }
      }
    } label: {
      VStack(alignment: .leading, spacing: 2) {
        Text(Self.stageTitle(stage))
          .foregroundStyle(.red)
        Text(message)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
    }
  }

  private static func stageTitle(_ stage: UpdateStage) -> String {
    switch stage {
    case .check: return "检查更新失败"
    case .download: return "下载更新失败"
    case .install: return "安装更新失败"
    }
  }

  private static func assetMeta(_ release: AppReleaseInfo) -> String {
    let size = release.asset.size > 0 ? ByteCountFormatter.string(fromByteCount: release.asset.size, countStyle: .file) : nil
    let parts = [release.asset.name, size].compactMap { $0 }
    return parts.joined(separator: " · ")
  }

  private static func progressText(received: Int64, total: Int64) -> String {
    let got = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
    guard total > 0 else { return got }
    let all = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    let pct = min(100, Int((Double(received) / Double(total)) * 100))
    return "\(got) / \(all)（\(pct)%）"
  }

  private static func timeText(_ date: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f.string(from: date)
  }
}

private struct UpdateReleaseNotesRow: View {
  let release: AppReleaseInfo
  @State private var contentHeight: CGFloat = 0

  private static let maxNotesHeight: CGFloat = 220

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("更新说明")
          .font(.subheadline.weight(.medium))
        Spacer()
        Link("在 GitHub 查看", destination: release.htmlURL)
          .font(.caption)
      }
      if !release.notes.isEmpty {
        ScrollView {
          MarkdownView(markdown: release.notes)
            .equatable()
            .padding(.trailing, 8)
            .background(
              GeometryReader { geo in
                Color.clear.preference(key: ReleaseNotesHeightKey.self, value: geo.size.height)
              }
            )
        }
        .onPreferenceChange(ReleaseNotesHeightKey.self) { height in
          if height > 0, abs(height - contentHeight) > 0.5 {
            contentHeight = height
          }
        }
        .frame(height: contentHeight > 0 ? min(contentHeight, Self.maxNotesHeight) : nil)
        .frame(maxHeight: Self.maxNotesHeight)
      }
    }
    .padding(.vertical, 2)
  }
}

/// 当前版本更新了什么：默认收起，点开才看；发现新版本时让位给新版本的说明。
/// 用按钮不用 DisclosureGroup：实测分组表单里它对辅助功能的按下（AXPress）没有反应
private struct WhatsNewRow: View {
  let notes: String
  @State private var expanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Button { expanded.toggle() } label: {
        HStack {
          Text("\(AppInfo.shortVersion) 更新了什么")
          Spacer()
          Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityValue(expanded ? "已展开" : "已收起")
      if expanded {
        MarkdownView(markdown: notes)
          .equatable()
        Link("在 GitHub 查看历史版本", destination: URL(string: "https://github.com/zlxamx/verso/releases")!)
          .font(.caption)
      }
    }
  }
}

private struct ReleaseNotesHeightKey: PreferenceKey {
  nonisolated static let defaultValue: CGFloat = 0
  nonisolated static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
    value = max(value, nextValue())
  }
}
