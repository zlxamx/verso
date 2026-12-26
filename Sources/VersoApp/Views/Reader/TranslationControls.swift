// 阅读页的翻译界面（路线 A）：软强调色胶囊「翻译 / 继续翻译」、不可译文章自动隐藏、
// 紧凑「对照 / 译文 / 原文」切换、2pt 极细贴边进度线、横幅与确认框。文章（ReaderStore）和书的一章（ChapterTranslation）共用。

import SwiftUI
import VersoModels

/// 顶栏里的翻译按钮组（放在已读、星标等按钮之前）
struct TranslationToolbarItems: View {
  let reader: any TranslationControlling
  let showTokenEstimate: Bool

  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    if reader.hasContent {
      HStack(spacing: 6) {
        if reader.hasSome { modeButton }
        if reader.status == .doneWithFailures { failures }
        if reader.status == .running {
          running
        } else if showStart && reader.translatable {
          startButton
        }
      }
      .fixedSize()
    }
  }

  private var showStart: Bool {
    (reader.status == .none || reader.status == .partial || reader.banner != nil) && reader.status != .doneWithFailures
  }

  private var modeButton: some View {
    let m = reader.mode
    return Button {
      reader.cycleMode()
    } label: {
      HStack(spacing: 4) {
        Image(systemName: VersoSymbols.translate).font(.system(size: 12.5))
        Text(m.label)
      }
    }
    .buttonStyle(.verso(.secondary, size: .sm))
    .help("点按切换显示方式，下一个：\(m.next.label)")
    .accessibilityLabel("显示方式：\(m.label)，点按切换")
  }

  private var failures: some View {
    HStack(spacing: 6) {
      Text("\(reader.counts.failed) 段翻译失败")
        .font(.system(size: 12))
        .foregroundStyle(VersoPalette.danger(isDark))
      Button("重试失败段落") { reader.start(.retryFailed) }
        .buttonStyle(.verso(.secondary, size: .sm))
    }
  }

  private var running: some View {
    HStack(spacing: 6) {
      HStack(spacing: 6) {
        ProgressView().controlSize(.small).scaleEffect(0.7)
        Text("正在翻译 \(reader.counts.done)/\(reader.counts.total) 段")
          .font(.system(size: 12, weight: .medium).monospacedDigit())
          .foregroundStyle(accent.strongColor(dark: isDark))
      }
      .padding(.horizontal, 11)
      .frame(height: 28)
      .background(accent.softColor(dark: isDark), in: Capsule())

      Button("停止") { reader.stop() }
        .buttonStyle(.verso(.secondary, size: .sm))
        .help("停止后，已翻好的段落会保留")
    }
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder private var startButton: some View {
    if let text = remainingText {
      Text(text)
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(VersoPalette.faint(isDark))
        .padding(.trailing, 2)
    }
    Button {
      reader.translate()
    } label: {
      HStack(spacing: 5) {
        Image(systemName: VersoSymbols.translate).font(.system(size: 13))
        Text(reader.hasSome ? "继续翻译" : "翻译")
      }
    }
    .buttonStyle(.verso(.soft, size: .sm))
  }

  /// 部分已译时总显示「剩 N 段」；预计 tokens 只在设置打开「显示预计 tokens」时显示
  private var remainingText: String? {
    guard reader.translatable, reader.remaining > 0 else { return nil }
    let tokens = showTokenEstimate ? "约 \(TokenText.format(reader.estimatedTokens)) tokens" : nil
    if reader.hasSome { return ["剩 \(reader.remaining) 段", tokens].compactMap { $0 }.joined(separator: " · ") }
    return tokens
  }
}

/// 「更多操作」菜单里的翻译项
struct TranslationMenuItems: View {
  let reader: any TranslationControlling

  var body: some View {
    let disabled = !reader.hasSome || reader.status == .running
    Button("重新翻译…") { reader.confirmRetranslate = true }.disabled(disabled)
    Button("清除译文…") { reader.confirmClear = true }.disabled(disabled)
    Divider()
  }
}

/// 顶栏底部的 2pt 极细强调色进度线（对齐原版 h-0.5 bg-accent）
struct TranslationProgressBar: View {
  let reader: any TranslationControlling
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent
  @Environment(\.versoReduceMotion) private var reduceMotion

