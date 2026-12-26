// 翻译控件要的状态和操作。文章由 ReaderStore 提供，书的一章由 ChapterTranslation 提供；控件见 TranslationControls.swift。

import Foundation
import VersoModels

@MainActor
protocol TranslationControlling: AnyObject, Observable {
  var app: AppStore? { get }
  var hasContent: Bool { get }
  /// 文案用：这一章 / 这篇文章
  var isChapter: Bool { get }
  var status: TranslationStatus { get }
  var counts: TranslationCounts { get }
  var hasSome: Bool { get }
  var translatable: Bool { get }
  var remaining: Int { get }
  var estimatedTokens: Int { get }
  var retranslateTokens: Int { get }
  var banner: VersoError? { get }
  var mode: ReadMode { get }
  var confirmLong: Bool { get set }
  var confirmRetranslate: Bool { get set }
  var confirmClear: Bool { get set }
  func translate()
  func start(_ mode: TranslateMode)
  func stop()
  func clearTranslation()
  func cycleMode()
  func dismissBanner()
}

/// 按章翻译。一章的正文不会变，所以比文章简单：没有换正文、没有标题译文。
@MainActor
@Observable
final class ChapterTranslation: TranslationControlling {
  weak var app: AppStore?
  @ObservationIgnored private let page: any BookPage
  @ObservationIgnored private let service: any TranslationService

  private(set) var chapterId: Int64?
  private var title = ""
  private(set) var status: TranslationStatus = .none
  private(set) var counts = TranslationCounts(total: 0, done: 0, failed: 0)
  private(set) var estimate: Estimate?
  private(set) var banner: VersoError?
  private(set) var sourceIsChinese = false
  /// 换章后保持：一直看对照的人不用每章再切
  private(set) var mode: ReadMode = .bilingual
  var confirmLong = false
  var confirmRetranslate = false
  var confirmClear = false
  @ObservationIgnored private var blocks: [String: BlockView] = [:]

  init(page: any BookPage, service: any TranslationService) {
    self.page = page
    self.service = service
  }

  var hasContent: Bool { chapterId != nil }
  var isChapter: Bool { true }
  var hasSome: Bool { counts.done > 0 }
  var translatable: Bool { counts.total > 0 && !sourceIsChinese }
  var remaining: Int { estimate?.remainingBlocks ?? 0 }
  var estimatedTokens: Int { (estimate?.inputTokens ?? 0) + (estimate?.outputTokens ?? 0) }
  var retranslateTokens: Int { (estimate?.inputTokens ?? 0) + counts.total * 120 }

  // MARK: - 换章

  /// 换到这一章（正文马上要画到网页上）
  func show(_ v: TranslationView, chapter: BookChapter) {
    if chapterId != chapter.id { banner = nil }
    chapterId = chapter.id
    title = chapter.title
    apply(v)
    Task { await refreshEstimate(chapter.id) }
  }

  /// 离开这一章或这本书：正在翻译就停下，已翻好的保留
  func leave() {
    guard let id = chapterId, status == .running else { return }
    status = .partial
    Task { await service.stop(.chapter(id)) }
    app?.show("已停止翻译「\(String(title.prefix(30)))」，保留已译 \(counts.done) 段")
  }

  private func apply(_ v: TranslationView) {
    blocks = v.blocks
    status = v.status
    counts = v.counts
    sourceIsChinese = v.sourceIsChinese
  }

  private func refreshEstimate(_ id: Int64) async {
    guard let e = try? await service.estimate(.chapter(id)), chapterId == id else { return }
    estimate = e
  }

  // MARK: - 事件

  func handle(_ e: VersoEvent) {
    switch e {
    case .translationBlock(.chapter(let id), let blockId, let block) where id == chapterId:
      blocks[blockId] = block
      let running = status == .running
      Task { await page.applyBlock(blockId, block, running: running) }
    case .translationStatus(.chapter(let id), let s, let c) where id == chapterId:
      let was = status
      status = s
      counts = c
      if s == .running, was != .running { Task { await page.setRunning(true) } }
      // 结束（含停止、失败）：重新取一次，补上失败原因和剩余估算
      if s != .running { Task { await sync(id) } }
    case .translationFatal(.chapter(let id), let error) where id == chapterId:
      banner = error
    default: break
    }
  }

  /// 按最新的译文逐段对齐网页，不动滚动位置
  private func sync(_ id: Int64) async {
    guard let v = try? await service.view(.chapter(id)), chapterId == id else { return }
    let old = blocks
    apply(v)
    let running = v.status == .running
    await page.setRunning(running)
    for (blockId, b) in v.blocks where old[blockId] != b {
      guard chapterId == id else { return }
      await page.applyBlock(blockId, b, running: running)
    }
    await refreshEstimate(id)
  }

  // MARK: - 操作

  func translate() {
    if estimate?.needsConfirm == true { confirmLong = true } else { start(.continue) }
  }

  func start(_ mode: TranslateMode) {
    guard let id = chapterId else { return }
    banner = nil
    Task {
      let ids = await page.visibleBlockIds()
      guard chapterId == id else { return }
      do throws(VersoError) {
        try await service.start(.chapter(id), mode: mode, priorityBlockIds: ids)
      } catch {
        report(error)
      }
    }
  }

  func stop() {
    guard let id = chapterId else { return }
    Task { await service.stop(.chapter(id)) }
  }

  func clearTranslation() {
    guard let id = chapterId else { return }
    Task {
      do throws(VersoError) {
        try await service.clear(.chapter(id))
        await sync(id)
      } catch {
        report(error)
      }
    }
  }

  func retry(_ blockId: String) {
    guard let id = chapterId else { return }
    banner = nil
    // 先标成「等待中」：再次失败时网页才会画出新的「重试」按钮（同样的失败状态不会重画）
    let pending = BlockView(status: .pending)
    blocks[blockId] = pending
    Task {
      await page.applyBlock(blockId, pending, running: true)
      do throws(VersoError) {
        try await service.retryBlock(.chapter(id), blockId)
      } catch {
        report(error)
        await sync(id)
      }
    }
  }

  func cycleMode() {
    mode = mode.next
    let m = mode.rawValue
    Task { await page.setMode(m) }
  }

  func dismissBanner() { banner = nil }

  private func report(_ e: VersoError) {
    if [.noKey, .auth, .balance].contains(e.code) {
      banner = e
    } else if e.code != .cancelled {
      app?.show(e.message)
    }
  }
}
