// 添加订阅源（系统表单）：粘贴网址 → 查找（自动发现，可能有多个候选）→ 名称、文件夹、总是抓取全文 → 添加。
// 逻辑参考 Mac 版 Views/Feeds/AddFeedSheet.swift。
import SwiftUI
import VersoModels

struct AddFeedSheet: View {
  let folders: [Folder]
  let onAdded: (Feed) -> Void
  @Environment(PhoneEnvironment.self) private var env
  @Environment(\.dismiss) private var dismiss
  @FocusState private var urlFocused: Bool

  @State private var url = ""
  @State private var searchedURL = ""
  @State private var searching = false
  @State private var adding = false
  @State private var error: VersoError?
  @State private var candidates: [DiscoverCandidate] = []
  @State private var selected = 0
  @State private var title = ""
  @State private var folderId: Int64?
  @State private var alwaysFullText = false

  private var trimmedURL: String { url.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var candidate: DiscoverCandidate? { candidates.indices.contains(selected) ? candidates[selected] : nil }
  private var stale: Bool { !candidates.isEmpty && trimmedURL != searchedURL }
  private var canAdd: Bool { !stale && !adding && candidate != nil && candidate?.alreadySubscribedFeedId == nil && !trimmedTitle.isEmpty }

  var body: some View {
    NavigationStack {
      Form {
        urlSection
        if let error, error.code != .validation { AddFeedErrorSection(error: error) }
        if !candidates.isEmpty { candidateSection.disabled(stale) }
      }
      .navigationTitle("添加订阅源")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          if adding { ProgressView() } else { Button("添加") { Task { await add() } }.disabled(!canAdd) }
        }
      }
      .onAppear { urlFocused = true }
      .onChange(of: selected) { _, _ in applyCandidate() }
      .interactiveDismissDisabled(adding)
    }
  }

  private var urlSection: some View {
    Section {
      HStack {
        TextField("网址", text: $url, prompt: Text(verbatim: "https://example.com/feed.xml"))
          .keyboardType(.URL)
          .textContentType(.URL)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .submitLabel(.search)
          .focused($urlFocused)
          .onSubmit { Task { await discover() } }
        if searching {
          ProgressView()
        } else {
          Button(stale ? "重新查找" : "查找") { Task { await discover() } }
            .disabled(trimmedURL.isEmpty)
        }
      }
    } footer: {
      if let error, error.code == .validation {
        Text(error.message).foregroundStyle(.red)
      } else if stale {
        Text("网址已修改，请重新查找后再添加。")
      } else {
        Text("填网站首页或 RSS 地址都可以。")
      }
    }
  }

  @ViewBuilder
  private var candidateSection: some View {
    Section(candidates.count > 1 ? "找到 \(candidates.count) 个订阅源" : "订阅源") {
      if candidates.count > 1 {
        Picker("选择", selection: $selected) {
          ForEach(candidates.indices, id: \.self) { i in
            Text(candidates[i].title.isEmpty ? candidates[i].feedUrl : candidates[i].title).tag(i)
          }
        }
        .pickerStyle(.inline)
        .labelsHidden()
      }
      if let c = candidate { AddFeedCandidateInfo(candidate: c) }
    }
    if candidate?.alreadySubscribedFeedId == nil {
      Section {
        TextField("名称", text: $title, prompt: Text("名称"))
        FeedsFolderPicker(folders: folders, folderId: $folderId)
        Toggle("总是抓取全文", isOn: $alwaysFullText)
      } footer: {
        if trimmedTitle.isEmpty {
          Text("订阅名称不能为空。").foregroundStyle(.red)
        } else if candidate?.summaryOnly == true {
          Text("这个源只提供摘要，已默认打开「总是抓取全文」。")
        }
      }
    }
  }

  private func discover() async {
    let input = trimmedURL
    guard !input.isEmpty, !searching, let kit = env.kit else { return }
    searching = true
    error = nil
    defer { searching = false }
    do throws(VersoError) {
      let found = try await kit.feeds.discover(input)
      guard input == trimmedURL else { return }
      candidates = found
      searchedURL = input
      selected = 0
      applyCandidate()
    } catch {
      guard input == trimmedURL else { return }
      candidates = []
      self.error = error
    }
  }

  private func applyCandidate() {
    guard let c = candidate else { return }
    title = c.title
    alwaysFullText = c.summaryOnly
  }

  private func add() async {
    guard canAdd, let c = candidate, let kit = env.kit else { return }
    adding = true
    error = nil
    defer { adding = false }
    do throws(VersoError) {
      let feed = try await kit.feeds.add(AddFeedInput(feedUrl: c.feedUrl, title: trimmedTitle, folderId: folderId, alwaysFullText: alwaysFullText))
      onAdded(feed)
      dismiss()
    } catch {
      self.error = error
    }
  }
}

private struct AddFeedCandidateInfo: View {
  let candidate: DiscoverCandidate

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(candidate.feedUrl).font(.footnote).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
      Text(meta).font(.footnote).foregroundStyle(.secondary)
      if candidate.alreadySubscribedFeedId != nil {
        Text("你已经订阅了这个源。").font(.footnote).foregroundStyle(.orange)
      }
    }
  }

  private var meta: String {
    var parts = ["\(candidate.itemCount) 篇文章"]
    if let t = candidate.lastUpdatedAt { parts.append("最近更新 \(FeedsTime.relative(t))") }
    return parts.joined(separator: " · ")
  }
}

private struct AddFeedErrorSection: View {
  let error: VersoError

  var body: some View {
    Section {
      if error.code == .feedNotFound {
        VStack(alignment: .leading, spacing: 4) {
          Text("没有在这个网址找到订阅源").fontWeight(.semibold)
          Text("请确认网址能在浏览器里打开，或者直接填 RSS 地址（通常以 /feed、/rss 或 .xml 结尾）。")
            .font(.footnote).foregroundStyle(.secondary)
        }
      } else {
        Text(error.message).foregroundStyle(.red)
      }
    }
  }
}

/// 文件夹选择（添加 / 编辑订阅源共用）
struct FeedsFolderPicker: View {
  let folders: [Folder]
  @Binding var folderId: Int64?

  var body: some View {
    Picker("文件夹", selection: $folderId) {
      Text("不放入文件夹").tag(Int64?.none)
      ForEach(folders) { f in Text(f.name).tag(Int64?.some(f.id)) }
    }
  }
}
