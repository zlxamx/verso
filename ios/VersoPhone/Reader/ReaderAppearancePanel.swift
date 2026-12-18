// 「Aa」面板：字号、字体、行距（与 Mac 共用同一组阅读设置；手机正文比设置值大 1px，见 ReaderStore.phoneFontSize）。
import SwiftUI
import VersoModels

struct ReaderAppearancePanel: View {
  let store: ReaderStore
  @Environment(\.dismiss) private var dismiss

  /// 设置里的范围（SettingsCodec 校验 15…18）
  static let sizes = 15...18

  var body: some View {
    NavigationStack {
      Form {
        Section("字号") { sizeRow }
        Section("字体") {
          Picker("字体", selection: binding(\.readerFont) { $0.readerFont = $1 }) {
            Text("无衬线").tag(ReaderFont.sans)
            Text("衬线").tag(ReaderFont.serif)
          }
          .pickerStyle(.segmented)
        }
        Section("行距") {
          Picker("行距", selection: binding(\.readerLineHeight) { $0.readerLineHeight = $1 }) {
            Text("紧凑").tag(ReaderLineHeight.compact)
            Text("标准").tag(ReaderLineHeight.normal)
            Text("宽松").tag(ReaderLineHeight.relaxed)
          }
          .pickerStyle(.segmented)
        }
      }
      .navigationTitle("字号与字体")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    }
    .presentationDetents([.medium])
  }

  private var sizeRow: some View {
    let size = store.settings.readerFontSize
    return HStack {
      Button("缩小字号", systemImage: "textformat.size.smaller") { setSize(size - 1) }
        .disabled(size <= Self.sizes.lowerBound)
      Spacer()
      Text("\(ReaderStore.phoneFontSize(size)) pt").font(.body.monospacedDigit())
      Spacer()
      Button("放大字号", systemImage: "textformat.size.larger") { setSize(size + 1) }
        .disabled(size >= Self.sizes.upperBound)
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.borderless)
    .font(.title3)
  }

  private func setSize(_ v: Int) {
    let clamped = min(Self.sizes.upperBound, max(Self.sizes.lowerBound, v))
    store.updateSettings { $0.readerFontSize = clamped }
  }

  private func binding<T: Sendable>(
    _ key: KeyPath<VersoModels.Settings, T>, _ write: @escaping @Sendable (inout VersoModels.Settings, T) -> Void
  ) -> Binding<T> {
    Binding(get: { store.settings[keyPath: key] }, set: { v in store.updateSettings { write(&$0, v) } })
  }
}
