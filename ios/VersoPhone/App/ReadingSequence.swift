// 阅读页的「下一篇」：顺序由进来的那个列表决定。列表打开文章时把自己交给 Router，阅读页首次出现时取走；
// 从笔记列表等没有顺序的地方进来时为 nil，文末不显示「下一篇」。

/// 文末卡片上的内容
struct NextArticle: Codable, Equatable {
  let id: Int64
  let title: String
  let titleZh: String?
  let feedTitle: String
}

protocol ReadingSequence: AnyObject {
  /// 列表里 id 后面的一篇；已加载的不够时会再取一页。没有了返回 nil
  func next(after id: Int64) async -> NextArticle?
  /// 打开了一篇（列表据此更新已读，返回时核对状态）
  func opened(_ id: Int64)
  /// 阅读页真正退出、回到列表了。换下一篇时系统也会让列表短暂出现一下，所以不能用列表自己的出现来判断
  func returned()
}
