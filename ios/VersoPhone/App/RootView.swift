// 导航栈：根页面是订阅源页，其余页面按 Route 映射（只在这里改映射）。
import SwiftUI

struct RootView: View {
  @Environment(PhoneEnvironment.self) private var env
  @Environment(Router.self) private var router

  var body: some View {
    @Bindable var router = router
    NavigationStack(path: $router.path) {
      FeedsView()
        .navigationDestination(for: Route.self) { Self.destination($0) }
    }
    .safeAreaInset(edge: .top) {
      if let message = env.startupError { StartupErrorBanner(message: message) }
    }
  }

  @ViewBuilder
  static func destination(_ route: Route) -> some View {
    switch route {
    case .articles(let scope): ArticleListView(scope: scope)
    // .id：「下一篇」会原地换掉同一层的文章，要当成新页面重建
    case .reader(let articleId, let excerptId): ReaderView(articleId: articleId, excerptId: excerptId).id(articleId)
    case .notes: NotesListView()
    case .settings: SettingsView()
    }
  }
}

private struct StartupErrorBanner: View {
  let message: String

  var body: some View {
    Text(message)
      .font(.footnote)
      .foregroundStyle(.white)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(10)
      .background(.red)
  }
}
