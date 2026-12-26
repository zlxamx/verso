// 笔记页改版（N4-01，视觉稿 NotesV2.dc.html）的排版与配色：卡片标题、正文、引文用衬线体（Charter，中文落到宋体，
// 与阅读页衬线选项里的 Charter + Songti SC 一致；两种字体 macOS 14 都自带）；正文放在居中的 620pt 窄栏里。
// 编辑态的 NSTextView 和预览的 SwiftUI Text 用同一个字体对象和行距，切换编辑 / 预览时版面不跳。

import AppKit
import SwiftUI
import VersoModels

enum NoteType {
  /// 卡片正文：17pt，行高约 1.8 倍
  static let bodySize: CGFloat = 17
  static let bodyLineHeight: CGFloat = 1.8
  /// 卡片标题
  static let titleSize: CGFloat = 32
  /// 卡片窄栏宽度
  static let columnWidth: CGFloat = 620

  private static var cache: [String: NSFont] = [:]

  /// 衬线体：拉丁字母用 Charter（阅读页衬线选项里的第二候选，macOS 自带），中日韩文字按级联表落到宋体（粗体用各自的粗体）。
  /// 不用系统衬线（New York）打底：以它为主字体时 CoreText 会给中文标点自动加半个字宽的间距（实测「，」17pt 宽 25.5），
  /// 标题里「工具，　不是」空得很开。没有 Charter 时才退回 New York
  static func nsSerif(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
    let key = "\(size)-\(weight.rawValue)"
    if let f = cache[key] { return f }
    let bold = weight.rawValue >= NSFont.Weight.semibold.rawValue
    let cjk = NSFontDescriptor(name: bold ? "STSongti-SC-Bold" : "STSongti-SC-Regular", size: size)
    let latin: NSFontDescriptor
    if let charter = NSFont(name: bold ? "Charter-Bold" : "Charter-Roman", size: size) {
      latin = charter.fontDescriptor
    } else {
      let base = NSFont.systemFont(ofSize: size, weight: weight)
      latin = base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor
    }
    let font = NSFont(descriptor: latin.addingAttributes([.cascadeList: [cjk]]), size: size) ?? NSFont.systemFont(ofSize: size, weight: weight)
    cache[key] = font
    return font
  }

