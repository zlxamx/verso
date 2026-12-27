// 双页版式的翻页手势：一次手势翻一次，惯性不连翻，滚轮连着拨也不会一下翻好几页。

import AppKit
import Testing

@testable import VersoApp

@MainActor
struct PageSwipeTests {
  /// 一次触控板手势：按下、移动、松手，再来一串惯性
  private func gesture(_ s: inout PageSwipe, _ d: CGVector, steps: Int = 10) -> [Bool] {
    var out = [s.add(.zero, phase: .began, momentum: [], time: 0)]
    for _ in 0..<steps { out.append(s.add(d, phase: .changed, momentum: [], time: 0)) }
    out.append(s.add(.zero, phase: .ended, momentum: [], time: 0))
    out.append(s.add(CGVector(dx: d.dx * 5, dy: d.dy * 5), phase: [], momentum: .began, time: 0))
    for _ in 0..<40 { out.append(s.add(CGVector(dx: d.dx * 3, dy: d.dy * 3), phase: [], momentum: .changed, time: 1)) }
    return out.compactMap { $0 }
  }

  @Test func oneTurnPerGesture() {
    var s = PageSwipe()
    #expect(gesture(&s, CGVector(dx: -20, dy: 3)) == [false], "往左扫：下一页")
    #expect(gesture(&s, CGVector(dx: 20, dy: 0)) == [true], "往右扫：上一页")
    #expect(gesture(&s, CGVector(dx: 2, dy: -20)) == [false], "往下滚：下一页")
    #expect(gesture(&s, CGVector(dx: -1, dy: 1)) == [], "轻轻碰一下不翻")
    #expect(gesture(&s, CGVector(dx: -4, dy: 0)) == [false], "慢慢扫，够远就翻")
  }

  @Test func wheelNotches() {
    var s = PageSwipe()
    let down = CGVector(dx: 0, dy: -1)
    func notch(_ t: TimeInterval) -> Bool? { s.add(down, phase: [], momentum: [], time: t) }
    #expect([10.0, 10.05, 10.1, 10.2, 10.3, 10.4].compactMap(notch).count == 2)
    #expect(s.add(CGVector(dx: 0, dy: 1), phase: [], momentum: [], time: 11) == true)
    #expect(s.add(.zero, phase: [], momentum: [], time: 12) == nil)
  }

  @Test func spinningTheWheelCountsAsHolding() {
    var s = PageSwipe()
    let down = CGVector(dx: 0, dy: -1)
    #expect(s.add(down, phase: [], momentum: [], time: 10) == false && !s.held)
    _ = s.add(down, phase: [], momentum: [], time: 10.15)
    #expect(s.add(down, phase: [], momentum: [], time: 10.3) == false && s.held, "连着拨：到章末就停")
    #expect(s.add(down, phase: [], momentum: [], time: 11) == false && !s.held, "停一下再拨：可以换章")
    _ = s.add(down, phase: [], momentum: [], time: 11.3)
    #expect(gesture(&s, CGVector(dx: -20, dy: 0)) == [false] && !s.held, "触控板一次一下")
  }
}
