import AppKit
import SwiftUI

/// Text blocks share a selection and the conversation's scroll view.
struct MarkdownProse: View {
    let messageID: String
    let blocks: [MarkdownDocument.Block]

    @Environment(\.apertureSearchHighlight) private var highlight
    @Environment(\.apertureMathCache) private var mathCache
    @Environment(\.apertureReplyForeground) private var replyForeground
    @AperturePalette private var palette
    @State private var formulas: [NativeMathCache.Request: NativeMathCache.Formula] = [:]

    var body: some View {
        let paragraphs = Paragraph.make(blocks)
        let requests = paragraphs.flatMap { paragraph in
            paragraph.spans.filter { $0.math != nil }.map { formulaRequest($0.value, size: paragraph.size) }
        }
        let content = attributed(paragraphs)
        ProseViewport(messageID: messageID, content: content, selectionColor: palette.textSelection)
            .task(id: requests) {
                guard !requests.isEmpty else { return }
                let result = await mathCache.prepare(requests)
                if !Task.isCancelled { formulas = result }
            }
    }

    private struct Paragraph {
        struct Cell {
            let block: NSTextTableBlock
            let alignment: NSTextAlignment
            let header: Bool
        }

        var spans: [MarkdownDocument.Span] = []
        var level: Int?
        var indent: CGFloat
        var quoteRules: [CGFloat]
        var marker: String?
        var divider = false
        var cell: Cell?
        var spacing: CGFloat = 0

        var size: CGFloat { level.map(markdownHeadingSize) ?? (cell == nil ? 15 : 14) }
        var bold: Bool { level != nil || cell?.header == true }

        static func make(_ blocks: [MarkdownDocument.Block], indent: CGFloat = 0, quoteRules: [CGFloat] = [],
                         spacing: CGFloat = 12) -> [Self] {
            var result: [Self] = []
            for block in blocks {
                let paragraphs: [Self]
                switch block {
                case .paragraph(let spans):
                    paragraphs = [Self(spans: spans, indent: indent, quoteRules: quoteRules)]
                case .heading(let level, let spans):
                    paragraphs = [Self(spans: spans, level: level, indent: indent, quoteRules: quoteRules)]
                case .divider:
                    paragraphs = [Self(indent: indent, quoteRules: quoteRules, divider: true)]
                case .quote(let quoted):
                    paragraphs = make(quoted, indent: indent + 15, quoteRules: quoteRules + [indent])
                case .list(let start, let items):
                    let markers = items.indices.map { index in
                        if let checked = items[index].checked { return checked ? "☑" : "☐" }
                        return start.map { "\($0 + index)." } ?? "•"
                    }
                    let inset = max(21, CGFloat(markers.map(\.count).max() ?? 0) * 9 + 6)
                    paragraphs = items.indices.flatMap { index -> [Self] in
                        var content = make(items[index].blocks, indent: indent + inset,
                                           quoteRules: quoteRules, spacing: 2)
                        if content.first?.indent == indent + inset, content.first?.divider == false {
                            content[0].marker = markers[index]
                        } else {
                            content.insert(Self(indent: indent + inset, quoteRules: quoteRules,
                                                marker: markers[index]), at: 0)
                        }
                        if index < items.count - 1 {
                            let last = content.count - 1
                            content[last].spacing = 3
                        }
                        return content
                    }
                case .table(let columns, let rows):
                    paragraphs = table(columns, rows: rows, indent: indent, quoteRules: quoteRules)
                case .code, .math:
                    continue
                }
                if !paragraphs.isEmpty, let last = result.indices.last { result[last].spacing = spacing }
                result.append(contentsOf: paragraphs)
            }
            return result
        }

