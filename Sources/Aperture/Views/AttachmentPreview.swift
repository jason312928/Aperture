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

    func thumbnail(_ url: URL) -> CGImage? {
        let key = url as NSURL
        if let cached = cache.object(forKey: key) { return cached.image }
        guard let source = CGImageSourceCreateWithURL(key, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 112
              ] as CFDictionary) else { return nil }
        cache.setObject(ImageValue(image), forKey: key)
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
                        .font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Text(item.attachment?.sizeLabel ?? language.text("正在读取…", "Reading…", "読み込み中…"))
                        .font(.system(size: 10)).foregroundStyle(Appearance.muted)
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
            guard let file = item.attachment, file.kind == .image, let url = try? files.url(for: file.id) else { return }
            let loaded = await AttachmentThumbnails.shared.thumbnail(url)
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
                    if let url = try? files.url(for: file.id) {
                        switch file.kind {
                        case .image:
                            ZoomImage(url: url, name: file.name, close: close)
                        case .pdf, .text:
                            Group {
                                if file.kind == .pdf { PDFPreview(url: url) }
                                else { TextAttachmentPreview(url: url) }
                            }
                            .padding(12)
                            .frame(width: proxy.size.width * 0.8, height: proxy.size.height * 0.8)
                            .background(Appearance.panel, in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                .padding(.top, 13).padding(.trailing, 14)
            }
        }
    }
}

private struct TextAttachmentPreview: View {
    @Environment(\.apertureLanguage) private var language
    let url: URL
    @State private var content: String?
    @State private var failed = false

    var body: some View {
        Group {
            if let content {
                ScrollView {
                    Text(content).font(.system(size: 12, design: .monospaced)).lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(13)
                }
                .background(Appearance.attachmentTextBackground, in: RoundedRectangle(cornerRadius: 7))
            } else {
                Text(failed ? language.text("无法读取此文本附件。", "Could not read this text attachment.", "このテキストファイルを読み込めませんでした。") : language.text("正在读取文本…", "Reading text…", "テキストを読み込み中…"))
                    .font(.system(size: 13)).foregroundStyle(Appearance.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: url) {
            do {
                content = try await Task.detached(priority: .userInitiated) {
                    try AttachmentFiles.decodeText(Data(contentsOf: url))
                }.value
            } catch { failed = true }
        }
    }
}

private struct PDFPreview: View {
    @Environment(\.apertureLanguage) private var language
    let url: URL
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
                        .font(.system(size: 13)).foregroundStyle(Appearance.muted)
                        .frame(minWidth: 58)
                    IconButton(icon: .chevronRight, label: language.text("下一页", "Next page", "次のページ"), size: 18) { move(1) }.disabled(page + 1 == document.pageCount)
                }
            } else {
                Text(error.isEmpty ? language.text("正在加载 PDF…", "Loading PDF…", "PDF を読み込み中…") : error)
                    .font(.system(size: 13)).foregroundStyle(Appearance.muted)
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
        .task(id: url) {
            let data = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url, options: .mappedIfSafe) }.value
            guard let data, let opened = PDFDocument(data: data) else { error = language.text("无法预览此 PDF。", "Could not preview this PDF.",
                "この PDF をプレビューできませんでした。"); return }
            guard !opened.isLocked else { error = language.text("此 PDF 需要密码才能预览。", "This PDF requires a password.", "この PDF を開くにはパスワードが必要です。"); return }
            guard opened.pageCount > 0 else { error = language.text("无法预览此 PDF。", "Could not preview this PDF.", "この PDF をプレビューできませんでした。"); return }
            document = opened
            focused = true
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
    let url: URL
    let name: String
    let close: () -> Void

    func makeNSView(context: Context) -> Stage {
        let stage = Stage()
        stage.status.stringValue = language.text("正在加载图片…", "Loading image…", "画像を読み込み中…")
        stage.setAccessibilityLabel(name)
        stage.close = close
        Task { [weak stage] in
            let data = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url, options: .mappedIfSafe) }.value
            guard let stage else { return }
            stage.picture.image = data.flatMap { NSImage(data: $0) }
            stage.status.stringValue = language.text("无法显示此图片。", "Could not display this image.", "この画像を表示できませんでした。")
            stage.status.isHidden = stage.picture.image != nil
            stage.needsLayout = true
        }
        return stage
    }

    func updateNSView(_ view: Stage, context: Context) { view.close = close }

    final class Stage: NSView {
        let picture = NSImageView()
        let status = NSTextField(labelWithString: "")
        var close: (() -> Void)?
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
            guard let size = picture.image?.size, size.width > 0, size.height > 0 else { return .zero }
            let ratio = min(bounds.width / size.width, bounds.height / size.height)
            return CGSize(width: size.width * ratio, height: size.height * ratio)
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
