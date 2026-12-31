// 选中文字后贴着它弹出的操作条，文章和书共用，样子和手机端一致（对齐微信读书）。一行小条，松开鼠标才出来：
// 拷贝、划线、写想法、查询（系统词典）、翻译（系统翻译，macOS 14.4 起）、分享为图片。
// 划线照上次的样子存；划完操作条留着，多出一排样式和颜色，「划线」换成「取消划线」。

import SwiftUI
import Translation
import VersoModels
import WebKit

struct SelectionBar: View {
  struct Actions {
    var copy: () -> Void
    /// 划线；已经划了的是删除
    var mark: () -> Void
    var restyle: (ExcerptPatch) -> Void
    var thought: () -> Void
    var lookUp: (String) -> Void
    var share: () -> Void
  }

  let text: String
  /// 刚划的线；nil = 还只是选中
  var marked: Excerpt?
  var thoughtOpen = false
  /// 尖在哪；nil = 不画
  let arrow: SelectionPlace.Arrow?
  let actions: Actions
  @State private var translating = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let marked { MarkLooks(excerpt: marked, pick: actions.restyle).frame(width: width) }
      strip
    }
    .fixedSize()
    .accessibilityElement(children: .contain)
    .accessibilityLabel(marked == nil ? "选中的文字" : "划线")
  }

  private var showsLookUp: Bool { text.count <= 24 }
  /// 上下两排一样宽：按钮少的时候也不窄过样式那一排
  private var width: CGFloat {
    var n: CGFloat = showsLookUp ? 5 : 4
    if #available(macOS 14.4, *) { n += 1 }
    return max(250, n * 46 + 8)
  }

  private var strip: some View {
    HStack(spacing: 0) {
      SelectionBarButton(title: "拷贝", symbol: "doc.on.doc", action: actions.copy)
      SelectionBarButton(title: marked == nil ? "划线" : "取消划线", symbol: marked == nil ? "highlighter" : "strikethrough", action: actions.mark)
      SelectionBarButton(title: "写想法", symbol: "square.and.pencil", active: thoughtOpen, action: actions.thought)
      // 词典只查得了词
      if showsLookUp { SelectionBarButton(title: "查询", symbol: "magnifyingglass") { actions.lookUp(text) } }
      if #available(macOS 14.4, *) {
        SelectionBarButton(title: "翻译", symbol: "character.bubble", active: translating) { translating = true }
          .translationPresentation(isPresented: $translating, text: text)
      }
      SelectionBarButton(title: "分享", symbol: "square.and.arrow.up", action: actions.share)
    }
    .padding(4)
    .frame(width: width)
    .background(SelectionBar.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(alignment: arrow?.up == false ? .bottomLeading : .topLeading) {
      // 在文字下方又有样式那一排时，尖会戳到它，不画
      if let arrow, !arrow.up || marked == nil {
        Triangle().fill(SelectionBar.background).frame(width: 14, height: 7).rotationEffect(.degrees(arrow.up ? 0 : 180))
          .offset(x: arrow.x - 7, y: arrow.up ? -6.5 : 6.5)
      }
    }
    .shadow(color: .black.opacity(0.2), radius: 10, y: 3)
  }

  /// 浅色、深色背景上都是深色的
  static let background = Color(hex: 0x3A3A3C)
}

/// 三种样式、四个颜色
private struct MarkLooks: View {
  let excerpt: Excerpt
  let pick: (ExcerptPatch) -> Void

