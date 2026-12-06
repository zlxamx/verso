// 设置 →「翻译」页：原生 macOS 分组表单，保留 API Key 折叠态与保存后自动测连。

import SwiftUI
import VersoModels

struct TranslationSettingsView: View {
  let app: AppStore

  @State private var keyStatus = ApiKeyStatus(configured: false, masked: nil)
  @State private var editingKey = false
  @State private var keyDraft = ""
  @State private var savingKey = false
  @State private var keyError: String?

  @State private var baseUrlDraft = ""
  @State private var modelDraft = ""
  @State private var models = ["deepseek-flash", "deepseek-v4-pro"]
  @State private var loadingModels = false
  @State private var modelsMessage: (text: String, isError: Bool)?
  @State private var testState: ConnectionTestState = .idle
  @FocusState private var focusedField: TranslationField?

  var body: some View {
    Form {
      connectionSection
      TranslationBodySection(settings: app.settings, update: app.updateSettings)
      TranslationTitlesSection(settings: app.settings, update: app.updateSettings)
    }
    .formStyle(.grouped)
    .scrollIndicators(.never)
    .task { await loadInitial() }
    .onChange(of: app.settings.baseUrl) { _, next in
      if focusedField != .baseUrl { baseUrlDraft = next }
    }
    .onChange(of: app.settings.model) { _, next in
      if focusedField != .model { modelDraft = next }
    }
    .onChange(of: focusedField) { old, _ in
      if old == .baseUrl { commitBaseUrl() }
      if old == .model { commitModel() }
    }
  }

  private var connectionSection: some View {
    Section("服务连接") {
      TranslationApiKeyRow(
        status: keyStatus, editing: $editingKey, keyDraft: $keyDraft, saving: savingKey, errorText: keyError,
        onSave: saveKey, onCancel: cancelKey, onClear: clearKey)
      baseUrlRow
      TranslationModelRow(
        modelDraft: $modelDraft, models: models, loading: loadingModels, configured: keyStatus.configured, message: modelsMessage,
        isFocused: $focusedField, onCommit: commitModel, onRefresh: refreshModels, onSelect: selectModel)
      TranslationTestRow(state: testState, configured: keyStatus.configured, onTest: runTest)
    }
  }

  private var baseUrlRow: some View {
    VStack(alignment: .leading, spacing: 4) {
      LabeledContent("接口地址") {
        TextField("接口地址", text: $baseUrlDraft, prompt: Text("https://api.deepseek.com"))
          .labelsHidden()
          .textFieldStyle(.roundedBorder)
          .frame(width: 240)
          .focused($focusedField, equals: .baseUrl)
          .onSubmit(commitBaseUrl)
      }
      Text("保持默认即可；换用其他兼容 OpenAI 接口的服务时再修改。")
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
  }

  private func loadInitial() async {
    baseUrlDraft = app.settings.baseUrl
    modelDraft = app.settings.model
    do throws(VersoError) {
      keyStatus = try await app.apiKeyStatus()
      editingKey = !keyStatus.configured
    } catch {
      keyError = error.message
    }
  }

  private func saveKey() {
    let raw = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty else {
      keyError = "请粘贴 API Key。"
      return
    }
    savingKey = true
    keyError = nil
    Task {
      defer { savingKey = false }
      do throws(VersoError) {
        keyStatus = try await app.setApiKey(raw)
        keyDraft = ""
        editingKey = false
        runTest()
      } catch {
        keyError = error.message
      }
    }
  }

  private func cancelKey() {
    editingKey = false
    keyDraft = ""
    keyError = nil
  }

  private func clearKey() {
    savingKey = true
    keyError = nil
    Task {
      defer { savingKey = false }
      do throws(VersoError) {
        keyStatus = try await app.clearApiKey()
        keyDraft = ""
        editingKey = true
        testState = .idle
      } catch {
        keyError = error.message
      }
    }
  }

  private func commitBaseUrl() {
    let trimmed = baseUrlDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed != app.settings.baseUrl else { return }
    app.updateSettings { $0.baseUrl = trimmed }
  }

  private func commitModel() {
    let trimmed = modelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != app.settings.model else { return }
    app.updateSettings { $0.model = trimmed }
  }

  private func selectModel(_ name: String) {
    modelDraft = name
    if name != app.settings.model { app.updateSettings { $0.model = name } }
  }

  private func refreshModels() {
    loadingModels = true
    modelsMessage = nil
    Task {
      defer { loadingModels = false }
      do throws(VersoError) {
        let fetched = try await app.listModels()
        if !fetched.isEmpty { models = fetched }
        modelsMessage = ("已拉取 \(fetched.count) 个模型。", false)
      } catch {
        modelsMessage = (error.message, true)
      }
    }
  }

  private func runTest() {
    testState = .testing
    Task {
      do throws(VersoError) {
        let res = try await app.testConnection()
        let seconds = String(format: "%.1f", Double(res.latencyMs) / 1000)
        testState = .ok("连接正常，模型可用（\(seconds) 秒）")
      } catch {
        switch error.code {
        case .noKey: testState = .fail("还没有设置 API Key。")
        case .auth: testState = .fail("连接失败：API Key 未通过验证（401）。请检查 Key 和接口地址。")
        default: testState = .fail("连接失败：\(error.message)")
        }
      }
    }
  }
}
