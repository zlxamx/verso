// 阅读页（M3）。入口 ReaderView(articleId:excerptId:)：excerptId 非空时（从笔记列表来）滚到那一句。
// reader-bridge.js / reader.css 等在 App bundle 的 reader/ 子目录（Bundle.main.url(forResource:withExtension:subdirectory: "reader")）。
import SwiftUI

struct ReaderView: View {
  let articleId: Int64
  var excerptId: Int64?

  var body: some View {
    PlaceholderPage(title: "阅读", detail: "M3 占位：文章 #\(articleId)" + (excerptId.map { "，摘录 #\($0)" } ?? "")) {
      EmptyView()
    }
    .navigationBarTitleDisplayMode(.inline)
  }
}
