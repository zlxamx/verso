// 通用设置视图，管理侧栏显示偏好与 OPML 订阅导入导出（初稿出自 Gemini）

import SwiftUI
import VersoModels

struct GeneralSettingsView: View {
    let settings: VersoModels.Settings
    let update: (@escaping @Sendable (inout VersoModels.Settings) -> Void) -> Void
    let onImportOPML: () -> Void
    let onExportOPML: () -> Void
    let importing: Bool

    var body: some View {
        Form {
            sidebarSection
            subscriptionsSection
        }
        .formStyle(.grouped)
    }

    private var sidebarSection: some View {
        Section("侧栏") {
            Toggle(
                isOn: Binding(
                    get: { settings.sidebarShowUnreadCount },
                    set: { v in update { $0.sidebarShowUnreadCount = v } }
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("侧栏显示未读数")
                    Text("关闭后只用小圆点提示有未读。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(
                isOn: Binding(
                    get: { settings.hideReadFeeds },
                    set: { v in update { $0.hideReadFeeds = v } }
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("隐藏已读的订阅源")
                    Text("只在「只看未读」打开时生效。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var subscriptionsSection: some View {
        Section("订阅") {
            LabeledContent {
                HStack(spacing: 8) {
                    importButton
                    Button("导出 OPML…", action: onExportOPML)
                }
            } label: {
                Text("从其他阅读器迁移订阅，或备份当前订阅。")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var importButton: some View {
        Button(action: onImportOPML) {
            HStack(spacing: 6) {
                if importing {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(importing ? "正在导入…" : "导入 OPML…")
            }
        }
        .disabled(importing)
    }
}
