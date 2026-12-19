// 手机端所有页面的路由集中在这里（M0 定义，改动要通知各页面的负责会话）。
// 页面之间只通过 Route 跳转：`NavigationLink(value: Route.articles(.unread))` 或 `router.push(.reader(articleId: id))`。
// 每个 case 对应一个页面的入口签名，目的地在 RootView.destination 里映射。
import Observation
import SwiftUI
import VersoModels

enum Route: Hashable {
  /// 文章列表 / 速览（M2）：Scope 来自 VersoModels —— .all / .unread / .starred / .folder(文件夹 id) / .feed(订阅源 id)
  case articles(Scope)
  /// 阅读页（M3）：文章 id；从笔记列表跳回原文时带上摘录 id，阅读页滚到那一句
  case reader(articleId: Int64, excerptId: Int64? = nil)
  /// 笔记列表（M4）
  case notes
  /// 设置
  case settings
}

/// 导航栈的路径。根页面是订阅源页（FeedsView），不在 path 里。
@Observable
final class Router {
  var path: [Route] = []
  /// 最近一次打开文章的列表，阅读页取它的「下一篇」。列表 Store 归列表页所有，这里不持有
  @ObservationIgnored weak var sequence: (any ReadingSequence)?

  func push(_ route: Route) { path.append(route) }
  func openArticle(_ id: Int64, from sequence: any ReadingSequence) {
    self.sequence = sequence
    sequence.opened(id)
    push(.reader(articleId: id))
  }

  /// 阅读页原地换成下一篇：替换而不是压栈，返回仍然直接回列表
  func replaceReader(at index: Int, with id: Int64, from sequence: any ReadingSequence) {
    guard path.indices.contains(index), case .reader = path[index] else { return }
    self.sequence = sequence
    sequence.opened(id)
    path[index] = .reader(articleId: id)
  }

  func pop() { if !path.isEmpty { path.removeLast() } }
  func popToRoot() { path.removeAll() }
}
