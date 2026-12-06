// 设置 →「翻译」「用量」两页的原生分组表单子视图。

import Foundation
import SwiftUI
import VersoModels

enum ConnectionTestState: Equatable {
  case idle
  case testing
  case ok(String)
  case fail(String)
}

enum TranslationField: Hashable {
  case baseUrl
  case model
}

struct TranslationApiKeyRow: View {
  let status: ApiKeyStatus
  @Binding var editing: Bool
  @Binding var keyDraft: String
  let saving: Bool
  let errorText: String?
  let onSave: () -> Void
  let onCancel: () -> Void
  let onClear: () -> Void
  @Environment(\.openURL) private var openURL

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      LabeledContent("API Key") {
        HStack(spacing: 8) {
          if status.configured, let masked = status.masked, !editing {
            Text(masked)
              .font(.system(.caption, design: .monospaced))
              .foregroundStyle(.secondary)
            Button("更换") { editing = true }
            Button("清除", role: .destructive, action: onClear)
              .disabled(saving)
          } else if !status.configured {
            Text("未设置")
              .font(.subheadline)
              .foregroundStyle(.secondary)
          }
        }
      }
      if editing || !status.configured {
        HStack(spacing: 8) {
          SecureField("API Key", text: $keyDraft, prompt: Text("sk-…"))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .font(.system(.body, design: .monospaced))
            .onSubmit(onSave)
          Button("保存", action: onSave)
            .disabled(saving)
          if status.configured {
            Button("取消", action: onCancel)
              .disabled(saving)
          }
        }
      }
      if let errorText {
        Text(errorText)
          .font(.subheadline)
          .foregroundStyle(.red)
      } else {
        HStack(spacing: 4) {
          Text("加密保存在 macOS 钥匙串中，只在翻译和测试连接时发送。")
            .font(.subheadline)
            .foregroundStyle(.secondary)
          Button("申请 Key") {
            if let url = URL(string: "https://platform.deepseek.com") { openURL(url) }
          }
          .buttonStyle(.link)
          .font(.subheadline)
        }
      }
    }
  }
}

struct TranslationModelRow: View {
  @Binding var modelDraft: String
  let models: [String]
  let loading: Bool
  let configured: Bool
  let message: (text: String, isError: Bool)?
  let isFocused: FocusState<TranslationField?>.Binding
  let onCommit: () -> Void
  let onRefresh: () -> Void
  let onSelect: (String) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      LabeledContent("模型") {
        HStack(spacing: 6) {
          TextField("模型", text: $modelDraft, prompt: Text("deepseek-flash"))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(width: 190)
            .focused(isFocused, equals: .model)
            .onSubmit(onCommit)
          if !models.isEmpty {
            Menu {
              ForEach(models, id: \.self) { name in
                Button(name) { onSelect(name) }
              }
            } label: {
              Image(systemName: "chevron.down")
            }
            .labelsHidden()
            .accessibilityLabel("选择模型")
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("选择模型")
          }
          Button(action: onRefresh) {
            if loading {
              ProgressView().controlSize(.small)
            } else {
              Image(systemName: "arrow.clockwise")
            }
          }
          .disabled(loading || !configured)
          .help("从接口刷新模型列表")
          .accessibilityLabel("从接口刷新模型列表")
        }
      }
      if let message {
        Text(message.text)
          .font(.subheadline)
          .foregroundStyle(message.isError ? .red : .green)
      } else {
        Text("建议用对话模型；推理模型更慢、更贵，翻译通常用不上。")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
    }
  }
}

struct TranslationTestRow: View {
  let state: ConnectionTestState
  let configured: Bool
  let onTest: () -> Void

  var body: some View {
    LabeledContent {
      Button(action: onTest) {
        HStack(spacing: 6) {
          if state == .testing { ProgressView().controlSize(.small) }
          Text("测试")
        }
      }
      .disabled(state == .testing || !configured)
    } label: {
      VStack(alignment: .leading, spacing: 2) {
        Text("测试连接")
        statusLabel
      }
    }
  }

  @ViewBuilder
  private var statusLabel: some View {
    switch state {
    case .idle:
      Text(configured ? "用当前的 Key、接口地址和模型发一次很短的请求。" : "先填写 API Key。")
        .font(.subheadline)
        .foregroundStyle(.secondary)
    case .testing:
      Text("正在测试连接…")
        .font(.subheadline)
        .foregroundStyle(.secondary)
    case .ok(let text):
      Text(text)
        .font(.subheadline)
        .foregroundStyle(.green)
    case .fail(let text):
      Text(text)
        .font(.subheadline)
        .foregroundStyle(.red)
    }
  }
}

