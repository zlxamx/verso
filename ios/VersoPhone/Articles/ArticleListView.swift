// 文章列表 / 速览（M2）。入口 ArticleListView(scope:)；点文章 → Route.reader(articleId:)。
import SwiftUI
import VersoModels

struct ArticleListView: View {
  let scope: Scope

  var body: some View {
    PlaceholderPage(title: Self.title(scope), detail: "M2 占位：文章列表、速览、全部标为已读") {
      NavigationLink("示例文章 #1", value: Route.reader(articleId: 1))
    }
  }

  static func title(_ scope: Scope) -> String {
    switch scope {
    case .all: "全部文章"
    case .unread: "未读"
    case .starred: "星标"
    case .folder(let id): "文件夹 #\(id)"
    case .feed(let id): "订阅源 #\(id)"
    }
  }
}