        private static func table(_ columns: [MarkdownDocument.Alignment], rows: [[[MarkdownDocument.Span]]],
                                  indent: CGFloat, quoteRules: [CGFloat]) -> [Self] {
            let table = NSTextTable()
            table.numberOfColumns = columns.count
            table.collapsesBorders = true
            table.setContentWidth(100, type: .percentage)
            return rows.enumerated().flatMap { row, cells in
                columns.indices.map { column in
                    let block = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1,
                                                 startingColumn: column, columnSpan: 1)
                    block.setWidth(8, type: .absolute, for: .padding, edge: .minY)
                    block.setWidth(8, type: .absolute, for: .padding, edge: .maxY)
                    if column > 0 { block.setWidth(10, type: .absolute, for: .padding, edge: .minX) }
                    if row < rows.count - 1 {
                        block.setWidth(row == 0 ? 1 : 0.5, type: .absolute, for: .border, edge: .maxY)
                        block.setBorderColor(NSColor(Appearance.line), for: .maxY)
                    }
                    let alignment: NSTextAlignment = switch columns[column] {
                    case .leading: .natural
                    case .center: .center
                    case .trailing: .right
                    }
                    return Self(spans: cells.indices.contains(column) ? cells[column] : [],
                                indent: indent, quoteRules: quoteRules,
                                cell: Cell(block: block, alignment: alignment, header: row == 0))
                }
            }
        }
    }

    private var ink: UInt32 {
        replyForeground ? palette.style.foregroundHex(dark: palette.dark) : Appearance.inkValue(dark: palette.dark)
    }

    private func formulaRequest(_ latex: String, size: CGFloat) -> NativeMathCache.Request {
        .init(latex: latex, size: size * 1.1 * palette.style.textSize.scale, display: false, color: ink)
    }

    private func attributed(_ paragraphs: [Paragraph]) -> NSAttributedString {
        let text = NSMutableAttributedString()
        let color = InterfaceStyle.nativeColor(ink)
        for (index, item) in paragraphs.enumerated() {
            let start = text.length
            let paragraph = NSMutableParagraphStyle()
            let weight: NSFont.Weight = item.bold ? .bold : .regular
            let font = palette.style.font.nativeFont(size: item.size * palette.style.textSize.scale, weight: weight)
            let ink = item.quoteRules.isEmpty ? color : Appearance.nativeMuted(dark: palette.dark)
            let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
            paragraph.lineSpacing = 6
            paragraph.paragraphSpacingBefore = item.level == nil ? 0 : 3
            paragraph.paragraphSpacing = item.spacing
            paragraph.headIndent = item.indent
            paragraph.firstLineHeadIndent = item.indent
            if let cell = item.cell {
                paragraph.textBlocks = [cell.block]
                paragraph.alignment = cell.alignment
            }
            if let marker = item.marker {
                let markerWidth = (marker as NSString).size(withAttributes: base).width
                paragraph.firstLineHeadIndent = max(0, item.indent - 6 - markerWidth)
                paragraph.tabStops = [NSTextTab(textAlignment: .left, location: item.indent)]
                text.append(NSAttributedString(string: marker + "\t", attributes: base))
            }
            if item.divider {
                let ruleFont = NSFont.systemFont(ofSize: 4)
                text.append(NSAttributedString(string: " ", attributes: [.font: ruleFont, .markdownDivider: item.indent]))
            }

            for span in item.spans {
                if span.math != nil {
                    let request = formulaRequest(span.value, size: item.size)
                    if let formula = formulas[request] ?? mathCache.cached(request) {
                        let attachment = NSTextAttachment()
                        attachment.image = formula.image
                        attachment.bounds = CGRect(origin: CGPoint(x: 0, y: -formula.descent), size: formula.image.size)
                        text.append(NSAttributedString(attachment: attachment))
                        continue
                    }
                }
                let code = span.styles.contains(.code)
                let math = span.math != nil
                let size = item.size * palette.style.textSize.scale * (code ? 0.88 : math ? 0.92 : 1)
                let weight: NSFont.Weight = item.bold || span.styles.contains(.bold) ? .bold : .regular
                var font = (code || math ? InterfaceFont.monospaced : palette.style.font).nativeFont(size: size, weight: weight)
                if span.styles.contains(.italic) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
                var attributes: [NSAttributedString.Key: Any] = [
                    .font: font, .foregroundColor: math ? NSColor(Appearance.danger) : ink
                ]
                if span.styles.contains(.strike) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if code && highlight.isEmpty { attributes[.backgroundColor] = NSColor(Appearance.raised) }
                if let link = span.link.flatMap(URL.init(string:)) {
                    attributes[.link] = link
                    attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    attributes[.foregroundColor] = NSColor(palette.tint)
                }
                text.append(NSAttributedString(string: span.value, attributes: attributes))
            }
            if index < paragraphs.count - 1 || item.cell != nil {
                let separator = item.divider ? [.font: NSFont.systemFont(ofSize: 4)] : base
                text.append(NSAttributedString(string: "\n", attributes: separator))
            }
            let range = NSRange(location: start, length: text.length - start)
            text.addAttribute(.paragraphStyle, value: paragraph, range: range)
            if !item.quoteRules.isEmpty { text.addAttribute(.markdownQuoteRules, value: item.quoteRules, range: range) }
        }
        if !highlight.isEmpty {
            let string = text.string as NSString
            var start = 0
            while start < string.length {
                let range = string.range(of: highlight, options: [.caseInsensitive, .diacriticInsensitive],
                                         range: NSRange(location: start, length: string.length - start))
                guard range.location != NSNotFound, range.length > 0 else { break }
                text.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.29), range: range)
                start = NSMaxRange(range)
            }
        }
        return text
    }
}

func markdownHeadingSize(_ level: Int) -> CGFloat {
    switch level {
    case 1: 22.5
    case 2: 19.5
    case 3: 17.25
    default: 15
    }
}

