// 外观设置视图：原生 macOS 分组表单，保留修正后的双语排版预览与强调色质感命名。

import SwiftUI
import VersoModels

struct AppearanceSettingsView: View {
  let settings: VersoModels.Settings
  let update: (@escaping @Sendable (inout VersoModels.Settings) -> Void) -> Void

  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    Form {
      appearanceSection
      listSection
      typographySection
      motionSection
    }
    .formStyle(.grouped)
    .scrollIndicators(.never)
  }

  private var appearanceSection: some View {
    Section("外观") {
      Picker(
        "主题",
        selection: Binding(
          get: { settings.theme },
          set: { v in update { $0.theme = v } }
        )
      ) {
        Text("跟随系统").tag(Theme.system)
        Text("浅色").tag(Theme.light)
        Text("深色").tag(Theme.dark)
      }
      .pickerStyle(.segmented)

      LabeledContent("强调色") {
        accentSwatchRow
      }
    }
  }

  private var accentSwatchRow: some View {
    let isDark = colorScheme == .dark
    return HStack(spacing: 8) {
      ForEach(AccentColor.allCases, id: \.self) { accent in
        let isSelected = settings.accentColor == accent
        Button {
          update { $0.accentColor = accent }
        } label: {
          AccentSwatchIcon(accent: accent, isSelected: isSelected, isDark: isDark)
        }
        .buttonStyle(.plain)
        .help(accent.displayName)
        .accessibilityLabel(accent.displayName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
      }
    }
  }

  private var listSection: some View {
    Section("文章列表") {
      Toggle(
        isOn: Binding(
          get: { settings.showThumbnails },
          set: { v in update { $0.showThumbnails = v } }
        )
      ) {
        VStack(alignment: .leading, spacing: 2) {
          Text("显示文章缩略图")
          Text("没有图片的文章只显示文字。")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
    }
  }

  private var typographySection: some View {
    Section("阅读排版") {
      Picker(
        "正文字体",
        selection: Binding(
          get: { settings.readerFont },
          set: { v in update { $0.readerFont = v } }
        )
      ) {
        Text("无衬线（默认）").tag(ReaderFont.sans)
        Text("书刊衬线").tag(ReaderFont.serif)
      }
      .pickerStyle(.segmented)

      Stepper(
        value: Binding(
          get: { settings.readerFontSize },
          set: { v in update { $0.readerFontSize = min(18, max(15, v)) } }
        ),
        in: 15...18,
        step: 1
      ) {
        HStack {
          Text("正文字号")
          Spacer()
          Text("\(settings.readerFontSize) px")
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
      }

      Picker(
        "行高",
        selection: Binding(
          get: { settings.readerLineHeight },
          set: { v in update { $0.readerLineHeight = v } }
        )
      ) {
        Text("紧凑").tag(ReaderLineHeight.compact)
        Text("标准").tag(ReaderLineHeight.normal)
        Text("宽松").tag(ReaderLineHeight.relaxed)
      }
      .pickerStyle(.segmented)

      ReaderTypographyPreview(
        font: settings.readerFont,
        fontSize: settings.readerFontSize,
        lineHeight: settings.readerLineHeight,
        quoteStyle: settings.translationQuoteStyle
      )
    }
  }

  private var motionSection: some View {
    Section("交互") {
      Toggle(
        isOn: Binding(
          get: { settings.reduceMotion },
          set: { v in update { $0.reduceMotion = v } }
        )
      ) {
        VStack(alignment: .leading, spacing: 2) {
          Text("减弱动态效果")
          Text("关闭界面过渡动画与正文平滑滚动。")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
    }
  }
}

private struct AccentSwatchIcon: View {
  let accent: AccentColor
  let isSelected: Bool
  let isDark: Bool

  var body: some View {
    let swatchColor = accent.color(dark: isDark)
    ZStack {
      Circle()
        .fill(swatchColor)
        .frame(width: 20, height: 20)
      if isSelected {
        Circle()
          .strokeBorder(swatchColor, lineWidth: 2)
          .frame(width: 26, height: 26)
        Image(systemName: "checkmark")
          .font(.system(size: 10, weight: .bold))
          .foregroundStyle(accent.onAccentColor(dark: isDark))
      }
    }
    .frame(width: 26, height: 26)
    .contentShape(Circle())
  }
}

private struct ReaderTypographyPreview: View {
  let font: ReaderFont
  let fontSize: Int
  let lineHeight: ReaderLineHeight
  let quoteStyle: Bool

  private var lineHeightMultiplier: CGFloat {
    switch lineHeight {
    case .compact: 1.62
    case .normal: 1.72
    case .relaxed: 1.88
    }
  }

  var body: some View {
    let size = CGFloat(fontSize)
    let design: Font.Design = font == .serif ? .serif : .default
    let spacing = max(2, (lineHeightMultiplier - 1.25) * size)

    VStack(alignment: .leading, spacing: 8) {
      Text("Good reading tools stay quiet in the background, letting clear typography carry ideas across languages.")
        .font(.system(size: size, design: design))
        .lineSpacing(spacing)
        .foregroundStyle(.primary)

      HStack(alignment: .top, spacing: 10) {
        if quoteStyle {
          RoundedRectangle(cornerRadius: 1)
            .fill(.quaternary)
            .frame(width: 2)
        }
        Text("好的阅读工具应当退居幕后，让清晰克制的排版跨越语言边界，把注意力留给真正值得思考的内容。")
          .font(.system(size: 14.5))
          .lineSpacing(5)
          .foregroundStyle(.secondary)
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
  }
}
