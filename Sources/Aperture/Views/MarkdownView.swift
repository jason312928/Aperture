import AppKit
import SwiftUI

struct MarkdownView: View, Equatable {
    @Environment(\.aperturePrivate) private var isPrivate
    let id: String
    let content: String
    var live: LiveReply?
    var sources: [WebSource] = []

    @State private var rendered: (request: RenderRequest, layout: MarkdownLayout)?

    private struct RenderRequest: Equatable {
        let id: String
        let savedContent: String?
        let sources: [WebSource]
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.live === rhs.live && lhs.content == rhs.content && lhs.sources == rhs.sources
    }

    var body: some View {
        let request = RenderRequest(id: id, savedContent: live == nil ? content : nil, sources: live == nil ? sources : [])
        VStack(alignment: .leading, spacing: 0) {
            if let layout = layout(for: request) {
                if live == nil, !layout.readingSections.isEmpty {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(layout.readingSections.indices, id: \.self) { index in
                            switch layout.readingSections[index] {
                            case .prose(let blocks):
                                MarkdownProse(messageID: id, blocks: blocks)
                            case .block(let block):
                                MarkdownBlock(block: block, streaming: false).equatable()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(layout.groups.indices, id: \.self) { index in
                            MarkdownBlocks(blocks: layout.groups[index], streaming: live != nil)
                                .equatable()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text(live?.content ?? content).lineSpacing(6).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: request) {
            if let live {
                await renderStream(live, request: request)
            } else if let layout = await MarkdownCache.shared.layout(id: id, content: content, sources: sources, cache: !isPrivate),
                      !Task.isCancelled {
                rendered = (request, layout)
            }
        }
    }

    private func layout(for request: RenderRequest) -> MarkdownLayout? {
        if let rendered, rendered.request == request { return rendered.layout }
        if !isPrivate, let content = request.savedContent,
           let cached = MarkdownCache.shared.cachedLayout(id: request.id, content: content, sources: request.sources) { return cached }
        if let rendered, rendered.request.id == request.id, rendered.request.savedContent == nil { return rendered.layout }
        return nil
    }

    private func renderStream(_ live: LiveReply, request: RenderRequest) async {
        let parser = MarkdownPreviewParser()
        for await content in live.textUpdates() {
            guard let layout = await parser.preview(content), !Task.isCancelled else { return }
            rendered = (request, layout)
        }
    }
}

private struct MarkdownBlocks: View, Equatable {
    let blocks: [MarkdownDocument.Block]
    let streaming: Bool
    var tight = false

    var body: some View {
        VStack(alignment: .leading, spacing: tight ? 2 : 12) {
            ForEach(blocks.indices, id: \.self) { index in
                MarkdownBlock(block: blocks[index], streaming: streaming)
                    .equatable()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MarkdownBlock: View, Equatable {
    @AperturePalette private var palette
    let block: MarkdownDocument.Block
    let streaming: Bool

    var body: some View {
        switch block {
        case .paragraph(let spans):
            MarkdownText(spans: spans, streaming: streaming)
        case .heading(let level, let spans):
            MarkdownText(spans: spans, size: markdownHeadingSize(level), bold: true, streaming: streaming)
                .padding(.top, 3).accessibilityAddTraits(.isHeader)
        case .quote(let blocks):
            MarkdownBlocks(blocks: blocks, streaming: streaming)
                .foregroundStyle(palette.muted)
                .padding(.leading, 15)
                .overlay(alignment: .leading) { Rectangle().fill(Appearance.line).frame(width: 3) }
        case .list(let start, let items):
            VStack(alignment: .leading, spacing: 3) {
                ForEach(items.indices, id: \.self) { index in
                    let item = items[index]
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let checked = item.checked {
                            Image(systemName: checked ? "checkmark.square" : "square")
                                .font(.system(size: 12)).foregroundStyle(palette.muted)
                                .frame(width: 16, alignment: .trailing)
                        } else {
                            Text(start.map { "\($0 + index)." } ?? "•")
                                .apertureFont(15)
                                .frame(minWidth: 15, alignment: .trailing)
                        }
                        MarkdownBlocks(blocks: item.blocks, streaming: streaming, tight: true)
                    }
                }
            }
        case .code(let content):
            MarkdownCode(content: content)
        case .table(let columns, let rows):
            MarkdownTable(columns: columns, rows: rows, streaming: streaming)
        case .math(let latex):
            DisplayMath(latex: latex, streaming: streaming)
        case .divider:
            Rectangle().fill(Appearance.line).frame(height: 1).padding(.vertical, 3)
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.block == rhs.block && lhs.streaming == rhs.streaming
    }

}

private struct MarkdownCode: View {
    @Environment(\.apertureSearchHighlight) private var highlight
    @Environment(\.apertureLanguage) private var language
    let content: String

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            ScrollView(.horizontal) {
                let text = highlight.isEmpty ? Text(verbatim: content) : Text(markedText(content, query: highlight))
                text.apertureFont(13, design: .monospaced).lineSpacing(5)
                    .fixedSize(horizontal: true, vertical: true).textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 10)
            }
            MessageCopyButton(content: content, title: language.text("复制代码", "Copy code", "コードをコピー"),
                              size: 28, iconSize: 15)
                .padding(.top, 5).padding(.trailing, 7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Appearance.raised, in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct MarkdownTable: View {
    @AperturePalette private var palette
    let columns: [MarkdownDocument.Alignment]
    let rows: [[[MarkdownDocument.Span]]]
    let streaming: Bool

    @State private var measured: Measurements?
    @State private var didMeasure = false
    @State private var viewportRows: Range<Int>?

    private struct Request: Equatable {
        let rows: [[[MarkdownDocument.Span]]]
        let columns: Int
        let font: InterfaceFont
        let size: CGFloat
    }

    private struct Measurements {
        let request: Request
        var widths: [CGFloat]
        var rowHeight: CGFloat
        var cellWidths: [String: CGFloat]

        init?(_ request: Request, previous: Self?) {
            // A fixed row height is safe for single-line plain cells. Rich cells
            // continue through SwiftUI's intrinsic grid measurement.
            guard request.rows.count >= 48, request.columns > 0 else { return nil }
            self.request = request
            let font = request.font.nativeFont(size: request.size)
            let bold = request.font.nativeFont(size: request.size, weight: .bold)
            rowHeight = ceil(max(font.ascender - font.descender + font.leading, request.size * 1.42)) + 8
            widths = Array(repeating: 16, count: request.columns)
            if let previous, previous.request.font == request.font, previous.request.size == request.size {
                cellWidths = previous.cellWidths
            } else {
                cellWidths = [:]
            }
            for (index, row) in request.rows.enumerated() {
                guard row.count == request.columns else { return nil }
                for (column, spans) in row.enumerated() {
                    guard let span = spans.first else { continue }
                    guard spans.count == 1, span.styles.isEmpty, span.link == nil, span.math == nil,
                          !span.value.contains(where: \.isNewline) else { return nil }
                    let width: CGFloat
                    if index == 0 {
                        width = (span.value as NSString).size(withAttributes: [.font: bold]).width
                    } else if let cached = cellWidths[span.value] {
                        width = cached
                    } else {
                        width = (span.value as NSString).size(withAttributes: [.font: font]).width
                        cellWidths[span.value] = width
                    }
                    widths[column] = max(widths[column], ceil(width) + 18)
                }
            }
        }
    }

    var body: some View {
        let request = Request(rows: rows, columns: columns.count, font: palette.style.font,
                              size: 15 * palette.style.textSize.scale)
        ScrollView(.horizontal) {
            if let measurement = measured ?? (didMeasure ? nil : Measurements(request, previous: nil)) {
                visibleRows(measurement)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(rows.indices, id: \.self) { row in
                        GridRow {
                            ForEach(rows[row].indices, id: \.self) { column in
                                cell(rows[row][column], row: row)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: cellAlignment(column))
                                    .overlay { border }
                            }
                        }
                    }
                }
                .fixedSize(horizontal: true, vertical: true)
            }
        }
        .onChange(of: request, initial: true) { _, next in
            measured = Measurements(next, previous: measured)
            didMeasure = true
        }
    }

    private func visibleRows(_ measurement: Measurements) -> some View {
        let data = measurement.request.rows
        let height = measurement.rowHeight
        let last = data.count
        let lower = min(last, viewportRows?.lowerBound ?? 0)
        let upper = min(last, viewportRows?.upperBound ?? 40)
        return VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: CGFloat(lower) * height).accessibilityHidden(true)
            ForEach(lower..<upper, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(data[row].indices, id: \.self) { column in
                        cell(data[row][column], row: row)
                            .frame(width: measurement.widths[column], height: height, alignment: cellAlignment(column))
                            .overlay { border }
                    }
                }
            }
            Color.clear.frame(height: CGFloat(last - upper) * height).accessibilityHidden(true)
        }
        .frame(width: measurement.widths.reduce(0, +), height: CGFloat(last) * height, alignment: .topLeading)
        .onGeometryChange(for: Range<Int>?.self) { proxy in
            guard let bounds = proxy.bounds(of: .scrollView(axis: .vertical)) else { return nil }
            let lower = max(0, Int(floor(bounds.minY / height)) - 10)
            let upper = max(lower, Int(ceil(bounds.maxY / height)) + 10)
            return lower..<upper
        } action: { range in
            viewportRows = range
        }
    }

    private func cell(_ spans: [MarkdownDocument.Span], row: Int) -> some View {
        MarkdownText(spans: spans, bold: row == 0, streaming: streaming)
            .equatable()
            .fixedSize(horizontal: true, vertical: true)
            .padding(.horizontal, 8).padding(.vertical, 4)
    }

    private var border: some View { Rectangle().strokeBorder(Appearance.line, lineWidth: 0.5) }

    private func cellAlignment(_ column: Int) -> Alignment {
        let alignment = columns.indices.contains(column) ? columns[column] : .leading
        return switch alignment {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

private struct MarkdownText: View, Equatable {
    @Environment(\.apertureSearchHighlight) private var highlight
    @Environment(\.apertureMathCache) private var mathCache
    @Environment(\.apertureReplyForeground) private var replyForeground
    @AperturePalette private var palette
    let spans: [MarkdownDocument.Span]
    var size: CGFloat = 15
    var bold = false
    let streaming: Bool
    @State private var rendered: [NativeMathCache.Request: NativeMathCache.Formula] = [:]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.spans == rhs.spans && lhs.size == rhs.size && lhs.bold == rhs.bold && lhs.streaming == rhs.streaming
    }

    @ViewBuilder var body: some View {
        let requests = spans.compactMap { $0.math == nil ? nil : formulaRequest($0.value) }
        if requests.isEmpty {
            selectableText
        } else {
            selectableText.task(id: requests) {
                let result = await mathCache.prepare(requests)
                if !Task.isCancelled { rendered = result }
            }
        }
    }

    private var selectableText: some View {
        formattedText
            .lineSpacing(6)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var formattedText: Text {
        if spans.count == 1, let span = spans.first, span.math == nil, span.link == nil,
           span.styles.isEmpty, highlight.isEmpty {
            return Text(verbatim: span.value).font(palette.style.typography(size, weight: bold ? .bold : .regular))
        }
        var run = AttributedString()
        var result: Text?
        for span in spans {
            guard span.math != nil else {
                run += attributed(span)
                continue
            }
            if !run.characters.isEmpty {
                result = joined(result, Text(run))
                run = AttributedString()
            }
            result = joined(result, mathText(span.value))
        }
        return run.characters.isEmpty ? result ?? Text("") : joined(result, Text(run))
    }

    private func joined(_ previous: Text?, _ next: Text) -> Text {
        guard let previous else { return next }
        return Text("\(previous)\(next)")
    }

    private var formulaColor: UInt32 { replyForeground ? palette.style.foregroundHex(dark: palette.dark) : Appearance.inkValue(dark: palette.dark) }

    private func formulaRequest(_ latex: String) -> NativeMathCache.Request {
        .init(latex: latex, size: size * 1.1 * palette.style.textSize.scale, display: false, color: formulaColor)
    }

    private func mathText(_ latex: String) -> Text {
        let request = formulaRequest(latex)
        if let formula = rendered[request] ?? mathCache.cached(request) {
            return Text(Image(nsImage: formula.image)).baselineOffset(-formula.descent)
        }
        return Text(latex)
            .font(palette.style.typography(size * 0.92, design: .monospaced))
            .foregroundColor(streaming ? palette.muted : Appearance.danger)
    }

    private func attributed(_ span: MarkdownDocument.Span) -> AttributedString {
        let code = span.styles.contains(.code)
        var attributed = markedText(span.value, query: highlight)
        attributed.font = palette.style.typography(code ? size * 0.88 : size,
                                  weight: bold || span.styles.contains(.bold) ? .bold : .regular,
                                  design: code ? .monospaced : .default)
        if span.styles.contains(.italic) { attributed.inlinePresentationIntent = .emphasized }
        if span.styles.contains(.strike) { attributed.strikethroughStyle = .single }
        if code && highlight.isEmpty { attributed.backgroundColor = Appearance.raised }
        if let url = span.link.flatMap(URL.init(string:)) {
            attributed.link = url
            attributed.underlineStyle = .single
            attributed.foregroundColor = palette.tint
        }
        return attributed
    }
}

private struct DisplayMath: View {
    @Environment(\.apertureMathCache) private var mathCache
    @Environment(\.apertureReplyForeground) private var replyForeground
    @AperturePalette private var palette
    let latex: String
    let streaming: Bool
    private var formulaColor: UInt32 { replyForeground ? palette.style.foregroundHex(dark: palette.dark) : Appearance.inkValue(dark: palette.dark) }

    @State private var rendered: (NativeMathCache.Request, NativeMathCache.Formula)?

    var body: some View {
        let request = NativeMathCache.Request(latex: latex, size: 16.5 * palette.style.textSize.scale,
                                              display: true, color: formulaColor)
        let formula = rendered?.0 == request ? rendered?.1 : mathCache.cached(request)
        ViewThatFits(in: .horizontal) {
            expression(formula).fixedSize().frame(maxWidth: .infinity)
            ScrollView(.horizontal) { expression(formula).fixedSize() }
        }
        .padding(.vertical, 5)
        .task(id: request) {
            let result = await mathCache.prepare([request])
            if !Task.isCancelled { rendered = result[request].map { (request, $0) } }
        }
    }

    @ViewBuilder private func expression(_ formula: NativeMathCache.Formula?) -> some View {
        if let formula {
            Image(nsImage: formula.image).accessibilityLabel(latex)
        } else {
            Text(latex).apertureFont(13, design: .monospaced)
                .foregroundStyle(streaming ? palette.muted : Appearance.danger)
                .textSelection(.enabled)
        }
    }
}
