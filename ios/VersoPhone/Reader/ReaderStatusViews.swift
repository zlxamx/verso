// 阅读页的翻译状态。顶部（顶栏下面）：横幅（没填 Key / Key 不对 / 余额不足，文案同 Mac 的 TranslationBanner）、
// 一行提示（离线、超时等没开始成的翻译，带重试）、打开中的转圈；底部（底栏上面）：翻译进度胶囊（可停止）、失败段落数（可重试），
// 放在底部是为了不压住标题。
// 逐段的「翻译中」骨架和「重试」按钮在网页里（reader-bridge.js），与 Mac 相同。
import SwiftUI
import VersoModels

struct ReaderStatusStack: View {
  let store: ReaderStore
  var openSettings: () -> Void

  var body: some View {
    VStack(spacing: 8) {
      if let e = store.banner {
        TranslationBanner(error: e, openSettings: openSettings, dismiss: store.dismissBanner)
      } else if let n = store.notice {
        ReaderNotice(text: n, retry: store.translatable ? { store.translate() } : nil, dismiss: store.dismissNotice)
      }
      if store.article == nil {
        if let e = store.error {
          Text(e).font(.callout).foregroundStyle(.secondary).padding(.top, 120)
        } else {
          ProgressView().controlSize(.large).padding(.top, 160)
        }
      }
      Spacer(minLength: 0)
      if store.status == .running, store.counts.total > 0 {
        TranslationProgressPill(done: store.counts.done, total: store.counts.total, stop: store.stopTranslation)
      } else if store.status == .doneWithFailures {
        FailuresPill(failed: store.counts.failed) { store.startTranslation(.retryFailed) }
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
  }
}

struct TranslationBanner: View {
  let error: VersoError
  var openSettings: () -> Void
  var dismiss: () -> Void
  @Environment(\.openURL) private var openURL

  private var info: (title: String, body: String, action: String, danger: Bool) {
    switch error.code {
    case .auth: ("无法翻译：API Key 未通过验证", "服务返回 401。请到设置里检查 API Key 和接口地址。本次没有产生费用。", "去设置", true)
    case .balance: ("翻译已停止：账户余额不足", "服务返回 402。充值后回来重新打开文章，已翻好的段落会保留。", "去 DeepSeek 充值", true)
    default: ("还没有设置 API Key", "Verso 用你自己的 DeepSeek API Key 翻译。在设置里填好后回到这里，会接着翻译。", "去设置", false)
    }
  }

  var body: some View {
    let i = info
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline) {
        Image(systemName: "exclamationmark.circle").foregroundStyle(i.danger ? Color.red : Color.accentColor)
        Text(i.title).font(.subheadline.weight(.semibold))
        Spacer(minLength: 4)
        Button("关闭提示", systemImage: "xmark", action: dismiss)
          .labelStyle(.iconOnly)
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
      Text(i.body).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Button(i.action, action: act).buttonStyle(.bordered).controlSize(.small)
    }
    .padding(12)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    .accessibilityElement(children: .contain)
  }

  private func act() {
    if error.code == .balance {
      openURL(URL(string: "https://platform.deepseek.com")!)
    } else {
      openSettings()
    }
  }
}

struct ReaderNotice: View {
  let text: String
  var retry: (() -> Void)?
  var dismiss: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      Text(text).font(.footnote).foregroundStyle(.primary).lineLimit(2)
      Spacer(minLength: 4)
      if let retry { Button("重试", action: retry).font(.footnote.weight(.semibold)) }
      Button("关闭提示", systemImage: "xmark", action: dismiss).labelStyle(.iconOnly).font(.footnote).foregroundStyle(.secondary)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
  }
}

struct TranslationProgressPill: View {
  let done: Int
  let total: Int
  var stop: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      ProgressView().controlSize(.mini)
      Text("正在翻译 \(done)/\(total) 段").font(.caption.weight(.medium).monospacedDigit())
      Button("停止", action: stop).font(.caption.weight(.semibold))
    }
    .padding(.horizontal, 12)
    .frame(height: 30)
    .background(.regularMaterial, in: Capsule())
    .frame(maxWidth: .infinity, alignment: .center)
  }
}

struct FailuresPill: View {
  let failed: Int
  var retry: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Text("\(failed) 段翻译失败").font(.caption).foregroundStyle(.red)
      Button("重试失败段落", action: retry).font(.caption.weight(.semibold))
    }
    .padding(.horizontal, 12)
    .frame(height: 30)
    .background(.regularMaterial, in: Capsule())
    .frame(maxWidth: .infinity, alignment: .center)
  }
}
