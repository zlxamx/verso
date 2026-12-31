// 「Aa」：读书的字号、背景、字体、行距、版式。改了马上生效，所有书共用，和文章的分开（字体、行距共用）。

import SwiftUI
import VersoModels

struct BookStyleButton: View {
  let app: AppStore
  let book: BookReaderStore
  @State private var open = false

  var body: some View {
    VersoIconButton(systemImage: "textformat.size", helpText: "字号和背景", active: open) { open.toggle() }
      .disabled(book.chapter == nil)
      .popover(isPresented: $open, arrowEdge: .bottom) { BookStylePanel(app: app) }
  }
}

private struct BookStylePanel: View {
  let app: AppStore

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      size
      HStack(spacing: 12) { ForEach(BookTheme.allCases, id: \.self) { BookThemeSwatch(theme: $0, app: app) } }
      choice("字体", \.readerFont, [("无衬线", .sans), ("衬线", .serif)])
      choice("行距", \.readerLineHeight, [("紧凑", .compact), ("标准", .normal), ("宽松", .relaxed)])
      choice("版式", \.bookLayout, [("双页", .spread), ("滚动", .scroll)])
      Toggle("首行缩进", isOn: Binding(get: { app.settings.bookIndent }, set: { v in app.updateSettings { $0.bookIndent = v } }))
        .font(.system(size: 13))
    }
    .padding(18)
    .frame(width: 300)
  }

  private var size: some View {
    let range = VersoModels.Settings.bookFontSizes
    return HStack(spacing: 10) {
      Text("A").font(.system(size: 12))
      Slider(
        value: Binding(
          get: { Double(app.settings.bookFontSize) },
          set: { v in if Int(v) != app.settings.bookFontSize { app.updateSettings { $0.bookFontSize = Int(v) } } }),
        in: Double(range.lowerBound)...Double(range.upperBound), step: 1
      )
      .labelsHidden()
      .accessibilityLabel("字号")
      .accessibilityValue("\(app.settings.bookFontSize)")
      Text("A").font(.system(size: 19))
      Text("\(app.settings.bookFontSize)").font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary).frame(width: 18, alignment: .trailing)
    }
    .accessibilityElement(children: .contain)
  }

  private func choice<T: Hashable & Sendable>(_ name: String, _ key: any WritableKeyPath<VersoModels.Settings, T> & Sendable, _ options: [(String, T)]) -> some View {
    HStack {
      Text(name).font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
      Picker(name, selection: Binding(get: { app.settings[keyPath: key] }, set: { v in app.updateSettings { $0[keyPath: key] = v } })) {
        ForEach(options, id: \.1) { Text($0.0).tag($0.1) }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
    }
  }
}

private struct BookThemeSwatch: View {
  let theme: BookTheme
  let app: AppStore

  var body: some View {
    let on = app.settings.bookTheme == theme
    Button { app.updateSettings { $0.bookTheme = theme } } label: {
      ZStack {
        Circle().fill(Color(hex: theme.page(dark: false)))
        if theme == .auto { Circle().trim(from: 0, to: 0.5).fill(Color(hex: theme.page(dark: true))).rotationEffect(.degrees(-90)) }
        Circle().strokeBorder(on ? Color.accentColor : Color.primary.opacity(0.18), lineWidth: on ? 2 : 1)
      }
      .frame(width: 32, height: 32)
      .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .frame(maxWidth: .infinity)
    .help(theme.label)
    .accessibilityLabel("背景：\(theme.label)")
    .accessibilityAddTraits(on ? .isSelected : [])
  }
}
