// 文章列表的 NSTableView 封装（方案 §5.3 的回退方案，S0-07 实测 SwiftUI List 换 50 行要 93–135 ms）。
// 只为可见行建视图（NSHostingView 承载 SwiftUI 行视图并复用）；行高自动。
// 刷新后插入新文章时按「第一个可见行」做偏移补偿，选中和看到的内容不动。

import AppKit
import SwiftUI
import VersoPlayer

struct ArticleTableView: NSViewRepresentable {
  let rows: [ArticleRowModel]
  let selectedId: Int64?
  let generation: Int
  let skim: Bool
  let onSelect: (Int64?) -> Void
  let onLoadMore: () -> Void
  let onOpen: (Int64) -> Void
  let onToggleStar: (Int64) -> Void
  var onRendered: (Int) -> Void = { _ in }
  /// 屏幕上的行（列表标题翻译用）
  var onVisible: ([Int64]) -> Void = { _ in }
  let menu: (ArticleRowModel) -> [ContextMenuItem]
  /// 播客行的封面播放键、进度条要读播放器状态（单例，行视图自己观察）
  var player: PlayerController?

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSScrollView {
    let table = ArticleNSTableView()
    table.headerView = nil
    table.style = .plain
    table.intercellSpacing = .zero
    table.usesAutomaticRowHeights = true
    table.rowHeight = skim ? 36 : 96
    table.backgroundColor = .clear
    table.selectionHighlightStyle = .regular
    table.allowsEmptySelection = true
    table.focusRingType = .default
    table.setAccessibilityLabel("文章列表")
    let column = NSTableColumn(identifier: .init("row"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    let c = context.coordinator
    table.dataSource = c
    table.delegate = c
    table.target = c
    table.doubleAction = #selector(Coordinator.doubleClicked)
    let menu = NSMenu()
    menu.delegate = c
    table.menu = menu
    c.table = table

    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    scroll.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(c, selector: #selector(Coordinator.scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    c.parent = self
    c.apply(self, force: true)
    return scroll
  }

  func updateNSView(_ nsView: NSScrollView, context: Context) {
    context.coordinator.parent = self
    context.coordinator.apply(self, force: false)
  }

  @MainActor
  final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    var parent: ArticleTableView!
    weak var table: NSTableView?
    private var rows: [ArticleRowModel] = []
    private var generation = -1
    private var skim = false
    private var syncingSelection = false
    private var lastVisible: [Int64] = []

    /// 正在执行 NSTableView 的委托回调时为 true：这期间不能改表格（AppKit 会报「reentrant operation」）
    private var inCallback = false

    func apply(_ p: ArticleTableView, force: Bool) {
      guard let table else { return }
      if inCallback {
        DispatchQueue.main.async { [weak self] in self?.apply(p, force: force) }
        return
      }
      let old = rows
      rows = p.rows
      if force || p.generation != generation || p.skim != skim {
        let modeChanged = p.skim != skim
        generation = p.generation
        skim = p.skim
        table.rowHeight = skim ? 36 : 96
        table.reloadData()
        if modeChanged { scrollToSelection(center: true) } else { table.scroll(.zero) }
        let gen = generation
        table.layoutSubtreeIfNeeded()
        DispatchQueue.main.async { p.onRendered(gen) }
      } else if old.map(\.id) == rows.map(\.id) {
        let changed = IndexSet(rows.indices.filter { rows[$0] != old[$0] })
        if !changed.isEmpty { table.reloadData(forRowIndexes: changed, columnIndexes: [0]) }
      } else if rows.count > old.count, Array(rows.prefix(old.count)).map(\.id) == old.map(\.id) {
        table.insertRows(at: IndexSet(old.count..<rows.count), withAnimation: [])
      } else {
        insertPreservingScroll(old: old)
      }
      syncSelection(p.selectedId)
      DispatchQueue.main.async { [weak self] in self?.scrolled() }
    }

    /// 刷新合并：已有行顺序不变、只插入新行。记住第一个可见的旧行在视口里的位置，插入后恢复
    private func insertPreservingScroll(old: [ArticleRowModel]) {
      guard let table, let scroll = table.enclosingScrollView else { return }
      let visible = table.rows(in: scroll.contentView.bounds)
      let anchor = visible.location < old.count ? old[visible.location].id : nil
      let anchorOffset = anchor.map { _ in table.rect(ofRow: visible.location).minY - scroll.contentView.bounds.minY }
      let newIds = Set(rows.map(\.id))
      let oldIds = Set(old.map(\.id))
      table.beginUpdates()
      let removed = IndexSet(old.indices.filter { !newIds.contains(old[$0].id) })
      if !removed.isEmpty { table.removeRows(at: removed, withAnimation: []) }
      let inserted = IndexSet(rows.indices.filter { !oldIds.contains(rows[$0].id) })
      if !inserted.isEmpty { table.insertRows(at: inserted, withAnimation: []) }
      table.endUpdates()
      let changed = IndexSet(rows.indices.filter { i in old.first { $0.id == rows[i].id }.map { $0 != rows[i] } ?? false })
      if !changed.isEmpty { table.reloadData(forRowIndexes: changed, columnIndexes: [0]) }
      if let anchor, let offset = anchorOffset, let i = rows.firstIndex(where: { $0.id == anchor }), scroll.contentView.bounds.minY > 0 {
        table.layoutSubtreeIfNeeded()
        let y = table.rect(ofRow: i).minY - offset
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, y)))
        scroll.reflectScrolledClipView(scroll.contentView)
      }
    }

