// 思维链连读（N4-02）：从当前卡片出发，按正文里 [[链接]] 出现的顺序深度优先展开——A 链到 B、B 又链到 C，就读成 A → B → C，
// 再回到 A 的下一个链接。读过的卡片跳过（环路也就跳过了），悬空链接（还没有这张卡）跳过，代码里的 [[ ]] 不算（与预览一致）。
// 一次最多展开 12 张、离起点最多 4 跳（起点算第 0 层）；超出的留到「继续展开」接着走，已经读到的顺序不变。纯函数，不依赖界面和存储。

import Foundation

public enum CardChain {
  /// 一次展开的张数上限（含起点）
  public static let batchCards = 12
  /// 一次展开的层数上限：离起点的跳数（起点 0）
  public static let batchDepth = 4

  /// 连读里的一张：depth = 离起点几跳（起点 0）；via = 从哪张链过来的（起点为 nil）
  public struct Step: Hashable, Sendable {
    public var cardId: Int64
    public var depth: Int
    public var via: Int64?
    public init(cardId: Int64, depth: Int, via: Int64?) {
      self.cardId = cardId
      self.depth = depth
      self.via = via
    }
  }

  /// 展开到哪一步了：steps 是已经排好的阅读顺序；pending 是下次「继续展开」接着走的入口（按深度优先的先后）
  public struct Walk: Hashable, Sendable {
    public let start: Int64
    public internal(set) var steps: [Step]
    /// 从起点能到、还没展开的卡片数（「还有 N 张没展开」）
    public internal(set) var hidden: Int
    var pending: [Step]
    var depthLimit: Int

    /// 从起点能连读的全部张数（含起点和还没展开的）
    public var total: Int { steps.count + hidden }
  }

  // MARK: - 出链

  /// 每张卡片正文里的出链：按出现顺序，只算代码之外、能解析到卡片的（标题比较同 CardLinkSyntax.key）；可能有重复和自链（展开时跳过）
  public static func links(of cards: [Card]) -> [Int64: [Int64]] {
    links(of: cards) { linkKeys(in: $0.body) }
  }

  /// 同上，每张卡片正文里的标题键由 keys 给（可以是缓存的 linkKeys 结果，见 CardChainIndex）
  public static func links(of cards: [Card], keys: (Card) -> [String]) -> [Int64: [Int64]] {
    var index: [String: Int64] = [:]
    for c in cards where index[CardLinkSyntax.key(c.title)] == nil { index[CardLinkSyntax.key(c.title)] = c.id }
    var out: [Int64: [Int64]] = [:]
    for c in cards { out[c.id] = keys(c).compactMap { index[$0] } }
    return out
  }

  /// 一段正文里 [[ ]] 的标题键（CardLinkSyntax.key），按出现顺序；围栏代码块、行内代码里的不算
  public static func linkKeys(in body: String) -> [String] {
    guard body.contains("[[") else { return [] }
    var out: [String] = []
    _ = CardMarkdown.rewriteLinksOutsideCode(body) { t, raw in
      out.append(CardLinkSyntax.key(t))
      return String(raw)
    }
    return out
  }

  /// 一段正文里的出链（index：标题键 → 卡片 id）；围栏代码块、行内代码里的不算，悬空的跳过
  public static func targets(in body: String, index: [String: Int64]) -> [Int64] {
    linkKeys(in: body).compactMap { index[$0] }
  }

  // MARK: - 展开

  /// 从 start 出发展开第一批（最多 maxCards 张、离起点最多 maxDepth 跳）
  public static func start(_ start: Int64, links: [Int64: [Int64]], maxCards: Int = batchCards, maxDepth: Int = batchDepth) -> Walk {
    var w = Walk(start: start, steps: [], hidden: 0, pending: [Step(cardId: start, depth: 0, via: nil)], depthLimit: maxDepth)
    advance(&w, links: links, maxCards: maxCards)
    return w
  }

  /// 继续展开：再走最多 maxCards 张，层数上限再放宽 maxDepth 跳；已有的顺序不变，新的接在后面
  public static func more(_ walk: Walk, links: [Int64: [Int64]], maxCards: Int = batchCards, maxDepth: Int = batchDepth) -> Walk {
    var w = walk
    w.depthLimit += maxDepth
    advance(&w, links: links, maxCards: maxCards)
    return w
  }

  /// 深度优先（出栈时才算读到，读过的跳过）。超过层数的入口和张数满了以后剩下的入口都留在 pending 里，
  /// 先是被层数截下的（它们在深度优先里本来排在前面），再是栈里剩下的
  static func advance(_ w: inout Walk, links: [Int64: [Int64]], maxCards: Int) {
    var visited = Set(w.steps.map(\.cardId))
    var stack = Array(w.pending.reversed())
    var deferred: [Step] = []
    var added = 0
    while let s = stack.popLast() {
      if visited.contains(s.cardId) { continue }
      if s.depth > w.depthLimit {
        deferred.append(s)
        continue
      }
      if added >= maxCards {
        stack.append(s)
        break
      }
      visited.insert(s.cardId)
      w.steps.append(s)
      added += 1
      for t in (links[s.cardId] ?? []).reversed() where !visited.contains(t) {
        stack.append(Step(cardId: t, depth: s.depth + 1, via: s.cardId))
      }
    }
    w.pending = deferred + stack.reversed()
    w.hidden = reachable(from: w.pending.map(\.cardId), links: links, excluding: visited)
  }

  /// 从这些入口能到、不在 excluding 里的不同卡片数
  static func reachable(from ids: [Int64], links: [Int64: [Int64]], excluding: Set<Int64>) -> Int {
    var seen = excluding
    var queue = ids
    var n = 0
    while let id = queue.popLast() {
      guard seen.insert(id).inserted else { continue }
      n += 1
      queue += links[id] ?? []
    }
    return n
  }

  // MARK: - 提示条

  /// 提示条里的简短名称：标题在第一个「，,：:；;。（(—」处截断，超过 8 个字符再截断加「…」
  public static func shortName(_ title: String) -> String {
    let stops: Set<Character> = ["，", ",", "：", ":", "；", ";", "。", "（", "(", "—"]
    let head = title.split(whereSeparator: { stops.contains($0) }).first.map(String.init) ?? title
    let t = head.trimmingCharacters(in: .whitespaces)
    let base = t.isEmpty ? title.trimmingCharacters(in: .whitespaces) : t
    return base.count > 8 ? String(base.prefix(8)) + "…" : base
  }
}

/// 全部卡片的出链（CardChain.links），每张卡片解析出的标题键按正文缓存：正文没变就不再解析。
/// 切卡片、自动保存后都要重算提示条；解析全部正文是主要开销（500 张约 2 KB 的卡片约 0.12 秒），在这个 actor 上做，不占主线程
public actor CardChainIndex {
  private var keys: [Int64: (body: String, keys: [String])] = [:]
  /// 实际解析过的正文数（测试用）
  public private(set) var parsed = 0

  public init() {}

  public func links(of cards: [Card]) -> [Int64: [Int64]] {
    var fresh: [Int64: (body: String, keys: [String])] = [:]
    for c in cards {
      if let old = keys[c.id], old.body == c.body {
        fresh[c.id] = old
      } else {
        fresh[c.id] = (c.body, CardChain.linkKeys(in: c.body))
        parsed += 1
      }
    }
    keys = fresh
    return CardChain.links(of: cards) { fresh[$0.id]?.keys ?? [] }
  }
}