  var body: some View {
    HStack(spacing: 6) {
      ForEach(HighlightStyle.allCases, id: \.self) { st in
        Button { pick(ExcerptPatch(style: st)) } label: {
          HighlightStyleIcon(style: st, tint: excerpt.style == st ? NotePalette.swatch(excerpt.color, true) : nil, ink: .white)
            .frame(width: 32, height: 32)
            .background(SelectionBar.background, in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(st.name)
        .accessibilityLabel(st.name)
        .accessibilityAddTraits(excerpt.style == st ? .isSelected : [])
      }
      Spacer(minLength: 0)
      HStack(spacing: 0) {
        ForEach(HighlightColor.allCases, id: \.self) { c in SelectionColorDot(color: c, selected: c == excerpt.color) { pick(ExcerptPatch(color: c)) } }
      }
      .padding(.horizontal, 5)
      .background(SelectionBar.background, in: Capsule())
    }
    .shadow(color: .black.opacity(0.2), radius: 10, y: 3)
  }
}

extension HighlightStyle {
  var name: String {
    switch self {
    case .fill: "涂色"
    case .line: "横线"
    case .wave: "波浪线"
    }
  }
}

/// 一个「A」：涂色、横线、波浪线。tint 不为空 = 正在用的
struct HighlightStyleIcon: View {
  let style: HighlightStyle
  let tint: Color?
  let ink: Color

  var body: some View {
    let mark = tint ?? ink.opacity(0.7)
    Text("A").font(.system(size: 13, weight: .medium)).foregroundStyle(ink)
      .frame(width: 17, height: 17)
      .background { if style == .fill { RoundedRectangle(cornerRadius: 3).fill(mark.opacity(tint == nil ? 0.3 : 0.75)) } }
      .overlay(alignment: .bottom) {
        if style == .line { Rectangle().fill(mark).frame(width: 13, height: 2).offset(y: 2) }
        if style == .wave { Wave().stroke(mark, lineWidth: 1.5).frame(width: 13, height: 3.5).offset(y: 3) }
      }
  }
}

/// 高亮面板里选样式
struct HighlightStylePicker: View {
  let excerpt: Excerpt
  let pick: (HighlightStyle) -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: 2) {
      ForEach(HighlightStyle.allCases, id: \.self) { st in
        let on = excerpt.style == st
        Button { pick(st) } label: {
          HighlightStyleIcon(style: st, tint: on ? NotePalette.bar(excerpt.color, dark) : nil, ink: VersoPalette.ink(dark))
            .frame(width: 26, height: 26)
            .background(on ? VersoPalette.sel(dark).opacity(0.7) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(st.name)
        .accessibilityLabel(st.name)
        .accessibilityAddTraits(on ? .isSelected : [])
      }
    }
  }
}

private nonisolated struct Wave: Shape {
  func path(in r: CGRect) -> Path {
    Path { p in
      let step = r.width / 8
      p.move(to: CGPoint(x: r.minX, y: r.midY))
      for i in 0..<4 {
        let x = r.minX + CGFloat(i) * step * 2
        p.addQuadCurve(to: CGPoint(x: x + step * 2, y: r.midY), control: CGPoint(x: x + step, y: i % 2 == 0 ? r.minY - 1 : r.maxY + 1))
      }
    }
  }
}

/// 刚划的线和它在眼前占的那一块
struct MarkedHighlight: Equatable {
  var excerpt: Excerpt
  var area: CGRect
  var rect: ReaderBridge.Rect { .init(x: area.minX, y: area.minY, width: area.width, height: area.height) }

  private static let colorKey = "verso.highlight.color", styleKey = "verso.highlight.style"
  /// 上次用的颜色、样式
  static var lastColor: HighlightColor {
    get { UserDefaults.standard.string(forKey: colorKey).flatMap(HighlightColor.init) ?? .default }
    set { UserDefaults.standard.set(newValue.rawValue, forKey: colorKey) }
  }
  static var lastStyle: HighlightStyle {
    get { UserDefaults.standard.string(forKey: styleKey).flatMap(HighlightStyle.init) ?? .default }
    set { UserDefaults.standard.set(newValue.rawValue, forKey: styleKey) }
  }

  /// 改了样子：记住，下次照着划
  mutating func apply(_ p: ExcerptPatch) {
    if let c = p.color {
      excerpt.color = c
      Self.lastColor = c
    }
    if let s = p.style {
      excerpt.style = s
      Self.lastStyle = s
    }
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
      VStack(spacing: 3) {
        Image(systemName: symbol).font(.system(size: 13)).frame(height: 15)
        Text(title).font(.system(size: 10)).lineLimit(1)
      }
      .foregroundStyle(.white)
      .frame(maxWidth: .infinity)
      .frame(height: 40)
      .background(.white.opacity(active ? 0.18 : hovered ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
  }
}

private struct SelectionColorDot: View {
  let color: HighlightColor
  let selected: Bool
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      Circle().fill(NotePalette.swatch(color, true)).frame(width: 16, height: 16)
        .overlay { if selected { Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.black.opacity(0.7)) } }
        .scaleEffect(hovered ? 1.12 : 1)
        .frame(width: 27, height: 32)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .help(NotePalette.name(color))
    .accessibilityLabel(NotePalette.name(color))
    .accessibilityAddTraits(selected ? .isSelected : [])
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

/// 操作条放哪：先放文字上方居中，放不下到下方，都不行（选了大半屏）就停在底部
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
    if target.minY - gap - size.height >= edge {
      offset = CGSize(width: x, height: target.minY - gap - size.height)
      arrow = Arrow(x: tip, up: false)
    } else if target.maxY + gap + size.height <= box.height - edge {
      offset = CGSize(width: x, height: max(edge, target.maxY + gap))
      arrow = Arrow(x: tip, up: true)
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
  /// 划的那一侧的文字
  var pickedText: String { anchor.side == .translation || anchor.quoteText.isEmpty ? quoteTranslated ?? anchor.quoteText : anchor.quoteText }

  /// 没存库的摘录（id = 0），只用来画分享图
  init(unsaved n: NewExcerpt, sourceTitle: String, sourceUrl: String? = nil, feedTitle: String, book: ExcerptBook? = nil) {
    self.init(
      id: 0, articleId: n.articleId, sourceTitle: sourceTitle, sourceUrl: sourceUrl, feedTitle: feedTitle, anchor: n.anchor,
      quoteTranslated: n.quoteTranslated, note: n.note, color: n.color, status: .inbox, createdAt: 0, updatedAt: 0, cards: [], book: book, style: n.style)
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
