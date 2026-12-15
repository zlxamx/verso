// 卡片的 #标签（N6-01，设计方案 §4.10）：编辑时 # 补全的候选、预览里点标签按它筛选。
// 标签不另外存：规则在 VersoModels/CardTagSyntax.swift，搜索框里的 #标签 由 NoteService.search 在卡片分段按标签筛选。

import Foundation
import VersoModels

extension NotesStore {
  /// 读全库的标签（不含正在编辑的这张：它的标签按草稿另算，免得自动保存时存下的半截标签也成了候选）
  func loadTagPool() async {
    guard let service = noteService, let all = try? await service.allCards() else { return }
    tagPool = await tagIndex.usage(of: all, excluding: editingCardId)
  }

  /// # 补全的候选：库里别的卡片的标签 + 这张草稿里的标签（start 处正在写的那个不算）
  func tagSuggestions(_ query: String, at start: Int) -> [CardTagSyntax.Usage] {
    var pool = tagPool
    let draft = bodyDraft
    var counted = Set<String>()
    for o in CardTagSyntax.occurrences(in: draft) where draft.utf16.distance(from: draft.startIndex, to: o.range.lowerBound) != start {
      let k = CardTagSyntax.key(o.name)
      guard counted.insert(k).inserted else { continue }
      if let i = pool.firstIndex(where: { CardTagSyntax.key($0.name) == k }) {
        pool[i].count += 1
      } else {
        pool.append(CardTagSyntax.Usage(name: o.name, count: 1))
      }
    }
    let ranked = pool.enumerated().sorted { a, b in
      a.element.count != b.element.count ? a.element.count > b.element.count : a.offset < b.offset
    }
    return CardTagSyntax.suggestions(query, in: ranked.map(\.element))
  }

  /// 预览里点了 #标签：在卡片分段按它筛选（搜索框里显示「#标签」，可以接着加词；当前卡片还在结果里就留着）
  func filterByTag(_ name: String) async {
    exitChain()
    if segment != .cards { await setSegment(.cards) }
    query = "#" + name
    searchTask?.cancel()
    await reload()
  }
}
