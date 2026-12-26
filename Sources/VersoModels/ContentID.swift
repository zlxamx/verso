/// 阅读页里正在读的东西：一篇文章，或书里的一章。翻译、摘录、阅读位置都按它找到各自的表。
/// 两种 id 各编各的号，不能混用，所以不直接传 Int64。
public enum ContentID: Hashable, Sendable {
  /// articles.id
  case article(Int64)
  /// book_chapters.id
  case chapter(Int64)

  public var articleId: Int64? { if case .article(let id) = self { id } else { nil } }
  public var chapterId: Int64? { if case .chapter(let id) = self { id } else { nil } }
}
