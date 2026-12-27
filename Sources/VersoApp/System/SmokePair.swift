// 选中一段译文，对应的原文铺淡底色、旁边有一条竖线（反过来也一样）：RSS、书的上下对照、双页左右对照共用这一段检查。

import Foundation

enum SmokePair {
  static func check(_ bridge: ReaderBridge, _ name: String, shot: () async -> Void) async {
    for zh in [true, false] {
      let r = await bridge.call(
        """
        var z = Array.from(document.querySelectorAll('[data-verso-for]')).find(function (n) { var r = n.getBoundingClientRect(); return n.classList.contains('verso-zh') && n.closest('p, div') && r.top > 60 && r.bottom < innerHeight - 60 && r.left >= 0 && r.right <= innerWidth && document.querySelector('[data-block-id="' + n.getAttribute('data-verso-for') + '"]') })
        if (!z) return { none: true }
        var o = document.querySelector('[data-block-id="' + z.getAttribute('data-verso-for') + '"]'), g = document.createRange(), s = getSelection()
        if (zh) g.selectNodeContents(z)
        else { g.setStart(z.nextSibling && o.contains(z) ? z.nextSibling : o.firstChild, 0); g.setEnd(g.startContainer, g.startContainer.nodeType === 3 ? Math.min(3, g.startContainer.length) : 1) }
        s.removeAllRanges(); s.addRange(g)
        await new Promise(function (ok) { setTimeout(ok, 350) })
        var bars = Array.from(document.querySelectorAll('.verso-pair')).map(function (b) { return b.getBoundingClientRect() }), t = (zh ? o : z).getBoundingClientRect()
        return { count: bars.length, left: bars[0] ? t.left - bars[0].left : -1, top: bars[0] ? Math.abs(bars[0].top - t.top) : -1, right: bars[0] ? bars[0].right - t.right : -1, picked: s.toString().length }
        """, ["zh": zh]) as? [String: Any] ?? [:]
      func n(_ k: String) -> Double { (r[k] as? NSNumber)?.doubleValue ?? -1 }
      Smoke.check(n("count") == 1 && (10...20).contains(n("left")) && (0...1.5).contains(n("top")) && (6...10).contains(n("right")), "\(name)：选中\(zh ? "译文，原文" : "原文，译文")铺了底色 \(r)")
      if zh { await shot() }
      await bridge.call("getSelection().removeAllRanges()")
      try? await Task.sleep(for: .milliseconds(250))
      let left = (await bridge.call("return document.querySelectorAll('.verso-pair').length") as? NSNumber)?.intValue
      Smoke.check(left == 0, "\(name)：取消选中，底色没了")
    }
  }
}
