// 设置页「翻译」一节（M3）：DeepSeek API Key（存手机钥匙串，明文只经过 SettingsService.setApiKey）、保存后自动校验、
// 翻译风格、列表标题翻译；接口地址和模型收在「高级」里。文案与 Mac 的设置 →「翻译」相同。
// 译文引用样式不放：手机上译文固定不带左竖线（设计稿已定）。
import Observation
import SwiftUI
import VersoModels

@MainActor
@Observable
final class TranslationSettingsModel {
  enum TestState: Equatable {
    case idle, testing
    case ok(String)
    case fail(String)
  }

  private(set) var settings = VersoModels.Settings()
  private(set) var keyStatus = ApiKeyStatus(configured: false, masked: nil)
  var keyDraft = ""
  var editingKey = false
  private(set) var savingKey = false
  private(set) var keyError: String?
  private(set) var test: TestState = .idle
  var baseUrlDraft = ""
  var modelDraft = ""

  @ObservationIgnored private let service: (any SettingsService)?
  /// 测试连接（iOS 17 不支持 typed throws 的函数类型，所以用 Result）
  @ObservationIgnored private let testConnection: (() async -> Result<ConnectionTest, VersoError>)?
  @ObservationIgnored private var testSeq = 0

  init(service: (any SettingsService)?, testConnection: (() async -> Result<ConnectionTest, VersoError>)?) {
    self.service = service
    self.testConnection = testConnection
  }

  convenience init(env: PhoneEnvironment) {
    let t = env.translation
    self.init(
      service: env.settings,
      testConnection: t.map { c in
        {
          do throws(VersoError) { return .success(try await c.testConnection()) } catch { return .failure(error) }
        }
      })
  }

  func load() async {
    guard let service else { return }
    do throws(VersoError) {
      let (s, k) = try await service.get()
      settings = s
      keyStatus = k
      editingKey = !k.configured
      baseUrlDraft = s.baseUrl
      modelDraft = s.model
    } catch {
      keyError = error.message
    }
  }

  /// 订阅设置变化（挂在视图 `.task` 里，随视图消失自动取消，避免泄漏订阅）
  func observe() async {
    guard let service else { return }
    for await s in service.observe() {
      guard !Task.isCancelled else { return }
      settings = s
    }
  }

  /// 保存 Key 后马上测一次连接（校验）
  func saveKey() async {
    guard !savingKey else { return }
    let raw = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty else {
      keyError = "请粘贴 API Key。"
      return
    }
    guard let service else { return }
    savingKey = true
    keyError = nil
    testSeq += 1
    defer { savingKey = false }
    do throws(VersoError) {
      keyStatus = try await service.setApiKey(raw)
      keyDraft = ""
      editingKey = false
    } catch {
      keyError = error.message
      return
    }
    await runTest()
  }

  func clearKey() async {
    guard let service else { return }
    do throws(VersoError) {
      keyStatus = try await service.clearApiKey()
      keyDraft = ""
      editingKey = true
      testSeq += 1
      test = .idle
    } catch {
      keyError = error.message
    }
  }

  func cancelEditing() {
    editingKey = false
    keyDraft = ""
    keyError = nil
  }

  func runTest() async {
    guard let testConnection else { return }
    testSeq += 1
    let seq = testSeq
    guard await commitAdvanced() else {
      if seq == testSeq { test = .idle }
      return
    }
    guard seq == testSeq else { return }
    test = .testing
    let result = await testConnection()
    guard seq == testSeq else { return }
    switch result {
    case .success(let r): test = .ok("连接正常，模型可用（\(String(format: "%.1f", Double(r.latencyMs) / 1000)) 秒）")
    case .failure(let e): test = .fail(Self.testFailure(e))
    }
  }

  static func testFailure(_ e: VersoError) -> String {
    switch e.code {
    case .noKey: "还没有设置 API Key。"
    case .auth: "连接失败：API Key 未通过验证（401）。请检查 Key 和接口地址。"
    default: "连接失败：\(e.message)"
    }
  }

  func update(_ edit: @escaping @Sendable (inout VersoModels.Settings) -> Void) {
    let prev = settings
    edit(&settings)
    Task { _ = await persistUpdate(edit, previous: prev) }
  }

  @discardableResult
  private func applyUpdate(_ edit: @escaping @Sendable (inout VersoModels.Settings) -> Void) async -> Bool {
    let prev = settings
    edit(&settings)
    return await persistUpdate(edit, previous: prev)
  }

  private func persistUpdate(
    _ edit: @escaping @Sendable (inout VersoModels.Settings) -> Void, previous prev: VersoModels.Settings
  ) async -> Bool {
    guard let service else { return true }
    do throws(VersoError) {
      settings = try await service.update(edit)
      keyError = nil
      return true
    } catch {
      settings = prev
      keyError = error.message
      return false
    }
  }

