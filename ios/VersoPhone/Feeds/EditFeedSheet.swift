// 编辑订阅源（系统表单）：名称、文件夹、总是抓取全文；显示订阅地址、上次更新与错误；底部取消订阅。
// 逻辑参考 Mac 版 Views/Feeds/EditFeedSheet.swift。
import SwiftUI
import VersoModels

struct EditFeedSheet: View {
  let feed: Feed
  let folders: [Folder]
  /// 点「取消订阅」：关掉表单后由订阅源页弹确认
  let onUnsubscribe: () -> Void
  @Environment(PhoneEnvironment.self) private var env
  @Environment(\.dismiss) private var dismiss

  @State private var title: String
  @State private var folderId: Int64?
  @State private var alwaysFullText: Bool
  @State private var saving = false
  @State private var error: String?

  init(feed: Feed, folders: [Folder], onUnsubscribe: @escaping () -> Void) {
    self.feed = feed
    self.folders = folders
    self.onUnsubscribe = onUnsubscribe
    _title = State(initialValue: feed.title)
    _folderId = State(initialValue: feed.folderId)
    _alwaysFullText = State(initialValue: feed.alwaysFullText)
  }

  private var trimmed: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("名称", text: $title, prompt: Text("名称"))
          FeedsFolderPicker(folders: folders, folderId: $folderId)
          Toggle("总是抓取全文", isOn: $alwaysFullText)
        } footer: {
          if trimmed.isEmpty { Text("订阅名称不能为空。").foregroundStyle(.red) } else if let error { Text(error).foregroundStyle(.red) }
        }
        EditFeedInfoSection(feed: feed)
        Section {
          Button("取消订阅", role: .destructive) {
            dismiss()
            onUnsubscribe()
          }
        }
      }
      .navigationTitle("编辑订阅源")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("保存") { Task { await save() } }.disabled(trimmed.isEmpty || saving)
        }
      }
      .interactiveDismissDisabled(saving)
    }
  }

  private func save() async {
    guard let kit = env.kit else { return }
    saving = true
    defer { saving = false }
    do throws(VersoError) {
      _ = try await kit.feeds.update(feed.id, FeedPatch(title: trimmed, folderId: .some(folderId), alwaysFullText: alwaysFullText))
      dismiss()
    } catch {
      self.error = error.message
    }
  }
}

private struct EditFeedInfoSection: View {
  let feed: Feed

  var body: some View {
    Section("订阅信息") {
      LabeledContent("订阅地址") {
        Text(feed.feedUrl).lineLimit(2).textSelection(.enabled)
      }
      LabeledContent("上次更新", value: feed.lastFetchedAt.map { FeedsTime.relative($0) } ?? "尚未抓取")
      if let e = feed.lastError {
        Text(FeedsMapper.errorText(e)).font(.footnote).foregroundStyle(.red)
      }
    }
  }
}
