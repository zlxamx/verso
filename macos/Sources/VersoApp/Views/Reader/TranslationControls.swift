// 阅读页的翻译界面（Reader.tsx 顶栏与横幅）：显示方式切换、状态与进度、翻译 / 继续 / 停止 / 重试失败段落、
// NO_KEY / AUTH / BALANCE 横幅、超长文 / 重新翻译 / 清除译文的确认框。数据都来自 ReaderStore。

import SwiftUI
import VersoModels

/// 顶栏里的翻译按钮组（放在已读、星标等按钮之前）
struct TranslationToolbarItems: View {
  let reader: ReaderStore
  let showTokenEstimate: Bool

  var body: some View {
    if reader.article != nil {
      HStack(spacing: 6) {
        if reader.hasSome { modeButton }
        if reader.status == .doneWithFailures { failures }
        if reader.status == .running { running } else if showStart { startButton }
      }
      .fixedSize()
    }
  }

  private var showStart: Bool {
    (reader.status == .none || reader.status == .partial || reader.banner != nil) && reader.status != .doneWithFailures
  }

  private var modeButton: some View {
    let m = reader.mode
    return Button { reader.cycleMode() } label: { Label(m.label, systemImage: "character.book.closed").labelStyle(.titleAndIcon) }
      .help("点按切换显示方式，下一个：\(m.next.label)")
      .accessibilityLabel("显示方式：\(m.label)，点按切换")
  }

  private var failures: some View {
    HStack(spacing: 6) {
      Text("\(reader.counts.failed) 段翻译失败").font(.caption).foregroundStyle(.red)
      Button("重试失败的段落") { reader.start(.retryFailed) }
    }
  }

  private var running: some View {
    HStack(spacing: 6) {
      ProgressView().controlSize(.small)
      Text("正在翻译 \(reader.counts.done)/\(reader.counts.total) 段").font(.callout).monospacedDigit()
      Button("停止") { reader.stop() }.help("停止后，已翻好的段落会保留")
    }
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder private var startButton: some View {
    if let text = remainingText { Text(text).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
    Button { reader.translate() } label: {
      Label(reader.hasSome ? "继续翻译" : "翻译", systemImage: "translate").labelStyle(.titleAndIcon)
    }
    .disabled(!reader.translatable)
    .help(reader.translatable ? "" : reader.sourceIsChinese ? "这篇文章是中文的，不需要翻译" : "这篇文章没有需要翻译的英文段落")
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
  let reader: ReaderStore
  let showTokenEstimate: Bool

  var body: some View {
    let disabled = !reader.hasSome || reader.status == .running
    Button(showTokenEstimate && reader.hasSome ? "重新翻译（约 \(TokenText.format(reader.retranslateTokens)) tokens）…" : "重新翻译…") {
      reader.confirmRetranslate = true
    }
    .disabled(disabled)
    Button("清除译文…") { reader.confirmClear = true }.disabled(disabled)
    Divider()
  }
}

/// 顶栏下方的细进度条
struct TranslationProgressBar: View {
  let reader: ReaderStore

  var body: some View {
    if reader.status == .running, reader.counts.total > 0 {
      ProgressView(value: Double(reader.counts.done), total: Double(reader.counts.total))
        .progressViewStyle(.linear)
        .controlSize(.mini)
        .accessibilityHidden(true)
    }
  }
}

/// NO_KEY（蓝）/ AUTH、BALANCE（红）横幅
struct TranslationBanner: View {
  let reader: ReaderStore
  let error: VersoError
  @Environment(\.openSettings) private var openSettings

  private var info: (title: String, body: String, action: String, danger: Bool) {
    switch error.code {
    case .auth: ("无法翻译：API Key 未通过验证", "服务返回 401。请到设置里检查 API Key 和接口地址。本次没有产生费用。", "去设置", true)
    case .balance: ("翻译已停止：账户余额不足", "服务返回 402。充值后点「继续翻译」，已翻好的段落会保留。", "去 DeepSeek 充值", true)
    default: ("还没有设置 API Key", "Verso 用你自己的 DeepSeek API Key 翻译。在设置里填好后，回到这里点「翻译」即可。", "去设置", false)
    }
  }

  var body: some View {
    let i = info
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: "exclamationmark.circle").foregroundStyle(i.danger ? .red : Color.accentColor)
      VStack(alignment: .leading, spacing: 2) {
        Text(i.title).font(.callout.weight(.semibold))
        Text(i.body).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 8)
      Button(i.action) { act() }
      Button { reader.dismissBanner() } label: { Image(systemName: "xmark") }
        .buttonStyle(.borderless).help("关闭提示").accessibilityLabel("关闭提示")
    }
    .padding(.horizontal, 16).padding(.vertical, 10)
    .background((i.danger ? Color.red : Color.accentColor).opacity(0.10))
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
  @Bindable var reader: ReaderStore

  func body(content: Content) -> some View {
    content
      .alert("这篇文章很长", isPresented: $reader.confirmLong) {
        Button("取消", role: .cancel) {}
        Button("翻译全文") { reader.start(.continue) }.keyboardShortcut(.defaultAction)
      } message: {
        Text("还有 \(reader.remaining) 段没翻，预计消耗约 \(TokenText.format(reader.estimatedTokens)) tokens。翻译过程中可以随时停止，已翻好的段落会保留。")
      }
      .alert("重新翻译整篇", isPresented: $reader.confirmRetranslate) {
        Button("取消", role: .cancel) {}
        Button("重新翻译") { reader.start(.retranslate) }.keyboardShortcut(.defaultAction)
      } message: {
        Text("已有的译文会被替换，预计消耗约 \(TokenText.format(reader.retranslateTokens)) tokens。")
      }
      .alert("清除译文", isPresented: $reader.confirmClear) {
        Button("保留", role: .cancel) {}
        Button("清除译文", role: .destructive) { reader.clearTranslation() }
      } message: {
        Text("这篇文章已翻好的译文会被删除。想再看译文，需要重新翻译，会再次消耗 tokens。")
      }
  }
}

/// tokens 数字格式：与 format.ts 的 toLocaleString('en-US') 相同（千分位逗号）
enum TokenText {
  static func format(_ n: Int) -> String {
    n.formatted(.number.locale(Locale(identifier: "en_US")))
  }
}
