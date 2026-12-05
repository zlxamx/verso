// 分批（S0 最小版，规则同 translator.ts 的 makeBatches）：每批 ≤ 2000 字符且 ≤ 8 段；
// 有视口优先段时，这些段排在最前，且第一批最多 3 段、800 字符（首屏快速出字）。
// S3 补齐：标题条目、缺 id 补发、退避重试、停止续翻等。

public import VersoDOM

public struct Batch: Sendable {
  public var blocks: [SegBlock]
  /// 该批第一段在原文里的前一段纯文本前 300 字（标注仅供参考）
  public var prevContext: String?
}

public enum BatchPlanner {
  public static let maxChars = 2000
  public static let maxItems = 8
  public static let fastFirstBatchMax = 3
  public static let fastFirstBatchChars = 800

  public static func plan(_ all: [SegBlock], todo: [SegBlock], priority: [String]) -> [Batch] {
    let pset = Set(priority)
    let ordered = todo.filter { pset.contains($0.id) } + todo.filter { !pset.contains($0.id) }
    let fast = !todo.filter { pset.contains($0.id) }.isEmpty
    var out: [[SegBlock]] = []
    var cur: [SegBlock] = []
    var chars = 0
    for b in ordered {
      let len = b.source.utf16.count
      let firstBatch = fast && out.isEmpty
      let items = firstBatch ? min(fastFirstBatchMax, maxItems) : maxItems
      let limit = firstBatch ? min(fastFirstBatchChars, maxChars) : maxChars
      if !cur.isEmpty, chars + len > limit || cur.count >= items {
        out.append(cur)
        cur = []
        chars = 0
      }
      cur.append(b)
      chars += len
    }
    if !cur.isEmpty { out.append(cur) }
    let index = Dictionary(all.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
    return out.map { blocks in
      let i = index[blocks[0].id] ?? 0
      return Batch(blocks: blocks, prevContext: i > 0 ? jsSlice(all[i - 1].text, 300) : nil)
    }
  }

  /// JS 的 slice(0, n)：按 UTF-16 单元截断
  static func jsSlice(_ s: String, _ n: Int) -> String {
    let u = Array(s.utf16.prefix(n))
    return String(decoding: u, as: UTF16.self)
  }
}
