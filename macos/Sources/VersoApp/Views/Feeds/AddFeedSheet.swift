// 添加订阅源面板，支持网址自动发现、多候选源选择与全文抓取配置（初稿出自 Gemini）

import Foundation
import SwiftUI
import VersoModels

struct AddFeedSheet: View {
  let feeds: any FeedService
  let folderService: any FolderService
  let folders: [Folder]
  let onAdded: (Feed) -> Void
  let onShowExisting: (Int64) -> Void

  private enum Phase {
    case empty
    case searching
    case found
    case stale
    case error
  }

  @Environment(\.dismiss) private var dismiss
  @FocusState private var isURLFocused: Bool

  @State private var url = ""
  @State private var phase: Phase = .empty
  @State private var discoverError: VersoError?
  @State private var candidates: [DiscoverCandidate] = []
  @State private var selectedIndex = 0

  @State private var title = ""
  @State private var folderId: Int64?
  @State private var alwaysFullText = false

  @State private var adding = false
  @State private var addError: String?
  @State private var discoverSeq = 0
  @State private var lastAutoURL = ""

  init(
    feeds: any FeedService,
    folderService: any FolderService,
    folders: [Folder],
    onAdded: @escaping (Feed) -> Void,
    onShowExisting: @escaping (Int64) -> Void
  ) {
    self.feeds = feeds
    self.folderService = folderService
    self.folders = folders
    self.onAdded = onAdded
    self.onShowExisting = onShowExisting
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
    .interactiveDismissDisabled(adding)
    .onAppear {
      isURLFocused = true
    }
    .onChange(of: url) { _, _ in
      handleURLChanged()
    }
    .task(id: url) {
      await scheduleAutoDiscoverIfNeeded()
    }
  }

  private var selectedCandidate: DiscoverCandidate? {
    guard candidates.indices.contains(selectedIndex) else { return nil }
    return candidates[selectedIndex]
  }

  private var isFound: Bool { phase == .found }
  private var isStale: Bool { phase == .stale }
  private var isSearching: Bool { phase == .searching }

  private var isAlreadySubscribed: Bool {
    selectedCandidate?.alreadySubscribedFeedId != nil
  }

  private var canViewExisting: Bool {
    isFound && isAlreadySubscribed
  }

  private var canAdd: Bool {
    isFound && selectedCandidate != nil && !isAlreadySubscribed
  }

  private var headerBar: some View {
    Text("添加订阅")
      .font(.headline)
      .padding(.horizontal, 20)
      .padding(.vertical, 14)
  }

  private var contentArea: some View {
    VStack(alignment: .leading, spacing: 16) {
      urlInputSection
      discoverErrorSection
      if (isFound || isStale), let candidate = selectedCandidate {
        resultSection(for: candidate)
      }
      if let addError {
        errorBanner(message: addError)
      }
    }
    .padding(20)
  }

  private var urlInputSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("网址")
        .font(.subheadline.weight(.medium))

      HStack(spacing: 8) {
        TextField("例如 https://www.theverge.com", text: $url)
          .textFieldStyle(.roundedBorder)
          .focused($isURLFocused)
          .disabled(adding)
          .onSubmit {
            handleURLSubmit()
          }

        discoverButton
      }

      if phase == .error, let error = discoverError, error.code == .validation {
        Text(error.message)
          .font(.caption)
          .foregroundStyle(Color.red)
      }

