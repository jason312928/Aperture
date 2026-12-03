import AppKit
import SwiftUI

struct NativeComposer: NSViewRepresentable {
    @Environment(\.apertureLanguage) private var language
    @Binding var text: String
    let key: String
    let focusRequest: Int
    let send: () -> Void
    let focus: (Bool) -> Void
    let composition: (Bool) -> Void
    let dropTarget: (Bool) -> Void
    let measure: (CGFloat) -> Void
    let receive: ([DraftStore.Input]) -> Void
    let report: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> ComposerScroll {
        let view = ComposerScroll()
        let input = view.input
        view.onMeasure = { [weak coordinator = context.coordinator] in coordinator?.parent.measure($0) }
        input.delegate = context.coordinator
        input.onFocus = { [weak coordinator = context.coordinator] in coordinator?.parent.focus($0) }
        input.onDropTarget = { [weak coordinator = context.coordinator] in coordinator?.parent.dropTarget($0) }
        input.onFiles = { [weak coordinator = context.coordinator] in coordinator?.parent.receive($0) }
        input.onPasteError = { [weak coordinator = context.coordinator] in coordinator?.parent.report($0) }
        input.onEdit = { [weak coordinator = context.coordinator] in coordinator?.edited(composing: $0, committed: $1) }
        input.language = language
        input.replaceDraft(with: text)
        return view
    }

    func updateNSView(_ view: ComposerScroll, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        view.input.language = language
        let changedDraft = coordinator.draftKey != key
        if changedDraft { view.input.undoManager?.removeAllActions() }
        if changedDraft || coordinator.committedText != text {
            coordinator.draftKey = key
            coordinator.committedText = text
            view.input.replaceDraft(with: text)
            coordinator.setComposing(false)
        }
        if coordinator.focusRequest != focusRequest {
            coordinator.focusRequest = focusRequest
            DispatchQueue.main.async { [weak view] in
                guard let view else { return }
                view.window?.makeFirstResponder(view.input)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NativeComposer
        var focusRequest: Int?
        var draftKey: String
        var committedText: String
        private var composing = false

        init(_ parent: NativeComposer) {
            self.parent = parent
            draftKey = parent.key
            committedText = parent.text
        }

        func edited(composing: Bool, committed: String?) {
            setComposing(composing)
            guard let committed, committedText != committed else { return }
            committedText = committed
            parent.text = committed
        }

        func setComposing(_ active: Bool) {
            guard composing != active else { return }
            composing = active
            DispatchQueue.main.async { [weak self] in
                guard let self, self.composing == active else { return }
                self.parent.composition(active)
            }
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            guard (textView as? ComposerInput)?.updatingMarkedText != true,
                  let replacementString else { return true }
            let available = max(0, 300_000 - textView.string.utf16.count + range.length)
            guard replacementString.utf16.count > available else { return true }
            let shortened = String(decoding: replacementString.utf16.prefix(available), as: UTF16.self)
            if !shortened.isEmpty { textView.insertText(shortened, replacementRange: range) }
            return false
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)),
                  !textView.hasMarkedText(),
                  NSApp.currentEvent?.modifierFlags.contains(.shift) != true else { return false }
            if (textView as? ComposerInput)?.keyStartedWithMarkedText != true { parent.send() }
            return true
        }
    }
}

final class ComposerScroll: NSScrollView {
    let input: ComposerInput
    private let storage: NSTextStorage
    private var lastHeight = ComposerMetrics.rowHeight
    var onMeasure: ((CGFloat) -> Void)?

    override init(frame frameRect: NSRect) {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 1, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        self.storage = storage
        input = ComposerInput(frame: .zero, textContainer: container)
        super.init(frame: frameRect)
        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        scrollerStyle = .overlay
        autohidesScrollers = true
        verticalScrollElasticity = .none
        documentView = input
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let width = contentSize.width
        guard width > 1, let container = input.textContainer, let layout = input.layoutManager else { return }
        if abs(container.containerSize.width - width) > 0.5 {
            container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        }
        layout.ensureLayout(for: container)
        let used = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
        let height = max(ComposerMetrics.rowHeight, ceil(used) + ComposerMetrics.textInset * 2)
        let frameHeight = max(contentSize.height, height)
        if abs(input.frame.width - width) > 0.5 || abs(input.frame.height - frameHeight) > 0.5 {
            input.setFrameSize(CGSize(width: width, height: frameHeight))
        }
        let capped = min(144, height)
        if capped != lastHeight {
            lastHeight = capped
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lastHeight == capped else { return }
                self.onMeasure?(capped)
            }
        }
    }
}

final class ComposerInput: NSTextView {
    var onFocus: ((Bool) -> Void)?
    var onDropTarget: ((Bool) -> Void)?
    var onFiles: (([DraftStore.Input]) -> Void)?
    var onPasteError: ((String) -> Void)?
    var onEdit: ((Bool, String?) -> Void)?
    private(set) var updatingMarkedText = false
    private(set) var keyStartedWithMarkedText = false
    private var replacingDraft = false
    var language: AppLanguage = .chinese {
        didSet {
            guard language != oldValue else { return }
            setAccessibilityLabel(language.text("输入消息", "Message input", "メッセージ入力欄"))
            needsDisplay = true
        }
    }

