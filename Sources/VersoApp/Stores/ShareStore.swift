// 分享为图片的面板（N5-01 / N5-02，设计方案 §4.9）：要分享什么（摘录 / 卡片 / 连读）、当前选项、按选项画出的图片，
// 以及拷贝（PNG + TIFF 写进剪贴板）、存储（NSSavePanel）、共享（NSSharingServicePicker）。
// 图片里放什么由 VersoModels.ShareContent 决定，这里只把选项交给它、再交给 SwiftUI 视图画、用 ImageRenderer 按 2× 输出。
// 上次选的样式和尺寸记在 UserDefaults（测试传独立的 UserDefaults 和剪贴板）。

import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VersoModels

@MainActor
@Observable
final class ShareStore {
  enum Source: Equatable {
    /// thought：当前的想法（可能还没存）
    case excerpt(Excerpt, thought: String)
    case card(title: String, body: String, excerpts: [Excerpt])
    case chain([ChainShareCard])
  }

  /// 不为 nil = 面板开着
  private(set) var source: Source?
  private(set) var options = ShareOptions()
  private(set) var chainOptions = ChainShareOptions()
  /// 按当前选项画出的图片（预览和导出用同一张）
  private(set) var image: CGImage?
  /// 正在弹存储面板（防止连点）
  private(set) var saving = false

  @ObservationIgnored let defaults: UserDefaults
  /// 拷贝写到哪个剪贴板（smoke 换成私有的，不动用户的剪贴板）
  @ObservationIgnored var pasteboard: NSPasteboard
  /// 提示条（AppStore.show）
  @ObservationIgnored var toast: (String) -> Void = { _ in }

  enum Key {
    static let look = "verso.share.look"
    static let excerptSize = "verso.share.size.excerpt"
    static let excerptLanguage = "verso.share.language.excerpt"
    static let cardSize = "verso.share.size.card"
    static let chainLook = "verso.share.chain.look"
    static let chainBody = "verso.share.chain.body"
  }

  init(defaults: UserDefaults = .standard, pasteboard: NSPasteboard = .general) {
    self.defaults = defaults
    self.pasteboard = pasteboard
  }

  var isChain: Bool { if case .chain = source { true } else { false } }

  var kind: ShareKind {
    if case .excerpt = source { return .excerpt }
    return .card
  }

  var looks: [ShareLook] {
    switch source {
    case .chain: ShareLayout.chainLooks
    case .excerpt: ShareLayout.looks(for: .excerpt)
    case .card(_, _, let excerpts): excerpts.isEmpty ? [.paper, .night] : [.paper, .night, .tint]
    case nil: ShareLayout.looks(for: kind)
    }
  }
  var toggles: [ShareToggle] { isChain ? [] : ShareLayout.toggles(for: kind) }
  /// 连读包含几张卡片
  var chainCount: Int { if case .chain(let cards) = source { cards.count } else { 0 } }

  /// 摘录色的色样（摘录的高亮颜色；卡片取附带的第一条摘录的高亮颜色）
  var tintColor: HighlightColor {
    switch source {
    case .excerpt(let e, _): e.color
    case .card(_, _, let excerpts): excerpts.first?.color ?? .default
    case .chain, nil: .default
    }
  }

  /// 当前分享内容里的摘录是否同时有原文和译文（摘录图、或附带双语摘录的卡片图显示「对照 / 译文 / 原文」分段）
  var hasBilingual: Bool {
    switch source {
    case .excerpt(let e, _): ShareContent.hasBilingual(e)
    case .card(_, _, let excerpts): excerpts.first.map(ShareContent.hasBilingual) ?? false
    case .chain, nil: false
    }
  }

  /// 「我的想法」只在想法不空时可用
  func isAvailable(_ t: ShareToggle) -> Bool {
    guard case .excerpt(let e, let thought) = source else { return true }
    return ShareContent.available(t, excerpt: e, thought: thought)
  }

  func isOn(_ t: ShareToggle) -> Bool { options.isOn(t) && isAvailable(t) }

  // MARK: - 打开 / 关闭

