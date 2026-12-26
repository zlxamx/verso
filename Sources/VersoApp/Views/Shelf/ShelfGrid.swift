// 封面网格的列数和键盘移动（纯计算，有单元测试），以及离开书架再回来时滚回原处。

import AppKit
import SwiftUI

/// 能用方向键走到、回车打开的一格。「上次读到」和网格里是同一本，所以分开
nonisolated enum ShelfTarget: Hashable {
  case resume(Int64), book(Int64)

  var bookId: Int64 {
    switch self {
    case .resume(let id), .book(let id): id
    }
  }
}

nonisolated struct ShelfGrid: Equatable {
  static let coverSize = CGSize(width: 148, height: 206)
  private static let minGap: CGFloat = 24

  let columns: Int
  let gap: CGFloat
  let resume: Int64?
  let books: [Int64]

  /// 两端对齐：能放几列放几列，剩下的宽度平分给间距
  init(width: CGFloat, resume: Int64?, books: [Int64]) {
    let cell = Self.coverSize.width
    columns = max(1, Int((width + Self.minGap) / (cell + Self.minGap)))
    gap = columns > 1 ? ((width - cell * CGFloat(columns)) / CGFloat(columns - 1)).rounded(.down) : Self.minGap
    self.resume = resume
    self.books = books
  }

  func contains(_ t: ShelfTarget) -> Bool {
    switch t {
    case .resume(let id): resume == id
    case .book(let id): books.contains(id)
    }
  }

  /// 还没有光标、或原来那格已经不在了：从第一格开始。走到头就停在原地
  func move(from current: ShelfTarget?, _ direction: MoveCommandDirection) -> ShelfTarget? {
    let top = resume.map { ShelfTarget.resume($0) }
    guard let current, contains(current) else { return top ?? books.first.map { .book($0) } }
    guard case .book(let id) = current, let i = books.firstIndex(of: id) else {
      // 在「上次读到」上：往下、往右都进网格
      return direction == .down || direction == .right ? books.first.map { .book($0) } ?? current : current
    }
    switch direction {
    case .left: return i > 0 ? .book(books[i - 1]) : top ?? current
    case .right: return i + 1 < books.count ? .book(books[i + 1]) : current
    case .up: return i >= columns ? .book(books[i - columns]) : top ?? current
    case .down:
      if i + columns < books.count { return .book(books[i + columns]) }
      // 下一行没那么长：停在最后一本；已经在最后一行就不动
      return i / columns < (books.count - 1) / columns ? .book(books[books.count - 1]) : current
    @unknown default: return current
    }
  }
}

/// 放在滚动内容的背景里：离开窗口时记下滚到哪，回来时滚回去
struct ShelfScrollMemory: NSViewRepresentable {
  let store: ShelfStore
  func makeNSView(context: Context) -> Probe { Probe(store) }
  func updateNSView(_ nsView: Probe, context: Context) {}

  final class Probe: NSView {
    private let store: ShelfStore
    init(_ store: ShelfStore) {
      self.store = store
      super.init(frame: .zero)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      if newWindow == nil, window != nil, let clip = enclosingScrollView?.contentView { store.scrollOffset = clip.bounds.minY }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      let y = store.scrollOffset
      guard window != nil, y > 0 else { return }
      // 等内容排好版才有那么高
      DispatchQueue.main.async { [weak self] in
        guard let scroll = self?.enclosingScrollView, let doc = scroll.documentView else { return }
        doc.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(y, max(0, doc.frame.height - scroll.contentView.bounds.height))))
        scroll.reflectScrolledClipView(scroll.contentView)
      }
    }
  }
}