  var body: some View {
    if reader.status == .running, reader.counts.total > 0 {
      let ratio = min(1.0, max(0.0, Double(reader.counts.done) / Double(reader.counts.total)))
      GeometryReader { geo in
        Rectangle()
          .fill(accent.color(dark: scheme == .dark))
          .frame(width: geo.size.width * ratio, height: 2)
          .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: ratio)
      }
      .frame(height: 2)
      .accessibilityHidden(true)
    }
  }
}

/// NO_KEY（蓝）/ AUTH、BALANCE（红）横幅
struct TranslationBanner: View {
  let reader: any TranslationControlling
  let error: VersoError
  @Environment(\.openSettings) private var openSettings
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  private var isDark: Bool { scheme == .dark }

  private var info: (title: String, body: String, action: String, danger: Bool) {
    switch error.code {
    case .auth: ("无法翻译：API Key 未通过验证", "服务返回 401。请到设置里检查 API Key 和接口地址。本次没有产生费用。", "去设置", true)
    case .balance: ("翻译已停止：账户余额不足", "服务返回 402。充值后点「继续翻译」，已翻好的段落会保留。", "去 DeepSeek 充值", true)
    default: ("还没有设置 API Key", "Verso 用你自己的 DeepSeek API Key 翻译。在设置里填好后，回到这里点「翻译」即可。", "去设置", false)
    }
  }

  var body: some View {
    let i = info
    HStack(alignment: .center, spacing: 12) {
      Image(systemName: "exclamationmark.circle")
        .font(.system(size: 16))
        .foregroundStyle(i.danger ? VersoPalette.danger(isDark) : accent.color(dark: isDark))
      VStack(alignment: .leading, spacing: 2) {
        Text(i.title)
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(VersoPalette.ink(isDark))
        Text(i.body)
          .font(.system(size: 12.5))
          .foregroundStyle(VersoPalette.muted(isDark))
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 8)
      Button(i.action) { act() }
        .buttonStyle(.verso(.secondary, size: .sm))
      VersoIconButton(systemImage: "xmark", helpText: "关闭提示", size: 26, iconSize: 12) {
        reader.dismissBanner()
      }
    }
    .padding(.leading, 22)
    .padding(.trailing, 14)
    .padding(.vertical, 11)
    .background(i.danger ? VersoPalette.dangerSoft(isDark) : accent.softColor(dark: isDark))
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(.isStaticText)
  }

  private func act() {
    if error.code == .balance {
      NSWorkspace.shared.open(URL(string: "https://platform.deepseek.com")!)
    } else {
      reader.app?.settingsTab = "translation"
      openSettings()
    }
  }
}

/// 三个确认框挂在正文栏上
struct TranslationDialogs: ViewModifier {
  let reader: any TranslationControlling


  func body(content: Content) -> some View {
    content
      .alert("\(reader.isChapter ? "这一章" : "这篇文章")很长", isPresented: Binding(get: { reader.confirmLong }, set: { reader.confirmLong = $0 })) {
        Button("取消", role: .cancel) {}
        Button(reader.isChapter ? "翻译这一章" : "翻译全文") { reader.start(.continue) }.keyboardShortcut(.defaultAction)
      } message: {
        Text("还有 \(reader.remaining) 段没翻，预计消耗约 \(TokenText.format(reader.estimatedTokens)) tokens。翻译过程中可以随时停止，已翻好的段落会保留。")
      }
      .alert(reader.isChapter ? "重新翻译这一章" : "重新翻译整篇", isPresented: Binding(get: { reader.confirmRetranslate }, set: { reader.confirmRetranslate = $0 })) {
        Button("取消", role: .cancel) {}
        Button("重新翻译") { reader.start(.retranslate) }.keyboardShortcut(.defaultAction)
      } message: {
        Text("已有的译文会被替换，预计消耗约 \(TokenText.format(reader.retranslateTokens)) tokens。")
      }
      .alert("清除译文", isPresented: Binding(get: { reader.confirmClear }, set: { reader.confirmClear = $0 })) {
        Button("保留", role: .cancel) {}
        Button("清除译文", role: .destructive) { reader.clearTranslation() }
      } message: {
        Text("\(reader.isChapter ? "这一章" : "这篇文章")已翻好的译文会被删除。想再看译文，需要重新翻译，会再次消耗 tokens。")
      }
  }
}

/// tokens 数字格式：与 format.ts 的 toLocaleString('en-US') 相同（千分位逗号）
enum TokenText {
  static func format(_ n: Int) -> String {
    n.formatted(.number.locale(Locale(identifier: "en_US")))
  }
}
