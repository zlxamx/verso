// 浮在正文上的东西：底部进度线和平时隐藏的进度小字、「回到刚才读的地方」、目录、专注的工具栏和提示。

import SwiftUI
import VersoModels

struct BookChrome: ViewModifier {
  let app: AppStore
  let book: BookReaderStore
  @Environment(\.versoReduceMotion) private var reduceMotion
  @State private var width: CGFloat = 0

  func body(content: Content) -> some View {
    // 动画只挂在叠加层上，不能挂到 content：正文会每帧重新换行
    content
      .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
      .overlay(alignment: .bottom) {
        BookBottom(app: app, book: book, shift: BookColumn.shift(width, drawer: book.notes.drawerOpen, paged: book.pages != nil))
          .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: book.progressVisible)
          .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: book.returnPoint)
          .animation(reduceMotion ? nil : .easeOut(duration: 0.4), value: book.focus.hintVisible)
      }
      .overlay {
        ZStack { if let pages = book.pages, book.progressVisible { BookPageButtons(book: book, pages: pages).transition(.opacity) } }
          .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: book.progressVisible)
      }
      .overlay(alignment: .topLeading) {
        ZStack {
          if book.tocOpen {
            // 点目录外面就收起
            Color.clear.contentShape(Rectangle()).onTapGesture { book.closeToc() }.padding(.top, 52).accessibilityHidden(true)
          }
        }
      }
      .overlay(alignment: .top) {
        ZStack { if book.focus.barVisible { BookTopBar(app: app, book: book).transition(.opacity) } }
          .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: book.focus.barVisible)
      }
      .overlay(alignment: .topLeading) { if book.tocOpen { BookTocPanel(app: app, book: book) } }
      .background {
        EdgeMouseTracker { book.mouseMoved(fromTop: $0, fromBottom: $1, fromSide: $2) }
          .modifier(FocusPopupWatcher(focus: book.focus))
          .onReceive(NSWorkspace.shared.publisher(for: \.isVoiceOverEnabled)) { book.voiceOverChanged($0) }
      }
  }
}

private struct BookBottom: View {
  let app: AppStore
  let book: BookReaderStore
  /// 正文栏偏了多少
  let shift: CGFloat
  @Environment(\.colorScheme) private var scheme
  @Environment(\.bookSurface) private var surface
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    VStack(spacing: 0) {
      if book.returnPoint != nil, !book.loading, app.toast == nil {
        ReturnChip(book: book).padding(.bottom, 18).offset(x: shift).transition(.opacity)
      } else if book.focus.hintVisible, app.toast == nil {
        hint(dark)
      }
      if book.focus.isActive { BookBanner(book: book, lineBelow: false) }
      if book.chapter != nil {
        if book.progressVisible { BookProgressText(book: book, shift: shift).transition(.opacity) }
        progressLine(accent.color(dark: dark))
      }
    }
  }

  private func hint(_ dark: Bool) -> some View {
    Text("按 \(app.settings.shortcutKey(.toggleFocus).uppercased()) 或 Esc 退出，鼠标移到顶部显示工具栏")
      .font(.system(size: 13))
      .foregroundStyle(VersoPalette.bg(dark))
      .padding(.horizontal, 16)
      .padding(.vertical, 9)
      .background(VersoPalette.ink(dark), in: Capsule())
      .padding(.bottom, 26)
      .allowsHitTesting(false)
      .transition(.opacity)
  }

  private func progressLine(_ color: Color) -> some View {
    GeometryReader { geo in
      Rectangle().fill(color).frame(width: geo.size.width * CGFloat(book.bookPercent) / 100)
    }
    .frame(height: 2)
    .background(book.progressVisible ? surface : .clear)
    .allowsHitTesting(false)
    .accessibilityElement()
    .accessibilityLabel("全书进度")
    .accessibilityValue("\(book.bookPercent)%")
  }
}

/// 双页：左右两边的「上一页」「下一页」，在两边留白的中间
private struct BookPageButtons: View {
  let book: BookReaderStore
  let pages: ReaderBridge.Pages

  var body: some View {
    HStack {
      BookPageButton(title: "上一页", systemImage: "chevron.left") { book.turnPage(up: true) }.frame(width: pages.left)
      Spacer(minLength: 0)
      BookPageButton(title: "下一页", systemImage: "chevron.right") { book.turnPage(up: false) }.frame(width: pages.right)
    }
  }
}

private struct BookPageButton: View {
  let title: String
  let systemImage: String
  let action: () -> Void
  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  var body: some View {
    let dark = scheme == .dark
    Button(action: action) {
      Image(systemName: systemImage)
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(VersoPalette.ink(dark))
        .frame(width: 44, height: 44)
        .background(VersoPalette.sel(dark).opacity(hovered ? 1 : 0.6), in: Circle())
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .help(title)
    .accessibilityLabel(title)
  }
}

/// 「本章还有约 7 分钟 …… 全书 38%」；双页时左边是「本章第 5–6 页，共 14 页」
private struct BookProgressText: View {
  let book: BookReaderStore
  let shift: CGFloat
  @Environment(\.colorScheme) private var scheme
  @Environment(\.bookSurface) private var surface

  var body: some View {
    let dark = scheme == .dark
    HStack {
      Text(book.pages?.text ?? book.chapterLeft ?? "")
      Spacer()
      Text("全书 \(book.bookPercent)%")
    }
    .font(.system(size: 12).monospacedDigit())
    .foregroundStyle(VersoPalette.muted(dark))
    // 和正文栏一样宽
    .frame(maxWidth: book.pages == nil ? 660 : .infinity)
    .padding(.leading, book.pages?.left ?? 20)
    .padding(.trailing, book.pages?.right ?? 20)
    .offset(x: shift)
    .frame(maxWidth: .infinity)
    .frame(height: 34)
    .background(surface)
    .allowsHitTesting(false)
    .accessibilityElement(children: .combine)
  }
}

private struct ReturnChip: View {
  let book: BookReaderStore
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    if let r = book.returnPoint {
      let dark = scheme == .dark
      HStack(spacing: 0) {
        Button { book.goBack() } label: {
          HStack(spacing: 9) {
            Image(systemName: "arrow.uturn.backward").font(.system(size: 12, weight: .medium))
            Text("回到刚才读的地方").fontWeight(.medium).fixedSize()
            Text(r.title.isEmpty ? "\(r.percent)%" : "\(r.title)，\(r.percent)%").opacity(0.75).lineLimit(1)
          }
          .padding(.leading, 16)
          .padding(.trailing, 8)
          .frame(height: 40)
          .contentShape(Rectangle())
        }
        Button { book.stayHere() } label: {
          Text("留在这里").fixedSize().padding(.leading, 12).padding(.trailing, 16).frame(height: 40).contentShape(Rectangle())
        }
        .overlay(alignment: .leading) { Rectangle().fill(VersoPalette.bg(dark).opacity(0.25)).frame(width: 1, height: 16) }
        .help("从这里接着读，不再回去")
      }
      .buttonStyle(.plain)
      .font(.system(size: 13))
      .foregroundStyle(VersoPalette.bg(dark))
      .background(VersoPalette.ink(dark), in: Capsule())
      .frame(maxWidth: 520)
    }
  }
}
