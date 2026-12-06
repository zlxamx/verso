// 外观设置视图，管理主题、强调色、阅读排版预览与动态效果（初稿出自 Gemini）

import SwiftUI
import VersoModels

extension AccentColor {
    nonisolated func color(dark: Bool) -> Color {
        switch self {
        case .blue:
            Color(hex: dark ? 0x8FA3FF : 0x3150C9)
        case .orange:
            Color(hex: dark ? 0xFF7A2E : 0xFF5C00)
        case .teal:
            Color(hex: dark ? 0x2DD4BF : 0x0D9488)
        case .purple:
            Color(hex: dark ? 0xA78BFA : 0x7C3AED)
        case .pink:
            Color(hex: dark ? 0xF472B6 : 0xDB2777)
        case .amber:
            Color(hex: dark ? 0xFBBF24 : 0xD97706)
        case .slate:
            Color(hex: dark ? 0x94A3B8 : 0x475569)
        }
    }

    nonisolated var displayName: String {
        switch self {
        case .blue: "蓝"
        case .orange: "橙"
        case .teal: "青"
        case .purple: "紫"
        case .pink: "粉"
        case .amber: "琥珀"
        case .slate: "石板灰"
        }
    }
}

private extension Color {
    nonisolated init(hex: UInt32) {
        let red = Double((hex >> 16) & 0xFF) / 255.0
        let green = Double((hex >> 8) & 0xFF) / 255.0
        let blue = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: red, green: green, blue: blue, opacity: 1.0)
    }
}

struct AppearanceSettingsView: View {
    let settings: VersoModels.Settings
    let update: (@escaping @Sendable (inout VersoModels.Settings) -> Void) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Form {
            appearanceSection
            typographySection
            motionSection
        }
        .formStyle(.grouped)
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

    private var typographySection: some View {
        Section("阅读排版") {
            Picker(
                "正文字体",
                selection: Binding(
                    get: { settings.readerFont },
                    set: { v in update { $0.readerFont = v } }
                )
            ) {
                Text("无衬线").tag(ReaderFont.sans)
                Text("衬线").tag(ReaderFont.serif)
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
                    Text("\(settings.readerFontSize) pt")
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
                lineHeight: settings.readerLineHeight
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
                    Text("减少动态效果")
                    Text("关闭列表、面板和正文里的过渡动画与平滑滚动。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct AccentSwatchIcon: View, Equatable {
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
                    .foregroundStyle(.background)
            }
        }
        .frame(width: 26, height: 26)
        .contentShape(Circle())
    }
}

private struct ReaderTypographyPreview: View, Equatable {
    let font: ReaderFont
    let fontSize: Int
    let lineHeight: ReaderLineHeight

    private var lineHeightMultiplier: CGFloat {
        switch lineHeight {
        case .compact: 1.35
        case .normal: 1.6
        case .relaxed: 1.85
        }
    }

    var body: some View {
        let size = CGFloat(fontSize)
        let design: Font.Design = font == .serif ? .serif : .default
        let spacing = (lineHeightMultiplier - 1.0) * size

        Text("Good reading tools stay quiet in the background, letting clear typography carry ideas across languages.\n好的阅读工具应当退居幕后，让清晰克制的排版跨越语言边界，把注意力留给真正值得思考的内容。")
            .font(.system(size: size, design: design))
            .lineSpacing(spacing)
            .foregroundStyle(.primary)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
    }
}
