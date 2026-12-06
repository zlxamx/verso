// 设置 →「用量」页：原生 macOS 分组表单。

import Foundation
import SwiftUI
import VersoModels

struct UsageSettingsView: View {
  let app: AppStore

  @State private var usage: MonthUsage?
  @State private var loadingUsage = false
  @State private var usageError: String?

  @State private var peakIn = ""
  @State private var peakOut = ""
  @State private var offPeakIn = ""
  @State private var offPeakOut = ""
  @State private var priceError: String?
  @FocusState private var focusedField: PriceField?

  private static let tokenFormatter: NumberFormatter = {
    let f = NumberFormatter()
    f.locale = Locale(identifier: "en_US")
    f.numberStyle = .decimal
    return f
  }()

  private var currentMonthTitle: String {
    let month = Calendar.current.component(.month, from: Date())
    return "本月用量 · \(month) 月 1 日起"
  }

  var body: some View {
    Form {
      usageSection
      priceSection
    }
    .formStyle(.grouped)
    .scrollIndicators(.never)
    .task {
      syncDraft(from: app.settings.price)
      await loadUsage()
    }
    .onChange(of: app.settings.price) { _, next in
      if focusedField == nil { syncDraft(from: next) }
      Task { await loadUsage() }
    }
    .onChange(of: focusedField) { old, _ in
      if old != nil { commitPrice() }
    }
  }

  private var usageSection: some View {
    Section {
      HStack(spacing: 16) {
        UsageMetricCell(title: "翻译篇数", value: usage.map { "\($0.articles)" } ?? "—")
        Divider()
        UsageMetricCell(
          title: "输入 / 输出 tokens",
          value: usage.map { "\(Self.formatTokens($0.inputTokens)) / \(Self.formatTokens($0.outputTokens))" } ?? "—")
        Divider()
        UsageMetricCell(
          title: "估算费用",
          value: usage?.estimatedCost.map { String(format: "¥%.2f", $0) } ?? "—")
      }
      .padding(.vertical, 4)

      if let usageError {
        Text(usageError)
          .font(.subheadline)
          .foregroundStyle(.red)
      }
    } header: {
      HStack {
        Text(currentMonthTitle)
        Spacer()
        Button {
          Task { await loadUsage() }
        } label: {
          if loadingUsage {
            ProgressView().controlSize(.small)
          } else {
            Text("刷新")
          }
        }
        .buttonStyle(.borderless)
        .disabled(loadingUsage)
      }
    }
  }

  private var priceSection: some View {
    Section("单价") {
      LabeledContent {
        UsagePriceGrid(
          peakIn: $peakIn, peakOut: $peakOut, offPeakIn: $offPeakIn, offPeakOut: $offPeakOut,
          focused: $focusedField, onCommit: commitPrice)
      } label: {
        VStack(alignment: .leading, spacing: 4) {
          Text("元 / 百万 tokens")
          Text("默认是 deepseek-flash 官网价。高峰为北京时间工作日 9–12 点、14–18 点；仅用于估算，不含缓存折扣，节假日按工作日算。")
            .font(.subheadline)
            .foregroundStyle(.secondary)
          if let priceError {
            Text(priceError)
              .font(.subheadline)
              .foregroundStyle(.red)
          }
          Button("恢复官网价", action: restoreDefaultPrice)
            .disabled(app.settings.price == .default)
            .padding(.top, 2)
        }
      }
    }
  }

  private func loadUsage() async {
    loadingUsage = true
    usageError = nil
    defer { loadingUsage = false }
    do throws(VersoError) {
      usage = try await app.usageMonth()
    } catch {
      usageError = error.message
    }
  }

  private func syncDraft(from price: Price) {
    peakIn = Self.formatPrice(price.inputPerM)
    peakOut = Self.formatPrice(price.outputPerM)
    offPeakIn = Self.formatPrice(price.offPeakInputPerM)
    offPeakOut = Self.formatPrice(price.offPeakOutputPerM)
  }

  private func commitPrice() {
    guard
      let inP = Self.parsePrice(peakIn),
      let outP = Self.parsePrice(peakOut),
      let offIn = Self.parsePrice(offPeakIn),
      let offOut = Self.parsePrice(offPeakOut)
    else {
      priceError = "请输入非负数字；留空表示不估算费用。"
      return
    }
    priceError = nil
    let next = Price(inputPerM: inP, outputPerM: outP, offPeakInputPerM: offIn, offPeakOutputPerM: offOut)
    if next != app.settings.price {
      app.updateSettings { $0.price = next }
    }
  }

  private func restoreDefaultPrice() {
    focusedField = nil
    priceError = nil
    syncDraft(from: .default)
    app.updateSettings { $0.price = .default }
  }

  private static func parsePrice(_ raw: String) -> Double?? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return .some(nil) }
    guard let value = Double(trimmed), value.isFinite, value >= 0 else { return nil }
    return .some(value)
  }

  private static func formatPrice(_ value: Double?) -> String {
    guard let value else { return "" }
    return value.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(value)) : String(value)
  }

  private static func formatTokens(_ count: Int) -> String {
    tokenFormatter.string(from: NSNumber(value: count)) ?? "\(count)"
  }
}
