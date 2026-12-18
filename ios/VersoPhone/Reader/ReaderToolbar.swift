// 阅读页的系统顶栏 / 底栏（设计稿 Main.dc.html）：
// 顶栏：返回（系统，带上一页标题）、源名（导航标题）、右上角「⋯」菜单；
// 底栏：星标、「对照 / 译文 / 原文」分段控件、「Aa」。
// M4：有选区（store.selection != nil）时底栏要换成摘录栏——在 bottomBar 里按 store.selection 分支即可，栏本身不会收起。
import SwiftUI

struct ReaderToolbar: ToolbarContent {
  @Bindable var store: ReaderStore
  @Binding var showAppearance: Bool

  var body: some ToolbarContent {
    ToolbarItem(placement: .topBarTrailing) { ReaderMoreMenu(store: store) }
    ToolbarItem(placement: .bottomBar) { StarButton(store: store) }
    ToolbarItem(placement: .bottomBar) { ReadModePicker(store: store) }
    ToolbarItem(placement: .bottomBar) {
      Button {
        showAppearance = true
      } label: {
        Text("Aa").font(.system(size: 17, weight: .medium))
      }
      .accessibilityLabel("字号与字体")
    }
  }
}

private struct StarButton: View {
  let store: ReaderStore

  var body: some View {
    let starred = store.article?.item.isStarred ?? false
    Button(action: store.toggleStar) {
      Image(systemName: starred ? "star.fill" : "star")
        .foregroundStyle(starred ? Color.yellow : Color.accentColor)
    }
    .disabled(store.article == nil)
    .accessibilityLabel(starred ? "取消星标" : "星标")
  }
}

/// 双语模式。文章不可译（中文为主、没有可译段落）时整组禁用
struct ReadModePicker: View {
  let store: ReaderStore

  var body: some View {
    Picker("双语模式", selection: Binding(get: { store.mode }, set: { store.setMode($0) })) {
      ForEach(ReadMode.allCases) { Text($0.label).tag($0) }
    }
    .pickerStyle(.segmented)
    .frame(minWidth: 200, idealWidth: 240)
    .disabled(!store.translatable)
  }
}

/// 右上角「⋯」：在 Safari 中打开 / 标为未读 / 重新翻译 / 分享…（翻译中多一项「停止翻译」）
private struct ReaderMoreMenu: View {
  let store: ReaderStore
  @Environment(\.openURL) private var openURL

  private var url: URL? {
    guard let s = store.article?.url, let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return nil }
    return u
  }

  var body: some View {
    Menu {
      Button("在 Safari 中打开", systemImage: "safari") { if let url { openURL(url) } }
        .disabled(url == nil)
      Button("标为未读", systemImage: "circle", action: store.markUnread)
        .disabled(store.article?.item.isRead == false)
      if store.status == .running {
        Button("停止翻译", systemImage: "stop.circle", action: store.stopTranslation)
      } else {
        Button("重新翻译", systemImage: "arrow.clockwise") { store.confirmRetranslate = true }
          .disabled(!store.hasSome)
      }
      if let url {
        ShareLink(item: url, subject: Text(store.article?.item.title ?? "")) { Label("分享…", systemImage: "square.and.arrow.up") }
      }
    } label: {
      Image(systemName: "ellipsis")
    }
    .accessibilityLabel("更多")
  }
}
