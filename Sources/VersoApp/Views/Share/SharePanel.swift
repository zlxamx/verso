// 「分享为图片」面板（N5-01 / N5-02，设计稿 ShareSheet.dc.html、ChainShareSheet.dc.html）：左边实时预览（就是要导出的那张图，
// 长图可以滚动），右边 300pt 选项栏：样式、内容开关 / 正文、尺寸 / 张数说明，底部「拷贝图片」「存储…」「共享…」。
// ⌘C 拷贝图片，Esc 关闭；面板底部不写快捷键提示。

import AppKit
import SwiftUI
import VersoModels

/// 挂在主窗口上的分享面板
struct ShareSheetHost: ViewModifier {
  let app: AppStore

  func body(content: Content) -> some View {
    content.sheet(isPresented: Binding(get: { app.share.source != nil }, set: { if !$0 { app.share.dismiss() } })) {
      SharePanel(app: app)
        .environment(\.versoAccent, app.settings.accentColor)
        .environment(\.versoReduceMotion, app.settings.reduceMotion)
    }
  }
}

struct SharePanel: View {
  let app: AppStore
  @Environment(\.colorScheme) private var scheme

  private var share: ShareStore { app.share }

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: 0) {
      SharePreview(share: share)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(hex: dark ? 0x1C1C1F : 0xF2F2EF))
      ShareOptionsColumn(share: share)
        .frame(width: 300)
        .background(NoteColors.detail(dark))
    }
    .frame(width: 920, height: SharePanel.height(screen: NSScreen.main?.visibleFrame.height))
    .tint(app.settings.accentColor.color(dark: dark))
    .overlay(alignment: .bottom) {
      // 主窗口的提示条被面板挡住：面板开着时在面板里也显示（「已拷贝图片」）
      if let t = app.toast {
        ToastView(toast: t, onAction: app.runToastAction, onDismiss: app.dismissToast).padding(.bottom, 20).id(t.id)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("分享为图片")
  }

  /// 面板高 760；屏幕可用高度不够（如 1280 × 800 的屏）时缩到屏幕里，选项栏最少要约 560
  static func height(screen: CGFloat?) -> CGFloat {
    guard let screen else { return 760 }
    return min(760, max(560, screen - 60))
  }
}

/// 预览：竖版、方形按比例缩到 432pt 宽；长图 432pt 宽、在框里滚动
private struct SharePreview: View {
  let share: ShareStore

  var body: some View {
    GeometryReader { geo in
      if let cg = share.image, cg.width > 0 {
        // 第一次布局时 geo.size 可能是 0：宽高至少 1pt，不给 SwiftUI 负尺寸
        let width = max(1, min(432, geo.size.width - 80))
        let full = CGFloat(cg.height) / CGFloat(cg.width) * width
        let box = max(1, min(full, geo.size.height - 80))
        ScrollView(.vertical) {
          Image(decorative: cg, scale: 1).resizable().interpolation(.high).frame(width: width, height: full)
        }
        .scrollIndicators(full > box ? .automatic : .never)
        .scrollDisabled(full <= box)
        .frame(width: width, height: box)
        .clipShape(RoundedRectangle(cornerRadius: share.isChain || share.options.size == .long ? 6 : 0, style: .continuous))
        .shadow(color: .black.opacity(0.16), radius: 17, y: 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityLabel("预览")
      }
    }
  }
}

private struct ShareOptionsColumn: View {
  let share: ShareStore
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ShareHeader(onClose: share.dismiss)
      ShareOptionLabel("样式")
      ShareLookPicker(share: share)
      if share.isChain {
        ChainShareOptionsView(share: share)
      } else {
        SingleShareOptionsView(share: share)
      }
      Spacer(minLength: 16)
      ShareActions(share: share)
    }
    .padding(.top, 22)
    .padding(.horizontal, 24)
    .padding(.bottom, 20)
  }
}