  static func serif(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> Font { Font(nsSerif(size, weight)) }

  /// 一行的高度：按主字体（Charter）的上下伸部算、向上取整——SwiftUI Text 就是这么排的（中文落到宋体也不变高）；
  /// NSTextView 默认会按宋体把含中文的行撑高（17pt 时 24 对 21），编辑器里用固定行高对齐到这里
  static func naturalLineHeight(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> CGFloat {
    let f = nsSerif(size, weight)
    return ceil(f.ascender - f.descender + f.leading)
  }

  /// 让行高约为 size × multiple 的行距（SwiftUI Text.lineSpacing 与 NSParagraphStyle.lineSpacing 用同一个值）
  static func lineSpacing(_ size: CGFloat, _ multiple: CGFloat, _ weight: NSFont.Weight = .regular) -> CGFloat {
    max(0, (size * multiple - naturalLineHeight(size, weight)).rounded())
  }

  static var bodyFont: NSFont { nsSerif(bodySize) }
  static var bodyLineSpacing: CGFloat { lineSpacing(bodySize, bodyLineHeight) }
  /// 预览里段落之间的距离 = 编辑器里一个空行占的高度（空行本身 + 前后各一份行距），两边对得上
  static var paragraphGap: CGFloat { naturalLineHeight(bodySize) + bodyLineSpacing * 2 }
}

/// 改版稿里的几种灰与底色（浅色照抄稿子，深色按同一套层级调）
enum NoteColors {
  /// 右栏底色（稿子 #FFFFFF）
  static func detail(_ dark: Bool) -> Color { dark ? VersoPalette.bg(true) : .white }
  /// 中栏底色（稿子 #F6F6F4）
  static func list(_ dark: Bool) -> Color { Color(hex: dark ? 0x161618 : 0xF6F6F4) }
  /// 中栏搜索框（稿子 #EDEDEA）
  static func search(_ dark: Bool) -> Color { Color(hex: dark ? 0x222226 : 0xEDEDEA) }
  /// 选中行：白底 + 细边
  static func rowSelected(_ dark: Bool) -> Color { Color(hex: dark ? 0x26262B : 0xFFFFFF) }
  static func rowRing(_ dark: Bool) -> Color { Color(hex: dark ? 0x34343B : 0xECECEE) }
  static func rowHover(_ dark: Bool) -> Color { dark ? Color.white.opacity(0.04) : Color.black.opacity(0.03) }
  /// 小节标题「摘录 · N」「我的想法」（#8A8A93）
  static func label(_ dark: Bool) -> Color { Color(hex: dark ? 0x8C8C97 : 0x8A8A93) }
  /// 日期、来源这类小字（#A0A0A8）
  static func faint(_ dark: Bool) -> Color { Color(hex: dark ? 0x74747F : 0xA0A0A8) }
  /// 更淡的提示（「已保存」、分隔线上的「经由」，#B0B0B7）
  static func faintest(_ dark: Bool) -> Color { Color(hex: dark ? 0x5F5F69 : 0xB0B0B7) }
  /// 正文墨色（#26262A）
  static func body(_ dark: Bool) -> Color { Color(hex: dark ? 0xE6E6E9 : 0x26262A) }
  /// 译文、摘要（#6B6B74）
  static func secondary(_ dark: Bool) -> Color { Color(hex: dark ? 0xA2A2AE : 0x6B6B74) }
  /// 细线（#ECECEA）
  static func hairline(_ dark: Bool) -> Color { Color(hex: dark ? 0x2A2A2E : 0xECECEA) }
  /// 连读提示条的浅灰底
  static func tint(_ dark: Bool) -> Color { Color(hex: dark ? 0x222226 : 0xF5F5F3) }
}

/// 小节标题：12pt 半粗、淡灰、略加字距（「摘录 · 1」「被引用 · 2」「我的想法」「路线」）
struct NoteSectionLabel: View {
  let text: String
  @Environment(\.colorScheme) private var scheme

  init(_ text: String) { self.text = text }

  var body: some View {
    Text(text).font(.system(size: 12, weight: .semibold)).tracking(0.24).foregroundStyle(NoteColors.label(scheme == .dark))
  }
}

/// 摘录的统一样式（列表以外的地方：卡片底部、摘录详情、连读页）：左边 2pt 高亮色竖线，引文衬线体，
/// 多段双语且段落数一致时逐段对照排布，译文清晰可读，想法与来源日期在最下（右侧可放操作）
struct ExcerptQuote<Accessory: View>: View {
  let color: HighlightColor
  let quote: String
  var translation: String? = nil
  var languageMode: ExcerptLanguageMode = .bilingual
  /// 摘录划在译文上：对照时译文在上
  var leadTranslation = false
  var note: String? = nil
  let source: String
  var quoteSize: CGFloat = 15.5
  var quoteLineHeight: CGFloat = 1.65
  var translationSize: CGFloat = 13.5
  var onSource: (() -> Void)? = nil
  var sourceHelp = ""
  @ViewBuilder var accessory: Accessory
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    let blocks = BilingualText.blocks(quote: quote, translation: translation, mode: languageMode, leadTranslation: leadTranslation)
    HStack(alignment: .top, spacing: 0) {
      Rectangle().fill(NotePalette.bar(color, dark)).frame(width: 2)
      VStack(alignment: .leading, spacing: 0) {
        ExcerptQuoteBlocks(
          blocks: blocks, quoteSize: quoteSize, quoteLineHeight: quoteLineHeight, translationSize: translationSize, dark: dark)
        if let note, !note.isEmpty {
          Text(note).font(.system(size: 13)).lineSpacing(5).foregroundStyle(VersoPalette.muted(dark))
            .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
        }
        ExcerptSourceRow(source: source, onSource: onSource, help: sourceHelp) { accessory }.padding(.top, 10)
      }
      .padding(.leading, 16)
      .padding(.vertical, 2)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .fixedSize(horizontal: false, vertical: true)
  }
}

struct ExcerptQuoteBlocks: View {
  let blocks: [BilingualBlock]
  let quoteSize: CGFloat
  let quoteLineHeight: CGFloat
  let translationSize: CGFloat
  let dark: Bool
  /// 能选中文字的地方点了不会触发外层的点击
  var selectable = true

  var body: some View {
    if selectable { content.textSelection(.enabled) } else { content.textSelection(.disabled) }
  }

  private var content: some View {
    let blockGap: CGFloat = quoteSize >= 18 ? 14 : 10
    let trTop: CGFloat = quoteSize >= 18 ? 6 : 4
    return VStack(alignment: .leading, spacing: blockGap) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { idx, block in
        let isSectionBreak = idx > 0 && block.original == nil && blocks[idx - 1].original != nil
        VStack(alignment: .leading, spacing: 0) {
          if let orig = block.original {
            Text(orig)
              .font(NoteType.serif(quoteSize))
              .lineSpacing(NoteType.lineSpacing(quoteSize, quoteLineHeight))
              .foregroundStyle(VersoPalette.ink(dark))
              .fixedSize(horizontal: false, vertical: true)
          }
          if let tr = block.translation {
            Text(tr)
              .font(.system(size: translationSize))
              .lineSpacing(translationSize * 0.55)
              .foregroundStyle(NoteColors.secondary(dark))
              .fixedSize(horizontal: false, vertical: true)
              .padding(.top, block.original != nil ? trTop : 0)
          }
        }
        .padding(.top, isSectionBreak ? 4 : 0)
      }
    }
  }
}

extension ExcerptQuote where Accessory == EmptyView {
  init(
    color: HighlightColor, quote: String, translation: String? = nil, languageMode: ExcerptLanguageMode = .bilingual,
    leadTranslation: Bool = false, note: String? = nil,
    source: String, quoteSize: CGFloat = 15.5, quoteLineHeight: CGFloat = 1.65, translationSize: CGFloat = 13.5,
    onSource: (() -> Void)? = nil, sourceHelp: String = ""
  ) {
    self.init(
      color: color, quote: quote, translation: translation, languageMode: languageMode, leadTranslation: leadTranslation, note: note,
      source: source, quoteSize: quoteSize,
      quoteLineHeight: quoteLineHeight, translationSize: translationSize, onSource: onSource, sourceHelp: sourceHelp, accessory: { EmptyView() })
  }
}

/// 摘录最下面一行：来源与日期（可点 = 跳回原文），右侧放操作
private struct ExcerptSourceRow<Accessory: View>: View {
  let source: String
  let onSource: (() -> Void)?
  let help: String
  @ViewBuilder var accessory: Accessory
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: 10) {
      if let onSource {
        Button(action: onSource) { Text(source).lineLimit(1) }.buttonStyle(.plain).help(help)
      } else if help.isEmpty {
        Text(source).lineLimit(1)
      } else {
        // 跳不回去时（原文删了、也没有链接）悬停说明原因
        Text(source).lineLimit(1).help(help)
      }
      Spacer(minLength: 8)
      accessory
    }
    .font(.system(size: 11.5))
    .foregroundStyle(NoteColors.faint(dark))
  }
}

