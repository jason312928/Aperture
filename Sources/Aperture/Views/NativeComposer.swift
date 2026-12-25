import AppKit
import SwiftUI

struct NativeComposer: NSViewRepresentable {
    @Environment(\.apertureStyle) private var style
    @Environment(\.apertureLanguage) private var language
    @Binding var text: String
    let key: String
    let focusRequest: Int
    var available = true
    var sendKey: SendKey = .returnKey
    var allowsAttachments = true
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
        input.onShortcut = { [weak coordinator = context.coordinator] event in
            coordinator?.sendAlternateShortcut(event) ?? false
        }
        input.onDropTarget = { [weak coordinator = context.coordinator] in coordinator?.parent.dropTarget($0) }
        input.onFiles = { [weak coordinator = context.coordinator] in coordinator?.parent.receive($0) }
        input.onPasteError = { [weak coordinator = context.coordinator] in coordinator?.parent.report($0) }
        input.onEdit = { [weak coordinator = context.coordinator] in coordinator?.edited(composing: $0, committed: $1) }
        input.language = language
        input.workspaceAvailable = available
        input.configureStyle(style)
        input.replaceDraft(with: text)
        return view
    }

    func updateNSView(_ view: ComposerScroll, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        view.input.workspaceAvailable = available
        view.input.acceptsAttachments = allowsAttachments
        view.input.language = language
        if view.input.configureStyle(style) { view.needsLayout = true }
        let changedDraft = coordinator.draftKey != key
        if changedDraft { view.input.undoManager?.removeAllActions() }
        if changedDraft || coordinator.committedText != text {
            coordinator.draftKey = key
            coordinator.committedText = text
            view.input.replaceDraft(with: text)
            coordinator.setComposing(false)
        }
        if available && coordinator.focusRequest != focusRequest {
            coordinator.focusRequest = focusRequest
            DispatchQueue.main.async { [weak view] in
                guard let view, view.input.workspaceAvailable else { return }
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
            let available = max(0, 300_000 - (textView.textStorage?.length ?? textView.string.utf16.count) + range.length)
            guard replacementString.utf16.count > available else { return true }
            let shortened = String(decoding: replacementString.utf16.prefix(available), as: UTF16.self)
            if !shortened.isEmpty { textView.insertText(shortened, replacementRange: range) }
            return false
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard parent.sendKey == .returnKey,
                  selector == #selector(NSResponder.insertNewline(_:)),
                  !textView.hasMarkedText(),
                  NSApp.currentEvent?.modifierFlags.contains(.shift) != true else { return false }
            if (textView as? ComposerInput)?.keyStartedWithMarkedText != true { parent.send() }
            return true
        }
        func sendAlternateShortcut(_ event: NSEvent) -> Bool {
            let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
            guard [36, 76].contains(event.keyCode),
                  parent.sendKey != .returnKey,
                  modifiers == (parent.sendKey == .commandReturn ? .command : .option) else { return false }
            parent.send()
            return true
        }

    }
}

