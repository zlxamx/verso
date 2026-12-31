// 书架上要显示的文字和模型，Mac 和手机共用（ios/project.yml 直接引用这个文件，改了要两端都编译）。

import Foundation
import VersoModels

nonisolated enum ShelfFilter: CaseIterable, Hashable {
  case all, reading, unread, finished

  var title: String {
    switch self {
    case .all: "全部"
    case .reading: "在读"
    case .unread: "待读"
    case .finished: "读完"
    }
  }

  var emptyText: String {
    switch self {
    case .all: "书架上还没有书"
    case .reading: "没有在读的书"
    case .unread: "没有待读的书"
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
}
