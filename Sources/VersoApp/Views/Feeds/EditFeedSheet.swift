// 编辑订阅源面板，支持修改名称、文件夹、全文抓取配置及取消订阅（初稿出自 Gemini）

import Foundation
import SwiftUI
import VersoModels

struct EditFeedSheet: View {
  let feed: Feed
  let feeds: any FeedService
  let folderService: any FolderService
  let folders: [Folder]
  var onRefresh: (() -> Void)? = nil
  let onSaved: (Feed) -> Void
  let onRemoved: (Feed) -> Void

  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme

  @State private var title: String
  @State private var feedUrl: String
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
    onRefresh: (() -> Void)? = nil,
    onSaved: @escaping (Feed) -> Void,
    onRemoved: @escaping (Feed) -> Void
  ) {
    self.feed = feed
    self.feeds = feeds
    self.folderService = folderService
    self.folders = folders
    self.onRefresh = onRefresh
    self.onSaved = onSaved
    self.onRemoved = onRemoved
    self._title = State(initialValue: feed.title)
    self._feedUrl = State(initialValue: feed.feedUrl)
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

  private var trimmedFeedUrl: String {
    feedUrl.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var isFeedUrlChanged: Bool {
    trimmedFeedUrl != feed.feedUrl
  }

  private var canSave: Bool {
    !isBusy && !isTitleEmpty && !trimmedFeedUrl.isEmpty
  }

  private var headerBar: some View {
    Text("编辑订阅")
      .font(.headline)
      .padding(.horizontal, 20)
      .padding(.vertical, 14)
  }

  private var contentArea: some View {
    VStack(alignment: .leading, spacing: 16) {
      if let lastError = feed.lastError {
        lastErrorBanner(message: lastError.message)
      }
      feedSummaryCard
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

  private func lastErrorBanner(message: String) -> some View {
    let isDark = scheme == .dark
    return HStack(alignment: .center, spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text("最近一次刷新失败")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(VersoPalette.ink(isDark))
        Text(message)
          .font(.system(size: 12))
          .foregroundStyle(VersoPalette.danger(isDark))
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      if let onRefresh {
        Button {
          onRefresh()
          dismiss()
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "arrow.clockwise").font(.system(size: 11))
            Text("立即刷新")
          }
        }
        .buttonStyle(.verso(.secondary, size: .sm))
        .disabled(isBusy)
      }
    }
    .padding(12)
    .background(VersoPalette.dangerSoft(isDark), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
  }

  private var feedSummaryCard: some View {
    let displayTitle = isTitleEmpty ? feed.title : trimmedTitle
    let updatedText = feed.lastFetchedAt.map { "上次更新：\(TimeText.relative($0))" } ?? "尚未抓取"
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

        Text(updatedText)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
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

      TextField("订阅地址", text: $feedUrl)
        .textFieldStyle(.roundedBorder)
        .font(.system(.caption, design: .monospaced))
        .disabled(isBusy)
        .onSubmit {
          if canSave {
            Task { await performSave() }
          }
        }

      if isFeedUrlChanged {
        Text("保存时会先抓一次新地址，抓不到就不改。链接相同的文章不会重复，已读、星标和划线都保留。")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
  }

  private var fullTextCard: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 3) {
        Text("总是抓取全文")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.primary)

        Text("打开摘要文章时 Verso 会自动尝试抓取全文。开启此项后，该源下所有文章（含已入库文章）都将优先从原网页抓取全文。")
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
        .buttonStyle(.verso(.secondary, size: .sm))
        .disabled(isDeleting)

        Button {
          Task { await performDelete() }
        } label: {
          HStack(spacing: 6) {
            if isDeleting {
              ProgressView()
                .controlSize(.small)
                .scaleEffect(0.75)
            }
            Text(isDeleting ? "正在取消订阅…" : "取消订阅")
          }
        }
        .buttonStyle(.verso(.danger, size: .sm))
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
      Button("取消订阅") {
        isConfirmingDelete = true
        actionError = nil
      }
      .buttonStyle(.verso(.dangerSoft, size: .md))
      .disabled(isBusy || isConfirmingDelete)

      Spacer()

      Button("取消") {
        dismiss()
      }
      .buttonStyle(.verso(.secondary, size: .md))
      .keyboardShortcut(.cancelAction)
      .disabled(isBusy)

      Button {
        Task { await performSave() }
      } label: {
        HStack(spacing: 6) {
          if isSaving {
            ProgressView()
              .controlSize(.small)
              .scaleEffect(0.75)
          }
          Text(isSaving ? "保存中…" : "保存")
        }
      }
      .buttonStyle(.verso(.primary, size: .md))
      .keyboardShortcut(.defaultAction)
      .disabled(!canSave)
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 14)
  }

  private func resetFromFeed() {
    title = feed.title
    feedUrl = feed.feedUrl
    folderId = feed.folderId
    alwaysFullText = feed.alwaysFullText
    isSaving = false
    isDeleting = false
    isConfirmingDelete = false
    actionError = nil
  }

  private func performSave() async {
    guard canSave else { return }
    let nextTitle = trimmedTitle

    let titlePatch: String? = (nextTitle != feed.title) ? nextTitle : nil
    let folderPatch: Int64?? = (folderId != feed.folderId) ? .some(folderId) : .none
    let fullTextPatch: Bool? = (alwaysFullText != feed.alwaysFullText) ? alwaysFullText : nil

    let urlPatch: String? = isFeedUrlChanged ? trimmedFeedUrl : nil

    if titlePatch == nil && folderPatch == nil && fullTextPatch == nil && urlPatch == nil {
      dismiss()
      return
    }

    isSaving = true
    actionError = nil
    let patch = FeedPatch(
      title: titlePatch,
      folderId: folderPatch,
      alwaysFullText: fullTextPatch,
      feedUrl: urlPatch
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