private struct ShareHeader: View {
  let onClose: () -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    HStack {
      Text("分享为图片").font(.system(size: 16, weight: .semibold)).foregroundStyle(VersoPalette.ink(dark))
      Spacer()
      Button(action: onClose) {
        Image(systemName: "xmark").font(.system(size: 14)).foregroundStyle(NoteColors.label(dark)).frame(width: 26, height: 26).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .keyboardShortcut(.cancelAction)
      .accessibilityLabel("关闭")
      .help("关闭")
    }
  }
}

private struct ShareOptionLabel: View {
  let text: String
  @Environment(\.colorScheme) private var scheme
  init(_ text: String) { self.text = text }

  var body: some View {
    Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(NoteColors.label(scheme == .dark)).padding(.top, 22).padding(.bottom, 10)
  }
}

/// 样式色样：62 × 78 的小卡片，左上角一个衬线引号；选中的描 2pt 强调色
private struct ShareLookPicker: View {
  let share: ShareStore
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    let current = share.isChain ? share.chainOptions.look : share.options.look
    HStack(spacing: 14) {
      ForEach(share.looks, id: \.self) { look in
        let (bg, ink) = colors(look)
        Button { share.setLook(look) } label: {
          VStack(spacing: 6) {
            Text("“").font(NoteType.serif(18, .semibold)).foregroundStyle(Color(hex: ink))
              .padding(.top, 10).padding(.leading, 9)
              .frame(width: 62, height: 78, alignment: .topLeading)
              .background(Color(hex: bg), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
              .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.black.opacity(look == current ? 0 : 0.08), lineWidth: 1))
              .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(accent.color(dark: dark), lineWidth: 2).padding(-1).opacity(look == current ? 1 : 0))
            Text(look.title).font(.system(size: 12, weight: look == current ? .medium : .regular))
              .foregroundStyle(look == current ? VersoPalette.ink(dark) : VersoPalette.muted(dark))
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(look == current ? .isSelected : [])
      }
    }
  }

  private func colors(_ look: ShareLook) -> (UInt32, UInt32) {
    if share.isChain {
      let p = ShareLayout.chainPalette(look)
      return (p.bg, p.ink)
    }
    let p = ShareLayout.palette(look, color: share.tintColor)
    return (p.bg, p.ink)
  }
}

/// 单张：语言模式（双语摘录）+ 内容开关 + 尺寸
private struct SingleShareOptionsView: View {
  let share: ShareStore

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ShareOptionLabel("内容")
      if share.hasBilingual {
        ShareSegments(
          items: ExcerptLanguageMode.allCases.map { ($0, $0.title) },
          selection: share.options.language, onSelect: share.setLanguage
        )
        .padding(.bottom, 8)
      }
      ForEach(share.toggles, id: \.self) { t in
        ShareSwitchRow(title: t.title, isOn: share.isOn(t), enabled: share.isAvailable(t)) { share.setToggle(t, $0) }
      }
      ShareOptionLabel("尺寸")
      ShareSegments(items: ShareSize.allCases.map { ($0, $0.title) }, selection: share.options.size, onSelect: share.setSize)
      ShareCaption(share.options.size.caption).padding(.top, 8)
    }
  }
}

/// 连读：正文节选 / 全文、附上摘录、张数说明
private struct ChainShareOptionsView: View {
  let share: ShareStore
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ShareOptionLabel("正文")
      ShareSegments(items: ChainBodyMode.allCases.map { ($0, $0.title) }, selection: share.chainOptions.body, onSelect: share.setChainBody)
      ShareCaption("节选：长卡片只留前几行，末尾淡出").padding(.top, 8)
      ShareSwitchRow(title: "附上摘录（每张最多一条）", isOn: share.chainOptions.showExcerpts, enabled: true, onChange: share.setChainExcerpts)
        .padding(.top, 10)
      Text("包含当前连读的 \(share.chainCount) 张卡片。").font(.system(size: 13)).lineSpacing(3)
        .foregroundStyle(VersoPalette.ink(scheme == .dark)).padding(.top, 22)
      ShareCaption("要包含更多，先在连读页点「继续展开」。").padding(.top, 4)
      ShareCaption("宽 \(ShareLayout.pixelWidth) 像素，高度随内容").padding(.top, 10)
    }
  }
}

