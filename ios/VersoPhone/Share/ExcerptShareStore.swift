// 划线分享图的选项与出图（对应 Mac 的 ShareStore，只有摘录这一种）。
// 图里放什么、用什么配色由 VersoModels.ShareContent / ShareLayout 决定，排版视图与 Mac 同一份；上次选的样式、尺寸、语言记在 UserDefaults。
import SwiftUI
import VersoModels

@MainActor
@Observable
final class ExcerptShareStore {
  @ObservationIgnored let excerpt: Excerpt
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let directory = FileManager.default.temporaryDirectory.appending(path: "Verso-share", directoryHint: .isDirectory)

  var options: ShareOptions {
    didSet {
      guard options != oldValue else { return }
      save()
      render()
    }
  }
  /// 按当前选项画出的图片（预览用）
  private(set) var image: UIImage?
  /// 同一张图写成的 PNG 文件（交给系统分享面板）；出图失败为 nil
  private(set) var file: URL?

  private enum Key {
    static let look = "verso.share.look"
    static let size = "verso.share.size.excerpt"
    static let language = "verso.share.language.excerpt"
  }

  init(excerpt: Excerpt, defaults: UserDefaults = .standard) {
    self.excerpt = excerpt
    self.defaults = defaults
    var o = ShareOptions(
      look: ShareLayout.look(defaults.string(forKey: Key.look).flatMap(ShareLook.init), for: .excerpt),
      size: defaults.string(forKey: Key.size).flatMap(ShareSize.init) ?? ShareLayout.defaultSize(for: .excerpt),
      language: defaults.string(forKey: Key.language).flatMap(ExcerptLanguageMode.init) ?? .bilingual)
    // 长内容打开时直接用长图，不硬挤进 3:4（同 Mac）
    if ShareContent.excerpt(excerpt, thought: excerpt.note, options: o).isLong { o.size = .long }
    options = o
    render()
  }

  var hasBilingual: Bool { ShareContent.hasBilingual(excerpt) }

  private var content: ExcerptShareContent { ShareContent.excerpt(excerpt, thought: excerpt.note, options: options) }

  /// 只记用户这次改过的项（自动切成的长图不算）
  private func save() {
    defaults.set(options.look.rawValue, forKey: Key.look)
    defaults.set(options.language.rawValue, forKey: Key.language)
  }

  func setSize(_ size: ShareSize) {
    defaults.set(size.rawValue, forKey: Key.size)
    options.size = size
  }

  private func render() {
    let view = ExcerptShareImage(content: content, palette: ShareLayout.palette(options.look, color: excerpt.color), size: options.size)
    let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light).environment(\.dynamicTypeSize, .large))
    renderer.scale = ShareLayout.scale
    renderer.isOpaque = true
    renderer.proposedSize = ProposedViewSize(width: ShareLayout.width, height: nil)
    image = renderer.uiImage
    file = writeFile()
  }

  /// 每次写进新的子目录：上一次分享的接收方可能还在读旧文件
  private func writeFile() -> URL? {
    guard let png = image?.pngData() else { return nil }
    let dir = directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let url = dir.appending(path: ShareLayout.fileName(content.quote))
    do {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try png.write(to: url, options: .atomic)
      return url
    } catch {
      return nil
    }
  }
}
