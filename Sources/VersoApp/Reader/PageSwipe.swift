// 双页版式：滚轮和触控板怎么算翻一页。触控板、妙控鼠标一次手势只翻一次，松手后的惯性不算；
// 普通滚轮没有「手势」，一格翻一页，连着拨时隔一会儿才翻下一页。网页里拿不到手势的阶段，所以在这里判断。

import AppKit

struct PageSwipe {
  static let distance: CGFloat = 30
  static let wheelGap: TimeInterval = 0.25

  private var total = CGVector.zero
  private var turned = false
  private var lastWheel: TimeInterval = -1

  /// 往下、往左是下一页。返回 true = 往回翻，false = 往后翻，nil = 不翻
  mutating func add(_ d: CGVector, phase: NSEvent.Phase, momentum: NSEvent.Phase, time: TimeInterval) -> Bool? {
    guard momentum.isEmpty else { return nil }
    guard !phase.isEmpty else {
      guard d != .zero, time - lastWheel >= Self.wheelGap else { return nil }
      lastWheel = time
      return Self.main(d) > 0
    }
    if phase.contains(.began) || phase.contains(.mayBegin) {
      total = .zero
      turned = false
    }
    guard !turned else { return nil }
    total.dx += d.dx
    total.dy += d.dy
    let m = Self.main(total)
    guard abs(m) >= Self.distance else { return nil }
    turned = true
    return m > 0
  }

  static func main(_ d: CGVector) -> CGFloat { abs(d.dx) > abs(d.dy) ? d.dx : d.dy }
}
