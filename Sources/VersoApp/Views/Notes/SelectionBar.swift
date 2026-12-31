// 选中文字后贴着它弹出的操作条，文章和书共用，样子和手机端一致（对齐微信读书）：
// 四个颜色圆点直接划线；拷贝、写想法、查询（系统词典）、翻译（系统翻译，macOS 14.4 起）、分享为图片。

import SwiftUI
import Translation
import VersoModels
import WebKit

struct SelectionBar: View {
  struct Actions {
    var color: (HighlightColor) -> Void
    var copy: () -> Void
    var thought: () -> Void
    var lookUp: (String) -> Void
    var share: () -> Void
  }

  let text: String
  let thoughtOpen: Bool
  /// 尖在哪；nil = 不画
  let arrow: SelectionPlace.Arrow?
  let actions: Actions
  @State private var translating = false

  static let width: CGFloat = 316
  /// 浅色、深色背景上都是深色的一条
  static let background = Color(hex: 0x2C2C2E)

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        ForEach(HighlightColor.allCases, id: \.self) { c in SelectionColorDot(color: c) { actions.color(c) } }
      }
      Rectangle().fill(.white.opacity(0.12)).frame(height: 1)
      HStack(spacing: 0) { buttons }.padding(4)
    }
    .frame(width: Self.width)
    .background(Self.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.08)))
    .overlay(alignment: arrow?.up == false ? .bottomLeading : .topLeading) {
      if let arrow {
        Triangle().fill(Self.background).frame(width: 14, height: 7).rotationEffect(.degrees(arrow.up ? 0 : 180))
          .offset(x: arrow.x - 7, y: arrow.up ? -6.5 : 6.5)
      }
    }
    .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("选中的文字")
  }

  @ViewBuilder private var buttons: some View {
    SelectionBarButton(title: "拷贝", symbol: "doc.on.doc", action: actions.copy)
    SelectionBarButton(title: "写想法", symbol: "square.and.pencil", active: thoughtOpen, action: actions.thought)
    // 词典只查得了词
    if text.count <= 24 { SelectionBarButton(title: "查询", symbol: "magnifyingglass") { actions.lookUp(text) } }
    if #available(macOS 14.4, *) {
      SelectionBarButton(title: "翻译", symbol: "character.bubble", active: translating) { translating = true }
        .translationPresentation(isPresented: $translating, text: text)
    }
    SelectionBarButton(title: "分享", symbol: "square.and.arrow.up", action: actions.share)
  }
}

private struct SelectionBarButton: View {
  let title: String
  let symbol: String
  var active = false
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      VStack(spacing: 4) {
        Image(systemName: symbol).font(.system(size: 15)).frame(height: 18)
        Text(title).font(.system(size: 11)).lineLimit(1)
      }
      .foregroundStyle(.white)
      .frame(maxWidth: .infinity)
      .frame(height: 48)
      .background(.white.opacity(active ? 0.18 : hovered ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
  }
}

private struct SelectionColorDot: View {
  let color: HighlightColor
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      Circle().fill(NotePalette.swatch(color, true)).frame(width: 20, height: 20)
        .scaleEffect(hovered ? 1.15 : 1)
        .frame(maxWidth: .infinity)
        .frame(height: 42)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .help("划线：" + NotePalette.name(color))
    .accessibilityLabel("划线：" + NotePalette.name(color))
  }
}

private nonisolated struct Triangle: Shape {
  func path(in r: CGRect) -> Path {
    Path { p in
      p.move(to: CGPoint(x: r.midX, y: r.minY))
      p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
      p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
      p.closeSubpath()
    }
  }
}

/// 操作条放哪：先放文字下方居中，放不下到上方，都不行（选了大半屏）就停在底部
struct SelectionPlace: Equatable {
  struct Arrow: Equatable {
    var x: CGFloat
    /// 尖朝上：操作条在文字下方
    var up: Bool
  }
  var offset: CGSize
  var arrow: Arrow?

  init(_ target: CGRect, size: CGSize, in box: CGSize) {
    let edge: CGFloat = 12, gap: CGFloat = 12
    let x = min(max(target.midX - size.width / 2, edge), max(edge, box.width - size.width - edge))
    let tip = min(max(target.midX - x, 20), max(20, size.width - 20))
    if target.maxY + gap + size.height <= box.height - edge {
      offset = CGSize(width: x, height: max(edge, target.maxY + gap))
      arrow = Arrow(x: tip, up: true)
    } else if target.minY - gap - size.height >= edge {
      offset = CGSize(width: x, height: target.minY - gap - size.height)
      arrow = Arrow(x: tip, up: false)
    } else {
      offset = CGSize(width: x, height: max(edge, box.height - size.height - edge))
    }
  }
}

extension ReaderBridge.Selection {
  /// 操作条贴着哪一块：整段选区；旧脚本没有时是末行
  var area: CGRect { (bounds ?? rect).cgRect }
  /// 选中的那一侧的文字
  var pickedText: String {
    side == QuoteSide.translation.rawValue || quoteText.isEmpty ? quoteTranslated ?? quoteText : quoteText
  }
}

extension Excerpt {
  /// 没存库的摘录（id = 0），只用来画分享图
  init(unsaved n: NewExcerpt, sourceTitle: String, sourceUrl: String? = nil, feedTitle: String, book: ExcerptBook? = nil) {
    self.init(
      id: 0, articleId: n.articleId, sourceTitle: sourceTitle, sourceUrl: sourceUrl, feedTitle: feedTitle, anchor: n.anchor,
      quoteTranslated: n.quoteTranslated, note: n.note, color: n.color, status: .inbox, createdAt: 0, updatedAt: 0, cards: [], book: book)
  }
}

extension ReaderBridge {
  /// 拷贝选中的文字：屏幕上看得到的，一段一行，不带注释号；网页里的选区已经没了就用留着的那份
  func copySelection(fallback: String, to board: NSPasteboard = .general) async {
    let raw = await call("return VersoReader.selectedText()") as? String ?? ""
    board.clearContents()
    board.setString(raw.isEmpty ? fallback : raw, forType: .string)
  }

  /// 系统词典，贴着选中的词弹出
  func lookUp(_ text: String, at area: CGRect) {
    webView.showDefinition(
      for: NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 17)]), at: CGPoint(x: area.minX, y: area.maxY - 6))
  }
}