  @discardableResult
  func commitBaseUrl() async -> Bool {
    let v = baseUrlDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !v.isEmpty, v != settings.baseUrl else { return true }
    return await applyUpdate { $0.baseUrl = v }
  }

  @discardableResult
  func commitModel() async -> Bool {
    let v = modelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !v.isEmpty, v != settings.model else { return true }
    return await applyUpdate { $0.model = v }
  }

  @discardableResult
  func commitAdvanced() async -> Bool {
    guard await commitBaseUrl() else { return false }
    return await commitModel()
  }
}

struct TranslationSettingsSection: View {
  @Environment(PhoneEnvironment.self) private var env
  @State private var model: TranslationSettingsModel?

  var body: some View {
    Group {
      if let model {
        TranslationSettingsRows(model: model)
      } else {
        Section("翻译") { ProgressView() }
      }
    }
    .task {
      if model == nil { model = TranslationSettingsModel(env: env) }
      guard let m = model else { return }
      await m.load()
      await m.observe()
    }
  }
}

private struct TranslationSettingsRows: View {
  @Bindable var model: TranslationSettingsModel

  var body: some View {
    Section {
      ApiKeyRows(model: model)
      TestRow(model: model)
    } header: {
      Text("DeepSeek 翻译")
    } footer: {
      Text("Verso 用你自己的 DeepSeek API Key 翻译。Key 加密保存在本机钥匙串中，只在翻译和测试连接时发送。")
    }
    Section("译文") {
      Picker("翻译风格", selection: Binding(get: { model.settings.translationStyle }, set: { v in model.update { $0.translationStyle = v } })) {
        Text("流畅自然").tag(TranslationStyle.fluent)
        Text("严谨直译").tag(TranslationStyle.literal)
      }
      Toggle("自动翻译列表标题", isOn: Binding(get: { model.settings.autoTranslateTitles }, set: { v in model.update { $0.autoTranslateTitles = v } }))
      Picker("列表标题", selection: Binding(get: { model.settings.listTitleMode }, set: { v in model.update { $0.listTitleMode = v } })) {
        Text("双语").tag(ListTitleMode.bilingual)
        Text("只看译文").tag(ListTitleMode.translationOnly)
      }
    }
    Section {
      DisclosureGroup("高级") { AdvancedRows(model: model) }
    }
  }
}

private struct ApiKeyRows: View {
  @Bindable var model: TranslationSettingsModel

  var body: some View {
    if model.editingKey {
      SecureField("API Key", text: $model.keyDraft, prompt: Text("sk-…"))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onSubmit { Task { await model.saveKey() } }
      HStack {
        Button("保存并校验") { Task { await model.saveKey() } }
          .disabled(model.savingKey || model.keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
        if model.keyStatus.configured {
          Spacer()
          Button("取消", role: .cancel, action: model.cancelEditing)
        }
      }
      .buttonStyle(.borderless)
    } else {
      LabeledContent("API Key", value: model.keyStatus.masked ?? "已设置")
      Button("更换 Key") { model.editingKey = true }
      Button("清除 Key", role: .destructive) { Task { await model.clearKey() } }
    }
    if let e = model.keyError {
      Text(e).font(.footnote).foregroundStyle(.red)
    }
  }
}

private struct TestRow: View {
  let model: TranslationSettingsModel

  var body: some View {
    HStack {
      Button("测试连接") { Task { await model.runTest() } }
        .disabled(!model.keyStatus.configured || model.test == .testing)
      Spacer()
      switch model.test {
      case .idle: EmptyView()
      case .testing: ProgressView()
      case .ok(let t): Text(t).font(.footnote).foregroundStyle(.green)
      case .fail(let t): Text(t).font(.footnote).foregroundStyle(.red)
      }
    }
  }
}

private struct AdvancedRows: View {
  @Bindable var model: TranslationSettingsModel

  var body: some View {
    LabeledContent("接口地址") {
      TextField("接口地址", text: $model.baseUrlDraft, prompt: Text("https://api.deepseek.com"))
        .labelsHidden()
        .multilineTextAlignment(.trailing)
        .keyboardType(.URL)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onSubmit { Task { await model.commitBaseUrl() } }
    }
    LabeledContent("模型") {
      TextField("模型", text: $model.modelDraft, prompt: Text("deepseek-flash"))
        .labelsHidden()
        .multilineTextAlignment(.trailing)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onSubmit { Task { await model.commitModel() } }
    }
    Text("保持默认即可；换用其他兼容 OpenAI 接口的服务时再修改。").font(.footnote).foregroundStyle(.secondary)
      .onDisappear {
        Task { await model.commitAdvanced() }
      }
  }
}