private struct ProseViewport: NSViewRepresentable {
    let messageID: String
    let content: NSAttributedString
    let selectionColor: NSColor

    func makeNSView(context: Context) -> SelectableProseTextView {
        let view = SelectableProseTextView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: SelectableProseTextView, context: Context) {
        view.messageID = messageID
        view.selectionColor = selectionColor
        view.update(content)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SelectableProseTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: nsView.fittingHeight(width: width))
    }
}

final class SelectableProseTextView: NSTextView {
    var messageID = ""
    var selectionColor = NSColor.selectedTextBackgroundColor {
        didSet { if selectionColor != oldValue { needsDisplay = true } }
    }
    private let storage = NSTextStorage()
    private var measurement: (width: CGFloat, height: CGFloat)?

    init() {
        let layout = ProseLayoutManager()
        let container = NSTextContainer(containerSize: CGSize(width: 1, height: CGFloat.greatestFiniteMagnitude))
        layout.addTextContainer(container)
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        super.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        textContainerInset = .zero
        linkTextAttributes = [.cursor: NSCursor.pointingHand]
        selectedTextAttributes = [.backgroundColor: NSColor.clear]
    }

    required init?(coder: NSCoder) { nil }

    func update(_ text: NSAttributedString) {
        guard !storage.isEqual(to: text) else { return }
        let selection = selectedRange()
        let sameText = storage.string == text.string
        storage.setAttributedString(text)
        if sameText, NSMaxRange(selection) <= storage.length { setSelectedRange(selection) }
        else { setSelectedRange(NSRange(location: 0, length: 0)) }
        measurement = nil
        invalidateIntrinsicContentSize()
    }

    func fittingHeight(width: CGFloat) -> CGFloat {
        if let measurement, measurement.width == width { return measurement.height }
        guard let container = textContainer, let layout = layoutManager else { return 0 }
        container.containerSize = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let height = ceil(layout.usedRect(for: container).maxY)
        measurement = (width, height)
        return height
    }
}

private extension NSAttributedString.Key {
    static let markdownQuoteRules = Self("ApertureMarkdownQuoteRules")
    static let markdownDivider = Self("ApertureMarkdownDivider")
}

private final class ProseLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphs, at: origin)
        guard let textStorage else { return }
        let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        drawTightSelection(in: glyphs, at: origin, text: textStorage.string as NSString)
        NSColor(Appearance.line).setFill()
        textStorage.enumerateAttribute(.markdownQuoteRules, in: characters) { value, range, _ in
            guard let positions = value as? [CGFloat] else { return }
            let range = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            enumerateLineFragments(forGlyphRange: range) { rect, _, _, _, _ in
                for x in positions {
                    NSBezierPath(rect: CGRect(x: origin.x + x, y: origin.y + rect.minY,
                                              width: 3, height: rect.height)).fill()
                }
            }
        }
        textStorage.enumerateAttribute(.markdownDivider, in: characters) { value, range, _ in
            guard let x = value as? CGFloat else { return }
            let range = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            enumerateLineFragments(forGlyphRange: range) { rect, _, container, _, _ in
                NSBezierPath(rect: CGRect(x: origin.x + x, y: origin.y + floor(rect.midY),
                                          width: max(0, container.size.width - x), height: 1)).fill()
            }
        }
    }

    private func drawTightSelection(in visible: NSRange, at origin: NSPoint, text: NSString) {
        guard let view = firstTextView as? SelectableProseTextView,
              view.window?.firstResponder === view, view.selectedRange().length > 0,
              let container = view.textContainer else { return }
        view.selectionColor.setFill()
        for value in view.selectedRanges {
            let selected = value.rangeValue
            guard selected.length > 0 else { continue }
            let glyphs = glyphRange(forCharacterRange: selected, actualCharacterRange: nil)
            let drawn = NSIntersectionRange(visible, glyphs)
            guard drawn.length > 0 else { continue }
            enumerateLineFragments(forGlyphRange: drawn) { _, _, _, line, _ in
                let glyphs = NSIntersectionRange(line, drawn)
                var characters = NSIntersectionRange(selected, self.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
                while characters.length > 0, let scalar = Unicode.Scalar(text.character(at: NSMaxRange(characters) - 1)),
                      CharacterSet.whitespacesAndNewlines.contains(scalar) {
                    characters.length -= 1
                }
                guard characters.length > 0 else { return }
                let trimmed = self.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
                self.enumerateEnclosingRects(forGlyphRange: trimmed,
                                             withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                             in: container) { rect, _ in
                    // The selection rect includes more space below the ink than above it.
                    let scale = view.window?.backingScaleFactor ?? 1
                    let opticalOffset = (rect.height * 0.105 * scale).rounded() / scale
                    NSBezierPath(rect: rect.offsetBy(dx: origin.x, dy: origin.y - opticalOffset)).fill()
                }
            }
        }
    }
}
