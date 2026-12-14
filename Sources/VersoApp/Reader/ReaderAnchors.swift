// N1-02：摘录锚点里段落 para_hash ↔ 当前 data-block-id 的换算（设计方案 §3.1）。
// data-block-id 只是段落序号（b0、b1…），正文一变就错位；para_hash 是段落内容的 hash，内容不变它就不变。
// JS 上报 blockId，存库前换成 hash；画高亮前把 hash 换回当前文章里的 blockId。

/// 存储侧的高亮锚点（hash 版）；集成时由存储层的摘录映射过来
struct HighlightAnchor: Equatable {
  var excerptId: Int64
  var color: String
  var hasNote: Bool
  var quoteText: String
  var prefixText: String
  var suffixText: String
  var startBlockHash: String?
  var startOffset: Int?
  var endBlockHash: String?
  var endOffset: Int?
}

/// 本文每段的 id ↔ hash
struct BlockHashMap: Equatable {
  private(set) var hashById: [String: String] = [:]
  private var idsByHash: [String: [String]] = [:]

  init(_ hashById: [String: String] = [:]) {
    self.hashById = hashById
    for (id, hash) in hashById { idsByHash[hash, default: []].append(id) }
  }

  /// 上报 / 存库用：当前段落 id → hash
  func hash(ofBlock id: String?) -> String? {
    id.flatMap { hashById[$0] }
  }

  /// 渲染用：hash → 当前段落 id。内容完全相同的段落有好几段时返回 nil，交给 JS 按原文和前后缀找
  func blockId(ofHash hash: String?) -> String? {
    guard let hash, let ids = idsByHash[hash], ids.count == 1 else { return nil }
    return ids[0]
  }

  func highlight(_ a: HighlightAnchor) -> ReaderBridge.Highlight {
    ReaderBridge.Highlight(
      excerptId: a.excerptId, color: a.color, hasNote: a.hasNote, quoteText: a.quoteText, prefixText: a.prefixText,
      suffixText: a.suffixText, startBlockId: blockId(ofHash: a.startBlockHash), startOffset: a.startOffset,
      endBlockId: blockId(ofHash: a.endBlockHash), endOffset: a.endOffset)
  }
}