    private func syncSelection(_ id: Int64?) {
      guard let table else { return }
      let index = id.flatMap { id in rows.firstIndex { $0.id == id } }
      guard table.selectedRow != (index ?? -1) else { return }
      syncingSelection = true
      if let index {
        table.selectRowIndexes([index], byExtendingSelection: false)
        table.scrollRowToVisible(index)
      } else {
        table.deselectAll(nil)
      }
      syncingSelection = false
    }

    private func scrollToSelection(center: Bool) {
      guard let table, table.selectedRow >= 0 else { return table?.scroll(.zero) ?? () }
      table.scrollRowToVisible(table.selectedRow)
    }

    // MARK: 数据源 / 委托

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
      inCallback = true
      defer { inCallback = false }
      let r = rows[row]
      // 选中背景是浅灰（ArticleRowBackground），行内颜色不随选中变化
      let selected = false
      if skim {
        let id = r.id
        let cell = HostingCell<SkimRowView>.make(in: tableView, id: "skim")
        cell.set(SkimRowView(row: r, selected: selected, onToggleStar: { [weak self] in self?.parent.onToggleStar(id) }))
        return cell
      }
      let cell = HostingCell<ArticleRowView>.make(in: tableView, id: "row")
      cell.set(ArticleRowView(row: r, selected: selected, player: parent.player))
      return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
      tableView.makeView(withIdentifier: .init("rowView"), owner: nil) as? ArticleRowBackground
        ?? { let v = ArticleRowBackground(); v.identifier = .init("rowView"); return v }()
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
      guard !syncingSelection, let table else { return }
      let row = table.selectedRow
      let id = row >= 0 && row < rows.count ? rows[row].id : nil
      let onSelect = parent.onSelect
      DispatchQueue.main.async { onSelect(id) }
    }

    @objc func doubleClicked() {
      guard let table, table.clickedRow >= 0, table.clickedRow < rows.count else { return }
      let id = rows[table.clickedRow].id
      let onOpen = parent.onOpen
      DispatchQueue.main.async { onOpen(id) }
    }

    @objc func scrolled() {
      guard let table, let scroll = table.enclosingScrollView, !rows.isEmpty else { return }
      let visible = table.rows(in: scroll.contentView.bounds)
      if visible.location + visible.length >= rows.count - 10 {
        let onLoadMore = parent.onLoadMore
        DispatchQueue.main.async { onLoadMore() }
      }
      let ids = rows[min(visible.location, rows.count)..<min(visible.location + visible.length, rows.count)].map(\.id)
      if ids != lastVisible {
        lastVisible = ids
        let onVisible = parent.onVisible
        DispatchQueue.main.async { onVisible(ids) }
      }
    }

    // MARK: 右键菜单（按点中的行现建）

    func menuNeedsUpdate(_ menu: NSMenu) {
      menu.removeAllItems()
      guard let table, table.clickedRow >= 0, table.clickedRow < rows.count else { return }
      for item in parent.menu(rows[table.clickedRow]) { menu.addItem(item.nsMenuItem()) }
    }
  }
}

/// 选中背景：用系统的「未强调」灰色（与 Electron 版的 bg-sel 接近），文字颜色不反白
final class ArticleRowBackground: NSTableRowView {
  override var isEmphasized: Bool {
    get { false }
    set {}
  }
  override func drawSelection(in dirtyRect: NSRect) {
    NSColor.unemphasizedSelectedContentBackgroundColor.setFill()
    NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 6, yRadius: 6).fill()
  }
}

/// 用 NSHostingView 承载 SwiftUI 行视图，随 NSTableView 复用
final class HostingCell<Content: View & Equatable>: NSTableCellView {
  private var host: NSHostingView<Content>?

  static func make(in table: NSTableView, id: String) -> HostingCell<Content> {
    if let cell = table.makeView(withIdentifier: .init(id), owner: nil) as? HostingCell<Content> { return cell }
    let cell = HostingCell<Content>()
    cell.identifier = .init(id)
    return cell
  }

  func set(_ view: Content) {
    if let host {
      if host.rootView != view { host.rootView = view }
      return
    }
    let h = NSHostingView(rootView: view)
    h.sizingOptions = [.intrinsicContentSize]
    h.translatesAutoresizingMaskIntoConstraints = false
    addSubview(h)
    NSLayoutConstraint.activate([
      h.leadingAnchor.constraint(equalTo: leadingAnchor), h.trailingAnchor.constraint(equalTo: trailingAnchor),
      h.topAnchor.constraint(equalTo: topAnchor), h.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])
    host = h
  }
}

/// 列表里 J/K 之外的方向键、回车交给系统；空格交给全局快捷键（翻页）
final class ArticleNSTableView: NSTableView {
  override func keyDown(with event: NSEvent) {
    if event.charactersIgnoringModifiers == " " { return nextResponder?.keyDown(with: event) ?? () }
    super.keyDown(with: event)
  }
}

/// 右键菜单项（AppKit 菜单，用闭包执行）
struct ContextMenuItem {
  var title: String
  var key: String = ""
  var enabled = true
  var separator = false
  var action: () -> Void = {}

  static let divider = ContextMenuItem(title: "", separator: true)

  func nsMenuItem() -> NSMenuItem {
    if separator { return .separator() }
    let item = NSMenuItem(title: title, action: #selector(MenuActionTarget.fire(_:)), keyEquivalent: "")
    item.target = MenuActionTarget.shared
    item.representedObject = MenuActionTarget.Box(action)
    item.keyEquivalent = key.lowercased()
    item.keyEquivalentModifierMask = []
    item.isEnabled = enabled
    return item
  }
}

/// 菜单项的统一 target：闭包放在 representedObject 里
final class MenuActionTarget: NSObject {
  static let shared = MenuActionTarget()
  final class Box: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
  }
  @objc func fire(_ sender: NSMenuItem) { (sender.representedObject as? Box)?.run() }
}
