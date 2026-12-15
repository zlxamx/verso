// 笔记页列表行的右键菜单（N6-03，设计方案 §4.11）：菜单项只是顶栏按钮的另一个入口，调用的是同一套方法，不另写逻辑。
// 摘录行：写成卡片、关联卡片…（这两项要用顶栏的弹出框：先选中这一条，再由它的顶栏接住请求）、标为已整理 / 移回待整理、
// 跳回原文、分享为图片、删除（§4.5 分级）。卡片行：从这里连读（能连读时）、分享为图片、导出 Markdown…、删除（确认）。
// 右键一行不改变当前选中；只有连读和要用顶栏弹出框的两项会先选中那一行。

import Foundation
import VersoModels

/// 摘录行菜单交给顶栏弹出框去做的操作
struct ExcerptToolbarRequest: Equatable {
  enum Action: Equatable { case writeCard, linkCard }
  let excerptId: Int64
  let action: Action
}

extension NotesStore {
  /// 列表里的这条摘录（菜单项按 id 取最新的那份）
  func listedExcerpt(_ id: Int64) -> Excerpt? { excerpts.first { $0.id == id } }

  /// 摘录行菜单「写成卡片」「关联卡片…」：选中这一条，请它的顶栏打开对应的弹出框
  func requestExcerptToolbar(_ action: ExcerptToolbarRequest.Action, for id: Int64) {
    guard isExcerptSegment, listedExcerpt(id) != nil else { return }
    select(id)
    excerptToolbarRequest = ExcerptToolbarRequest(excerptId: id, action: action)
  }

  /// 顶栏接住发给自己的请求（接住后清掉，别的摘录的顶栏不会再收到）
  func takeExcerptToolbarRequest(for id: Int64) -> ExcerptToolbarRequest.Action? {
    guard let r = excerptToolbarRequest, r.excerptId == id else { return nil }
    excerptToolbarRequest = nil
    return r.action
  }

  /// 卡片行菜单「从这里连读」：先选中这张，再按「连读 →」打开（openChain 只从选中的卡片出发）
  func chainFromRow(_ id: Int64) async {
    guard segment == .cards, chainableIds.contains(id) else { return }
    if selectedId != id { select(id) }
    await openChain()
  }

  /// 卡片行菜单「分享为图片」：不改变选中
  func shareCard(_ id: Int64) async {
    if let s = await cardShareSource(id) { app?.share.present(s) }
  }

  /// 卡片行菜单「删除…」：读出这张卡片（确认框要写清挂着几条摘录），之后同顶栏的删除按钮（总要确认）。
  /// 读库回来后核对：还是最后一次点的、还在卡片分段（换了分段就不弹，先点的晚回来也不顶掉后点的）
  func requestDeleteCard(_ id: Int64) async {
    guard let service = noteService else { return }
    deleteCardSeq += 1
    let seq = deleteCardSeq
    do throws(VersoError) {
      let d = try await service.card(id)
      guard seq == deleteCardSeq, segment == .cards else { return }
      requestDelete(d)
    } catch {
      app?.show(error.message)
    }
  }

  /// 哪些卡片能连读：正文里有指向别的卡片的链接（同提示条：CardChain 展开出 ≥ 1 张别的卡片）。
  /// 「链接 N」为 0 的卡片不可能连读，全部为 0 时不读全部卡片
  func refreshChainableIds() async {
    chainableSeq += 1
    let seq = chainableSeq
    guard segment == .cards, cards.contains(where: { $0.linkCount > 0 }), let service = noteService else {
      if !chainableIds.isEmpty { chainableIds = [] }
      return
    }
    guard let all = try? await service.allCards() else { return }
    let links = await mergedChainLinks(of: all, service: service)
    guard seq == chainableSeq else { return }
    let ids = Set(links.compactMap { id, targets in targets.contains { $0 != id } ? id : nil })
    if ids != chainableIds { chainableIds = ids }
  }
}
