// 思维链连读（N4-02，改版稿 NotesV2.dc.html 的 chain 场景，按 6 处修正调整）：
// 卡片正文下面的提示条（浅灰底，只有「连读 →」用强调色）；连读页顶栏「← 退出连读 · 从『起点』出发 · N 张卡片」，
// 左边「路线」按层级缩进、当前读到的那张高亮、点击滚过去；右边连续长文，每张「k / N」+ 标题 + 正文（双链可点）+ 第一条摘录，
// 卡片之间的分隔线写「经由『链过来的那张』」；末尾「还有 N 张没展开」。从第 1 张起完整显示，不淡化。

import SwiftUI
import VersoModels

/// 卡片正文下面的提示条：「从这里出发能连读 N 张卡片 · A → B → C …」「连读 →」
struct ChainPromptBar: View {
  let preview: ChainPreview
  let onOpen: () -> Void
  @State private var hovered = false
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    Button(action: onOpen) {
      HStack(spacing: 14) {
        ChainDots(count: min(preview.total, 4))
        (Text("从这里出发能连读 ") + Text("\(preview.total) 张卡片").fontWeight(.semibold).foregroundColor(VersoPalette.ink(dark))
          + Text(" · " + preview.route))
          .font(.system(size: 13))
          .foregroundStyle(VersoPalette.muted(dark))
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        Text("连读 →").font(.system(size: 13, weight: .medium)).foregroundStyle(accent.color(dark: dark))
      }
      .padding(.vertical, 14)
      .padding(.horizontal, 16)
      .background(
        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hovered ? NoteColors.tint(dark).opacity(0.7) : NoteColors.tint(dark)))
      .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .help("按正文里 [[链接]] 的顺序把这几张卡片连起来读")
  }
}

/// 提示条左边的小路线：第一个实心，其余空心，用细线连起来
private struct ChainDots: View {
  let count: Int
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let c = NoteColors.label(scheme == .dark)
    HStack(spacing: 0) {
      ForEach(0..<count, id: \.self) { i in
        if i > 0 { Rectangle().fill(NoteColors.faintest(scheme == .dark)).frame(width: 14, height: 1.5) }
        Circle().fill(i == 0 ? c : .clear).overlay(Circle().strokeBorder(c, lineWidth: 1.5)).frame(width: 9, height: 9)
      }
    }
    .accessibilityHidden(true)
  }
}

/// 连读页
struct CardChainView: View {
  let notes: NotesStore
  let chain: ChainReading
  /// 当前读到的那张（视口顶部附近）
  @State private var current: Int64?
  /// 算「当前读到的那张」用的位置（引用类型：滚动时更新它不触发重画，只有 current 变了才重画）
  @State private var spy = ChainScrollSpy()

  var body: some View {
    VStack(spacing: 0) {
      ChainTopBar(notes: notes, chain: chain)
      ScrollViewReader { proxy in
        HStack(alignment: .top, spacing: 48) {
          ChainRoute(sections: chain.sections, startId: chain.startId, current: current ?? chain.startId) { id in
            spy.picked = id
            current = id
            withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .top) }
          }
          .frame(width: 210, alignment: .leading)
          .padding(.top, 40)
          ScrollView(.vertical) {
            ChainArticle(notes: notes, chain: chain)
              .frame(maxWidth: 640, alignment: .leading)
              .padding(.top, 40)
              .padding(.bottom, 80)
              .background(GeometryReader { g in Color.clear.preference(key: ChainContentKey.self, value: g.frame(in: .named(ChainOffsetKey.space))) })
              // 滚动区铺满路线右边的全部宽度（空白处也能滚、滚动条在最右边），正文贴着路线
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(OverlayScrollEnforcer())
          }
          .coordinateSpace(name: ChainOffsetKey.space)
          .background(GeometryReader { g in Color.clear.preference(key: ChainViewportKey.self, value: g.size.height) })
          .onPreferenceChange(ChainOffsetKey.self) { spy.offsets = $0; updateCurrent() }
          .onPreferenceChange(ChainContentKey.self) { spy.content = $0; updateCurrent() }
          .onPreferenceChange(ChainViewportKey.self) { spy.viewport = $0; updateCurrent() }
        }
        .padding(.leading, 40)
        .padding(.trailing, 48)
      }
    }
    .environment(\.openURL, OpenURLAction { url in notes.openChainLink(url) ? .handled : .systemAction })
  }

  private func updateCurrent() {
    let now = spy.current(chain.sections.map(\.id))
    if now != current { current = now }
  }
}

