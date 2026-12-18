// 设置页「订阅」一节（M1）：导入 / 导出 OPML，自动刷新间隔、订阅源排序、显示未读数。
// 设置项只取 Mac 版里适合手机的（Dock 角标、开机启动、隐藏已读的源等不要）。
import SwiftUI
import VersoModels

struct SubscriptionSettingsSection: View {
  @Environment(PhoneEnvironment.self) private var env
  @State private var settings = VersoModels.Settings()
  @State private var importing = false
  @State private var exportDoc: OPMLDocument?
  @State private var message: String?

  private static let intervals = [0, 15, 30, 60]

  var body: some View {
    Section {
      Button("导入 OPML…") { importing = true }
      Button("导出 OPML…") { prepareExport() }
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
      Text(message ?? "App 打开时按这个间隔刷新全部订阅，刷新不会自动翻译；也可以在订阅页下拉刷新。")
    }
    .opmlImporter(isPresented: $importing) { message = $0 }
    .fileExporter(isPresented: Binding(get: { exportDoc != nil }, set: { if !$0 { exportDoc = nil } }),
                  document: exportDoc, contentType: .opml, defaultFilename: "Verso.opml") { result in
      if case .failure(let error) = result { message = "导出失败：\(error.localizedDescription)" } else { message = "已导出 OPML" }
    }
    .task { await observe() }
  }

  private var intervalChoices: [Int] {
    Self.intervals.contains(settings.refreshIntervalMin) ? Self.intervals : Self.intervals + [settings.refreshIntervalMin]
  }

  private func observe() async {
    guard let svc = env.settings else { return }
    for await s in svc.observe() { settings = s }
  }

  private func binding<T>(_ key: WritableKeyPath<VersoModels.Settings, T>) -> Binding<T> where T: Sendable {
    Binding(
      get: { settings[keyPath: key] },
      set: { value in
        settings[keyPath: key] = value
        guard let svc = env.settings else { return }
        Task { _ = try? await svc.update { $0[keyPath: key] = value } }
      })
  }

  private func prepareExport() {
    guard let opml = env.kit?.opml else { return }
    do throws(VersoError) {
      exportDoc = OPMLDocument(xml: try opml.exportXML())
    } catch {
      message = error.message
    }
  }
}