private struct ShareCaption: View {
  let text: String
  @Environment(\.colorScheme) private var scheme
  init(_ text: String) { self.text = text }

  var body: some View {
    Text(text).font(.system(size: 11.5)).lineSpacing(2).foregroundStyle(NoteColors.faint(scheme == .dark)).fixedSize(horizontal: false, vertical: true)
  }
}

private struct ShareSwitchRow: View {
  let title: String
  let isOn: Bool
  let enabled: Bool
  let onChange: (Bool) -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    // 文字靠左、开关靠右（系统的 Toggle 会把开关贴在文字后面）
    HStack {
      Text(title).font(.system(size: 13)).foregroundStyle(enabled ? VersoPalette.ink(scheme == .dark) : NoteColors.faint(scheme == .dark))
      Spacer(minLength: 8)
      Toggle(title, isOn: Binding(get: { isOn }, set: onChange)).labelsHidden().toggleStyle(.switch).controlSize(.small)
    }
    .disabled(!enabled)
    .frame(height: 34)
  }
}

/// 等宽分段（尺寸、正文）：灰底胶囊，选中的白底
private struct ShareSegments<T: Hashable>: View {
  let items: [(T, String)]
  let selection: T
  let onSelect: (T) -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: 0) {
      ForEach(items, id: \.0) { item in
        let on = item.0 == selection
        Button { onSelect(item.0) } label: {
          Text(item.1).font(.system(size: 12, weight: .medium))
            .foregroundStyle(on ? VersoPalette.ink(dark) : VersoPalette.muted(dark))
            .frame(maxWidth: .infinity).frame(height: 28)
            .background(
              RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? (dark ? VersoPalette.sel(dark) : Color.white) : .clear)
                .shadow(color: .black.opacity(on ? 0.12 : 0), radius: 1, y: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
      }
    }
    .padding(2)
    .background(Color(hex: dark ? 0x26262A : 0xF0F0EE), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }
}

/// 「拷贝图片」（⌘C）、「存储…」「共享…」
private struct ShareActions: View {
  let share: ShareStore
  @State private var anchor = ShareAnchor()
  @Environment(\.colorScheme) private var scheme
  @Environment(\.versoAccent) private var accent

  var body: some View {
    let dark = scheme == .dark
    VStack(spacing: 8) {
      Button { share.copy() } label: {
        Text("拷贝图片").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
          .frame(maxWidth: .infinity).frame(height: 38)
          .background(accent.color(dark: dark), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .keyboardShortcut("c", modifiers: .command)
      HStack(spacing: 8) {
        ShareSecondaryButton(title: "存储…") { Task { await share.save(in: anchor.view?.window) } }.disabled(share.saving)
        ShareSecondaryButton(title: "共享…") { if let v = anchor.view { share.share(from: v) } }
          .background(ShareAnchorView(anchor: anchor))
      }
    }
    .disabled(share.image == nil)
  }
}

private struct ShareSecondaryButton: View {
  let title: String
  let action: () -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    Button(action: action) {
      Text(title).font(.system(size: 13)).foregroundStyle(VersoPalette.ink(dark))
        .frame(maxWidth: .infinity).frame(height: 34)
        .background(NoteColors.detail(dark), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color(hex: dark ? 0x34343B : 0xE6E6E2), lineWidth: 1))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

/// 「共享…」按钮背后的 NSView（系统共享菜单要从一个视图弹出）
@MainActor
final class ShareAnchor {
  weak var view: NSView?
}

private struct ShareAnchorView: NSViewRepresentable {
  let anchor: ShareAnchor
  func makeNSView(context: Context) -> NSView {
    let v = NSView()
    anchor.view = v
    return v
  }
  func updateNSView(_ nsView: NSView, context: Context) { anchor.view = nsView }
}
