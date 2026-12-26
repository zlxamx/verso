// 占位：图书阅读页（EB2B）和书的笔记（EB2C）的入口。联调（EB3）时整个文件删掉。

import VersoModels

extension AppStore {
  /// 先只做「开始读」会记下的事：上次读到、还没开始 → 在读
  func openBook(_ bookId: Int64) {
    guard let books = env.books else { return }
    Task {
      do throws(VersoError) {
        let o = try await books.outline(bookId)
        guard let chapter = o.book.position?.chapterId ?? o.chapters.first(where: \.linear)?.id else { return }
        try await books.openChapter(chapter)
        show("《\(o.book.title)》：图书阅读页还没接上")
      } catch {
        show(error.message)
      }
    }
  }

  func showBookNotes(uid: String) { show("按书看笔记还没接上") }
}
