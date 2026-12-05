// 设置 →「翻译」页（对应 src/renderer/src/features/settings/SettingsDialog.tsx 的 Translation）。
// 管理 API Key、接口地址、模型、连接测试、译文风格、引用样式、tokens 预估与列表标题设置。

import SwiftUI
import VersoModels

struct TranslationSettingsView: View {
  let app: AppStore

  @State private var keyStatus = ApiKeyStatus(configured: false, masked: nil)
  @State private var keyDraft = ""
  @State private var savingKey = false
  @State private var keyError: String?

  @State private var baseUrlDraft = ""
  @State private var modelDraft = ""
  @State private var models = ["deepseek-flash", "deepseek-v4-pro"]
  @State private var loadingModels = false
  @State private var modelsError: String?
  @State private var testState: ConnectionTestState = .idle
  @FocusState private var focusedField: TranslationField?

  var body: some View {
    Form {
      connectionSection
      TranslationBodySection(settings: app.settings, update: app.updateSettings)
      TranslationTitlesSection(settings: app.settings, update: app.updateSettings)
    }
    .formStyle(.grouped)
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
        status: keyStatus, keyDraft: $keyDraft, saving: savingKey, errorText: keyError,
        onSave: saveKey, onClear: clearKey)
      baseUrlRow
      TranslationModelRow(
        modelDraft: $modelDraft, models: models, loading: loadingModels, configured: keyStatus.configured, errorText: modelsError,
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
    } catch {
      keyError = error.message
    }
  }

  private func saveKey() {
    let raw = keyDraft
    savingKey = true
    keyError = nil
    Task {
      defer { savingKey = false }
      do throws(VersoError) {
        keyStatus = try await app.setApiKey(raw)
        keyDraft = ""
      } catch {
        keyError = error.message
      }
    }
  }

  private func clearKey() {
    savingKey = true
    keyError = nil
    Task {
      defer { savingKey = false }
      do throws(VersoError) {
        keyStatus = try await app.clearApiKey()
        keyDraft = ""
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
    modelsError = nil
    Task {
      defer { loadingModels = false }
      do throws(VersoError) {
        let fetched = try await app.listModels()
        if !fetched.isEmpty { models = fetched }
      } catch {
        modelsError = error.message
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
        // 与 SettingsDialog.tsx 的 runTest 相同的文案
        switch error.code {
        case .noKey: testState = .fail("还没有设置 API Key。")
        case .auth: testState = .fail("连接失败：API Key 未通过验证（401）。请检查 Key 和接口地址。")
        default: testState = .fail("连接失败：\(error.message)")
        }
      }
    }
  }
}
