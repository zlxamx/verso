// 正文栏（路线 A）：52pt 无边框扁平顶栏（滚动吸顶标题 + 阅读进度百分比 + 软胶囊翻译入口 + 透明图标按钮 + 2pt 极细进度线）
// + 单例 WKWebView（ReaderBridge 持有，视图重建不重新加载页面）。

import SwiftUI
import VersoModels
import WebKit

struct ReaderColumn: View {
  let app: AppStore
  @Environment(\.colorScheme) private var scheme

  private var reader: ReaderStore { app.reader }
  private var isDark: Bool { scheme == .dark }

  var body: some View {
    HStack(spacing: 0) {
      VStack(spacing: 0) {
        // 专注时顶栏和横幅浮在正文上（FocusChrome）；正文的位置在视图树里不变，WKWebView 不重建
        if !app.focus.isActive { top }
        ZStack {
          VersoPalette.bg(isDark)
          if reader.bridgeCreated {
            ReaderWebView(bridge: reader.bridge)
              .opacity(reader.article == nil ? 0 : 1)
              .accessibilityLabel("正文")
          }
          placeholder
          if reader.article != nil { ReaderNotesOverlay(app: app) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(FindBarOverlay(find: reader.find, focus: app.focus))
      }
      .modifier(FocusChrome(app: app))
      // 「本文笔记」抽屉（N3-01）：与正文栏并排，自带 52pt 顶栏
      if app.articleNotes.isOpen && reader.article != nil {
        Rectangle().fill(VersoPalette.line(isDark)).frame(width: 1)
        ArticleNotesDrawer(app: app)
      }
    }
    .background(VersoPalette.bg(isDark))
    .modifier(TranslationDialogs(reader: reader))
  }

  @ViewBuilder private var top: some View {
    headerBar
    if let banner = reader.banner, reader.article != nil {
      TranslationBanner(reader: reader, error: banner)
      Rectangle().fill(VersoPalette.line(isDark)).frame(height: 1)
    }
  }

  private var headerBar: some View {
    HStack(spacing: 12) {
      stickyTitle
      if let a = reader.article {
        ReaderToolbarItems(app: app, article: a)
      }
    }
    .padding(.leading, 22)
    .padding(.trailing, 14)
    .frame(height: 52)
    .background(WindowDragArea())
    .overlay(alignment: .bottom) {
      ZStack(alignment: .bottom) {
        Rectangle()
          .fill(reader.article != nil && reader.headerSticky ? VersoPalette.line(isDark).opacity(0.75) : .clear)
          .frame(height: 1)
        TranslationProgressBar(reader: reader)
      }
    }
  }

  private var stickyTitle: some View {
    let show = reader.article != nil && reader.headerSticky && !reader.displayTitle.isEmpty
    return ReaderTitleLabel(reader: reader)
      .opacity(show ? 1 : 0)
      .offset(y: show ? 0 : 4)
      .animation(app.settings.reduceMotion ? nil : .easeOut(duration: 0.18), value: show)
      .allowsHitTesting(false)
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

/// 来源图标 · 标题 · 百分比（顶栏吸顶时、专注的工具栏里）
struct ReaderTitleLabel: View {
  let reader: ReaderStore
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let isDark = scheme == .dark
    HStack(spacing: 8) {
      if let feed = reader.feed {
        FeedIcon(title: feed.title, iconURL: feed.iconUrl.flatMap(URL.init(string:)), size: 16)
      }
      Text(reader.displayTitle)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(VersoPalette.ink(isDark))
        .lineLimit(1)
        .truncationMode(.tail)
      Text("\(reader.scrollPercent)%")
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(VersoPalette.faint(isDark))
        .fixedSize()
    }
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
  }
}

/// 正文工具栏右边的按钮：平时的顶栏和专注的工具栏共用
struct ReaderToolbarItems: View {
  let app: AppStore
  let article: Article
  @Environment(\.colorScheme) private var scheme

  private var reader: ReaderStore { app.reader }

  var body: some View {
    HStack(spacing: 4) {
      TranslationToolbarItems(reader: reader, showTokenEstimate: app.settings.showTokenEstimate)

      if reader.hasSome || reader.translatable || reader.status == .running || reader.status == .doneWithFailures {
        Rectangle()
          .fill(VersoPalette.line(scheme == .dark))
          .frame(width: 1, height: 16)
          .padding(.horizontal, 4)
      }

      HStack(spacing: 2) {
        stateButtons
        sourceButtons
      }
    }
    .fixedSize()
  }

  @ViewBuilder private var stateButtons: some View {
    VersoIconButton(
      systemImage: article.item.isRead ? "circle" : "record.circle",
      helpText: article.item.isRead ? "标为未读" + app.settings.shortcutHint(.toggleRead) : "标为已读" + app.settings.shortcutHint(.toggleRead),
      active: !article.item.isRead
    ) {
      app.list.toggleRead(article.id)
    }

    VersoIconButton(
      systemImage: article.item.isStarred ? "star.fill" : "star",
      helpText: article.item.isStarred ? "取消星标" + app.settings.shortcutHint(.toggleStar) : "添加星标" + app.settings.shortcutHint(.toggleStar),
      active: article.item.isStarred
    ) {
      app.list.toggleStar(article.id)
    }
  }

  @ViewBuilder private var sourceButtons: some View {
    VersoIconButton(
      systemImage: "doc.text",
      helpText: article.isFullText ? "重新抓取全文" : "抓取全文",
      active: article.isFullText,
      loading: reader.fetchingFullText
    ) {
      reader.fetchFullText()
    }
    .disabled(article.url == nil || reader.fetchingFullText)

    VersoIconButton(
      systemImage: "safari",
      helpText: "在浏览器中打开" + app.settings.shortcutHint(.openInBrowser)
    ) {
      app.openExternal(article.url)
    }
    .disabled(article.url == nil)

    VersoIconButton(
      systemImage: "link",
      helpText: "复制链接"
    ) {
      app.copyArticleLink(article.id)
    }
    .disabled(article.url == nil)

    VersoIconButton(
      systemImage: "highlighter",
      helpText: app.articleNotes.isOpen ? "收起本文笔记" : "本文笔记",
      active: app.articleNotes.isOpen
    ) {
      app.articleNotes.toggle()
    }
    .disabled(app.noteService == nil)

    if !app.focus.isActive {
      VersoIconButton(
        systemImage: "arrow.up.left.and.arrow.down.right", helpText: "专注阅读" + app.settings.shortcutHint(.toggleFocus)
      ) {
        app.focus.enter()
      }
    }

    ReaderMoreMenuButton(app: app, article: article)
  }
}

private struct ReaderMoreMenuButton: View {
  let app: AppStore
  let article: Article

  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  private var isDark: Bool { scheme == .dark }
  private var reader: ReaderStore { app.reader }

  var body: some View {
    Menu {
      TranslationMenuItems(reader: reader)
      if !ArticleListStore.isUntitled(article.item.title) {
        Button("复制标题") { app.copy(article.item.title, done: "已复制标题") }
      }
      Button("导出为 PDF…") { app.exportPDF() }.disabled(app.exportingPDF)
      if let feed = reader.feed {
        Divider()
        Button("查看「\(feed.title)」全部文章") { app.select(.feed(feed.id)) }
        Button("编辑订阅…") { app.editingFeed = feed }
      }
    } label: {
      Image(systemName: "ellipsis")
        .font(.system(size: 15, weight: .regular))
        .foregroundStyle(hovered ? VersoPalette.ink(isDark) : VersoPalette.muted(isDark))
        .frame(width: 30, height: 30)
        .background(
          RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(hovered ? VersoPalette.sel(isDark).opacity(0.65) : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .frame(width: 30, height: 30)
    .onHover { hovered = $0 }
    .help("更多操作")
    .accessibilityLabel("更多操作")
  }
}

/// 把单例 WKWebView 放进 SwiftUI
struct ReaderWebView: NSViewRepresentable {
  let bridge: ReaderBridge
  func makeNSView(context: Context) -> WKWebView { bridge.webView }
  func updateNSView(_ nsView: WKWebView, context: Context) {}
}