    private var dark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    private var placeholderStyle: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: Appearance.nativeMuted(dark: dark)]
    }

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        font = .systemFont(ofSize: 16)
        updatePalette()
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = ComposerMetrics.lineHeight
        paragraph.maximumLineHeight = ComposerMetrics.lineHeight
        defaultParagraphStyle = paragraph
        typingAttributes[.paragraphStyle] = paragraph
        drawsBackground = false
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        minSize = NSSize(width: 0, height: ComposerMetrics.rowHeight)
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        autoresizingMask = [.width]
        textContainerInset = NSSize(width: 0, height: ComposerMetrics.textInset)
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = true
        setAccessibilityLabel(language.text("输入消息", "Message input", "メッセージ入力欄"))
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updatePalette()
    }

    private func updatePalette() {
        let color = Appearance.nativeInk(dark: dark)
        textColor = color
        insertionPointColor = color
        needsDisplay = true
    }

    var showsPlaceholder: Bool { string.isEmpty && !updatingMarkedText && !hasMarkedText() }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsPlaceholder else { return }
        let origin = textContainerOrigin
        let placeholder = language.text("输入消息…", "Message…", "メッセージを入力…") as NSString
        let style = placeholderStyle
        let height = placeholder.size(withAttributes: style).height
        let y = origin.y + (ComposerMetrics.lineHeight - height) / 2 + 1
        placeholder.draw(at: NSPoint(x: origin.x + 1.5, y: y), withAttributes: style)
    }

    func replaceDraft(with text: String) {
        replacingDraft = true
        if hasMarkedText() {
            inputContext?.discardMarkedText()
            if hasMarkedText() { unmarkText() }
        }
        string = text
        setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        replacingDraft = false
        refreshEditingState(notify: false)
    }

    override func keyDown(with event: NSEvent) {
        keyStartedWithMarkedText = hasMarkedText()
        defer { keyStartedWithMarkedText = false }
        super.keyDown(with: event)
    }

    override func setMarkedText(_ text: Any, selectedRange: NSRange, replacementRange: NSRange) {
        updatingMarkedText = true
        super.setMarkedText(text, selectedRange: selectedRange, replacementRange: replacementRange)
        updatingMarkedText = false
        refreshEditingState()
    }

    override func unmarkText() {
        super.unmarkText()
        refreshEditingState()
    }

    override func insertText(_ text: Any, replacementRange: NSRange) {
        super.insertText(text, replacementRange: replacementRange)
        refreshEditingState()
    }

    override func didChangeText() {
        super.didChangeText()
        refreshEditingState()
    }

    private func refreshEditingState(notify: Bool = true) {
        needsDisplay = true
        enclosingScrollView?.needsLayout = true
        guard notify, !replacingDraft, !updatingMarkedText else { return }
        let composing = hasMarkedText()
        onEdit?(composing, composing ? nil : string)
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { DispatchQueue.main.async { [weak self] in self?.onFocus?(true) } }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { DispatchQueue.main.async { [weak self] in self?.onFocus?(false) } }
        return accepted
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        allowsAttachmentPaste(item.action) || super.validateUserInterfaceItem(item)
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        allowsAttachmentPaste(item.action) || super.validateMenuItem(item)
    }

    private func allowsAttachmentPaste(_ action: Selector?) -> Bool {
        action == #selector(paste(_:)) && isEditable && ComposerPasteboard.hasAttachments(.general)
    }

    override func paste(_ sender: Any?) {
        if !pasteAttachments(from: .general) { super.pasteAsPlainText(sender) }
    }

    @discardableResult
    func pasteAttachments(from pasteboard: NSPasteboard) -> Bool {
        guard isEditable, ComposerPasteboard.hasAttachments(pasteboard) else { return false }
        let inputs = ComposerPasteboard.attachments(from: pasteboard)
        if inputs.isEmpty { onPasteError?(language.text("无法读取剪贴板中的附件。", "Could not read attachments from the clipboard.", "クリップボードの添付ファイルを読み込めませんでした。")) }
        else { onFiles?(inputs) }
        return true
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if !ComposerPasteboard.fileURLs(from: sender.draggingPasteboard).isEmpty { onDropTarget?(true); return .copy }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        ComposerPasteboard.fileURLs(from: sender.draggingPasteboard).isEmpty ? super.draggingUpdated(sender) : .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onDropTarget?(false)
        super.draggingExited(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let files = ComposerPasteboard.fileURLs(from: sender.draggingPasteboard)
        guard !files.isEmpty else { return super.performDragOperation(sender) }
        onDropTarget?(false)
        onFiles?(files.map(DraftStore.Input.file))
        return true
    }
}

enum ComposerMetrics {
    static let rowHeight: CGFloat = 40
    static let lineHeight: CGFloat = 22
    static let textInset = (rowHeight - lineHeight) / 2
}
