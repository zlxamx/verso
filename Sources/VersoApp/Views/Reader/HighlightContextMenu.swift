// 阅读页已高亮文字的右键菜单（N6-03，设计方案 §4.11）：reader-bridge.js 在高亮上拦下 contextmenu（WebKit 不出自己的菜单），
// 把 excerptId 和右键位置报给 Swift，这里在 WKWebView 上弹原生 NSMenu。菜单项交给 ReaderNotesStore.performHighlightMenu。
//
// 为什么不用 WKUIDelegate / willOpenMenu：macOS 上 WKUIDelegate 没有公开的右键菜单回调；willOpenMenu 拿到的是 WebKit 已经
// 建好的菜单，判断「这次右键是不是落在高亮上」还得另外问网页（异步，菜单已经在弹了），容易错位。由 JS 在 contextmenu 里
// 判断并 preventDefault，WebKit 就不弹菜单，不在高亮上的右键完全不受影响。

import AppKit
import SwiftUI
import VersoModels
import WebKit

@MainActor
enum HighlightContextMenu {
  typealias Action = ReaderNotesStore.HighlightMenuAction

  /// 颜色（四色子菜单，当前色打勾）、记想法…、升级为卡片…、分享为图片、拷贝原文、删除高亮
  static func make(_ req: ReaderNotesStore.HighlightMenuRequest, perform: @escaping (Action) -> Void) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    let colors = NSMenu()
    colors.autoenablesItems = false
    for c in HighlightColor.allCases {
      let item = ActionItem.make(NotePalette.name(c)) { perform(.color(c)) }
      item.state = c == req.excerpt.color ? .on : .off
      item.image = swatch(c)
      colors.addItem(item)
    }
    let colorItem = NSMenuItem(title: "颜色", action: nil, keyEquivalent: "")
    colorItem.submenu = colors
    menu.addItem(colorItem)
    menu.addItem(ActionItem.make("记想法…") { perform(.thought) })
    menu.addItem(ActionItem.make("升级为卡片…") { perform(.writeCard) })
    menu.addItem(.separator())
    menu.addItem(ActionItem.make("分享为图片") { perform(.share) })
    menu.addItem(ActionItem.make("拷贝原文") { perform(.copyQuote) })
    menu.addItem(.separator())
    menu.addItem(ActionItem.make("删除高亮") { perform(.delete) })
    return menu
  }

  /// 在右键处弹出。放到 run loop 里弹：菜单的跟踪循环不占着主队列，弹出期间别的主线程任务照常执行
  static func present(_ req: ReaderNotesStore.HighlightMenuRequest, in webView: WKWebView, perform: @escaping (Action) -> Void) {
    guard webView.window != nil else { return }
    let menu = make(req, perform: perform)
    let p = NSPoint(x: req.point.x, y: webView.isFlipped ? req.point.y : webView.bounds.height - req.point.y)
    RunLoop.main.perform { [weak webView] in
      guard let webView, webView.window != nil else { return }
      menu.popUp(positioning: nil, at: p, in: webView)
    }
  }

  /// 子菜单里的小色点（与面板的 4 色一致，按当前外观取浅 / 深色）
  private static func swatch(_ c: HighlightColor) -> NSImage {
    let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let color = NSColor(NotePalette.swatch(c, dark))
    return NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
      color.setFill()
      NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
      NSColor.black.withAlphaComponent(0.12).setStroke()
      NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).stroke()
      return true
    }
  }
}

/// 带闭包的菜单项：NSMenuItem.target 是弱引用，把动作对象放在 representedObject 里由菜单项持有
private final class ActionItem: NSObject {
  let run: () -> Void
  init(_ run: @escaping () -> Void) { self.run = run }

  @objc func fire(_ sender: Any?) { run() }

  static func make(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
    let target = ActionItem(run)
    let item = NSMenuItem(title: title, action: #selector(fire(_:)), keyEquivalent: "")
    item.target = target
    item.representedObject = target
    return item
  }
}
