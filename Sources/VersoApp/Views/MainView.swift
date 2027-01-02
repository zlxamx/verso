// 主窗口（路线 A）：三栏独立 52pt 无边框扁平顶栏 + 1px 发丝拖拽分隔条（侧栏 256 / 列表 340 / 正文自适应），
// 速览模式为侧栏 + 宽列表，专注模式只剩正文。提示条、图片查看层、添加 / 编辑订阅面板都挂在这里。

import AppKit
import SwiftUI
import VersoModels

struct MainView: View {
  @Bindable var app: AppStore
  @Environment(\.colorScheme) private var scheme

  @State private var sidebarWidth: CGFloat = Self.storedWidth("verso.sidebarWidth", fallback: 256, min: 190, max: 360)
  @State private var listWidth: CGFloat = Self.storedWidth("verso.listWidth", fallback: 340, min: 280, max: 520)

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    ZStack {
      columns.modifier(ParkedWhileReadingBook(parked: app.bookReader != nil))
      if let book = app.bookReader { BookReaderView(app: app, book: book).id(ObjectIdentifier(book)) }
    }
    .ignoresSafeArea(.all, edges: .top)
    .background(VersoPalette.bg(isDark))
    .frame(minWidth: 1000, minHeight: 600)
    .modifier(ShelfSheets(app: app, shelf: app.shelf))
    .overlay(alignment: .bottom) { toast }
    .onChange(of: app.image) { _, item in
      if let item {
        ImageViewerPanel.shared.show(item, over: KeyboardShortcuts.shared.mainWindow) { app.image = nil }
      } else {
        ImageViewerPanel.shared.close()
      }
    }
    .overlay { if let e = app.env.startupError { StartupErrorView(text: e) } }
    .animation(app.settings.reduceMotion ? nil : .easeOut(duration: 0.18), value: app.toast)
    .transaction { if app.settings.reduceMotion { $0.disablesAnimations = true } }
    .tint(app.settings.accentColor.color(dark: isDark))
    .environment(\.versoAccent, app.settings.accentColor)
    .environment(\.versoReduceMotion, app.settings.reduceMotion)
    .modifier(FocusTrafficLights(hidden: app.isFocused && !app.currentFocus.barVisible))
    .modifier(FeedSheets(app: app))
    .modifier(ShareSheetHost(app: app))
    .sheet(isPresented: Binding(
      get: { app.opmlProgress != nil },
      set: { if !$0 { app.cancelOPMLImport() } }
    )) {
      OPMLImportPanel(app: app)
        .environment(\.versoAccent, app.settings.accentColor)
        .environment(\.versoReduceMotion, app.settings.reduceMotion)
    }
    .background(WindowAccessor { window in
      KeyboardShortcuts.shared.mainWindow = window
      Self.configureWindow(window)
    })
  }

  private var columns: some View {
    HStack(spacing: 0) {
      if !app.sidebarCollapsed && !app.focus.isActive && app.showsSidebar {
        SidebarView(app: app)
          .frame(width: sidebarWidth)
        ColumnResizer(
          width: $sidebarWidth, minWidth: 190, maxWidth: 360, defaultWidth: 256, storageKey: "verso.sidebarWidth"
        )
      }

      contentColumns
    }
  }

  /// 侧栏右边的栏：首次打开 / 书架 / 笔记页 / 速览 / 列表 + 正文
  @ViewBuilder private var contentColumns: some View {
    if app.showsWelcome {
      WelcomeView(app: app)
    } else if app.selection == .shelf {
      ShelfPage(app: app)
    } else if app.selection == .notes {
      // 连读是沉浸式长文：收起中栏，把宽度留给路线和正文
      if !(app.notes.segment == .cards && app.notes.chain != nil) {
        NotesListColumn(app: app)
          .modifier(ListFrame(width: listWidth))
        ColumnResizer(
          width: $listWidth, minWidth: 280, maxWidth: 520, defaultWidth: 340, storageKey: "verso.listWidth"
        )
      }
      NoteDetailColumn(app: app)
        .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
    } else if app.skimMode {
      ArticleListColumn(app: app, skim: true)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      if !app.focus.isActive {
        ArticleListColumn(app: app, skim: false)
          .modifier(ListFrame(width: listWidth))
        ColumnResizer(
          width: $listWidth, minWidth: 280, maxWidth: 520, defaultWidth: 340, storageKey: "verso.listWidth"
        )
      }
      ReaderColumn(app: app)
        .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  @ViewBuilder private var toast: some View {
    if let t = app.toast {
      ToastView(toast: t, onAction: app.runToastAction, onDismiss: app.dismissToast)
        .padding(.bottom, 20)
        .id(t.id)
    }
  }

  private static func storedWidth(_ key: String, fallback: CGFloat, min: CGFloat, max: CGFloat) -> CGFloat {
    let raw = UserDefaults.standard.double(forKey: key)
    guard raw >= Double(min), raw <= Double(max) else { return fallback }
    return CGFloat(raw.rounded())
  }

  private static func configureWindow(_ window: NSWindow?) {
    guard let window else { return }
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.styleMask.insert(.fullSizeContentView)
    window.isMovableByWindowBackground = false
    window.toolbar = nil
  }
}

/// 列表栏平时是拖好的宽度；窗口窄、侧栏又宽时先压缩它，免得三栏加起来超出窗口、两边被裁掉。
/// 278 = 最窄窗口 1000 − 最宽侧栏 360 − 正文最少 360 − 两条分隔线
private struct ListFrame: ViewModifier {
  let width: CGFloat
  func body(content: Content) -> some View {
    content.frame(minWidth: 278, maxWidth: width).layoutPriority(1)
  }
}

/// 添加订阅、编辑订阅面板及打开设置窗口
private struct FeedSheets: ViewModifier {
  @Bindable var app: AppStore
  @Environment(\.openSettings) private var openSettings

  func body(content: Content) -> some View {
    content
      .onChange(of: app.openSettingsSeq) { _, _ in openSettings() }
      .sheet(isPresented: $app.showAddFeed) {
        if let kit = app.env.kit {
          AddFeedSheet(
            feeds: kit.feeds, folderService: kit.folders, folders: app.tree.folders,
            onAdded: app.feedAdded,
            onSavePage: app.savePage,
            onShowExisting: { id in
              app.showAddFeed = false
              app.select(.feed(id))
            })
            .environment(\.versoAccent, app.settings.accentColor)
            .environment(\.versoReduceMotion, app.settings.reduceMotion)
        }
      }
      .sheet(isPresented: $app.showFeedReview) {
        FeedReviewSheet(app: app)
          .environment(\.versoAccent, app.settings.accentColor)
          .environment(\.versoReduceMotion, app.settings.reduceMotion)
      }
      .sheet(isPresented: $app.showSavePage) {
        SavePageSheet(app: app)
          .environment(\.versoAccent, app.settings.accentColor)
          .environment(\.versoReduceMotion, app.settings.reduceMotion)
      }
      .alert("删除这个网页", isPresented: Binding(get: { app.confirmDeletePage != nil }, set: { if !$0 { app.confirmDeletePage = nil } }), presenting: app.confirmDeletePage) { row in
        Button("取消", role: .cancel) {}
        Button("删除", role: .destructive) { app.deletePage(row.id) }
      } message: { row in
        Text("确定要删除「\(row.primaryTitle)」吗？正文和译文一起删，划线和想法会留在笔记里。")
      }
      .sheet(item: $app.editingFeed) { feed in
        if let kit = app.env.kit {
          EditFeedSheet(
            feed: feed, feeds: kit.feeds, folderService: kit.folders, folders: app.tree.folders,
            onRefresh: { app.refresh(.feed(feed.id)) },
            onSaved: { f in
              let turnedOnFullText = !feed.alwaysFullText && f.alwaysFullText
              app.editingFeed = nil
              app.show("已保存「\(f.title)」")
              if turnedOnFullText {
                app.reader.onFeedAlwaysFullTextEnabled(feedId: f.id)
              }
            },
            onRemoved: { f in
              app.editingFeed = nil
              app.show("已取消订阅「\(f.title)」")
            })
            .environment(\.versoAccent, app.settings.accentColor)
            .environment(\.versoReduceMotion, app.settings.reduceMotion)
        }
      }
  }
}

struct StartupErrorView: View {
  let text: String
  var body: some View {
    Text(text)
      .padding(20)
      .background(.regularMaterial, in: .rect(cornerRadius: 10))
      .textSelection(.enabled)
  }
}

/// 拿到 SwiftUI 视图所在的 NSWindow（快捷键和窗口外观配置用）
struct WindowAccessor: NSViewRepresentable {
  let onWindow: (NSWindow?) -> Void
  func makeNSView(context: Context) -> NSView {
    let v = NSView()
    DispatchQueue.main.async { [weak v] in onWindow(v?.window) }
    return v
  }
  func updateNSView(_ nsView: NSView, context: Context) {
    DispatchQueue.main.async { [weak nsView] in onWindow(nsView?.window) }
  }
}
