import AppKit
import ImageIO
import PDFKit
import SwiftUI

struct AttachmentCards: View {
    let items: [DraftStore.Item]
    let files: AttachmentFiles
    let preview: (Attachment) -> Void
    var remove: ((DraftStore.Item) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        AttachmentFlow(spacing: 6) {
            ForEach(items) { item in
                AttachmentCard(item: item, files: files, preview: preview, remove: remove.map { action in
                    { action(item) }
                })
                .frame(maxWidth: 238)
                .transition(reduceMotion || remove == nil ? .identity : Appearance.transition(y: 4, scale: 0.94, anchor: .bottomLeading))
            }
        }
    }
}

private struct AttachmentFlow: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        positions(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = positions(width: bounds.width, subviews: subviews).frames
        for (subview, frame) in zip(subviews, frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: .init(frame.size))
        }
    }

    private func positions(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var used: CGFloat = 0
        for subview in subviews {
            let natural = subview.sizeThatFits(.unspecified)
            let item = subview.sizeThatFits(ProposedViewSize(width: min(238, width, natural.width), height: nil))
            if x > 0 && x + item.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: item))
            used = max(used, x + item.width)
            x += item.width + spacing
            rowHeight = max(rowHeight, item.height)
        }
        return (frames, CGSize(width: used, height: y + rowHeight))
    }
}

private actor AttachmentThumbnails {
    static let shared = AttachmentThumbnails()
    private let cache = NSCache<NSURL, ImageValue>()

    private final class ImageValue {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private init() { cache.countLimit = 128 }

    func thumbnail(_ files: AttachmentFiles, id: String) -> CGImage? {
        let key = files.isEncrypted ? nil : (try? files.url(for: id)).map { $0 as NSURL }
        if let key, let cached = cache.object(forKey: key) { return cached.image }
        guard let data = try? files.data(for: id),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 112
              ] as CFDictionary) else { return nil }
        if let key { cache.setObject(ImageValue(image), forKey: key) }
        return image
    }

}

private struct AttachmentCard: View {
    @Environment(\.apertureLanguage) private var language
    let item: DraftStore.Item
    let files: AttachmentFiles
    let preview: (Attachment) -> Void
    let remove: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var thumbnail: CGImage?
    @State private var hovering = false

    var body: some View {
        Button { if let file = item.attachment { preview(file) } } label: {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5).fill(Color(hex: 0xd8dde4, alpha: 0.37))
                    if let thumbnail {
                        Image(decorative: thumbnail, scale: 1)
                            .resizable().scaledToFill().frame(width: 37, height: 37).clipped()
                            .transition(.opacity)
                    } else {
                        Icon(.fileText, size: 17).foregroundStyle(Appearance.muted).transition(.opacity)
                    }
                }
                .frame(width: 37, height: 37)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.attachment?.name ?? item.name)
                        .apertureFont(12, weight: .medium).lineLimit(1)
                    Text(item.attachment?.sizeLabel ?? language.text("正在读取…", "Reading…", "読み込み中…"))
                        .apertureFont(10).foregroundStyle(Appearance.muted)
                }
            }
            .padding(.leading, 5).padding(.trailing, remove == nil ? 7 : 17)
            .padding(.vertical, 5)
            .background(Appearance.attachmentGlass(hover: hovering),
                        in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Appearance.line) }
        }
        .buttonStyle(.plain)
        .disabled(item.attachment == nil)
        .accessibilityLabel(language.text("预览 \(item.name)", "Preview \(item.name)", "「\(item.name)」をプレビュー"))
        .restoresWorkspaceFocus(to: .attachment(item.id))
        .overlay(alignment: .topTrailing) {
            if let remove {
                Button(action: remove) {
                    Icon(.x, size: 12, stroke: 1.7).foregroundStyle(Appearance.muted)
                        .frame(width: 22, height: 22)
                        .background(Appearance.attachmentRemove, in: Circle())
                        .overlay { Circle().strokeBorder(Appearance.attachmentRemoveOutline, lineWidth: 2) }
                        .shadow(color: Color.black.opacity(0.12), radius: 1.5, y: 1)
                }
                .buttonStyle(.plain)
                .opacity(hovering ? 1 : 0)
                .scaleEffect(hovering ? 1 : 0.88)
                .offset(x: 3, y: -3)
                .allowsHitTesting(hovering)
                .accessibilityLabel(language.text("移除 \(item.name)", "Remove \(item.name)", "「\(item.name)」を取り除く"))
                .help(language.text("移除附件", "Remove attachment", "添付ファイルを取り除く"))
            }
        }
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : Appearance.quick, value: hovering)
        .task(id: item.attachment?.id) {
            guard let file = item.attachment, file.kind == .image else { return }
            let loaded = await AttachmentThumbnails.shared.thumbnail(files, id: file.id)
            if Task.isCancelled { return }
            withAnimation(reduceMotion ? nil : Appearance.quick) { thumbnail = loaded }
        }
    }
}

