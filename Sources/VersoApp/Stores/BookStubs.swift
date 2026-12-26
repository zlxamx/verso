// 图书阅读视图（EB2B）做好之前的占位：联调（EB3）时整个文件删掉。

import Foundation
import VersoModels

extension AppStore {
  /// 打开书，回到上次读的地方
  func openBook(_ bookId: Int64) {
    Log.info("占位：打开书 \(bookId)", "notes")
    show("图书阅读页还没有接上")
  }

  /// 打开到某章，有摘录就滚到那条
  func openBook(_ bookId: Int64, chapterId: Int64, excerptId: Int64?) {
    Log.info("占位：打开书 \(bookId) 第 \(chapterId) 章，摘录 \(excerptId ?? 0)", "notes")
    show("图书阅读页还没有接上")
  }
}
