// 文章列表的 NSTableView 封装（路线 A：强制 overlay 沉浸滚动条、通栏选中态、鼠标悬停高亮与 0.5pt 极淡分隔线）。
// 只为可见行建视图（NSHostingView 承载 SwiftUI 行视图并复用）；行高自动。

import AppKit
import SwiftUI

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
  /// 列表是否滚动离开顶部（用于显隐 52pt 顶栏底部分隔线）
  var onScrolled: (Bool) -> Void = { _ in }
  /// 最上面一行和它的顶边离视口顶边多远：去书架再回来时滚回那里
  var onTopRow: (Int64, CGFloat) -> Void = { _, _ in }
  /// 刚从书架回来、表格重建时滚到哪；平时 nil
  var returnTop: () -> (id: Int64, offset: CGFloat)? = { nil }
  let menu: (ArticleRowModel) -> [ContextMenuItem]

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> OverlayNSScrollView {
    let table = ArticleNSTableView()
    table.headerView = nil
    table.style = .plain
    table.intercellSpacing = .zero
    table.usesAutomaticRowHeights = true
    table.rowHeight = skim ? 36 : 96
    table.backgroundColor = .clear
    table.selectionHighlightStyle = .regular
    table.allowsEmptySelection = true
    table.focusRingType = .none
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
    table.onHoverRowChanged = { [weak c] oldRow, newRow in
      c?.hoverChanged(from: oldRow, to: newRow)
    }
    let menu = NSMenu()
    menu.delegate = c
    table.menu = menu
    c.table = table

    let scroll = OverlayNSScrollView()
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = false
    scroll.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(c, selector: #selector(Coordinator.scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    c.parent = self
    c.apply(self, force: true)
    return scroll
  }

  func updateNSView(_ nsView: OverlayNSScrollView, context: Context) {
    context.coordinator.parent = self
    context.coordinator.apply(self, force: false)
  }

  @MainActor
  final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    var parent: ArticleTableView!
    weak var table: ArticleNSTableView?
    private var rows: [ArticleRowModel] = []
    private var generation = -1
    private var skim = false
    private var syncingSelection = false
    private var lastVisible: [Int64] = []
    private var lastScrolled = false
    private var hoveredRow = -1

    /// 正在执行 NSTableView 的委托回调时为 true：这期间不能改表格（AppKit 会报「reentrant operation」）
    private var inCallback = false

    func apply(_ p: ArticleTableView, force: Bool) {
      guard let table else { return }
      if inCallback {
        // 推迟时用执行那一刻的最新 parent：捕获当时的 p 会在更新的数据已上表之后再把表格倒退回旧快照，
        // 而 SwiftUI 不会再调 updateNSView，表格就一直停在旧内容（如标题译文只显示前几条）
        DispatchQueue.main.async { [weak self] in
          guard let self, let latest = self.parent else { return }
          self.apply(latest, force: force)
        }
        return
      }
      let old = rows
      rows = p.rows
      if force || p.generation != generation || p.skim != skim {
        let modeChanged = p.skim != skim
        generation = p.generation
        skim = p.skim
        hoveredRow = -1
        table.rowHeight = skim ? 36 : 96
        // 清掉旧的选中：新列表里选中的恰好是同一行号时，syncSelection 也要滚过去
        syncingSelection = true
        table.deselectAll(nil)
        syncingSelection = false
        table.reloadData()
        if modeChanged { scrollToSelection(center: true) } else { table.scroll(.zero) }
        let gen = generation
        let back = force ? p.returnTop() : nil
        table.layoutSubtreeIfNeeded()
        DispatchQueue.main.async { [weak self] in
          if let back, let i = self?.rows.firstIndex(where: { $0.id == back.id }) { self?.scroll(toRow: i, offset: back.offset) } else { self?.revealSelection() }
          p.onRendered(gen)
        }
      } else if old.map(\.id) == rows.map(\.id) {
        let changed = IndexSet(rows.indices.filter { rows[$0] != old[$0] })
        // 缩略图出现或消失会改变行高，表格不会自己重量（开关缩略图时整个列表都变）
        if !skim, changed.contains(where: { (rows[$0].thumbnailURL == nil) != (old[$0].thumbnailURL == nil) }) {
          reloadPreservingScroll()
        } else {
          for idx in changed { refreshCell(idx) }
        }
      } else if rows.count > old.count, Array(rows.prefix(old.count)).map(\.id) == old.map(\.id) {
        table.insertRows(at: IndexSet(old.count..<rows.count), withAnimation: [])
      } else {
        insertPreservingScroll(old: old)
      }
      syncSelection(p.selectedId)
      DispatchQueue.main.async { [weak self] in self?.scrolled() }
    }

    func hoverChanged(from oldRow: Int, to newRow: Int) {
      hoveredRow = newRow
      guard let table else { return }
      for idx in [oldRow, newRow] where idx >= 0 && idx < rows.count {
        if let rv = table.rowView(atRow: idx, makeIfNecessary: false) as? ArticleRowBackground {
          rv.isHovered = (idx == newRow)
        }
        if skim, let cell = table.view(atColumn: 0, row: idx, makeIfNecessary: false) as? HostingCell<SkimRowView> {
          let r = rows[idx]
          let id = r.id
          cell.set(SkimRowView(row: r, selected: table.selectedRow == idx, hovered: idx == newRow, onToggleStar: { [weak self] in self?.parent.onToggleStar(id) }))
        }
      }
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
      let changed = rows.indices.filter { i in old.first { $0.id == rows[i].id }.map { $0 != rows[i] } ?? false }
      for idx in changed { refreshCell(idx) }
      if let anchor, let offset = anchorOffset, let i = rows.firstIndex(where: { $0.id == anchor }), scroll.contentView.bounds.minY > 0 {
        table.layoutSubtreeIfNeeded()
        let y = table.rect(ofRow: i).minY - offset
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, y)))
        scroll.reflectScrolledClipView(scroll.contentView)
      }
    }

    /// 整表重排，第一个可见行留在原来的位置
    private func reloadPreservingScroll() {
      guard let table, let scroll = table.enclosingScrollView else { return }
      let clip = scroll.contentView
      let first = table.rows(in: clip.bounds).location
      let offset = table.rect(ofRow: first).minY - clip.bounds.minY
      let atTop = clip.bounds.minY <= 0
      // 重排会清掉选中；在这里原样选回去，免得 syncSelection 以为换了文章、滚到选中的那一行
      let selected = table.selectedRow
      syncingSelection = true
      table.reloadData()
      if selected >= 0, selected < rows.count { table.selectRowIndexes([selected], byExtendingSelection: false) }
      syncingSelection = false
      table.layoutSubtreeIfNeeded()
      guard !atTop, first < rows.count else { return }
      self.scroll(toRow: first, offset: offset)
    }

    /// 这一行的顶边离视口顶边 offset。上面的行还没量过，按估高先滚过去，排好版再对一次
    private func scroll(toRow row: Int, offset: CGFloat) {
      guard let table, let scroll = table.enclosingScrollView else { return }
      let clip = scroll.contentView
      for _ in 0..<2 {
        clip.scroll(to: NSPoint(x: 0, y: max(0, table.rect(ofRow: row).minY - offset)))
        scroll.reflectScrolledClipView(clip)
        table.layoutSubtreeIfNeeded()
      }
    }

    /// 就地更新屏幕上已有的单元格；不在屏幕上的行不用管，滚到时 viewFor 按最新 rows 建。
    /// 不用 reloadData(forRowIndexes:)：实测那条路径换上的 NSHostingView 不重绘，数据已更新、屏幕却停在旧内容，
    /// 要滚动或切换后才显示（列表标题译文只显示前几条）
    private func refreshCell(_ idx: Int) {
      guard let table, idx < rows.count, let view = table.view(atColumn: 0, row: idx, makeIfNecessary: false) else { return }
      let r = rows[idx]
      if let cell = view as? HostingCell<SkimRowView> {
        let id = r.id
        cell.set(
          SkimRowView(
            row: r, selected: table.selectedRow == idx, hovered: hoveredRow == idx,
            onToggleStar: { [weak self] in self?.parent.onToggleStar(id) }))
      } else if let cell = view as? HostingCell<ArticleRowView> {
        cell.set(ArticleRowView(row: r))
      }
    }

    private func syncSelection(_ id: Int64?) {
      guard let table else { return }
      let prev = table.selectedRow
      let index = id.flatMap { id in rows.firstIndex { $0.id == id } }
      guard prev != (index ?? -1) else { return }
      syncingSelection = true
      if let index {
        table.selectRowIndexes([index], byExtendingSelection: false)
        table.scrollRowToVisible(index)
      } else {
        table.deselectAll(nil)
      }
      syncingSelection = false
      refreshSelectionAdjacents(old: prev, new: index ?? -1)
    }

    /// 换了一批行之后，选中的那行可能在很下面：行高是估的，滚过去排好版再对一次。表格刚建时还没有大小，所以推迟一拍才调用
    private func revealSelection() {
      guard let table, let scroll = table.enclosingScrollView, table.selectedRow >= 0 else { return }
      for _ in 0..<3 where !scroll.contentView.bounds.contains(table.rect(ofRow: table.selectedRow)) {
        table.scrollRowToVisible(table.selectedRow)
        table.layoutSubtreeIfNeeded()
      }
    }

    private func refreshSelectionAdjacents(old: Int, new: Int) {
      guard let table else { return }
      let candidates = Set([old - 1, old, new - 1, new].filter { $0 >= 0 && $0 < rows.count })
      for idx in candidates {
        if let rv = table.rowView(atRow: idx, makeIfNecessary: false) as? ArticleRowBackground {
          rv.needsDisplay = true
        }
        if skim, let cell = table.view(atColumn: 0, row: idx, makeIfNecessary: false) as? HostingCell<SkimRowView> {
          let r = rows[idx]
          let id = r.id
          cell.set(SkimRowView(row: r, selected: table.selectedRow == idx, hovered: hoveredRow == idx, onToggleStar: { [weak self] in self?.parent.onToggleStar(id) }))
        }
      }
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
      let selected = tableView.selectedRow == row
      if skim {
        let id = r.id
        let cell = HostingCell<SkimRowView>.make(in: tableView, id: "skim")
        cell.set(SkimRowView(row: r, selected: selected, hovered: hoveredRow == row, onToggleStar: { [weak self] in self?.parent.onToggleStar(id) }))
        return cell
      }
      let cell = HostingCell<ArticleRowView>.make(in: tableView, id: "row")
      cell.set(ArticleRowView(row: r))
      return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
      let rv = tableView.makeView(withIdentifier: .init("rowView"), owner: nil) as? ArticleRowBackground
        ?? { let v = ArticleRowBackground(); v.identifier = .init("rowView"); return v }()
      rv.isHovered = (row == hoveredRow)
      return rv
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
      guard !syncingSelection, let table else { return }
      let row = table.selectedRow
      for idx in max(0, row - 2)..<min(rows.count, row + 2) {
        if let rv = table.rowView(atRow: idx, makeIfNecessary: false) as? ArticleRowBackground {
          rv.needsDisplay = true
        }
      }
      if skim {
        let visible = table.rows(in: table.visibleRect)
        for idx in visible.location..<min(rows.count, visible.location + visible.length) {
          if let cell = table.view(atColumn: 0, row: idx, makeIfNecessary: false) as? HostingCell<SkimRowView> {
            let r = rows[idx]
            let id = r.id
            cell.set(SkimRowView(row: r, selected: idx == row, hovered: idx == hoveredRow, onToggleStar: { [weak self] in self?.parent.onToggleStar(id) }))
          }
        }
      }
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
      guard let table, let scroll = table.enclosingScrollView else { return }
      let isScrolled = scroll.contentView.bounds.origin.y > 10
      if isScrolled != lastScrolled {
        lastScrolled = isScrolled
        let onScrolled = parent.onScrolled
        DispatchQueue.main.async { onScrolled(isScrolled) }
      }
      guard !rows.isEmpty else { return }
      let visible = table.rows(in: scroll.contentView.bounds)
      if scroll.window != nil, visible.length > 0, visible.location < rows.count {
        parent.onTopRow(rows[visible.location].id, table.rect(ofRow: visible.location).minY - scroll.contentView.bounds.minY)
      }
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

/// 通栏选中态 + 鼠标悬停态 + 0.5pt 极淡底部分隔线（对齐 Electron 版 ArticleList.tsx）
final class ArticleRowBackground: NSTableRowView {
  var isHovered = false {
    didSet { if oldValue != isHovered { needsDisplay = true } }
  }

  override var isEmphasized: Bool {
    get { false }
    set {}
  }

  private var isDark: Bool {
    effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
  }

  override func drawSelection(in dirtyRect: NSRect) {
    VersoPalette.nsSel(isDark).setFill()
    bounds.fill()
  }

  override func drawBackground(in dirtyRect: NSRect) {
    if isHovered && !isSelected {
      VersoPalette.nsHover(isDark).setFill()
      bounds.fill()
    }
    if !isSelected && !isNextRowSelected {
      VersoPalette.nsLine(isDark).setFill()
      NSRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5).fill()
    }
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

/// 支持鼠标悬停行追踪；空格交给全局快捷键（翻页）
final class ArticleNSTableView: NSTableView {
  var onHoverRowChanged: ((Int, Int) -> Void)?
  private var trackedRow = -1
  private var trackingArea: NSTrackingArea?

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea { removeTrackingArea(trackingArea) }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingArea = area
  }

  override func mouseMoved(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    let next = row(at: point)
    updateHoveredRow(next)
    super.mouseMoved(with: event)
  }

  override func mouseExited(with event: NSEvent) {
    updateHoveredRow(-1)
    super.mouseExited(with: event)
  }

  private func updateHoveredRow(_ next: Int) {
    guard next != trackedRow else { return }
    let old = trackedRow
    trackedRow = next
    onHoverRowChanged?(old, next)
  }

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
