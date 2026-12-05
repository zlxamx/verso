// 正文栏：单例 WKWebView（ReaderBridge 持有，视图重建不重新加载页面）+ 工具栏。
// 没选文章时盖一层占位；换文章时旧文章留着直到新文章上屏，不白屏。翻译的横幅、按钮、进度条、确认框在 TranslationControls.swift。

import SwiftUI
import VersoModels
import WebKit

struct ReaderColumn: View {
  let app: AppStore
  private var reader: ReaderStore { app.reader }

  var body: some View {
    VStack(spacing: 0) {
      if let banner = reader.banner, reader.article != nil {
        TranslationBanner(reader: reader, error: banner)
        Divider()
      }
      if let audio = reader.audioURL {
        OpenAudioBar(url: audio)
        Divider()
      }
      ZStack(alignment: .top) {
        if reader.bridgeCreated {
          ReaderWebView(bridge: reader.bridge)
            .opacity(reader.article == nil ? 0 : 1)
            .accessibilityLabel("正文")
        }
        placeholder
        TranslationProgressBar(reader: reader)
      }
    }
    // S5-06：正文栏工具栏（7 个按钮，建和排版要占第一帧上百毫秒）等列表上屏、WKWebView 建好后再放出
    .toolbar { if reader.bridgeCreated { ReaderToolbar(app: app) } }
    .modifier(TranslationDialogs(reader: reader))
  }

  @ViewBuilder private var placeholder: some View {
    if reader.article == nil {
      if let error = reader.error {
        PlaceholderView(systemImage: "exclamationmark.triangle", text: error)
      } else if reader.loadingId != nil {
        ProgressView().controlSize(.small)
      } else {
        PlaceholderView(systemImage: "book", text: "选择一篇文章开始阅读")
      }
    }
  }
}

/// 带音频的文章：用系统默认播放器打开音频（播客播放推迟，用户决定 2026-12）
private struct OpenAudioBar: View {
  let url: URL

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "waveform").foregroundStyle(.secondary).accessibilityHidden(true)
      Text("这篇文章带有音频").foregroundStyle(.secondary)
      Spacer()
      Button("用默认播放器打开音频") { NSWorkspace.shared.open(url) }
        .help(url.absoluteString)
    }
    .font(.callout)
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
  }
}

/// 把单例 WKWebView 放进 SwiftUI
struct ReaderWebView: NSViewRepresentable {
  let bridge: ReaderBridge
  func makeNSView(context: Context) -> WKWebView { bridge.webView }
  func updateNSView(_ nsView: WKWebView, context: Context) {}
}

private struct ReaderToolbar: ToolbarContent {
  let app: AppStore
  private var reader: ReaderStore { app.reader }

  var body: some ToolbarContent {
    // 没打开文章时也放出（禁用的）按钮，工具栏布局不跳动
    ToolbarItem(placement: .primaryAction) {
      TranslationToolbarItems(reader: reader, showTokenEstimate: app.settings.showTokenEstimate)
    }
    ToolbarItemGroup(placement: .primaryAction) {
      let a = reader.article
      Button { if let a { app.list.toggleRead(a.id) } } label: {
        Label(a?.item.isRead == false ? "标为已读" : "标为未读", systemImage: a?.item.isRead == false ? "circle.inset.filled" : "circle")
      }
      .help(a?.item.isRead == false ? "标为已读（M）" : "标为未读（M）")
      .disabled(a == nil)
      Button { if let a { app.list.toggleStar(a.id) } } label: {
        Label(a?.item.isStarred == true ? "取消星标" : "添加星标", systemImage: a?.item.isStarred == true ? "star.fill" : "star")
      }
      .help(a?.item.isStarred == true ? "取消星标（S）" : "添加星标（S）")
      .disabled(a == nil)
      fullTextButton(a)
      Button { app.openExternal(a?.url) } label: { Label("在浏览器中打开", systemImage: "safari") }
        .help("在浏览器中打开（V）").disabled(a?.url == nil)
      Button { if let a { app.copyArticleLink(a.id) } } label: { Label("复制链接", systemImage: "link") }
        .help("复制链接").disabled(a?.url == nil)
      moreMenu(a)
    }
  }

  @ViewBuilder private func fullTextButton(_ a: Article?) -> some View {
    let label = a?.isFullText == true ? "重新抓取全文" : "抓取全文"
    Button { reader.fetchFullText() } label: {
      if reader.fetchingFullText { ProgressView().controlSize(.small) } else { Label(label, systemImage: "doc.text") }
    }
    .help(label).accessibilityLabel(label)
    .disabled(a?.url == nil || reader.fetchingFullText)
  }

  private func moreMenu(_ a: Article?) -> some View {
    Menu {
      TranslationMenuItems(reader: reader, showTokenEstimate: app.settings.showTokenEstimate)
      if let a, !ArticleListStore.isUntitled(a.item.title) {
        Button("复制标题") { app.copy(a.item.title, done: "已复制标题") }
      }
      Button(reader.fetchingFullText ? "正在抓取全文…" : (a?.isFullText == true ? "重新抓取全文" : "抓取全文")) { reader.fetchFullText() }
        .disabled(a?.url == nil || reader.fetchingFullText)
      Button("导出 PDF…") { app.exportPDF() }.disabled(app.exportingPDF)
      Divider()
      if let feed = reader.feed {
        Button("查看「\(feed.title)」全部文章") { app.select(.feed(feed.id)) }
        Button("编辑订阅…") { app.editingFeed = feed }
      }
    } label: {
      Label("更多操作", systemImage: "ellipsis.circle")
    }
    .help("更多操作")
    .disabled(a == nil)
  }
}