  func present(_ s: Source) {
    source = s
    switch s {
    case .chain:
      chainOptions = ChainShareOptions(
        look: defaults.string(forKey: Key.chainLook).flatMap(ShareLook.init) ?? .paper,
        body: defaults.string(forKey: Key.chainBody).flatMap(ChainBodyMode.init) ?? .brief)
    case .excerpt(let e, let thought):
      let lang = defaults.string(forKey: Key.excerptLanguage).flatMap(ExcerptLanguageMode.init) ?? .bilingual
      let savedSize = defaults.string(forKey: Key.excerptSize).flatMap(ShareSize.init) ?? ShareLayout.defaultSize(for: .excerpt)
      let look = ShareLayout.look(defaults.string(forKey: Key.look).flatMap(ShareLook.init), for: .excerpt)
      var opt = ShareOptions(look: look, size: savedSize, language: lang)
      // 长内容（多段或字数较多）打开时自动切到长图，避免一打开就被硬挤进 3:4
      if ShareContent.excerpt(e, thought: thought, options: opt).isLong { opt.size = .long }
      options = opt
    case .card:
      let lang = defaults.string(forKey: Key.excerptLanguage).flatMap(ExcerptLanguageMode.init) ?? .bilingual
      let size = defaults.string(forKey: Key.cardSize).flatMap(ShareSize.init) ?? ShareLayout.defaultSize(for: .card)
      let savedLook = defaults.string(forKey: Key.look).flatMap(ShareLook.init)
      let look = savedLook.map { looks.contains($0) ? $0 : .paper } ?? .paper
      options = ShareOptions(look: look, size: size, language: lang)
    }
    render()
  }

  func dismiss() {
    source = nil
    image = nil
  }

  // MARK: - 选项

  func setLook(_ look: ShareLook) {
    guard looks.contains(look) else { return }
    if isChain {
      chainOptions.look = look
      defaults.set(look.rawValue, forKey: Key.chainLook)
    } else {
      options.look = look
      defaults.set(look.rawValue, forKey: Key.look)
    }
    render()
  }

  func setSize(_ size: ShareSize) {
    options.size = size
    defaults.set(size.rawValue, forKey: kind == .card ? Key.cardSize : Key.excerptSize)
    render()
  }

  func setLanguage(_ mode: ExcerptLanguageMode) {
    guard hasBilingual else { return }
    options.language = mode
    defaults.set(mode.rawValue, forKey: Key.excerptLanguage)
    render()
  }

  func setToggle(_ t: ShareToggle, _ on: Bool) {
    guard toggles.contains(t), isAvailable(t) else { return }
    options.set(t, on)
    render()
  }

  func setChainBody(_ mode: ChainBodyMode) {
    chainOptions.body = mode
    defaults.set(mode.rawValue, forKey: Key.chainBody)
    render()
  }

  func setChainExcerpts(_ on: Bool) {
    chainOptions.showExcerpts = on
    render()
  }

  // MARK: - 画图

  /// 当前选项下的图片视图（540pt 宽）
  @ViewBuilder var imageView: some View {
    switch source {
    case .excerpt(let e, let thought):
      ExcerptShareImage(
        content: ShareContent.excerpt(e, thought: thought, options: options), palette: ShareLayout.palette(options.look, color: e.color),
        size: options.size)
    case .card(let title, let body, let excerpts):
      CardShareImage(
        content: ShareContent.card(title: title, body: body, excerpts: excerpts, options: options),
        palette: ShareLayout.palette(options.look, color: excerpts.first?.color ?? .default),
        size: options.size)
    case .chain(let cards):
      ChainShareImage(
        content: ShareContent.chain(cards, options: chainOptions, lines: ShareMeasure.lines), palette: ShareLayout.chainPalette(chainOptions.look))
    case nil:
      EmptyView()
    }
  }

  func render() {
    guard source != nil else { return }
    let renderer = ImageRenderer(content: imageView.environment(\.colorScheme, .light))
    renderer.scale = ShareLayout.scale
    renderer.isOpaque = true
    renderer.proposedSize = ProposedViewSize(width: ShareLayout.width, height: nil)
    image = renderer.cgImage
  }

  func pngData() -> Data? {
    guard let image else { return nil }
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
  }

  /// 默认文件名：标题或主引文的前 20 个字
  var fileName: String {
    switch source {
    case .excerpt(let e, let thought):
      ShareLayout.fileName(ShareContent.excerpt(e, thought: thought, options: options).quote)
    case .card(let title, _, _): ShareLayout.fileName(title)
    case .chain(let cards): ShareLayout.fileName(cards.first?.title ?? "")
    case nil: ShareLayout.fileName("")
    }
  }

  // MARK: - 拷贝 / 存储 / 共享

