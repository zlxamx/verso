// 设置页「订阅」一节（M1）：导入 / 导出 OPML，自动刷新间隔、订阅源排序、显示未读数。
// 设置项只取 Mac 版里适合手机的（Dock 角标、开机启动、隐藏已读的源等不要）。
import Observation
import SwiftUI
import VersoModels

@Observable
final class SubscriptionSettingsState {
  var settings = VersoModels.Settings()
  var importing = false
  var exportDoc: OPMLDocument?
  var message: String?

  func observe(_ env: PhoneEnvironment) async {
    guard let svc = env.settings else { return }
    for await s in svc.observe() { settings = s }
  }

  func prepareExport(_ env: PhoneEnvironment) {
    guard let opml = env.kit?.opml else { return }
    do throws(VersoError) {
      exportDoc = OPMLDocument(xml: try opml.exportXML())
    } catch {
      message = error.message
    }
  }
}

struct SubscriptionSettingsSection: View {
  @Environment(PhoneEnvironment.self) private var env
  let state: SubscriptionSettingsState

  private static let intervals = [0, 15, 30, 60]

  var body: some View {
    Section {
      Button("导入 OPML…") { state.importing = true }
      Button("导出 OPML…") { state.prepareExport(env) }
      Picker("自动刷新", selection: binding(\.refreshIntervalMin)) {
        ForEach(intervalChoices, id: \.self) { m in Text(m == 0 ? "只手动刷新" : "每 \(m) 分钟").tag(m) }
      }
      Picker("订阅源排序", selection: binding(\.feedSortOrder)) {
        ForEach(FeedSortOrder.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      Toggle("显示未读数", isOn: binding(\.sidebarShowUnreadCount))
    } header: {
      Text("订阅")
    } footer: {
      Text(state.message ?? "App 打开时按这个间隔刷新全部订阅，刷新不会自动翻译；也可以在订阅页下拉刷新。")
    }
  }

  private var intervalChoices: [Int] {
    Self.intervals.contains(state.settings.refreshIntervalMin) ? Self.intervals : Self.intervals + [state.settings.refreshIntervalMin]
  }

  private func binding<T>(_ key: WritableKeyPath<VersoModels.Settings, T>) -> Binding<T> where T: Sendable {
    Binding(
      get: { state.settings[keyPath: key] },
      set: { value in
        state.settings[keyPath: key] = value
        guard let svc = env.settings else { return }
        Task { _ = try? await svc.update { $0[keyPath: key] = value } }
      })
  }
}

/// 挂在外层 Form 上，避免 Section 把 .overlay / .fileImporter / .fileExporter / .task 复制到每一行
struct SubscriptionSettingsModifiers: ViewModifier {
  @Bindable var state: SubscriptionSettingsState
  @Environment(PhoneEnvironment.self) private var env

  func body(content: Content) -> some View {
    content
      .opmlImporter(isPresented: $state.importing) { state.message = $0 }
      .fileExporter(
        isPresented: Binding(get: { state.exportDoc != nil }, set: { if !$0 { state.exportDoc = nil } }),
        document: state.exportDoc, contentType: .opml, defaultFilename: "Verso.opml"
      ) { result in
        if case .failure(let error) = result {
          state.message = "导出失败：\(error.localizedDescription)"
        } else {
          state.message = "已导出 OPML"
        }
      }
      .task { await state.observe(env) }
  }
}
