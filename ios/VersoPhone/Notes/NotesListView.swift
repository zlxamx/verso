// 笔记列表（M4）。入口 NotesListView()；点一条摘录 → Route.reader(articleId:excerptId:)。
import SwiftUI

struct NotesListView: View {
  var body: some View {
    PlaceholderPage(title: "笔记", detail: "M4 占位：摘录列表，可筛「有想法」") {
      NavigationLink("示例摘录（文章 #1）", value: Route.reader(articleId: 1, excerptId: 1))
    }
  }
}
