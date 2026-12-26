// 联调时整个删掉：EB2A 的 showShelf、EB2C 的 showBookNotes 在各自的分支里实现。

import VersoModels

extension AppStore {
  func showShelf() { closeBook() }
  func showBookNotes(uid: String) { select(.notes) }
}
