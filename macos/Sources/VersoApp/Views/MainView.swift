// 主窗口：NavigationSplitView 三栏（侧栏 256 / 列表 340 / 正文自适应），速览模式换成两栏（侧栏 + 宽列表）。
// 提示条、图片查看层、添加 / 编辑订阅面板都挂在这里。

import SwiftUI
import VersoModels

struct MainView: View {
  @Bindable var app: AppStore
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Group {
      if app.skimMode { skimLayout } else { threeColumns }
    }
    .frame(minWidth: 1000, minHeight: 600)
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
    .tint(app.settings.accentColor.color(dark: scheme == .dark))
    .modifier(FeedSheets(app: app))
    .sheet(isPresented: Binding(
      get: { app.opmlProgress != nil },
      set: { if !$0 { app.cancelOPMLImport() } }
    )) {
      OPMLImportPanel(app: app)
    }
    .background(WindowAccessor { KeyboardShortcuts.shared.mainWindow = $0 })
    .task { await app.observeAll() }
  }

  private var threeColumns: some View {
    NavigationSplitView(columnVisibility: $app.columnVisibility) {
      SidebarView(app: app).navigationSplitViewColumnWidth(min: 190, ideal: 256, max: 360)
    } content: {
      ArticleListColumn(app: app, skim: false).navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 520)
    } detail: {
      ReaderColumn(app: app).navigationSplitViewColumnWidth(min: 360, ideal: 680)
    }
  }

  private var skimLayout: some View {
    NavigationSplitView(columnVisibility: $app.columnVisibility) {
      SidebarView(app: app).navigationSplitViewColumnWidth(min: 190, ideal: 256, max: 360)
    } detail: {
      ArticleListColumn(app: app, skim: true)
    }
  }

  @ViewBuilder private var toast: some View {
    if let t = app.toast {
      ToastView(toast: t, onAction: app.runToastAction, onDismiss: app.dismissToast)
        .padding(.bottom, 20)
        .id(t.id)
    }
  }
}

/// 添加订阅、编辑订阅面板
private struct FeedSheets: ViewModifier {
  @Bindable var app: AppStore

  func body(content: Content) -> some View {
    content
      .sheet(isPresented: $app.showAddFeed) {
        if let kit = app.env.kit {
          AddFeedSheet(
            feeds: kit.feeds, folderService: kit.folders, folders: app.tree.folders,
            onAdded: app.feedAdded,
            onShowExisting: { id in
              app.showAddFeed = false
              app.select(.feed(id))
            })
        }
      }
      .sheet(item: $app.editingFeed) { feed in
        if let kit = app.env.kit {
          EditFeedSheet(
            feed: feed, feeds: kit.feeds, folderService: kit.folders, folders: app.tree.folders,
            onSaved: { f in
              app.editingFeed = nil
              app.show("已保存「\(f.title)」")
            },
            onRemoved: { f in
              app.editingFeed = nil
              app.show("已取消订阅 \(f.title)")
            })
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

/// 拿到 SwiftUI 视图所在的 NSWindow（快捷键只在主窗口生效）
struct WindowAccessor: NSViewRepresentable {
  let onWindow: (NSWindow?) -> Void
  func makeNSView(context: Context) -> NSView {
    let v = NSView()
    DispatchQueue.main.async { [weak v] in onWindow(v?.window) }
    return v
  }
  func updateNSView(_ nsView: NSView, context: Context) {}
}