      Text("填网站首页或 RSS 地址都可以，粘贴后会自动查找订阅源；找到后按回车即可添加。")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
  }

  @ViewBuilder
  private var discoverButton: some View {
    let disabled = isSearching || adding || trimmedURL.isEmpty
    let label = HStack(spacing: 6) {
      if isSearching {
        ProgressView()
          .controlSize(.small)
      }
      Text(isStale ? "重新查找" : "查找")
    }

    if isFound {
      Button {
        Task { await performDiscover() }
      } label: {
        label
      }
      .buttonStyle(.bordered)
      .disabled(disabled)
    } else {
      Button {
        Task { await performDiscover() }
      } label: {
        label
      }
      .buttonStyle(.borderedProminent)
      .disabled(disabled)
    }
  }

  @ViewBuilder
  private var discoverErrorSection: some View {
    if phase == .error, let error = discoverError {
      switch error.code {
      case .validation:
        EmptyView()
      case .feedNotFound:
        VStack(alignment: .leading, spacing: 4) {
          Text("没有在这个网址找到订阅源")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
          Text("请确认网址能在浏览器里打开，或者直接填 RSS 地址（通常以 /feed、/rss 或 .xml 结尾）。")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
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
      default:
        errorBanner(message: error.message)
      }
    }
  }

  private func resultSection(for candidate: DiscoverCandidate) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      if isStale {
        Text("网址已修改，请重新查找后再添加。")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      VStack(alignment: .leading, spacing: 14) {
        candidatesView(selected: candidate)
        if !isAlreadySubscribed {
          subscriptionFieldsSection(for: candidate)
        }
      }
      .opacity(isStale ? 0.5 : 1)
      .disabled(isStale || adding)
    }
  }

  @ViewBuilder
  private func candidatesView(selected: DiscoverCandidate) -> some View {
    if candidates.count == 1 {
      DiscoverCandidateRow(
        candidate: selected,
        metaText: Self.formatCandidateMeta(selected),
        isSelected: false,
        showsRadio: false
      )
      .equatable()
    } else {
      VStack(alignment: .leading, spacing: 8) {
        Text("找到 \(candidates.count) 个订阅源，请选择一个")
          .font(.subheadline.weight(.semibold))

        ViewThatFits(in: .vertical) {
          candidateListStack
          ScrollView {
            candidateListStack
          }
        }
        .frame(maxHeight: 190)
      }
    }
  }

  private var candidateListStack: some View {
    VStack(spacing: 8) {
      ForEach(Array(candidates.enumerated()), id: \.element.feedUrl) { index, item in
        Button {
          selectCandidate(at: index)
        } label: {
          DiscoverCandidateRow(
            candidate: item,
            metaText: Self.formatCandidateMeta(item),
            isSelected: index == selectedIndex,
            showsRadio: true
          )
          .equatable()
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(index == selectedIndex ? .isSelected : [])
      }
    }
  }

  private func subscriptionFieldsSection(for candidate: DiscoverCandidate) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .top, spacing: 12) {
        VStack(alignment: .leading, spacing: 6) {
          Text("名称")
            .font(.subheadline.weight(.medium))
          TextField("订阅源名称", text: $title)
            .textFieldStyle(.roundedBorder)
            .onSubmit {
              if canAdd {
                Task { await performAdd() }
              }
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
            disabled: isStale || adding
          )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }

      fullTextToggleCard(summaryOnly: candidate.summaryOnly)
    }
  }

  private func fullTextToggleCard(summaryOnly: Bool) -> some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 3) {
        Text("总是抓取全文")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.primary)
        Text(
          summaryOnly
            ? "这个源只提供简短摘要。开启后，Verso 会从原网页抓取正文，方便完整阅读和翻译。"
            : "开启后，Verso 会从原网页抓取正文，方便完整阅读和翻译。以后也可以在订阅设置里修改。"
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .onTapGesture {
        if !isStale && !adding {
          alwaysFullText.toggle()
        }
      }

      Toggle("总是抓取全文", isOn: $alwaysFullText)
        .toggleStyle(.switch)
        .labelsHidden()
    }
    .padding(12)
    .background {
      if summaryOnly {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(.tint.opacity(0.12))
      } else {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(.quaternary.opacity(0.4))
      }
    }
    .overlay {
      if !summaryOnly {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(.quaternary, lineWidth: 1)
      }
    }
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
      Spacer()

      Button("取消") {
        dismiss()
      }
      .keyboardShortcut(.cancelAction)
      .disabled(adding)

      if canViewExisting, let existingId = selectedCandidate?.alreadySubscribedFeedId {
        Button("查看") {
          onShowExisting(existingId)
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
      } else {
        Button {
          Task { await performAdd() }
        } label: {
          HStack(spacing: 6) {
            if adding {
              ProgressView()
                .controlSize(.small)
            }
            Text(adding ? "正在添加…" : "添加订阅")
          }
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
        .disabled(!canAdd || adding)
      }
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 14)
  }

  private var trimmedURL: String {
    url.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func applyCandidate(_ candidate: DiscoverCandidate) {
    title = candidate.title
    alwaysFullText = candidate.summaryOnly
    addError = nil
  }

  private func selectCandidate(at index: Int) {
    guard candidates.indices.contains(index) else { return }
    selectedIndex = index
    applyCandidate(candidates[index])
  }

  private func handleURLChanged() {
    addError = nil

    if isSearching {
      discoverSeq += 1
      phase = candidates.isEmpty ? .empty : .stale
      return
    }

    switch phase {
    case .found, .stale:
      phase = .stale
    case .error:
      discoverError = nil
      phase = .empty
    case .empty, .searching:
      break
    }
  }

  private func handleURLSubmit() {
    if canAdd {
      Task { await performAdd() }
    } else {
      Task { await performDiscover() }
    }
  }

  private func scheduleAutoDiscoverIfNeeded() async {
    let current = trimmedURL
    guard Self.looksLikeURL(current), current != lastAutoURL else { return }

    try? await Task.sleep(for: .milliseconds(700))
    guard !Task.isCancelled else { return }
    guard trimmedURL == current, current != lastAutoURL else { return }

    lastAutoURL = current
    guard !isSearching, !isFound, !adding else { return }
    await performDiscover()
  }

  private func performDiscover() async {
    let target = trimmedURL
    guard !target.isEmpty, !isSearching, !adding else { return }

    discoverSeq += 1
    let seq = discoverSeq
    phase = .searching
    discoverError = nil
    addError = nil

    do {
      let result = try await feeds.discover(target)
      guard seq == discoverSeq else { return }

      guard let first = result.first else {
        candidates = []
        selectedIndex = 0
        discoverError = VersoError(.feedNotFound, "没有在这个网址找到订阅源")
        phase = .error
        return
      }

      candidates = result
      selectedIndex = 0
      applyCandidate(first)
      phase = .found
    } catch {
      guard seq == discoverSeq else { return }
      candidates = []
      selectedIndex = 0
      discoverError = error
      phase = .error
    }
  }

  private func performAdd() async {
    guard canAdd, let candidate = selectedCandidate, !adding else { return }
    adding = true
    addError = nil

    let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let input = AddFeedInput(
      feedUrl: candidate.feedUrl,
      title: trimmedTitle.isEmpty ? candidate.title : trimmedTitle,
      folderId: folderId,
      alwaysFullText: alwaysFullText
    )

    do {
      let added = try await feeds.add(input)
      adding = false
      onAdded(added)
    } catch {
      if error.code == .duplicate {
        addError = "你已经订阅了这个源。"
      } else {
        addError = error.message
      }
      adding = false
    }
  }

  private static func looksLikeURL(_ text: String) -> Bool {
    text.range(
      of: #"^(https?://)?[^\s/.]+\.[^\s/.]{2,}"#,
      options: [.regularExpression, .caseInsensitive]
    ) != nil
  }

  private static func formatCandidateMeta(_ candidate: DiscoverCandidate) -> String {
    var parts = [candidate.feedUrl, "\(candidate.itemCount) 篇文章"]
    if let lastUpdatedAt = candidate.lastUpdatedAt {
      parts.append("\(formatRelativeTime(lastUpdatedAt))更新")
    }
    return parts.joined(separator: " · ")
  }

  private static func formatRelativeTime(_ epochMillis: EpochMillis) -> String {
    let date = Date(timeIntervalSince1970: TimeInterval(epochMillis) / 1000.0)
    let seconds = Date.now.timeIntervalSince(date)

    if seconds < 60 {
      return "刚刚"
    }
    let minutes = Int(seconds / 60)
    if minutes < 60 {
      return "\(minutes) 分钟前"
    }
    let hours = Int(seconds / 3600)
    if hours < 24 {
      return "\(hours) 小时前"
    }
    let days = seconds / 86400.0
    let wholeDays = Int(days)
    if wholeDays < 7 {
      return "\(wholeDays) 天前"
    }
    if days < 28 {
      let weeks = max(1, Int((days / 7.0).rounded()))
      return "\(weeks) 周前"
    }

    let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
    let year = components.year ?? 1970
    let month = components.month ?? 1
    let day = components.day ?? 1
    return "\(year) 年 \(month) 月 \(day) 日"
  }
}

private struct DiscoverCandidateRow: View, Equatable {
  let candidate: DiscoverCandidate
  let metaText: String
  let isSelected: Bool
  let showsRadio: Bool

  var body: some View {
    HStack(spacing: 12) {
      if showsRadio {
        Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
          .font(.system(size: 15))
          .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
      }

      FeedIcon(
        title: candidate.title,
        iconURL: candidate.iconUrl.flatMap(URL.init(string:)),
        size: 32
      )

      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 8) {
          Text(candidate.title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)

          if candidate.alreadySubscribedFeedId != nil {
            subscribedBadge
          }
        }

        Text(metaText)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .background {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(isSelected ? AnyShapeStyle(.tint.opacity(0.1)) : AnyShapeStyle(.quaternary.opacity(0.4)))
    }
    .overlay {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), lineWidth: 1)
    }
    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
  }

  private var subscribedBadge: some View {
    Text("你已经订阅了这个源")
      .font(.caption2.weight(.medium))
      .foregroundStyle(.tint)
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(
        RoundedRectangle(cornerRadius: 5, style: .continuous)
          .fill(.tint.opacity(0.12))
      )
  }
}