struct AttachmentPreview: View {
    @Environment(\.apertureLanguage) private var language
    let file: Attachment
    let files: AttachmentFiles
    let close: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @FocusState private var closeFocused: Bool
    @AccessibilityFocusState private var closeAccessibilityFocused: Bool

    private var backdropColor: Color {
        if reduceTransparency { return Color(hex: 0x252b36) }
        return Color(hex: 0x10151f, alpha: file.kind == .image ? 0.22 : 0.45)
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topTrailing) {
                PanelBackdrop(color: backdropColor, close: close)
                    .background {
                        if !reduceTransparency && file.kind != .image { Rectangle().fill(.ultraThinMaterial) }
                    }
                Group {
                    switch file.kind {
                    case .image:
                        ZoomImage(files: files, id: file.id, name: file.name, close: close)
                    case .pdf, .text, .office:
                        Group {
                            if file.kind == .pdf { PDFPreview(files: files, id: file.id) }
                            else { TextAttachmentPreview(files: files, id: file.id) }
                        }
                        .padding(12)
                        .frame(width: proxy.size.width * 0.8, height: proxy.size.height * 0.8)
                        .background(Appearance.panel, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Button {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = file.name
                    panel.begin { response in
                        guard response == .OK, let url = panel.url else { return }
                        do { try files.data(for: file.id).write(to: url, options: .atomic) }
                        catch { NSAlert(error: error).runModal() }
                    }
                } label: {
                    Image(systemName: "arrow.down.to.line").foregroundStyle(.white)
                        .frame(width: 36, height: 36).background(.black.opacity(0.75), in: Circle())
                }
                .buttonStyle(.plain)
                .help(language.text("另存为…", "Save As…", "別名で保存…"))
                .accessibilityLabel(language.text("另存为", "Save As", "別名で保存"))
                .padding(.top, 13).padding(.trailing, 58)
                Button(action: close) {
                    Icon(.x, size: 17, stroke: 1.6)
                        .foregroundStyle(Color(hex: 0xf2f3f7))
                        .frame(width: 36, height: 36)
                        .background(Color(hex: 0x252b37, alpha: 0.93), in: Circle())
                        .overlay { Circle().strokeBorder(Color.white.opacity(0.13)) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(language.text("关闭", "Close", "閉じる"))
                .help(language.text("关闭", "Close", "閉じる"))
                .focusable()
                .focused($closeFocused)
                .accessibilityFocused($closeAccessibilityFocused)
                .padding(.top, 13).padding(.trailing, 14)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .defaultFocus($closeFocused, true)
        .task {
            closeFocused = true
            closeAccessibilityFocused = true
        }
    }
}

private struct TextAttachmentPreview: View {
    @Environment(\.apertureLanguage) private var language
    let files: AttachmentFiles
    let id: String
    @State private var content: String?
    @State private var failed = false

    var body: some View {
        Group {
            if let content {
                ScrollView {
                    Text(content).apertureFont(12, design: .monospaced).lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(13)
                }
                .background(Appearance.attachmentTextBackground, in: RoundedRectangle(cornerRadius: 7))
            } else {
                Text(failed ? language.text("无法读取此文本附件。", "Could not read this text attachment.", "このテキストファイルを読み込めませんでした。") : language.text("正在读取文本…", "Reading text…", "テキストを読み込み中…"))
                    .apertureFont(13).foregroundStyle(Appearance.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: id) {
            do {
                content = try await Task.detached(priority: .userInitiated) {
                    try files.contextText(for: files.metadata(for: id))
                }.value
            } catch { failed = true }
        }
    }
}

private struct PDFPreview: View {
    @Environment(\.apertureLanguage) private var language
    let files: AttachmentFiles
    let id: String
    @State private var document: PDFDocument?
    @State private var page = 0
    @State private var error = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 8) {
            if let document, document.pageCount > 0 {
                PDFPageView(document: document, page: page)
                HStack(spacing: 10) {
                    IconButton(icon: .chevronLeft, label: language.text("上一页", "Previous page", "前のページ"), size: 18) { move(-1) }.disabled(page == 0)
                    Text("\(page + 1) / \(document.pageCount)").monospacedDigit()
                        .apertureFont(13).foregroundStyle(Appearance.muted)
                        .frame(minWidth: 58)
                    IconButton(icon: .chevronRight, label: language.text("下一页", "Next page", "次のページ"), size: 18) { move(1) }.disabled(page + 1 == document.pageCount)
                }
            } else {
                Text(error.isEmpty ? language.text("正在加载 PDF…", "Loading PDF…", "PDF を読み込み中…") : error)
                    .apertureFont(13).foregroundStyle(Appearance.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
            move(key.key == .leftArrow ? -1 : 1)
            return .handled
        }
        .task(id: id) {
            let task = Task.detached(priority: .userInitiated) { PDFLoad(files: files, id: id) }
            let opened = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled else { return }
            switch opened {
            case .failed:
                error = language.text("无法预览此 PDF。", "Could not preview this PDF.", "この PDF をプレビューできませんでした。")
            case .locked:
                error = language.text("此 PDF 需要密码才能预览。", "This PDF requires a password.", "この PDF を開くにはパスワードが必要です。")
            case .ready(let loaded):
                document = loaded
                focused = true
            }
        }
    }

    // Document creation and page inspection finish before PDFView takes ownership.
    private enum PDFLoad: @unchecked Sendable {
        case ready(PDFDocument), locked, failed

        init(files: AttachmentFiles, id: String) {
            guard !Task.isCancelled, let data = try? files.data(for: id), let document = PDFDocument(data: data) else {
                self = .failed
                return
            }
            if document.isLocked { self = .locked }
            else if let page = document.page(at: 0) {
                _ = page.bounds(for: .cropBox)
                self = .ready(document)
            } else { self = .failed }
        }
    }

    private func move(_ delta: Int) {
        if let document { page = min(document.pageCount - 1, max(0, page + delta)) }
    }
}

private struct PDFPageView: NSViewRepresentable {
    @Environment(\.apertureLanguage) private var language
    let document: PDFDocument
    let page: Int

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.backgroundColor = .clear
        view.displayMode = .singlePage
        view.displayBox = .cropBox
        view.displaysPageBreaks = false
        view.autoScales = true
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
        if let target = document.page(at: page), view.currentPage !== target { view.go(to: target) }
        view.autoScales = true
        view.setAccessibilityLabel(language.text("PDF 第 \(page + 1) 页", "PDF page \(page + 1)", "PDF の \(page + 1) ページ目"))
    }
}

private struct ZoomImage: NSViewRepresentable {
    @Environment(\.apertureLanguage) private var language
    let files: AttachmentFiles
    let id: String
    let name: String
    let close: () -> Void

    func makeNSView(context: Context) -> Stage {
        let stage = Stage()
        stage.loader = ImagePreviewLoader(files: files, id: id)
        stage.status.stringValue = language.text("正在加载图片…", "Loading image…", "画像を読み込み中…")
        stage.failure = language.text("无法显示此图片。", "Could not display this image.", "この画像を表示できませんでした。")
        stage.setAccessibilityLabel(name)
        stage.close = close
        return stage
    }

    func updateNSView(_ view: Stage, context: Context) { view.close = close }

    static func dismantleNSView(_ view: Stage, coordinator: ()) { view.stopLoading() }

    final class Stage: NSView {
        let picture = NSImageView()
        let status = NSTextField(labelWithString: "")
        var close: (() -> Void)?
        fileprivate var loader: ImagePreviewLoader?
        fileprivate var failure = ""
        private var imageSize = CGSize.zero
        private var loadedPixels = 0
        private var loading: Task<Void, Never>?
        private var scale: CGFloat = 0.86
        private var shift = CGPoint.zero
        private var dragging = false
        private var backdropDown = false
        override var acceptsFirstResponder: Bool { true }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.masksToBounds = true
            picture.imageScaling = .scaleAxesIndependently
            picture.animates = true
            status.textColor = NSColor(white: 0.96, alpha: 1)
            status.font = .systemFont(ofSize: 13)
            addSubview(picture)
            addSubview(status)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

        private var fit: CGSize {
            guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
            let ratio = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
            return CGSize(width: imageSize.width * ratio, height: imageSize.height * ratio)
        }

        override func layout() {
            super.layout()
            contain()
            let size = CGSize(width: fit.width * scale, height: fit.height * scale)
            picture.frame = CGRect(x: bounds.midX - size.width / 2 + shift.x, y: bounds.midY - size.height / 2 + shift.y,
                                   width: size.width, height: size.height)
            status.sizeToFit()
            status.frame.origin = CGPoint(x: bounds.midX - status.frame.width / 2, y: bounds.midY - status.frame.height / 2)
            window?.invalidateCursorRects(for: self)
            loadVisibleResolution()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            needsLayout = true
        }

        fileprivate func stopLoading() {
            loading?.cancel()
            loading = nil
            loader = nil
        }

        private func loadVisibleResolution() {
            guard let loader, loading == nil, bounds.width > 1, bounds.height > 1 else { return }
            let display = loadedPixels == 0 ? max(bounds.width, bounds.height) : max(fit.width, fit.height) * scale
            let pixels = Int(ceil(display * (window?.backingScaleFactor ?? 2)))
            guard pixels > loadedPixels else { return }
            // Leave headroom so a continuous pinch doesn't request a new decode at every scale step.
            let target = loadedPixels == 0 ? pixels : max(pixels, loadedPixels * 2)
            loading = Task { [weak self] in
                let result = await loader.image(maxPixels: target)
                guard !Task.isCancelled, let self else { return }
                loading = nil
                guard let result else {
                    loaderFailed()
                    return
                }
                switch result {
                case let .bitmap(bitmap, fullResolution):
                    picture.image = NSImage(cgImage: bitmap, size: .zero)
                    loadedPixels = fullResolution ? Int.max : target
                case let .native(image):
                    picture.image = image
                    loadedPixels = Int.max
                }
                if imageSize == .zero { imageSize = picture.image?.size ?? .zero }
                status.isHidden = true
                needsLayout = true
            }
        }

        private func loaderFailed() {
            loader = nil
            if picture.image == nil { status.stringValue = failure }
            needsLayout = true
        }

        override func resetCursorRects() {
            if canPan { addCursorRect(picture.frame.intersection(bounds), cursor: dragging ? .closedHand : .openHand) }
        }

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            window?.makeFirstResponder(self)
            backdropDown = !picture.frame.contains(point)
            dragging = !backdropDown && canPan
            if dragging { NSCursor.closedHand.set() }
        }

        override func mouseDragged(with event: NSEvent) {
            if dragging { pan(event.deltaX, -event.deltaY) }
        }

        override func mouseUp(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            if backdropDown && !picture.frame.contains(point) { close?() }
            dragging = false
            if picture.frame.contains(point) && canPan { NSCursor.openHand.set() }
        }

        override func scrollWheel(with event: NSEvent) {
            if event.modifierFlags.contains(.control) {
                zoom(exp(event.scrollingDeltaY / 100), event: event)
            } else {
                pan(event.scrollingDeltaX, -event.scrollingDeltaY)
            }
        }

        override func magnify(with event: NSEvent) { zoom(max(0.05, 1 + event.magnification), event: event) }

        override func keyDown(with event: NSEvent) {
            switch event.charactersIgnoringModifiers {
            case "+", "=": zoom(1.12)
            case "-": zoom(1 / 1.12)
            case "0": scale = 0.86; shift = .zero; needsLayout = true
            case "\u{1b}": close?()
            default: super.keyDown(with: event)
            }
        }

        private var canPan: Bool { fit.width * scale > bounds.width || fit.height * scale > bounds.height }

        private func contain() {
            let x = max(0, (fit.width * scale - bounds.width) / 2)
            let y = max(0, (fit.height * scale - bounds.height) / 2)
            shift.x = min(x, max(-x, shift.x))
            shift.y = min(y, max(-y, shift.y))
        }

        private func pan(_ x: CGFloat, _ y: CGFloat) {
            guard canPan else { return }
            shift.x += x
            shift.y += y
            contain()
            needsLayout = true
        }

        private func zoom(_ factor: CGFloat, event: NSEvent? = nil) {
            let size = fit
            guard size.width > 0, size.height > 0 else { return }
            let old = scale
            let maximum = max(8, bounds.width / size.width, bounds.height / size.height)
            scale = min(maximum, max(0.25, old * factor))
            if let event {
                let point = convert(event.locationInWindow, from: nil)
                let anchor = CGPoint(x: point.x - bounds.midX, y: point.y - bounds.midY)
                shift.x = anchor.x - (anchor.x - shift.x) * scale / old
                shift.y = anchor.y - (anchor.y - shift.y) * scale / old
            } else {
                shift.x *= scale / old
                shift.y *= scale / old
            }
            contain()
            needsLayout = true
        }
    }
}

/// Owns the encoded source while the preview is open, including in Private Space.
private actor ImagePreviewLoader {
    enum Result: @unchecked Sendable {
        case bitmap(CGImage, fullResolution: Bool)
        case native(NSImage)
    }

    private let files: AttachmentFiles
    private let id: String
    private var source: CGImageSource?
    private var longestEdge = 0

    init(files: AttachmentFiles, id: String) {
        self.files = files
        self.id = id
    }

    func image(maxPixels: Int) -> Result? {
        if source == nil {
            guard !Task.isCancelled, let data = try? files.data(for: id) else { return nil }
            guard let opened = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetCount(opened) == 1,
                  let properties = CGImageSourceCopyPropertiesAtIndex(opened, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else {
                return NSImage(data: data).map(Result.native)
            }
            source = opened
            longestEdge = max(width, height)
        }
        guard !Task.isCancelled, let source else { return nil }
        let limit = min(longestEdge, maxPixels)
        let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: limit
        ] as CFDictionary)
        return image.map { .bitmap($0, fullResolution: limit == longestEdge) }
    }
}
