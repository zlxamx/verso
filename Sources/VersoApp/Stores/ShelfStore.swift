// 书架：在架的书（订阅 observeBooks，写操作后不手动刷新）、筛选、「上次读到」、侧栏要列的几本、键盘光标和滚动位置。
// 视图要的文字都在这里算好；记住上次停在书架还是订阅，下次启动回到那里。

import Foundation
import VersoModels

nonisolated enum ShelfFilter: CaseIterable, Hashable {
  case all, reading, unread, finished

  var title: String {
    switch self {
    case .all: "全部"
    case .reading: "在读"
    case .unread: "还没开始"
    case .finished: "读完"
    }
  }

  var emptyText: String {
    switch self {
    case .all: "书架上还没有书"
    case .reading: "没有在读的书"
    case .unread: "没有还没开始的书"
    case .finished: "还没有读完的书"
    }
  }

  func includes(_ s: BookState) -> Bool {
    switch self {
    case .all: true
    case .reading: s == .reading
    case .unread: s == .unread
    case .finished: s == .finished
    }
  }
}

/// 封面要的几样；没有图片时用书名生成
nonisolated struct BookCoverModel: Hashable {
  var title: String
  var author = ""
  var url: URL?
}

/// 书架网格里的一本
nonisolated struct ShelfBookModel: Identifiable, Hashable {
  let id: Int64
  let title: String
  let cover: BookCoverModel
  let state: BookState
  /// 「读到 38%」「还没开始」「读完」
  let status: String
  let accessibilityLabel: String

  init(_ b: Book) {
    id = b.id
    title = b.title
    cover = BookCoverModel(title: b.title, author: b.author, url: b.coverURL)
    state = b.state
    status = ShelfText.status(b)
    accessibilityLabel = [b.title, b.author, status].filter { !$0.isEmpty }.joined(separator: "，")
  }
}

/// 书架顶上「上次读到」那一条
nonisolated struct ShelfResumeModel: Hashable {
  let id: Int64
  let title: String
  let cover: BookCoverModel
  /// 「退潮之后 · 本章还有约 7 分钟」；只写章名，不自己编「第几章」
  let detail: String
  /// 0...1
  let fraction: Double

  init(_ b: Book) {
    id = b.id
    title = b.title
    cover = BookCoverModel(title: b.title, author: b.author, url: b.coverURL)
    detail = b.position.map { p in
      [p.chapterTitle, "本章还有约 \(p.minutesLeft) 分钟"].filter { !$0.isEmpty }.joined(separator: " · ")
    } ?? "从头开始"
    fraction = min(1, max(0, b.percent / 100))
  }
}

/// 侧栏「书架」下面的一行
nonisolated struct ShelfSidebarRow: Identifiable, Hashable {
  let id: Int64
  let title: String
  let cover: BookCoverModel
  /// 「38%」；还没开始的为 nil
  let percent: String?
}

nonisolated enum ShelfText {
  /// 往下取整：没读完就不会显示 100%
  static func percent(_ b: Book) -> Int { percent(b.percent) }
  /// 所有地方的百分比都用它。小数误差（56.9999…）不能少算 1
  static func percent(_ p: Double) -> Int { Int(min(100, max(0, p)) + 1e-6) }

  static func status(_ b: Book) -> String {
    switch b.state {
    // 读过又放下的
    case .unread: percent(b) > 0 ? "停在 \(percent(b))%" : "还没开始"
    case .finished: "读完"
    case .reading: percent(b) == 0 ? "刚开始读" : "读到 \(percent(b))%"
    }
  }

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
