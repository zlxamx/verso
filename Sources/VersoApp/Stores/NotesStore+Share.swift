// 分享为图片的入口（N5-01 / N5-02）：卡片顶栏、待整理 / 摘录详情顶栏、连读页顶栏。这里只整理出要分享的内容，面板在 ShareStore。
// 卡片先存掉正在编辑的标题和正文（同「连读 →」），再从库里读一遍，分享的是最新内容。

import Foundation
import VersoModels

extension NotesStore {
  /// 当前卡片（卡片分段选中的那张）
  func cardShareSource() async -> ShareStore.Source? {
    guard segment == .cards, let id = selectedId, let service = noteService else { return nil }
    await flushCardEdits()
    do throws(VersoError) {
      let d = try await service.card(id)
      guard selectedId == id else { return nil }
      return .card(title: d.card.title, body: d.card.body, excerpts: d.excerpts)
    } catch {
      app?.show(error.message)
      return nil
    }
  }

  /// 摘录：想法取正在编辑的草稿（可能还没存）
  func excerptShareSource(_ e: Excerpt) -> ShareStore.Source {
    .excerpt(e, thought: thought(of: e))
  }

  /// 连读页：当前已经展开的卡片（要包含更多，先在连读页点「继续展开」）
  func chainShareSource() -> ShareStore.Source? {
    guard let c = chain, !c.sections.isEmpty else { return nil }
    return .chain(
      c.sections.map {
        ChainShareCard(
          id: $0.id, title: $0.title, body: $0.body, createdAt: $0.createdAt, viaId: $0.viaId, viaTitle: $0.viaTitle, firstExcerpt: $0.firstExcerpt)
      })
  }

  func shareCurrentCard() async {
    if let s = await cardShareSource() { app?.share.present(s) }
  }

  func shareExcerpt(_ e: Excerpt) {
    app?.share.present(excerptShareSource(e))
  }

  func shareChain() {
    if let s = chainShareSource() { app?.share.present(s) }
  }
}
