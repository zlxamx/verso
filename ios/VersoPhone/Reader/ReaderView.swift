// 阅读页（M3）。入口 ReaderView(articleId:excerptId:)：excerptId 非空时（从笔记列表来）高亮画好后滚到那一句。
// 结构：ReaderStore（状态、翻译、桥）+ ReaderWebView（WKWebView，盖满屏幕）+ 系统顶栏 / 底栏（往下读自动收起）。
// 设计稿 docs/design/mobile/Main.dc.html；资源在 App bundle 的 reader/ 子目录，手机样式 reader-phone.css 在根目录。
import SwiftUI

struct ReaderView: View {
  let articleId: Int64
  var excerptId: Int64?

  @Environment(PhoneEnvironment.self) private var env
  @State private var store: ReaderStore?

  var body: some View {
    Group {
      if let store {
        ReaderScreen(store: store)
      } else {
        Color(uiColor: .systemBackground)
      }
    }
    .onAppear {
      if store == nil { store = ReaderStore(articleId: articleId, excerptId: excerptId, env: env) }
    }
  }
}

struct ReaderScreen: View {
  @Bindable var store: ReaderStore
  /// 摘录栏 / 记想法面板 / 点已有高亮（M4）
  @State private var excerpts: ReaderExcerptStore

  init(store: ReaderStore) {
    self.store = store
    _excerpts = State(initialValue: ReaderExcerptStore(reader: store))
  }
  @Environment(Router.self) private var router
  @Environment(\.openURL) private var openURL
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @State private var showAppearance = false
  @State private var statusBarHeight: CGFloat = 0
  @State private var stackIndex: Int?
  /// 进来的那个列表；首次出现时取走，之后别的列表打开文章不影响这一层
  @State private var sequence = WeakSequence()

  private var reduceMotion: Bool { systemReduceMotion || store.settings.reduceMotion }

  var body: some View {
    ZStack(alignment: .top) {
      ReaderWebView(bridge: store.bridge) { insets in
        Task { @MainActor in
          if statusBarHeight != insets.top { statusBarHeight = insets.top }
          await store.bridge.setInsets(top: insets.top + 58, bottom: insets.bottom + 98)
        }
      }
      .ignoresSafeArea()
      ReaderStatusStack(store: store, openSettings: { router.push(.settings) })
      if store.barsHidden { StatusBarScrim(height: statusBarHeight) }
    }
    .overlay(alignment: .bottom) { ExcerptOverlay(excerpts: excerpts) }
    .navigationTitle(store.feed?.title ?? "")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { ReaderToolbar(store: store, excerpts: excerpts, showAppearance: $showAppearance) }
    .toolbar(store.barsHidden ? .hidden : .visible, for: .navigationBar, .bottomBar)
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: store.barsHidden)
    .sheet(isPresented: $showAppearance) { ReaderAppearancePanel(store: store) }
    .modifier(ReaderDialogs(store: store))
    .modifier(ExcerptDialogs(excerpts: excerpts))
    .onAppear(perform: appear)
    .onDisappear(perform: disappear)
    .task(id: store.article?.id) {
      if let s = sequence.value { await store.showNext(from: s) }
    }
    .onChange(of: systemReduceMotion, initial: true) { _, on in store.setSystemReduceMotion(on) }
  }

  private func appear() {
    if stackIndex == nil {
      stackIndex = Self.stackIndex(in: router.path, articleId: store.articleId)
      sequence.value = store.openedFromExcerpt ? nil : router.sequence
    }
    store.openNext = { id in
      guard let stackIndex, let s = sequence.value else { return }
      router.replaceReader(at: stackIndex, with: id, from: s)
    }
    store.openURL = { openURL($0) }
    store.openFeed = { router.push(.articles(.feed($0))) }
    store.start()
    store.resumeAfterSettings()
  }

  /// 被盖住（去设置、去订阅源）时不停；真正从导航栈移除时才停翻译。
  /// 按首次出现时的栈位置匹配，避免栈里同时存在同一篇文章的两层阅读页时内层漏调 leave()
  private func disappear() {
    if !Self.isStillInStack(path: router.path, stackIndex: stackIndex, articleId: store.articleId) {
      store.leave()
      if let stackIndex, router.path.count <= stackIndex { sequence.value?.returned() }
    }
  }

  static func stackIndex(in path: [Route], articleId: Int64) -> Int? {
    path.lastIndex {
      if case .reader(let id, _) = $0 { return id == articleId }
      return false
    }
  }

  static func isStillInStack(path: [Route], stackIndex: Int?, articleId: Int64) -> Bool {
    if let idx = stackIndex {
      guard path.indices.contains(idx), case .reader(let id, _) = path[idx] else { return false }
      return id == articleId
    }
    return path.contains {
      if case .reader(let id, _) = $0 { return id == articleId }
      return false
    }
  }
}

private final class WeakSequence {
  weak var value: (any ReadingSequence)?
}

/// 栏收起后状态栏下面垫一条模糊底，正文不和时间、电量叠在一起
private struct StatusBarScrim: View {
  let height: CGFloat

  var body: some View {
    Rectangle()
      .fill(.bar)
      .frame(height: height)
      .ignoresSafeArea(edges: .top)
      .frame(maxHeight: .infinity, alignment: .top)
      .allowsHitTesting(false)
      .transition(.opacity)
  }
}

/// 超长文确认、重新翻译确认（与 Mac 文案相同）
private struct ReaderDialogs: ViewModifier {
  @Bindable var store: ReaderStore

  func body(content: Content) -> some View {
    content
      .alert("这篇文章很长", isPresented: $store.confirmLong) {
        Button("取消", role: .cancel) {}
        Button("翻译全文") { store.startTranslation(.continue) }
      } message: {
        Text("还有 \(store.remaining) 段没翻，预计消耗约 \(TokenText.format(store.estimatedTokens)) tokens。翻译过程中可以随时停止，已翻好的段落会保留。")
      }
      .alert("重新翻译整篇", isPresented: $store.confirmRetranslate) {
        Button("取消", role: .cancel) {}
        Button("重新翻译") { store.startTranslation(.retranslate) }
      } message: {
        Text("已有的译文会被替换，预计消耗约 \(TokenText.format(store.retranslateTokens)) tokens。")
      }
  }
}

/// tokens 数字格式：千分位逗号（同 Mac）
enum TokenText {
  static func format(_ n: Int) -> String {
    n.formatted(.number.locale(Locale(identifier: "en_US")))
  }
}
