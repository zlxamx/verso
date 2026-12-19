// 空状态（没有订阅时）：「还没有订阅」+ 导入 OPML（主按钮）+ 添加订阅源；没填 DeepSeek Key 时下面多一张提醒卡片。
import SwiftUI

struct FeedsEmptyView: View {
  let apiKeyConfigured: Bool
  let dialogs: FeedsDialogState

  var body: some View {
    ScrollView {
      VStack(spacing: 36) {
        intro
        if !apiKeyConfigured { FeedsApiKeyCard() }
      }
      .padding(.horizontal, 16)
      .padding(.top, 56)
    }
    .background(Color(.systemGroupedBackground))
  }

  private var intro: some View {
    VStack(spacing: 0) {
      Image(systemName: "dot.radiowaves.up.forward")
        .font(.system(size: 48, weight: .light))
        .foregroundStyle(.secondary)
      Text("还没有订阅").font(.title3.weight(.semibold)).padding(.top, 14)
      Text("从 Mac 版或其他阅读器导出 OPML 文件，在这里导入；也可以直接添加一个网站。")
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(.top, 8)
      Button { dialogs.importingOPML = true } label: {
        Text("导入 OPML").font(.headline).foregroundStyle(Color(.onAccent)).frame(maxWidth: .infinity, minHeight: 40)
      }
      .buttonStyle(.borderedProminent)
      .padding(.top, 24)
      Button { dialogs.addingFeed = true } label: {
        Text("添加订阅源").frame(maxWidth: .infinity, minHeight: 40)
      }
      .buttonStyle(.bordered)
      .padding(.top, 10)
    }
    .padding(.horizontal, 16)
  }
}

private struct FeedsApiKeyCard: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("还没填 DeepSeek API Key").font(.subheadline.weight(.semibold))
      Text("不填也能阅读，填了才能双语翻译。Key 只存在这台 iPhone 的钥匙串里。")
        .font(.footnote)
        .foregroundStyle(.secondary)
      NavigationLink("去填写", value: Route.settings)
        .font(.subheadline.weight(.medium))
        .padding(.top, 6)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 16)
    .padding(.vertical, 14)
    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
  }
}
