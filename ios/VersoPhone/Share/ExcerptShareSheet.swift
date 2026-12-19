// 划线分享面板：上面是要分享的那张图，下面是选项，最底下「分享图片」打开系统分享面板（存到相册、拷贝、发给别人都在里面）。
// 入口：阅读页摘录栏的分享按钮（选中文字或点开高亮）、笔记列表左滑。
import SwiftUI
import VersoModels

struct ExcerptShareSheet: View {
  let excerpt: Excerpt
  @State private var store: ExcerptShareStore?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      Group {
        if let store {
          VStack(spacing: 0) {
            ShareImagePreview(image: store.image, scrolls: store.options.size == .long)
            ShareControls(store: store)
          }
        } else {
          Color.clear
        }
      }
      .background(Color(uiColor: .secondarySystemBackground))
      .navigationTitle("分享划线")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
    }
    .onAppear { if store == nil { store = ExcerptShareStore(excerpt: excerpt) } }
  }
}

/// 竖版、方形整张缩进框里；长图按宽度铺开、可以滚动
private struct ShareImagePreview: View {
  let image: UIImage?
  let scrolls: Bool

  var body: some View {
    Group {
      if let image {
        if scrolls {
          ScrollView { picture(image).padding(.horizontal, 40).padding(.vertical, 16) }
        } else {
          picture(image).padding(.horizontal, 24).padding(.vertical, 16)
        }
      } else {
        ContentUnavailableView("没能生成图片", systemImage: "photo")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func picture(_ image: UIImage) -> some View {
    Image(uiImage: image)
      .resizable()
      .scaledToFit()
      .clipShape(RoundedRectangle(cornerRadius: 8))
      .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
      .accessibilityLabel("分享图预览")
  }
}

private struct ShareControls: View {
  @Bindable var store: ExcerptShareStore

  var body: some View {
    VStack(spacing: 12) {
      Picker("样式", selection: $store.options.look) {
        ForEach(ShareLayout.looks(for: .excerpt), id: \.self) { Text($0.title).tag($0) }
      }
      Picker("尺寸", selection: Binding(get: { store.options.size }, set: { store.setSize($0) })) {
        ForEach(ShareSize.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      if store.hasBilingual {
        Picker("语言", selection: $store.options.language) {
          ForEach(ExcerptLanguageMode.allCases, id: \.self) { Text($0.title).tag($0) }
        }
      }
      if store.excerpt.hasThought { Toggle(ShareToggle.thought.title, isOn: $store.options.showThought) }
      Toggle(ShareToggle.source.title, isOn: $store.options.showSource)
      shareButton
    }
    .pickerStyle(.segmented)
    .padding(.horizontal, 20)
    .padding(.top, 16)
    .padding(.bottom, 8)
    .background(Color(uiColor: .systemBackground), ignoresSafeAreaEdges: .bottom)
  }

  @ViewBuilder
  private var shareButton: some View {
    if let file = store.file, let image = store.image {
      ShareLink(item: file, preview: SharePreview(file.deletingPathExtension().lastPathComponent, image: Image(uiImage: image))) {
        Label("分享图片", systemImage: "square.and.arrow.up")
          .font(.system(size: 17, weight: .semibold))
          .frame(maxWidth: .infinity, minHeight: 50)
          .background(Capsule().fill(Color.accentColor))
          .foregroundStyle(Color(.onAccent))
      }
      .buttonStyle(.plain)
    }
  }
}