/// 连读页「当前读到的那张」：视口顶部 120pt 以内最后一张，都还在下面时是第一张。
/// 滚到底（或整篇不用滚）时末尾几张矮的永远到不了顶部：点过的那张还在视口里就是它，否则滚到底时是最后一张。
/// 从底部往上滚开时忘掉点过的那张
@MainActor
final class ChainScrollSpy {
  /// 每张卡片顶部在滚动区里的位置
  var offsets: [Int64: CGFloat] = [:]
  /// 整篇内容在滚动区里的位置（含上下留白）
  var content: CGRect = .zero
  var viewport: CGFloat = 0
  /// 在路线里点过的那张
  var picked: Int64?
  private var wasAtEnd = false

  static let band: CGFloat = 120

  func current(_ ids: [Int64]) -> Int64? {
    // 内容底边进了视口：滚到底了，或者整篇不用滚
    let atEnd = viewport > 0 && content.maxY <= viewport + 1
    if wasAtEnd && !atEnd { picked = nil }
    wasAtEnd = atEnd
    if atEnd {
      if let p = picked, ids.contains(p), let y = offsets[p], y < viewport { return p }
      if content.minY < -1 { return ids.last }
    }
    return ids.last { (offsets[$0] ?? .infinity) <= Self.band } ?? ids.first
  }
}

/// 每张卡片顶部在滚动区里的位置（算「当前读到的那张」）
private struct ChainOffsetKey: PreferenceKey {
  nonisolated static let space = "verso.chain.scroll"
  nonisolated static let defaultValue: [Int64: CGFloat] = [:]
  nonisolated static func reduce(value: inout [Int64: CGFloat], nextValue: () -> [Int64: CGFloat]) {
    value.merge(nextValue()) { $1 }
  }
}

/// 整篇内容在滚动区里的位置
private struct ChainContentKey: PreferenceKey {
  nonisolated static let defaultValue: CGRect = .zero
  nonisolated static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

/// 滚动区（视口）的高度
private struct ChainViewportKey: PreferenceKey {
  nonisolated static let defaultValue: CGFloat = 0
  nonisolated static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// 顶栏：「← 退出连读」「从『起点』出发 · N 张卡片」，右侧「分享为图片」（N5-02）
private struct ChainTopBar: View {
  let notes: NotesStore
  let chain: ChainReading
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: 10) {
      Button { notes.exitChain() } label: { Text("← 退出连读") }
        .buttonStyle(.verso(.ghost))
        .keyboardShortcut(.cancelAction)
        .help("回到「\(chain.startTitle)」（Esc）")
      Text("从「\(chain.startTitle)」出发 · \(chain.total) 张卡片")
        .font(.system(size: 13))
        .foregroundStyle(NoteColors.label(dark))
        .lineLimit(1)
      Spacer(minLength: 8)
      VersoIconButton(systemImage: "square.and.arrow.up", helpText: "分享为图片") { notes.shareChain() }
    }
    .padding(.leading, 20)
    .padding(.trailing, 14)
    .frame(height: 52)
    .background(WindowDragArea())
    .overlay(alignment: .bottom) { Rectangle().fill(NoteColors.hairline(dark)).frame(height: 1) }
  }
}

/// 左边的路线：按层级缩进（起点和它直接链到的同一列），起点实心点，当前这张强调色，点击滚过去
private struct ChainRoute: View {
  let sections: [ChainSection]
  let startId: Int64
  let current: Int64
  let onPick: (Int64) -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 0) {
      NoteSectionLabel("路线").padding(.bottom, 14)
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 14) {
          ForEach(sections) { s in
            Button { onPick(s.id) } label: { ChainRouteRow(section: s, isStart: s.id == startId, isCurrent: s.id == current) }
              .buttonStyle(.plain)
              // 与右边长文的 id 区分开：scrollTo 只该滚右边
              .id("route-\(s.id)")
          }
        }
        .padding(.leading, 22)
        .background(alignment: .leading) {
          Rectangle().fill(accent.softColor(dark: dark)).frame(width: 1.5).padding(.leading, 4).padding(.vertical, 6)
        }
      }
      .scrollIndicators(.never)
    }
  }
}