struct TranslationBodySection: View {
  let settings: VersoModels.Settings
  let update: (@escaping @Sendable (inout VersoModels.Settings) -> Void) -> Void

  var body: some View {
    Section("正文翻译") {
      VStack(alignment: .leading, spacing: 4) {
        Picker(
          "译文风格",
          selection: Binding(
            get: { settings.translationStyle },
            set: { v in update { $0.translationStyle = v } }
          )
        ) {
          Text("流畅自然").tag(TranslationStyle.fluent)
          Text("严谨直译").tag(TranslationStyle.literal)
        }
        .pickerStyle(.segmented)
        Text(
          settings.translationStyle == .fluent
            ? "读起来像中文母语写的，适合博客、评论和新闻。"
            : "贴近原文句式，专业术语保留英文对照，适合技术文档。"
        )
        .font(.subheadline)
        .foregroundStyle(.secondary)
      }

      Toggle(
        isOn: Binding(
          get: { settings.translationQuoteStyle },
          set: { v in update { $0.translationQuoteStyle = v } }
        )
      ) {
        VStack(alignment: .leading, spacing: 2) {
          Text("译文引用样式")
          Text("译文左侧加竖线缩进，和原文区分开；关闭后译文作为普通段落显示。")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }

      Toggle(
        isOn: Binding(
          get: { settings.showTokenEstimate },
          set: { v in update { $0.showTokenEstimate = v } }
        )
      ) {
        VStack(alignment: .leading, spacing: 2) {
          Text("显示预计 tokens")
          Text("在阅读页的翻译按钮旁显示本篇预计消耗的 tokens。")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
    }
  }
}

struct TranslationTitlesSection: View {
  let settings: VersoModels.Settings
  let update: (@escaping @Sendable (inout VersoModels.Settings) -> Void) -> Void

  var body: some View {
    Section("列表标题") {
      Toggle(
        isOn: Binding(
          get: { settings.autoTranslateTitles },
          set: { v in update { $0.autoTranslateTitles = v } }
        )
      ) {
        VStack(alignment: .leading, spacing: 2) {
          Text("自动翻译列表标题")
          Text("英文标题自动翻译成中文。关闭时可以用列表顶部的翻译按钮临时翻译。")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }

      VStack(alignment: .leading, spacing: 4) {
        Picker(
          "标题显示方式",
          selection: Binding(
            get: { settings.listTitleMode },
            set: { v in update { $0.listTitleMode = v } }
          )
        ) {
          Text("双语").tag(ListTitleMode.bilingual)
          Text("只看译文").tag(ListTitleMode.translationOnly)
        }
        .pickerStyle(.segmented)
        Text(
          settings.listTitleMode == .bilingual
            ? "原标题下方显示中文译文。"
            : "有译文时只显示中文标题，没有译文的仍显示原标题。"
        )
        .font(.subheadline)
        .foregroundStyle(.secondary)
      }
    }
  }
}

struct UsageMetricCell: View {
  let title: String
  let value: String

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title)
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(value)
        .font(.title3.weight(.semibold))
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

enum PriceField: Hashable {
  case peakIn, peakOut, offPeakIn, offPeakOut
}

struct UsagePriceGrid: View {
  @Binding var peakIn: String
  @Binding var peakOut: String
  @Binding var offPeakIn: String
  @Binding var offPeakOut: String
  let focused: FocusState<PriceField?>.Binding
  let onCommit: () -> Void

  var body: some View {
    Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 6) {
      GridRow {
        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
        Text("输入").font(.caption).foregroundStyle(.secondary).gridColumnAlignment(.center)
        Text("输出").font(.caption).foregroundStyle(.secondary).gridColumnAlignment(.center)
      }
      GridRow {
        Text("高峰").font(.subheadline).foregroundStyle(.secondary)
        priceInput($peakIn, field: .peakIn, label: "高峰输入单价")
        priceInput($peakOut, field: .peakOut, label: "高峰输出单价")
      }
      GridRow {
        Text("非高峰").font(.subheadline).foregroundStyle(.secondary)
        priceInput($offPeakIn, field: .offPeakIn, label: "非高峰输入单价")
        priceInput($offPeakOut, field: .offPeakOut, label: "非高峰输出单价")
      }
    }
  }

  private func priceInput(_ binding: Binding<String>, field: PriceField, label: String) -> some View {
    TextField("单价", text: binding, prompt: Text("留空"))
      .labelsHidden()
      .textFieldStyle(.roundedBorder)
      .monospacedDigit()
      .frame(width: 78)
      .focused(focused, equals: field)
      .accessibilityLabel(label)
      .onSubmit(onCommit)
  }
}
