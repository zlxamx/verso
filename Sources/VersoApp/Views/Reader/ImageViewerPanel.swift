// 图片查看层放进一个盖住整个主窗口（含工具栏）的无边框子窗口（S2 遗留：原来只盖内容区，工具栏仍可点）。
// 子窗口跟着主窗口移动、缩放；Esc、点背景、点 × 关闭。

import AppKit
import SwiftUI

@MainActor
final class ImageViewerPanel {
  static let shared = ImageViewerPanel()
  private var panel: KeyPanel?
  private var observers: [any NSObjectProtocol] = []

  func show(_ item: ImageViewerItem, over parent: NSWindow?, onClose: @escaping () -> Void) {
    guard let parent else { return }
    close()
    let p = KeyPanel(contentRect: parent.frame, styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = false
    p.isReleasedWhenClosed = false
    p.onCancel = onClose
    let host = NSHostingView(rootView: ImageViewerOverlay(item: item, onClose: onClose))
    host.wantsLayer = true
    host.layer?.cornerRadius = parent.styleMask.contains(.fullScreen) ? 0 : 12
    host.layer?.masksToBounds = true
    p.contentView = host
    parent.addChildWindow(p, ordered: .above)
    p.makeKeyAndOrderFront(nil)
    for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
      observers.append(
        NotificationCenter.default.addObserver(forName: name, object: parent, queue: .main) { [weak p, weak parent] _ in
          MainActor.assumeIsolated { if let parent { p?.setFrame(parent.frame, display: true) } }
        })
    }
    panel = p
  }

  func close() {
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    guard let p = panel else { return }
    p.parent?.removeChildWindow(p)
    p.orderOut(nil)
    panel = nil
  }
}

/// 无边框窗口默认不能成为 key（收不到 Esc）
private final class KeyPanel: NSWindow {
  var onCancel: (() -> Void)?
  override var canBecomeKey: Bool { true }
  override func cancelOperation(_ sender: Any?) { onCancel?() }
  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53 { onCancel?() } else { super.keyDown(with: event) }
  }
}