private struct ChainRouteRow: View {
  let section: ChainSection
  let isStart: Bool
  let isCurrent: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    let color = isCurrent ? accent.color(dark: dark) : isStart ? VersoPalette.ink(dark) : VersoPalette.muted(dark)
    Text(section.title)
      .font(.system(size: 12.5, weight: isStart ? .semibold : isCurrent ? .medium : .regular))
      .lineSpacing(3)
      .foregroundStyle(color)
      .multilineTextAlignment(.leading)
      .padding(.leading, CGFloat(min(max(section.depth - 1, 0), 4)) * 14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay(alignment: .topLeading) {
        Circle()
          .fill(isStart ? accent.color(dark: dark) : NoteColors.detail(dark))
          .overlay(Circle().strokeBorder(isStart || isCurrent ? accent.color(dark: dark) : accent.softColor(dark: dark), lineWidth: 2))
          .frame(width: 10, height: 10)
          .offset(x: -22, y: 3)
      }
      .contentShape(Rectangle())
      .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
  }
}

/// 右边的连续长文
private struct ChainArticle: View {
  let notes: NotesStore
  let chain: ChainReading

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(chain.sections) { s in
        if let via = s.viaTitle { ChainDivider(via: via) }
        ChainCardSection(section: s, total: chain.total, languageMode: notes.excerptLanguage)
          .id(s.id)
          .background(
            GeometryReader { g in
              Color.clear.preference(key: ChainOffsetKey.self, value: [s.id: g.frame(in: .named(ChainOffsetKey.space)).minY])
            })
      }
      if chain.hidden > 0 {
        ChainMoreButton(hidden: chain.hidden) { Task { await notes.continueChain() } }.padding(.top, 40)
      }
    }
  }
}

/// 一张卡片：「k / N」、标题、正文（双链可点）、第一条摘录（另有 N 条时注明）
private struct ChainCardSection: View {
  let section: ChainSection
  let total: Int
  let languageMode: ExcerptLanguageMode
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    VStack(alignment: .leading, spacing: 0) {
      Text("\(section.index) / \(total)").font(.system(size: 11.5)).foregroundStyle(NoteColors.faint(dark))
      Text(section.title)
        .font(NoteType.serif(26, .semibold))
        .lineSpacing(NoteType.lineSpacing(26, 1.35, .semibold))
        .foregroundStyle(VersoPalette.ink(dark))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 6)
      if !section.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        MarkdownView(
          markdown: section.body,
          style: .card(links: section.links, ink: NoteColors.body(dark), link: accent.color(dark: dark), dangling: NoteColors.faint(dark), tag: NoteColors.faint(dark))
        )
        .padding(.top, 14)
      }
      if let e = section.firstExcerpt {
        ExcerptQuote(
          color: e.color, quote: e.anchor.quoteText, translation: e.quoteTranslated, languageMode: languageMode,
          leadTranslation: e.leadsWithTranslation,
          source: Self.source(e, more: section.moreExcerpts), quoteSize: 14.5, quoteLineHeight: 1.6
        )
        .padding(.top, 18)
      }
    }
  }

  /// 「文章标题 · 另有 2 条摘录」；只有这一条时是「文章标题 · 订阅源 · 日期」
  static func source(_ e: Excerpt, more: Int) -> String {
    let title = e.sourceNames.title
    return more > 0 ? "\(title.isEmpty ? "未命名文章" : title) · 另有 \(more) 条摘录" : e.sourceText()
  }
}

/// 卡片之间的分隔线：「经由『上一张』」
private struct ChainDivider: View {
  let via: String
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: 10) {
      Rectangle().fill(NoteColors.hairline(dark)).frame(height: 1)
      Text("经由「\(via)」").font(.system(size: 11.5)).foregroundStyle(NoteColors.faintest(dark)).lineLimit(1).layoutPriority(1)
      Rectangle().fill(NoteColors.hairline(dark)).frame(height: 1)
    }
    .padding(.vertical, 30)
    .accessibilityHidden(true)
  }
}

/// 末尾：「还有 N 张没展开」，点了接着往下展开
private struct ChainMoreButton: View {
  let hidden: Int
  let onMore: () -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    Button(action: onMore) {
      HStack(spacing: 6) {
        Text("还有 \(hidden) 张没展开").foregroundStyle(NoteColors.secondary(dark))
        Text("继续展开 ↓").fontWeight(.medium).foregroundStyle(accent.color(dark: dark))
      }
      .font(.system(size: 13))
      .padding(.vertical, 12)
      .frame(maxWidth: .infinity)
      .background(NoteColors.tint(dark), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}
