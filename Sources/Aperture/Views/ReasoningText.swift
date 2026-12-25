import AppKit
import SwiftUI

struct ReasoningText: View {
    @AperturePalette private var palette
    let content: String
    let live: LiveReply?

    var body: some View {
        ReasoningViewport(content: live?.reasoning ?? content, streamID: live?.id,
                          font: palette.style.font.nativeFont(size: 13 * palette.style.textSize.scale),
                          color: Appearance.nativeMuted(dark: palette.dark))
    }
}

private struct ReasoningViewport: NSViewRepresentable {
    let content: String
    let streamID: String?
    let font: NSFont
    let color: NSColor

    func makeNSView(context: Context) -> ReasoningScrollView {
        let view = ReasoningScrollView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: ReasoningScrollView, context: Context) {
        view.update(content, streamID: streamID, font: font, color: color)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ReasoningScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: nsView.fittingHeight(width: width))
    }

    static func dismantleNSView(_ view: ReasoningScrollView, coordinator: ()) {
        view.cancelDeferredUpdate()
    }
}

@MainActor
final class ReasoningScrollView: NSScrollView {
    private static let maximumHeight: CGFloat = 260
    private let storage = NSTextStorage()
    private let manager = NSLayoutManager()
    private let container: NSTextContainer
    let textView: NSTextView
    private var attributes: [NSAttributedString.Key: Any] = [:]
    private var displayFont: NSFont?
    private var displayColor: NSColor?
    private var streamID: String?
    private var presentedBytes = 0
    private var measuredWidth: CGFloat = 0
    private var measuredHeight: CGFloat?
    private var scrollDeadline = ContinuousClock.now
    private var deferredText: String?
    private var deferredUpdate: Task<Void, Never>?

    init() {
        let container = NSTextContainer(containerSize: NSSize(width: 1, height: CGFloat.greatestFiniteMagnitude))
        self.container = container
        textView = NSTextView(frame: .zero, textContainer: container)
        storage.addLayoutManager(manager)
        manager.allowsNonContiguousLayout = true
        manager.addTextContainer(container)
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        super.init(frame: .zero)

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = .zero
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = .zero
        textView.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        scrollerStyle = .overlay
        autohidesScrollers = true
        verticalScrollElasticity = .none
        documentView = textView
    }

    required init?(coder: NSCoder) { nil }

    func update(_ text: String, streamID: String?, font: NSFont, color: NSColor) {
        if font != displayFont || color != displayColor {
            displayFont = font
            displayColor = color
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 5
            attributes = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
            storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
            measuredHeight = nil
        }

        if let streamID, streamID == self.streamID, ContinuousClock.now < scrollDeadline {
            deferredText = text
            if deferredUpdate == nil {
                deferredUpdate = Task { [weak self] in
                    while let deadline = self?.scrollDeadline, ContinuousClock.now < deadline {
                        do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                    }
                    guard let self, !Task.isCancelled, let text = self.deferredText else { return }
                    self.deferredText = nil
                    self.deferredUpdate = nil
                    self.apply(text, streamID: streamID)
                }
            }
        } else {
            cancelDeferredUpdate()
            apply(text, streamID: streamID)
        }
    }

    private func apply(_ text: String, streamID: String?) {
        let bytes = text.utf8
        let appendOnly = self.streamID != nil && (streamID == self.streamID ||
            (streamID == nil && bytes.starts(with: storage.string.utf8)))
        self.streamID = streamID
        if appendOnly && bytes.count >= presentedBytes {
            guard bytes.count > presentedBytes else { return }
            let delta = String(decoding: bytes.dropFirst(presentedBytes), as: UTF8.self)
            storage.append(NSAttributedString(string: delta, attributes: attributes))
        } else {
            guard text != storage.string else { return }
            storage.setAttributedString(NSAttributedString(string: text, attributes: attributes))
            measuredHeight = nil
        }
        presentedBytes = bytes.count
        if measuredHeight != Self.maximumHeight {
            measuredHeight = nil
            invalidateIntrinsicContentSize()
        }
    }

    func fittingHeight(width: CGFloat) -> CGFloat {
        if width != measuredWidth {
            measuredWidth = width
            measuredHeight = nil
        }
        if container.containerSize.width != width {
            container.containerSize = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
        if let measuredHeight { return measuredHeight }
        manager.ensureLayout(forBoundingRect: CGRect(x: 0, y: 0, width: width, height: Self.maximumHeight), in: container)
        let height = min(Self.maximumHeight, ceil(max(manager.usedRect(for: container).maxY, manager.extraLineFragmentRect.maxY)))
        measuredHeight = height
        return height
    }

    override func scrollWheel(with event: NSEvent) {
        guard measuredHeight == Self.maximumHeight else {
            nextResponder?.scrollWheel(with: event)
            return
        }
        if streamID != nil { scrollDeadline = .now + .milliseconds(120) }
        super.scrollWheel(with: event)
    }

    func cancelDeferredUpdate() {
        deferredUpdate?.cancel()
        deferredUpdate = nil
        deferredText = nil
    }
}
