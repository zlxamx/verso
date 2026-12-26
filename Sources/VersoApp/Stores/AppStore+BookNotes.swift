// 笔记页里书的部分与外面的接线：书架、图书阅读页从这里打开一本书的笔记。

import Foundation
import VersoModels

extension AppStore {
  /// 笔记页打开这本书的笔记（书架右键「看这本书的笔记」、图书阅读页顶栏的「笔记」）。uid 是 Book.uid / ExcerptBook.uid
  func showBookNotes(uid: String) {
    select(.notes)
    Task { await notes.openBook(uid) }
  }
}