final class ComposerScroll: NSScrollView, NSTextStorageDelegate {
    let input: ComposerInput
    private let storage: NSTextStorage
    private var lastHeight = ComposerMetrics.rowHeight
    private var measuredHeight: CGFloat?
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
        storage.delegate = self
        input.onTypographyChange = { [weak self] in self?.invalidateMeasurement() }
    }

    required init?(coder: NSCoder) { nil }

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        invalidateMeasurement()
    }

    private func invalidateMeasurement() {
        measuredHeight = nil
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = contentSize.width
        guard width > 1, let container = input.textContainer, let layout = input.layoutManager else { return }
        if abs(container.containerSize.width - width) > 0.5 {
            container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
            measuredHeight = nil
        }
        let height: CGFloat
        if let measuredHeight {
            height = measuredHeight
        } else {
            layout.ensureLayout(for: container)
            let used = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
            height = max(ComposerMetrics.rowHeight, ceil(used) + ComposerMetrics.textInset * 2)
            measuredHeight = height
        }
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
    var workspaceAvailable = true
    var acceptsAttachments = true {
        didSet {
            if acceptsAttachments != oldValue { updateAccessibilityLabel() }
        }
    }
    override var acceptsFirstResponder: Bool { workspaceAvailable && super.acceptsFirstResponder }
    override func isAccessibilityElement() -> Bool { workspaceAvailable && super.isAccessibilityElement() }
    var onFocus: ((Bool) -> Void)?
    var onShortcut: ((NSEvent) -> Bool)?
    var onDropTarget: ((Bool) -> Void)?
    var onFiles: (([DraftStore.Input]) -> Void)?
    var onPasteError: ((String) -> Void)?
    var onEdit: ((Bool, String?) -> Void)?
    var onTypographyChange: (() -> Void)?
    private var editDepth = 0
    private(set) var updatingMarkedText = false
    private(set) var keyStartedWithMarkedText = false
    private var replacingDraft = false
    var language: AppLanguage = .chinese {
        didSet {
            guard language != oldValue else { return }
            updateAccessibilityLabel()
            needsDisplay = true
        }
    }

    private var dark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    private var style = InterfaceStyle()
    private var initialSelectionStyle: [NSAttributedString.Key: Any] = [:]
    private var lineHeight: CGFloat { max(ComposerMetrics.lineHeight, ceil(ComposerMetrics.lineHeight * style.textSize.scale)) }

    private func updateAccessibilityLabel() {
        setAccessibilityLabel(acceptsAttachments ? language.text("输入消息", "Message input", "メッセージ入力欄")
                              : language.text("编辑消息", "Edit message", "メッセージを編集"))
    }

    private var placeholderStyle: [NSAttributedString.Key: Any] {
        [.font: style.font.nativeFont(size: 16 * style.textSize.scale), .foregroundColor: Appearance.nativeMuted(dark: dark)]
    }

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        initialSelectionStyle = selectedTextAttributes
        updateTypography()
        updatePalette()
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
        textContainer?.widthTracksTextView = false
        setAccessibilityLabel(language.text("输入消息", "Message input", "メッセージ入力欄"))
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updatePalette()
    }

    @discardableResult func configureStyle(_ value: InterfaceStyle) -> Bool {
        guard style != value else { return false }
        let resized = style.textSize != value.textSize || style.font != value.font
        style = value
        if resized {
            updateTypography()
            onTypographyChange?()
        }
        updatePalette()
        return resized
    }

    private func updateTypography() {
        font = style.font.nativeFont(size: 16 * style.textSize.scale)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        defaultParagraphStyle = paragraph
        if let textStorage, textStorage.length > 0 {
            textStorage.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: textStorage.length))
        }
        typingAttributes[.paragraphStyle] = paragraph
    }

    private func updatePalette() {
        let color = style.nativeInk(dark: dark)
        textColor = color
        insertionPointColor = InterfaceStyle.nativeColor(Appearance.inkValue(dark: dark))
        if style.accent == .aperture {
            selectedTextAttributes = initialSelectionStyle
        } else {
            selectedTextAttributes = [
                .backgroundColor: InterfaceStyle.nativeColor(style.accent.hex(dark: dark)),
                .foregroundColor: dark ? NSColor.black : NSColor.white
            ]
        }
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
        let y = origin.y + (lineHeight - height) / 2 + 1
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
        if !keyStartedWithMarkedText, onShortcut?(event) == true { return }
        super.keyDown(with: event)
    }

    override func setMarkedText(_ text: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let wasUpdating = updatingMarkedText
        updatingMarkedText = true
        editDepth += 1
        super.setMarkedText(text, selectedRange: selectedRange, replacementRange: replacementRange)
        updatingMarkedText = wasUpdating
        finishEdit()
    }

    override func unmarkText() {
        editDepth += 1
        super.unmarkText()
        finishEdit()
    }

    override func insertText(_ text: Any, replacementRange: NSRange) {
        editDepth += 1
        super.insertText(text, replacementRange: replacementRange)
        finishEdit()
    }

    override func didChangeText() {
        super.didChangeText()
        if editDepth == 0 { refreshEditingState() }
    }

    private func finishEdit() {
        editDepth -= 1
        if editDepth == 0 { refreshEditingState() }
    }

    private func refreshEditingState(notify: Bool = true) {
        needsDisplay = true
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
        action == #selector(paste(_:)) && isEditable && acceptsAttachments && ComposerPasteboard.hasAttachments(.general)
    }

    override func paste(_ sender: Any?) {
        if !pasteAttachments(from: .general) { super.pasteAsPlainText(sender) }
    }

    @discardableResult
    func pasteAttachments(from pasteboard: NSPasteboard) -> Bool {
        guard isEditable, acceptsAttachments, ComposerPasteboard.hasAttachments(pasteboard) else { return false }
        let inputs = ComposerPasteboard.attachments(from: pasteboard)
        if let text = ComposerPasteboard.messageText(from: pasteboard), !text.isEmpty {
            insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        if inputs.isEmpty { onPasteError?(language.text("无法读取剪贴板中的附件。", "Could not read attachments from the clipboard.", "クリップボードの添付ファイルを読み込めませんでした。")) }
        else { onFiles?(inputs) }
        return true
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if !ComposerPasteboard.fileURLs(from: sender.draggingPasteboard).isEmpty {
            guard acceptsAttachments else { return [] }
            onDropTarget?(true)
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if ComposerPasteboard.fileURLs(from: sender.draggingPasteboard).isEmpty { return super.draggingUpdated(sender) }
        return acceptsAttachments ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onDropTarget?(false)
        super.draggingExited(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let files = ComposerPasteboard.fileURLs(from: sender.draggingPasteboard)
        guard !files.isEmpty else { return super.performDragOperation(sender) }
        guard acceptsAttachments else { return false }
        onDropTarget?(false)
        onFiles?(files.map(DraftStore.Input.file))
        return true
    }
}

enum ComposerMetrics {
    static let cornerRadius: CGFloat = 27
    static let rowHeight: CGFloat = 40
    static let lineHeight: CGFloat = 22
    static let textInset = (rowHeight - lineHeight) / 2
}
