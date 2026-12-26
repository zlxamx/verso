// 原生正文图片全屏预览层，支持原图回退加载、缩放平移与 HDR 显示（初稿出自 Gemini；Claude 审查：图片按 1 像素 = 1pt 排版，与浏览器一致）

import AppKit
import Nuke
import SwiftUI
import VersoModels

struct ImageViewerOverlay: View {
    let item: ImageViewerItem
    let onClose: () -> Void

    private enum LoadState {
        case loading
        case loaded(NSImage)
        case failed
    }

    @State private var loadState: LoadState = .loading
    @State private var isHoveringClose = false
    @State private var retryCount = 0

    var body: some View {
        ZStack(alignment: .topTrailing) {
            backgroundLayer
            viewerContent
            closeButton
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
        .transition(.opacity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("图片预览")
        .task(id: "\(item.id.uuidString)-\(retryCount)") {
            await loadImage()
        }
    }

    private var backgroundLayer: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
            Color.black.opacity(0.8)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture(perform: onClose)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var viewerContent: some View {
        switch loadState {
        case .loading:
            ProgressView()
                .controlSize(.large)
                .tint(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
        case .loaded(let image):
            ZoomableImageView(image: image, onBackgroundClick: onClose)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            failedView
        }
    }

    private var failedView: some View {
        VStack(spacing: 12) {
            Image(systemName: VersoSymbols.brokenImage)
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("图片加载失败")
                .font(.headline)
                .foregroundStyle(.primary)
            HStack(spacing: 10) {
                Button("重试") {
                    retryCount += 1
                }
                .buttonStyle(.verso(.secondary))
                // 书里的图片没有网址
                if item.data == nil {
                    Button("在浏览器中打开") {
                        NSWorkspace.shared.open(item.fallback ?? item.src)
                    }
                    .buttonStyle(.verso(.primary))
                }
            }
        }
        .padding(24)
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(.white.opacity(isHoveringClose ? 0.25 : 0.15), in: Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHoveringClose = $0 }
        .padding(20)
        .help("关闭图片预览（Esc）")
        .accessibilityLabel("关闭图片预览")
    }

    private func loadImage() async {
        if let data = item.data {
            loadState = NSImage(data: data).map(LoadState.loaded) ?? .failed
            return
        }
        loadState = .loading
        let fallback = (item.fallback != nil && item.fallback != item.src) ? item.fallback : nil

        // 有回退图（正文里已经显示的那张）时并行拉取：回退图先到就立即上屏，原图随后无感升级，避免卡转圈
        guard let fallback else {
            if let img = await Self.fetchImage(item.src) {
                guard !Task.isCancelled else { return }
                loadState = .loaded(img)
            } else if !Task.isCancelled {
                loadState = .failed
            }
            return
        }

        let primaryURL = item.src
        var shownPrimary = false
        var shownAny = false

        await withTaskGroup(of: (Bool, NSImage?).self) { group in
            group.addTask { (true, await Self.fetchImage(primaryURL)) }
            group.addTask { (false, await Self.fetchImage(fallback)) }
            for await (isPrimary, image) in group {
                guard !Task.isCancelled else { return }
                guard let image else { continue }
                if isPrimary {
                    shownPrimary = true
                    shownAny = true
                    loadState = .loaded(image)
                } else if !shownPrimary {
                    shownAny = true
                    loadState = .loaded(image)
                }
            }
        }
        if !Task.isCancelled && !shownAny {
            loadState = .failed
        }
    }

    private static func fetchImage(_ url: URL) async -> NSImage? {
        if url.scheme?.lowercased() == "data" {
            return (try? Data(contentsOf: url)).flatMap(NSImage.init(data:))
        }
        return try? await ImagePipeline.shared.image(for: url)
    }
}

struct ZoomableImageView: NSViewRepresentable {
    let image: NSImage
    var onBackgroundClick: (() -> Void)? = nil

    func makeNSView(context: Context) -> ZoomableScrollView {
        let scrollView = ZoomableScrollView(frame: .zero)
        scrollView.onBackgroundClick = onBackgroundClick
        scrollView.configure(with: image)
        return scrollView
    }

    func updateNSView(_ nsView: ZoomableScrollView, context: Context) {
        nsView.onBackgroundClick = onBackgroundClick
        if nsView.currentImage !== image {
            nsView.configure(with: image)
        }
    }
}

final class ZoomableScrollView: NSScrollView {
    var onBackgroundClick: (() -> Void)?
    private(set) var currentImage: NSImage?

    private let imageView = NonInteractiveImageView()
    private var fitMagnification: CGFloat = 1.0
    private var isFittedToWindow = true
    private var lastLayoutSize: NSSize = .zero

    private var dragStartWindowPoint: NSPoint = .zero
    private var dragStartBoundsOrigin: NSPoint = .zero
    private var mouseDownInsideImage = false
    private var didDrag = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let clipView = CenteringClipView()
        clipView.drawsBackground = false
        contentView = clipView

        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = false
        hasHorizontalScroller = false
        allowsMagnification = true

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.preferredImageDynamicRange = .high
        imageView.animates = true
        documentView = imageView
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with image: NSImage) {
        currentImage = image
        imageView.image = image
        isFittedToWindow = true
        lastLayoutSize = .zero
        updateDocumentSize()
        if bounds.width > 0, bounds.height > 0 {
            lastLayoutSize = bounds.size
            updateMagnificationLimits(resetToFit: true)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard currentImage != nil else { return }
        updateDocumentSize()
        if bounds.width > 0, bounds.height > 0 {
            updateMagnificationLimits(resetToFit: isFittedToWindow)
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard currentImage != nil else { return }
        let wasFitted = isFittedToWindow
        updateDocumentSize()
        if bounds.width > 0, bounds.height > 0 {
            updateMagnificationLimits(resetToFit: wasFitted)
        }
    }

    override func layout() {
        super.layout()
        guard currentImage != nil, bounds.width > 0, bounds.height > 0 else { return }
        if bounds.size != lastLayoutSize {
            let wasFitted = isFittedToWindow
            lastLayoutSize = bounds.size
            updateMagnificationLimits(resetToFit: wasFitted)
        } else {
            centerContentIfNeeded()
        }
    }

    override func magnify(with event: NSEvent) {
        super.magnify(with: event)
        updateFittedState()
    }

    override func scrollWheel(with event: NSEvent) {
        let shouldZoom = event.modifierFlags.contains(.command) || !canPan || !event.hasPreciseScrollingDeltas
        if shouldZoom {
            let delta = event.scrollingDeltaY
            guard delta != 0 else { return }
            let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.005 : 0.05
            let multiplier = min(1.25, max(0.8, 1.0 + delta * sensitivity))
            let target = min(maxMagnification, max(minMagnification, magnification * multiplier))
            let centerPoint = contentView.convert(event.locationInWindow, from: nil)
            setMagnification(target, centeredAt: centerPoint)
            updateFittedState()
            centerContentIfNeeded()
            return
        }
        super.scrollWheel(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        dragStartWindowPoint = event.locationInWindow
        dragStartBoundsOrigin = contentView.bounds.origin
        let pointInImage = imageView.convert(event.locationInWindow, from: nil)
        mouseDownInsideImage = imageView.bounds.contains(pointInImage)
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        let current = event.locationInWindow
        let dx = current.x - dragStartWindowPoint.x
        let dy = current.y - dragStartWindowPoint.y
        if !didDrag, hypot(dx, dy) > 3 {
            didDrag = true
        }
        guard didDrag, canPan else { return }
        NSCursor.closedHand.set()

        let scale = max(magnification, 0.01)
        let rawOrigin = NSPoint(
            x: dragStartBoundsOrigin.x - dx / scale,
            y: dragStartBoundsOrigin.y + (contentView.isFlipped ? dy : -dy) / scale
        )
        let constrained = contentView.constrainBoundsRect(
            NSRect(origin: rawOrigin, size: contentView.bounds.size)
        )
        contentView.scroll(to: constrained.origin)
        reflectScrolledClipView(contentView)
    }

    override func mouseUp(with event: NSEvent) {
        if didDrag {
            NSCursor.arrow.set()
            window?.invalidateCursorRects(for: self)
            return
        }
        guard mouseDownInsideImage else {
            onBackgroundClick?()
            return
        }
        if event.clickCount >= 2, event.clickCount.isMultiple(of: 2) {
            toggleZoom(at: event.locationInWindow)
        }
    }

    private var canPan: Bool {
        let docSize = imageView.frame.size
        let visibleSize = contentView.bounds.size
        return docSize.width > visibleSize.width + 0.5 || docSize.height > visibleSize.height + 0.5
    }

    private func toggleZoom(at windowPoint: NSPoint) {
        let centerPoint = contentView.convert(windowPoint, from: nil)
        if abs(magnification - fitMagnification) < 0.01 {
            let zoomed = min(maxMagnification, fitMagnification * 2.0)
            setMagnification(zoomed, centeredAt: centerPoint)
            isFittedToWindow = false
        } else {
            setMagnification(fitMagnification, centeredAt: centerPoint)
            isFittedToWindow = true
        }
        centerContentIfNeeded()
    }

    private func updateDocumentSize() {
        guard let image = currentImage else { return }
        let pixels = Self.pixelSize(of: image)
        // 与浏览器一致：1 个图片像素 = 1pt（Electron 版也是按 CSS 像素显示），放大到 2 倍即视网膜屏上的 1:1 像素
        let pointSize = NSSize(width: max(1, pixels.width), height: max(1, pixels.height))
        imageView.frame = NSRect(origin: .zero, size: pointSize)
    }

    private func updateMagnificationLimits(resetToFit: Bool) {
        let docSize = imageView.frame.size
        guard docSize.width > 0, docSize.height > 0, bounds.width > 0, bounds.height > 0 else { return }

        let usableWidth = bounds.width * 0.9
        let usableHeight = bounds.height * 0.9
        let fit = min(1.0, min(usableWidth / docSize.width, usableHeight / docSize.height))
        let oneToOneMagnification: CGFloat = 1.0

        fitMagnification = fit
        maxMagnification = max(2.0, oneToOneMagnification)
        minMagnification = fit

        if resetToFit || magnification <= fit {
            magnification = fit
            isFittedToWindow = true
        }
        centerContentIfNeeded()
    }

    private func updateFittedState() {
        isFittedToWindow = abs(magnification - fitMagnification) < 0.005
    }

    private func centerContentIfNeeded() {
        let centered = contentView.constrainBoundsRect(contentView.bounds)
        if contentView.bounds.origin != centered.origin {
            contentView.setBoundsOrigin(centered.origin)
            reflectScrolledClipView(contentView)
        }
    }

    private static func pixelSize(of image: NSImage) -> NSSize {
        if let rep = image.representations.max(by: { $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh }),
           rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        }
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
           cgImage.width > 0, cgImage.height > 0 {
            return NSSize(width: cgImage.width, height: cgImage.height)
        }
        return image.size
    }
}

private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let docFrame = documentView?.frame else { return rect }
        if docFrame.width < rect.width {
            rect.origin.x = docFrame.midX - rect.width / 2
        }
        if docFrame.height < rect.height {
            rect.origin.y = docFrame.midY - rect.height / 2
        }
        return rect
    }
}

private final class NonInteractiveImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
