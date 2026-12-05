// 阅读页：打开文章 → DOMWorker 切段 → VersoReader.loadArticle（单例 WKWebView，不重新加载页面）→ 标为已读。
// S2 不做翻译：blocks 传空，桥接接口（applyBlock / setRunning / setMode / setPrintMode）保持完整，S3 接 TranslationService。

import AppKit
import Foundation
import VersoDOM
import VersoModels

@MainActor
@Observable
final class ReaderStore {
  weak var app: AppStore?
  let bridge = ReaderBridge()
  private let articles: (any ArticleService)?
  private let worker: DOMWorker?

  private(set) var article: Article?
  private(set) var loadingId: Int64?
  private(set) var error: String?
  private(set) var fetchingFullText = false
  /// 最近一次打开的耗时（S2-16 记录）
  private(set) var lastOpenMs: Double?
  private var openTask: Task<Void, Never>?
  /// 最近切过段的文章（按正文缓存，正文变了自动失效）；J/K 的下一篇会提前切好
  @ObservationIgnored private var segCache: [(id: Int64, html: String, seg: Segmented)] = []
  @ObservationIgnored private var prefetchTask: Task<Void, Never>?

  init(articles: (any ArticleService)?, worker: DOMWorker?) {
    self.articles = articles
    self.worker = worker
    bridge.onMessage = { [weak self] msg in self?.handle(msg) }
  }

  var feed: Feed? { article.flatMap { app?.feedsById[$0.item.feedId] } }

  // MARK: - 打开

  func open(_ id: Int64?) {
    openTask?.cancel()
    prefetchTask?.cancel()
    error = nil
    guard let id else {
      article = nil
      loadingId = nil
      return
    }
    loadingId = id
    openTask = Task { await load(id, markRead: true) }
  }

  private func load(_ id: Int64, markRead: Bool) async {
    guard let articles, let worker else { return }
    let t0 = ContinuousClock.now
    do throws(VersoError) {
      var a = try await articles.get(id)
      let seg = try await segment(a, worker)
      let segMs = millis(since: t0)
      guard !Task.isCancelled else { return }
      if markRead, !a.item.isRead {
        a.item.isRead = true
        app?.list.setRead(id, true)
      }
      let payload = ReaderBridge.LoadPayload(
        articleId: a.id, segmentedHtml: seg.segmentedHtml, blocks: [:], running: false, mode: "bilingual", lang: "en",
        header: header(for: a))
      await bridge.loadArticle(payload)
      guard !Task.isCancelled else { return }
      article = a
      loadingId = nil
      lastOpenMs = millis(since: t0)
      Log.info(String(format: "打开文章 %lld：读取+切段 %.1f ms，上屏 %.1f ms（%d 段）", id, segMs, lastOpenMs!, seg.blocks.count))
      prefetchNeighbor(of: id)
    } catch {
      guard !Task.isCancelled else { return }
      loadingId = nil
      article = nil
      self.error = error.message
    }
  }

  private func segment(_ a: Article, _ worker: DOMWorker) async throws(VersoError) -> Segmented {
    if let hit = segCache.first(where: { $0.id == a.id && $0.html == a.contentHtml }) { return hit.seg }
    let seg = try await worker.segment(a.contentHtml)
    segCache.removeAll { $0.id == a.id }
    segCache.append((a.id, a.contentHtml, seg))
    if segCache.count > 8 { segCache.removeFirst() }
    return seg
  }

  /// 打开后顺手把列表里的下一篇切好（JSContext 串行，只预取一篇，避免挡住用户的下一次点击太久）
  private func prefetchNeighbor(of id: Int64) {
    prefetchTask?.cancel()
    guard let rows = app?.list.rows, let i = rows.firstIndex(where: { $0.id == id }), i + 1 < rows.count,
      let articles, let worker
    else { return }
    let next = rows[i + 1].id
    prefetchTask = Task {
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled, let a = try? await articles.get(next) else { return }
      _ = try? await segment(a, worker)
    }
  }

  private func header(for a: Article) -> ReaderBridge.Header {
    let f = app?.feedsById[a.item.feedId]
    let untitled = ArticleListStore.isUntitled(a.item.title)
    let reading: String
    if let audio = a.item.audio {
      reading = (audio.durationSec ?? 0) > 0 ? Self.humanDuration(audio.durationSec!) : ""
    } else {
      reading = "预计阅读 \(max(1, Int((Double(a.wordCount) / 230).rounded()))) 分钟"
    }
    return ReaderBridge.Header(
      title: untitled ? "" : a.item.title, titleZh: untitled ? nil : a.item.titleZh, url: a.url,
      feedId: f?.id, feedTitle: f?.title, feedIcon: f?.iconUrl, author: a.author,
      dateText: TimeText.relative(a.item.publishedAt), dateTitle: TimeText.fullDate(a.item.publishedAt), readingText: reading,
      summaryOnly: !a.isFullText && a.wordCount < 80 && a.url != nil)
  }

  static func humanDuration(_ sec: Int) -> String {
    let total = max(1, Int((Double(sec) / 60).rounded()))
    let h = total / 60, m = total % 60
    if h <= 0 { return "\(total) 分钟" }
    return m > 0 ? "\(h) 小时 \(m) 分钟" : "\(h) 小时"
  }

  // MARK: - 状态同步（列表改了已读/星标时调用）

  func patch(_ id: Int64, read: Bool?, starred: Bool?) {
    guard article?.id == id else { return }
    if let read { article?.item.isRead = read }
    if let starred { article?.item.isStarred = starred }
  }

  // MARK: - 操作

  func fetchFullText() {
    guard let articles, let a = article, a.url != nil, !fetchingFullText else { return }
    fetchingFullText = true
    Task {
      defer { fetchingFullText = false }
      do throws(VersoError) {
        _ = try await articles.fetchFullText(a.id)
        app?.show("已抓取全文")
        if article?.id == a.id { await load(a.id, markRead: false) }
      } catch {
        app?.show(error.message, action: "在浏览器中打开") { self.app?.openExternal(a.url) }
      }
    }
  }

  func scrollPage(up: Bool) {
    Task { await bridge.scrollPage(up: up) }
  }

  func applyAppearance(_ s: VersoModels.Settings) {
    let a = ReaderBridge.Appearance(
      font: s.readerFont.rawValue, fontSize: s.readerFontSize, lineHeight: s.readerLineHeight.rawValue,
      accent: s.accentColor.rawValue, quoteStyle: s.translationQuoteStyle, scheme: s.theme.rawValue, reduceMotion: s.reduceMotion)
    Task { await bridge.setAppearance(a) }
  }

  // MARK: - 阅读页消息

  private func handle(_ msg: ReaderBridge.Message) {
    switch msg {
    case .openImage(let src, let srcset, let linkHref):
      guard let pick = SrcsetParser.pickOriginalImage(src: src, srcset: srcset, linkHref: linkHref),
        let url = URL(string: pick.src)
      else { return }
      app?.image = ImageViewerItem(src: url, fallback: URL(string: pick.fallback))
    case .openFeed(let id):
      app?.select(.feed(id))
    case .fetchFullText:
      fetchFullText()
    case .retryBlock(let id):
      Log.info("重试段落 \(id)（S3 实现）")
    }
  }
}
