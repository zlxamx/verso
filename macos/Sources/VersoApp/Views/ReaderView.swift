import SwiftUI

struct ReaderView: View {
  let store: ReaderStore
  @Binding var showSettings: Bool

  var body: some View {
    VStack(spacing: 0) {
      if let banner = store.banner { BannerView(text: banner) }
      ReaderWebView(bridge: store.bridge)
      MetricsBar(store: store)
    }
    .toolbar { ReaderToolbar(store: store, showSettings: $showSettings) }
  }
}

struct ReaderToolbar: ToolbarContent {
  let store: ReaderStore
  @Binding var showSettings: Bool

  var body: some ToolbarContent {
    ToolbarItem {
      Picker("模式", selection: Binding(get: { store.mode }, set: { m in Task { await store.setMode(m) } })) {
        ForEach(ReadMode.allCases) { Text($0.label).tag($0) }
      }
      .pickerStyle(.segmented)
      .help("对照 / 只看译文 / 只看原文")
    }
    ToolbarItem {
      Button(store.running ? "停止" : "翻译") { store.running ? store.stop() : store.translate() }
        .disabled(store.article == nil)
        .help(store.running ? "停止翻译，已译段落保留" : "流式翻译这篇文章")
    }
    ToolbarItem {
      Button("抓全文") { Task { await store.fetchFullText() } }.disabled(store.article?.url == nil).help("用 Readability 抓取原文网页正文")
    }
    ToolbarItem {
      Button("导出 PDF") { Task { await store.exportPDF() } }.disabled(store.article == nil).help("导出浅色 PDF")
    }
    ToolbarItem {
      Button("设置") { showSettings = true }.help("API Key 与输入法测试")
    }
  }
}

struct BannerView: View {
  let text: String
  var body: some View {
    Text(text)
      .font(.callout)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(10)
      .background(Color.accentColor.opacity(0.12))
  }
}

struct MetricsBar: View {
  let store: ReaderStore
  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      if !store.status.isEmpty { Text(store.status).font(.caption.weight(.medium)) }
      ForEach(Array(store.metrics.suffix(4).enumerated()), id: \.offset) { Text($0.element).font(.caption) }
    }
    .foregroundStyle(.secondary)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .background(.bar)
    .textSelection(.enabled)
  }
}
