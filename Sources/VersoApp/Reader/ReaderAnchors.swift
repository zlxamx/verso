// N1-02：摘录锚点里段落 para_hash ↔ 当前 data-block-id 的换算（设计方案 §3.1）。
// data-block-id 只是段落序号（b0、b1…），正文一变就错位；para_hash 是段落内容的 hash，内容不变它就不变。
// JS 上报 blockId，存库前换成 hash；画高亮前把 hash 换回当前文章里的 blockId。

import VersoModels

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
  /// 对应的译文（N3-02：只看译文模式下画在译文上）
  var quoteTranslated: String? = nil
  /// 划在哪一侧（划译文的只在译文上画）
  var side: QuoteSide = .original
  var style: String = HighlightStyle.default.rawValue
}

/// 本文每段的 id ↔ hash
struct BlockHashMap: Equatable {
  private(set) var hashById: [String: String] = [:]
  private var idsByHash: [String: [String]] = [:]

  init(_ hashById: [String: String] = [:]) {
    self.hashById = hashById
    for (id, hash) in hashById { idsByHash[hash, default: []].append(id) }
    // 字典遍历无序：同 hash 的段落按文中先后排好（b2 在 b10 前），== 和「取第一个」才确定
    for k in idsByHash.keys { idsByHash[k]?.sort(by: Self.documentOrder) }
  }

  static func documentOrder(_ a: String, _ b: String) -> Bool {
    switch (Int(a.dropFirst()), Int(b.dropFirst())) {
    case let (x?, y?): x < y
    default: a < b
    }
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

  /// 第一个内容是这个 hash 的段落（只划在译文上的摘录没有原文可找，重复段落时退而取第一处）
  func firstBlockId(ofHash hash: String?) -> String? {
    hash.flatMap { idsByHash[$0]?.first }
  }

  func highlight(_ a: HighlightAnchor) -> ReaderBridge.Highlight {
    let translatedOnly = a.quoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let lookup: (String?) -> String? = translatedOnly ? firstBlockId(ofHash:) : blockId(ofHash:)
    return ReaderBridge.Highlight(
      excerptId: a.excerptId, color: a.color, hasNote: a.hasNote, quoteText: a.quoteText, prefixText: a.prefixText,
      suffixText: a.suffixText, startBlockId: lookup(a.startBlockHash), startOffset: a.startOffset,
      endBlockId: lookup(a.endBlockHash), endOffset: a.endOffset, quoteTranslated: a.quoteTranslated, side: a.side.rawValue, style: a.style)
  }
}
