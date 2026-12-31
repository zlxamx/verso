// 书架：在架的书（订阅 observeBooks，写操作后不手动刷新）、筛选、「上次读到」、侧栏要列的几本、键盘光标和滚动位置。
// 视图要的文字都在这里算好；记住上次停在书架还是订阅，下次启动回到那里。

import Foundation
import VersoModels

/// 侧栏「书架」下面的一行
nonisolated struct ShelfSidebarRow: Identifiable, Hashable {
  let id: Int64
  let title: String
  let cover: BookCoverModel
  /// 「38%」；还没开始的为 nil
  let percent: String?
}

extension ShelfText {
static func deleteMessage(_ b: Book) -> String {
    "《\(b.title)》会从书架上删除，Verso 里的这份文件移到废纸篓，阅读进度和译文一起删掉。你划的线、写的笔记和卡片都会保留。你原来的文件不受影响。"
  }
}

@MainActor
@Observable
final class ShelfStore {
  let service: (any BookService)?
  let importer: BookImportStore
  /// nil = 不记（自查、没打开库时）
  @ObservationIgnored private let defaults: UserDefaults?

  /// 最近读过的在前（服务排好的）
  private(set) var books: [Book] = []
  private(set) var loaded = false
  private(set) var counts: [ShelfFilter: Int] = [:]
  private(set) var resume: ShelfResumeModel?
  private(set) var visible: [ShelfBookModel] = []
  private(set) var sidebar: [ShelfSidebarRow] = []

  var filter = ShelfFilter.all {
    didSet { if filter != oldValue { updateVisible() } }
  }
  /// 键盘光标，离开书架再回来还在
  var cursor: ShelfTarget?
  @ObservationIgnored var scrollOffset: CGFloat = 0
  var confirmDelete: Book?
  /// 正拖着书经过窗口：文件名
  var dropNames: [String]?

  private static let sideKey = "verso.side"

  init(service: (any BookService)?, defaults: UserDefaults?) {
    self.service = service
    self.defaults = defaults
    importer = BookImportStore(service: service)
  }

  func apply(_ list: [Book]) {
    books = list
    loaded = true
    counts = Dictionary(uniqueKeysWithValues: ShelfFilter.allCases.map { f in (f, list.count { f.includes($0.state) }) })
    resume = list.first { $0.state == .reading && $0.lastReadAt != nil }.map(ShelfResumeModel.init)
    sidebar = Self.sidebarRows(list)
    updateVisible()
  }

  private func updateVisible() {
    visible = books.filter { filter.includes($0.state) }.map(ShelfBookModel.init)
  }

  func book(_ id: Int64) -> Book? { books.first { $0.id == id } }

  /// 在读的书。一本在读的都没有时，列最近加进来、还没开始的那本：导入第一本后侧栏能直接点开它
  static func sidebarRows(_ list: [Book]) -> [ShelfSidebarRow] {
    let reading = list.filter { $0.state == .reading }
    let shown = reading.isEmpty ? list.filter { $0.state == .unread }.max { $0.addedAt < $1.addedAt }.map { [$0] } ?? [] : reading
    return shown.map { b in
      ShelfSidebarRow(
        id: b.id, title: b.title, cover: BookCoverModel(title: b.title, url: b.coverURL),
        percent: b.state == .reading ? "\(ShelfText.percent(b))%" : nil)
    }
  }

  // MARK: - 上次停在哪边

  var startsOnShelf: Bool { defaults?.string(forKey: Self.sideKey) == "shelf" }

  /// 笔记不算哪一边，不改
  func rememberSide(_ item: SidebarItem) {
    guard let defaults, item != .notes else { return }
    defaults.set(item == .shelf ? "shelf" : "feeds", forKey: Self.sideKey)
  }
}