  /// 写进剪贴板：public.png 和 TIFF 都写（微信等只认其中一种）
  @discardableResult
  func copy() -> Bool {
    guard let image, let png = pngData() else { return false }
    let tiff = NSBitmapImageRep(cgImage: image).tiffRepresentation
    pasteboard.clearContents()
    pasteboard.declareTypes(tiff == nil ? [.png] : [.png, .tiff], owner: nil)
    pasteboard.setData(png, forType: .png)
    if let tiff { pasteboard.setData(tiff, forType: .tiff) }
    Log.info("分享图：拷贝 \(image.width)×\(image.height)", "notes")
    toast("已拷贝图片")
    return true
  }

  func write(to url: URL) throws {
    guard let png = pngData() else { throw CocoaError(.fileWriteUnknown) }
    try png.write(to: url, options: .atomic)
  }

  /// 存储…：保存面板挂在分享面板所在的窗口上（window：「存储…」按钮所在的窗口），默认文件名见 fileName。
  /// 弹面板前先把 PNG 拍下来：写进文件的就是点「存储…」时看到的那张
  func save(in window: NSWindow?) async {
    guard !saving, let png = pngData() else { return }
    saving = true
    defer { saving = false }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.png]
    panel.nameFieldStringValue = fileName
    panel.canCreateDirectories = true
    let ok = if let w = window ?? NSApp.keyWindow { await panel.beginSheetModal(for: w) == .OK } else { panel.runModal() == .OK }
    guard ok, let url = panel.url else { return }
    do {
      try png.write(to: url, options: .atomic)
      Log.info("分享图：存储 \(url.lastPathComponent)", "notes")
      toast("已存储图片")
    } catch {
      toast("存储失败：\(error.localizedDescription)")
    }
  }

  /// 共享…：先把图片写成临时文件（隔空投送、邮件里有文件名），再弹系统的共享菜单
  func share(from view: NSView) {
    guard let url = try? writeShareFile() else { return toast("生成图片失败") }
    NSSharingServicePicker(items: [url]).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
  }

  /// 共享用的临时文件：每次写进 Verso-share 下新的子目录（文件名不变），上一次共享的接收方还在读旧文件时不会被覆盖；
  /// 一小时前的子目录顺手删掉
  func writeShareFile(root: URL = FileManager.default.temporaryDirectory.appending(path: "Verso-share", directoryHint: .isDirectory)) throws -> URL {
    let fm = FileManager.default
    let old = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    for dir in old {
      let modified = (try? dir.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
      if modified < Date(timeIntervalSinceNow: -3600) { try? fm.removeItem(at: dir) }
    }
    let dir = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appending(path: fileName)
    try write(to: url)
    return url
  }
}

/// 连读节选：卡片正文在图片里排成几行（与图片同一字体、同一宽度，用 TextKit 量）
enum ShareMeasure {
  /// 连读图卡片正文的宽度：540 − 两边 28 − 卡片内边距两边 26
  static let chainBodyWidth: CGFloat = ShareLayout.width - 28 * 2 - 26 * 2
  /// 连读图正文字号（ChainShareTileView 的 ShareBody）
  static let size: CGFloat = 15.5

  static func lines(_ paragraphs: [ShareParagraph]) -> Int {
    paragraphs.reduce(0) { $0 + lines($1, width: chainBodyWidth) }
  }

  /// 一段的行数：扣掉与 ShareParagraphView 相同的缩进（列表层级、引用竖线、列表符号、代码块内边距），用同样的字体量
  static func lines(_ p: ShareParagraph, width: CGFloat) -> Int {
    var w = width - CGFloat(p.indent) * 18 - (p.quoted ? 14 : 0)
    let font: NSFont
    switch p.style {
    case .body:
      font = NoteType.nsSerif(size)
    case .heading:
      font = NoteType.nsSerif(size * 1.12, .bold)
    case .item(let marker):
      font = NoteType.nsSerif(size)
      w -= ceil((marker as NSString).size(withAttributes: [.font: font]).width) + 8
    case .code:
      font = NSFont.monospacedSystemFont(ofSize: size * 0.8, weight: .regular)
      w -= 20
    }
    return lines(ShareContent.plain(p), width: w, font: font)
  }

  static func lines(_ text: String, width: CGFloat, font: NSFont = NoteType.nsSerif(size)) -> Int {
    let storage = NSTextStorage(string: text.isEmpty ? " " : text, attributes: [.font: font])
    let layout = NSLayoutManager()
    // 宽度至少 1pt：嵌套极深时扣完缩进可能 ≤ 0，TextKit 会当成不换行
    let container = NSTextContainer(size: CGSize(width: max(1, width), height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    layout.addTextContainer(container)
    storage.addLayoutManager(layout)
    layout.ensureLayout(for: container)
    var n = 0
    layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, _, _, _, _ in n += 1 }
    return max(1, n)
  }
}
