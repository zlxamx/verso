// 编辑订阅源面板，支持修改名称、文件夹、全文抓取配置及取消订阅（初稿出自 Gemini）

import Foundation
import SwiftUI
import VersoModels

struct EditFeedSheet: View {
  let feed: Feed
  let feeds: any FeedService
  let folderService: any FolderService
  let folders: [Folder]
  let onSaved: (Feed) -> Void
  let onRemoved: (Feed) -> Void

  @Environment(\.dismiss) private var dismiss

  @State private var title: String
  @State private var folderId: Int64?
  @State private var alwaysFullText: Bool

  @State private var isSaving = false
  @State private var isDeleting = false
  @State private var isConfirmingDelete = false
  @State private var actionError: String?

  init(
    feed: Feed,
    feeds: any FeedService,
    folderService: any FolderService,
    folders: [Folder],
    onSaved: @escaping (Feed) -> Void,
    onRemoved: @escaping (Feed) -> Void
  ) {
    self.feed = feed
    self.feeds = feeds
    self.folderService = folderService
    self.folders = folders
    self.onSaved = onSaved
    self.onRemoved = onRemoved
    self._title = State(initialValue: feed.title)
    self._folderId = State(initialValue: feed.folderId)
    self._alwaysFullText = State(initialValue: feed.alwaysFullText)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      headerBar
      Divider()
      contentArea
      Divider()
      footerBar
    }
    .frame(width: 560)
    .interactiveDismissDisabled(isBusy)
    .onChange(of: feed.id) { _, _ in
      resetFromFeed()
    }
  }

  private var isBusy: Bool {
    isSaving || isDeleting
  }

  private var trimmedTitle: String {
    title.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var isTitleEmpty: Bool {
    trimmedTitle.isEmpty
  }

  private var headerBar: some View {
    Text("编辑订阅")
      .font(.headline)
      .padding(.horizontal, 20)
      .padding(.vertical, 14)
  }

  private var contentArea: some View {
    VStack(alignment: .leading, spacing: 16) {
      feedSummaryCard
      if let lastError = feed.lastError {
        errorBanner(message: "上次刷新失败：\(lastError.message)")
      }
      primaryFieldsRow
      feedURLSection
      fullTextCard
      if isConfirmingDelete {
        deleteConfirmSection
      }
      if let actionError {
        errorBanner(message: actionError)
      }
    }
    .padding(20)
  }

  private var feedSummaryCard: some View {
    let displayTitle = isTitleEmpty ? feed.title : trimmedTitle
    return HStack(spacing: 12) {
      FeedIcon(
        title: displayTitle,
        iconURL: feed.iconUrl.flatMap(URL.init(string:)),
        size: 32
      )

      VStack(alignment: .leading, spacing: 3) {
        Text(displayTitle)
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.primary)
          .lineLimit(1)

        Text(feed.feedUrl)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .textSelection(.enabled)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(12)
    .background(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(.quaternary.opacity(0.4))
    )
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(.quaternary, lineWidth: 1)
    )
  }

  private var primaryFieldsRow: some View {
    HStack(alignment: .top, spacing: 12) {
      VStack(alignment: .leading, spacing: 6) {
        Text("名称")
          .font(.subheadline.weight(.medium))

        TextField("订阅源名称", text: $title)
          .textFieldStyle(.roundedBorder)
          .disabled(isBusy)
          .onSubmit {
            if !isBusy && !isTitleEmpty {
              Task { await performSave() }
            }
          }

        if isTitleEmpty {
          Text("名称不能为空")
            .font(.caption)
            .foregroundStyle(Color.red)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      VStack(alignment: .leading, spacing: 6) {
        Text("文件夹")
          .font(.subheadline.weight(.medium))

        FolderPicker(
          selection: $folderId,
          folders: folders,
          folderService: folderService,
          disabled: isBusy
        )
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var feedURLSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("订阅地址")
        .font(.subheadline.weight(.medium))

      Text(feed.feedUrl)
        .font(.system(.caption, design: .monospaced))
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(.quaternary.opacity(0.35))
        )
        .overlay(
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(.quaternary, lineWidth: 1)
        )
    }
  }

  private var fullTextCard: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 3) {
        Text("总是抓取全文")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.primary)

        Text("开启后，Verso 会从原网页抓取新文章的正文，方便完整阅读和翻译。")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .onTapGesture {
        if !isBusy {
          alwaysFullText.toggle()
        }
      }

      Toggle("总是抓取全文", isOn: $alwaysFullText)
        .toggleStyle(.switch)
        .labelsHidden()
        .disabled(isBusy)
    }
    .padding(12)
    .background(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(.quaternary.opacity(0.4))
    )
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(.quaternary, lineWidth: 1)
    )
  }

  private var deleteConfirmSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("确定要取消订阅「\(feed.title)」吗？")
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Color.red)

      Text("该源下的本地文章与译文缓存也会一并删除。")
        .font(.caption)
        .foregroundStyle(.secondary)

      HStack(spacing: 8) {
        Spacer()

        Button("保留") {
          isConfirmingDelete = false
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(isDeleting)

        Button {
          Task { await performDelete() }
        } label: {
          HStack(spacing: 6) {
            if isDeleting {
              ProgressView()
                .controlSize(.small)
            }
            Text(isDeleting ? "正在取消订阅…" : "取消订阅")
          }
        }
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .controlSize(.small)
        .disabled(isBusy)
      }
      .padding(.top, 4)
    }
    .padding(12)
    .background(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(Color.red.opacity(0.1))
    )
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(Color.red.opacity(0.25), lineWidth: 1)
    )
  }

  private func errorBanner(message: String) -> some View {
    Text(message)
      .font(.subheadline)
      .foregroundStyle(Color.red)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(12)
      .background(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(Color.red.opacity(0.1))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(Color.red.opacity(0.25), lineWidth: 1)
      )
  }

  private var footerBar: some View {
    HStack(spacing: 10) {
      Button {
        isConfirmingDelete = true
        actionError = nil
      } label: {
        Text("取消订阅…")
          .foregroundStyle(Color.red)
      }
      .buttonStyle(.plain)
      .disabled(isBusy || isConfirmingDelete)

      Spacer()

      Button("取消") {
        dismiss()
      }
      .keyboardShortcut(.cancelAction)
      .disabled(isBusy)

      Button {
        Task { await performSave() }
      } label: {
        HStack(spacing: 6) {
          if isSaving {
            ProgressView()
              .controlSize(.small)
          }
          Text(isSaving ? "保存中…" : "保存")
        }
      }
      .buttonStyle(.borderedProminent)
      .keyboardShortcut(.defaultAction)
      .disabled(isBusy || isTitleEmpty)
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 14)
  }

  private func resetFromFeed() {
    title = feed.title
    folderId = feed.folderId
    alwaysFullText = feed.alwaysFullText
    isSaving = false
    isDeleting = false
    isConfirmingDelete = false
    actionError = nil
  }

  private func performSave() async {
    guard !isBusy else { return }
    let nextTitle = trimmedTitle
    guard !nextTitle.isEmpty else { return }

    let titlePatch: String? = (nextTitle != feed.title) ? nextTitle : nil
    let folderPatch: Int64?? = (folderId != feed.folderId) ? .some(folderId) : .none
    let fullTextPatch: Bool? = (alwaysFullText != feed.alwaysFullText) ? alwaysFullText : nil

    if titlePatch == nil && folderPatch == nil && fullTextPatch == nil {
      dismiss()
      return
    }

    isSaving = true
    actionError = nil
    let patch = FeedPatch(
      title: titlePatch,
      folderId: folderPatch,
      alwaysFullText: fullTextPatch
    )

    do {
      let updated = try await feeds.update(feed.id, patch)
      isSaving = false
      onSaved(updated)
    } catch {
      actionError = error.message
      isSaving = false
    }
  }

  private func performDelete() async {
    guard !isBusy else { return }
    isDeleting = true
    actionError = nil

    do {
      try await feeds.remove(feed.id)
      isDeleting = false
      onRemoved(feed)
    } catch {
      actionError = error.message
      isDeleting = false
    }
  }
}