extension Excerpt {
  /// 主引文：你划的那一侧（列表、拷贝原文、长短判断用）。划在译文上时是选中的译文；只有一侧时用那一侧
  var mainQuote: String {
    if anchor.side == .translation, let t = quoteTranslated, !t.isEmpty { return t }
    return anchor.quoteText.isEmpty ? (quoteTranslated ?? "") : anchor.quoteText
  }
  /// 原文和译文都有（这时显示「对照 / 译文 / 原文」切换）
  var hasBothSides: Bool { !anchor.quoteText.isEmpty && !(quoteTranslated ?? "").isEmpty }
  /// 对照时译文在上（划在译文上）
  var leadsWithTranslation: Bool { anchor.side == .translation }

  /// 是否属于长摘录（多段或字数较多）：详情页自动降字号，读起来不压迫。按这个语言模式下大字显示的那段文字算
  func isLongQuote(_ mode: ExcerptLanguageMode) -> Bool {
    let text = primaryText(mode)
    return BilingualText.paragraphs(text).count > 1 || text.count > 180
  }

  /// 这个语言模式下大字显示的那段：原文模式是原文、译文模式是译文（缺哪侧就用另一侧），对照模式是划的那一侧
  func primaryText(_ mode: ExcerptLanguageMode) -> String {
    let original = anchor.quoteText
    let translated = quoteTranslated ?? ""
    switch mode {
    case .original: return original.isEmpty ? translated : original
    case .translation: return translated.isEmpty ? original : translated
    case .bilingual: return mainQuote
    }
  }

  /// 「文章标题 · 订阅源 · 日期」，书里的是「书名 · 作者 · 章名 · 日期」（原文章或书已删除时注明）
  func sourceText(withTime: Bool = false) -> String {
    let names = sourceNames
    var parts = [names.title.isEmpty ? "未命名文章" : names.title]
    if !names.detail.isEmpty { parts.append(names.detail) }
    parts.append(NoteDate.short(createdAt, withTime: withTime))
    if source == nil { parts.append(book == nil ? "原文已删除" : "这本书已删除") }
    return parts.joined(separator: " · ")
  }
}
