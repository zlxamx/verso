// 思维链连读（N4-02）：卡片正文下面的提示条「从这里出发能连读 N 张卡片 · A → B → C …」，点「连读 →」打开连读页——
// 从当前卡片出发，按 [[链接]] 出现的顺序深度优先连成一篇长文（规则在 VersoModels.CardChain，这里只取数据、映射成值类型）。
// 一次最多 12 张、4 层，超出的在末尾「还有 N 张没展开」，点了接着往下展开。连读页里点双链：退出连读，按普通方式打开那张卡片（进返回栈）。

import Foundation
import VersoModels

/// 提示条：从这张卡片出发能连读几张（含它自己），以及接下来几张的简短名称
struct ChainPreview: Equatable {
  let cardId: Int64
  let total: Int
  /// 起点之后前三张的简短名称
  let names: [String]

  /// 「A → B → C …」：多于三张时末尾加「…」
  var route: String {
    names.joined(separator: " → ") + (total - 1 > names.count ? " …" : "")
  }
}

/// 连读页里的一张卡片（视图只接收值）
struct ChainSection: Identifiable, Equatable {
  let id: Int64
  /// 第几张（从 1 开始）
  let index: Int
  /// 离起点几跳（路线缩进用）
  let depth: Int
  let title: String
  let body: String
  /// 正文里能解析到的双链（预览把 [[标题]] 换成链接）
  let links: [CardRef]
  /// 从哪张链过来的（分隔线「经由『…』」；起点为 nil）
  let viaTitle: String?
  /// 只显示第一条摘录，其余写「另有 N 条摘录」
  let firstExcerpt: Excerpt?
  let moreExcerpts: Int
  /// 链过来的那张的 id（分享长图判断「承接自」用；起点为 nil）
  var viaId: Int64? = nil
  /// 卡片的创建时间（分享长图「写于 X 至 Y」用）
  var createdAt: EpochMillis = 0
}

/// 打开着的连读页
struct ChainReading: Equatable {
  let startId: Int64
  let startTitle: String
  var walk: CardChain.Walk
  /// 展开时用的出链表（继续展开用同一份，顺序不会因为中途改了正文而乱）
  var links: [Int64: [Int64]]
  var titles: [Int64: String]
  var sections: [ChainSection]

  /// 展开时已被删掉的卡片不算（连读期间删了卡片，序号和张数都不跳）
  var total: Int { walk.total - (walk.steps.count - sections.count) }
  var hidden: Int { walk.hidden }
}

extension NotesStore {
  /// 合并正文 [[…]] 出链与手动关联出链（正文出链按出现顺序在前，手动关联去重接在后）
  func mergedChainLinks(of all: [Card], service: any NoteService) async -> [Int64: [Int64]] {
    var links = await chainIndex.links(of: all)
    if let manual = try? await service.allManualCardLinks() {
      for (src, targets) in manual {
        var existing = links[src] ?? []
        for t in targets where !existing.contains(t) { existing.append(t) }
        links[src] = existing
      }
    }
    return links
  }

  /// 读完卡片详情后算提示条（全部卡片的标题和正文一次读出，合并手动关联后按顺序展开）。
  /// 当前卡片既没有正文 [[ 也没有手动关联，就不读全部卡片
  func refreshChainPreview(for id: Int64) async {
    chainSeq += 1
    let seq = chainSeq
    let hasInline = cardDetail?.card.body.contains("[[") == true
    let hasManual = !(cardDetail?.manualLinks.isEmpty ?? true)
    guard cardDetail?.id == id, hasInline || hasManual else {
      if chainPreview != nil { chainPreview = nil }
      return
    }
    guard let service = noteService, let all = try? await service.allCards() else { return }
    let links = await mergedChainLinks(of: all, service: service)
    guard seq == chainSeq, selectedId == id, segment == .cards else { return }
    let walk = CardChain.start(id, links: links)
    let titles = Dictionary(all.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
    guard walk.total > 1 else {
      chainPreview = nil
      return
    }
    let names = walk.steps.dropFirst().prefix(3).compactMap { titles[$0.cardId] }.map(CardChain.shortName)
    let preview = ChainPreview(cardId: id, total: walk.total, names: names)
    if chainPreview != preview { chainPreview = preview }
  }

  /// 点「连读 →」：先存掉正在编辑的标题和正文，再从当前卡片展开第一批。
  /// 等待期间退出了连读、换了卡片 / 分段，或又点了一次（以最后一次为准），这次的结果作废；起点卡片已经删了就不打开
  func openChain() async {
    guard segment == .cards, let id = selectedId, let service = noteService else { return }
    chainOpenSeq += 1
    let seq = chainOpenSeq
    await flushCardEdits()
    do throws(VersoError) {
      let all = try await service.allCards()
      let links = await mergedChainLinks(of: all, service: service)
      let titles = Dictionary(all.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
      let walk = CardChain.start(id, links: links)
      let sections = try await chainSections(walk.steps, from: 0, titles: titles, service: service)
      guard seq == chainOpenSeq, segment == .cards, selectedId == id, sections.first?.id == id else { return }
      chain = ChainReading(startId: id, startTitle: titles[id] ?? "", walk: walk, links: links, titles: titles, sections: sections)
    } catch {
      app?.show(error.message)
    }
  }

  /// 「还有 N 张没展开」：接着往下展开一批，接在后面
  func continueChain() async {
    guard let c = chain, c.hidden > 0, let service = noteService else { return }
    let seq = chainOpenSeq
    let walk = CardChain.more(c.walk, links: c.links)
    let added = Array(walk.steps.dropFirst(c.walk.steps.count))
    do throws(VersoError) {
      let more = try await chainSections(added, from: c.sections.count, titles: c.titles, service: service)
      guard seq == chainOpenSeq, chain?.startId == c.startId, chain?.walk == c.walk else { return }
      chain?.walk = walk
      chain?.sections += more
    } catch {
      app?.show(error.message)
    }
  }

  /// 「← 退出连读」：回到起点卡片（换卡片、换分段时也走这里）
  func exitChain() {
    chainOpenSeq += 1
    chain = nil
  }

  /// 连读页里点了双链：退出连读，按普通方式打开（当前这张进返回栈；悬空的照常以它为标题新建）；点了标签：退出连读、按标签筛选
  @discardableResult
  func openChainLink(_ url: URL) -> Bool {
    guard CardLinkSyntax.target(of: url) != nil || CardTagSyntax.name(of: url) != nil else { return false }
    exitChain()
    return openCardLink(url)
  }

  /// 按步骤取详情并映射成值类型（已经删掉的卡片跳过，序号接着排）；offset：前面已经有几张
  private func chainSections(
    _ steps: [CardChain.Step], from offset: Int, titles: [Int64: String], service: any NoteService
  ) async throws(VersoError) -> [ChainSection] {
    let details = Dictionary(try await service.cards(ids: steps.map(\.cardId)).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let found = steps.compactMap { step in details[step.cardId].map { (step, $0) } }
    return found.enumerated().map { i, pair in
      let (step, d) = pair
      return ChainSection(
        id: d.id, index: offset + i + 1, depth: step.depth, title: d.card.title, body: d.card.body, links: d.links,
        viaTitle: step.via.flatMap { titles[$0] }, firstExcerpt: d.excerpts.first, moreExcerpts: max(0, d.excerpts.count - 1),
        viaId: step.via, createdAt: d.card.createdAt)
    }
  }
}
