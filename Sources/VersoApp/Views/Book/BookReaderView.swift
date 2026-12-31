// 读书的界面：顶栏（书架 · 目录 · 书名和章名 · 翻译 · 笔记 · 专注 · 更多）+ 正文 + 右侧笔记抽屉。
// 目录、进度、「回到刚才读的地方」、专注的工具栏都浮在正文上，出现和收起时正文不动。

import SwiftUI
import VersoModels

/// 正文栏的中线离这一块（顶栏、网页）的中线多远。右边开着抽屉时正文尽量停在原处，算法同 reader.css 里 .verso-book #verso-page
enum BookColumn {
  static func shift(_ width: CGFloat, drawer: Bool, paged: Bool = false) -> CGFloat {
    // 748 = 正文 660 加两边留白。双页总是居中
    guard drawer, !paged, width > 748 else { return 0 }
    return max(0, min((width + BookNotesStore.drawerWidth - 748) / 2, width - 724)) + 374 - width / 2
  }
}

extension EnvironmentValues {
  /// 书页外面的底色：顶栏、底部进度都用它
  @Entry var bookSurface = Color.clear
}

struct BookReaderView: View {
  let app: AppStore
  let book: BookReaderStore
  @Environment(\.colorScheme) private var appScheme

  var body: some View {
    let theme = app.settings.bookTheme
    let dark = theme.isDark ?? (appScheme == .dark)
    let surface = Color(hex: app.settings.bookLayout == .spread ? theme.desk(dark: dark) : theme.page(dark: dark))
    content(dark, surface)
      .environment(\.colorScheme, dark ? .dark : .light)
      .environment(\.bookSurface, surface)
  }

  private func content(_ dark: Bool, _ surface: Color) -> some View {
    HStack(spacing: 0) {
      VStack(spacing: 0) {
        // 专注时顶栏和横幅浮在正文上；正文在视图树里的位置不变，WKWebView 不重建
        if !book.focus.isActive {
          BookTopBar(app: app, book: book)
          BookBanner(book: book, lineBelow: true)
        }
        page(surface)
      }
      .modifier(BookChrome(app: app, book: book))
      if book.notes.drawerOpen {
        Rectangle().fill(VersoPalette.line(dark)).frame(width: 1)
        BookNotesDrawer(app: app, book: book)
      }
    }
    .background(surface)
    .modifier(TranslationDialogs(reader: book.translation))
    .modifier(DeleteExcerptAlert(notes: book.notes))
  }

  private func page(_ surface: Color) -> some View {
    ZStack {
      surface
      if let bridge = book.bridge {
        ReaderWebView(bridge: bridge)
          .opacity(book.chapter == nil ? 0 : 1)
          .accessibilityLabel("正文")
      }
      if book.chapter == nil {
        if let error = book.error {
          PlaceholderView(
            systemImage: "exclamationmark.triangle", text: error, actionTitle: book.fileMissing ? "选择原文件…" : nil,
            action: book.fileMissing ? { app.chooseFile(for: book) } : nil)
        } else {
          ProgressView().controlSize(.small)
        }
      } else {
        BookNotesOverlay(book: book)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .modifier(FindBarOverlay(find: book.find, focus: book.focus))
  }
}

/// 读书时原来的界面（侧栏、列表、正文、书架）留在原处不拆，只是挪出窗口：回来时滚动位置、选中、正文都和离开时一样。
/// 用 offset 而不是 opacity：AppKit 的光标、提示、鼠标跟踪不认透明度，会透过来。
struct ParkedWhileReadingBook: ViewModifier {
  let parked: Bool

  func body(content: Content) -> some View {
    content
      .offset(x: parked ? 20_000 : 0)
      .disabled(parked)
      .accessibilityHidden(parked)
  }
}

private struct DeleteExcerptAlert: ViewModifier {
  let notes: BookNotesStore

  func body(content: Content) -> some View {
    let text = NotesStore.confirmText(.confirmExcerpt)
    content.alert(text.title, isPresented: Binding(get: { notes.confirming != nil }, set: { if !$0 { notes.confirming = nil } })) {
      Button("删除", role: .destructive) { notes.confirmDelete() }
      Button("取消", role: .cancel) {}
    } message: {
      Text(text.message)
    }
  }
}

/// 翻译横幅（没有 Key、余额不足）：平时在顶栏下面，专注时在底部
struct BookBanner: View {
  let book: BookReaderStore
  let lineBelow: Bool
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    if let banner = book.translation.banner {
      if !lineBelow { line }
      TranslationBanner(reader: book.translation, error: banner)
      if lineBelow { line }
    }
  }

  private var line: some View { Rectangle().fill(VersoPalette.line(scheme == .dark)).frame(height: 1) }
}
