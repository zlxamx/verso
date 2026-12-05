import SwiftUI

struct MainView: View {
  let env: AppEnvironment
  @State private var list: ArticleListStore
  @State private var reader: ReaderStore
  @State private var showSettings = false

  init(env: AppEnvironment) {
    self.env = env
    _list = State(initialValue: ArticleListStore(repo: env.articles))
    _reader = State(initialValue: ReaderStore(env: env))
  }

  var body: some View {
    NavigationSplitView {
      ArticleListView(store: list)
        .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 480)
    } detail: {
      ReaderView(store: reader, showSettings: $showSettings)
    }
    .overlay { if let e = env.startupError { StartupErrorView(text: e) } }
    .sheet(isPresented: $showSettings) { SettingsSheet(secrets: env.secrets) }
    .onChange(of: list.selection) { _, id in
      if let id { Task { await reader.open(id) } }
    }
    .task {
      list.select(scope: .all)
      if let path = env.smokePath { await Smoke.run(list: list, reader: reader, output: path) }
    }
  }
}

struct StartupErrorView: View {
  let text: String
  var body: some View {
    Text(text)
      .padding(20)
      .background(.regularMaterial, in: .rect(cornerRadius: 10))
      .textSelection(.enabled)
  }
}
