// 把书拖进窗口。用一层透明的 AppKit 视图盖在最上面接文件：正文的 WKWebView 和笔记的输入框都会先把拖来的文件截走，
// SwiftUI 的 dropDestination 收不到。它不接鼠标点击；只登记「文件」，拖订阅整理文件夹（字符串）照常归侧栏。

import AppKit
import SwiftUI

struct BookDropArea: NSViewRepresentable {
  /// 拖着书进来：文件名；拖出去、松开：nil
  let onHover: ([String]?) -> Void
  let onDrop: ([URL]) -> Void

  func makeNSView(context: Context) -> BookDropNSView { BookDropNSView() }
  func updateNSView(_ v: BookDropNSView, context: Context) {
    v.onHover = onHover
    v.onDrop = onDrop
  }
}

final class BookDropNSView: NSView {
  var onHover: ([String]?) -> Void = { _ in }
  var onDrop: ([URL]) -> Void = { _ in }

  override init(frame: NSRect) {
    super.init(frame: frame)
    registerForDraggedTypes([.fileURL])
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private func urls(_ info: any NSDraggingInfo) -> [URL] {
    // 有面板开着时归面板；里面没有书的不接
    guard window?.attachedSheet == nil,
      let list = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
      BookImportStore.acceptsDrop(list)
    else { return [] }
    return list
  }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    let list = urls(sender)
    guard !list.isEmpty else { return [] }
    onHover(list.map(\.lastPathComponent))
    return .copy
  }

  override func draggingExited(_ sender: (any NSDraggingInfo)?) { onHover(nil) }
  override func draggingEnded(_ sender: any NSDraggingInfo) { onHover(nil) }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    let list = urls(sender)
    onHover(nil)
    guard !list.isEmpty else { return false }
    onDrop(list)
    return true
  }
}

/// 拖着书经过时盖住整个窗口的提示
struct BookDropHint: View {
  let names: [String]
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  private var isDark: Bool { scheme == .dark }
  private var title: String { ((names.first ?? "") as NSString).deletingPathExtension }

  var body: some View {
    ZStack {
      VersoPalette.bg(isDark).opacity(0.86)
      VStack(spacing: 0) {
        BookCover(model: BookCoverModel(title: title), size: CGSize(width: 62, height: 86))
        Text("松开，把书放进 Verso")
          .font(.system(size: 17, weight: .semibold))
          .foregroundStyle(VersoPalette.ink(isDark))
          .padding(.top, 22)
        Text(names.count > 1 ? "\(names[0]) 等 \(names.count) 个文件" : names.first ?? "")
          .font(.system(size: 13))
          .foregroundStyle(VersoPalette.muted(isDark))
          .lineLimit(1)
          .padding(.top, 8)
      }
      .padding(24)
      .frame(width: 460, height: 260)
      .background(ShelfColors.card(isDark), in: .rect(cornerRadius: 20))
      .overlay {
        RoundedRectangle(cornerRadius: 20).strokeBorder(accent.color(dark: isDark), style: StrokeStyle(lineWidth: 2, dash: [7, 4]))
      }
    }
    .ignoresSafeArea()
    .allowsHitTesting(false)
  }
}

/// 主窗口上和书有关的浮层：导入窗口、拖放、删除确认
struct ShelfSheets: ViewModifier {
  let app: AppStore
  @Bindable var shelf: ShelfStore

  func body(content: Content) -> some View {
    content
      .overlay { if let names = shelf.dropNames { BookDropHint(names: names) } }
      .overlay {
        if shelf.service != nil {
          BookDropArea(onHover: { shelf.dropNames = $0 }, onDrop: shelf.importer.add).ignoresSafeArea().accessibilityHidden(true)
        }
      }
      .sheet(isPresented: Binding(get: { shelf.importer.isOpen }, set: { if !$0 { shelf.importer.cancel() } })) {
        BookImportSheet(app: app)
          .environment(\.versoAccent, app.settings.accentColor)
          .environment(\.versoReduceMotion, app.settings.reduceMotion)
      }
      .alert("删除这本书？", isPresented: Binding(get: { shelf.confirmDelete != nil }, set: { if !$0 { shelf.confirmDelete = nil } }), presenting: shelf.confirmDelete) { b in
        Button("取消", role: .cancel) {}
        Button("删除", role: .destructive) { app.deleteBook(b) }
      } message: { b in
        Text(ShelfText.deleteMessage(b))
      }
  }
}
