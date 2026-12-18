// 订阅源页（M1）：根页面。入口 FeedsView()。
// 跳转：全部 / 未读 / 星标 / 文件夹 / 单个源 → Route.articles(Scope)；笔记 → Route.notes；设置 → Route.settings。
import SwiftUI
import VersoModels

struct FeedsView: View {
  var body: some View {
    PlaceholderPage(title: "订阅", detail: "M1 占位：订阅源、文件夹、导入 OPML") {
      NavigationLink("全部文章", value: Route.articles(.all))
      NavigationLink("未读", value: Route.articles(.unread))
      NavigationLink("星标", value: Route.articles(.starred))
      NavigationLink("示例订阅源 #1", value: Route.articles(.feed(1)))
      NavigationLink("笔记", value: Route.notes)
    }
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        NavigationLink(value: Route.settings) { Image(systemName: "gearshape") }
          .accessibilityLabel("设置")
      }
    }
  }
}
