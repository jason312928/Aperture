import AppKit
import SwiftMath
import SwiftUI

struct MarkdownView: View {
    let id: String
    let content: String
    var streaming = false

    @State private var document: MarkdownDocument?

    var body: some View {
        Group {
            if let document {
                MarkdownBlocks(blocks: document.blocks, streaming: streaming)
            } else if streaming {
                RoundedRectangle(cornerRadius: 8).fill(Appearance.raised).frame(width: 64, height: 12)
                    .padding(.vertical, 6).accessibilityHidden(true)
            } else {
                Text(content).lineSpacing(6).textSelection(.enabled)
            }
        }
        .task(id: RenderRequest(content: content, streaming: streaming)) {
            let rendered = await MarkdownCache.shared.document(id: id, content: content, streaming: streaming)
            if !Task.isCancelled { document = rendered }
        }
    }

    private struct RenderRequest: Equatable { let content: String; let streaming: Bool }
}

private struct MarkdownBlocks: View {
    let blocks: [MarkdownDocument.Block]
    let streaming: Bool
    var tight = false

    var body: some View {
        VStack(alignment: .leading, spacing: tight ? 2 : 12) {
            ForEach(blocks.indices, id: \.self) { index in
                MarkdownBlock(block: blocks[index], streaming: streaming)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MarkdownBlock: View {
    let block: MarkdownDocument.Block
    let streaming: Bool

    var body: some View {
        switch block {
        case .paragraph(let spans):
            MarkdownText(spans: spans, streaming: streaming)
        case .heading(let level, let spans):
            MarkdownText(spans: spans, size: headingSize(level), bold: true, streaming: streaming)
                .padding(.top, 3).accessibilityAddTraits(.isHeader)
        case .quote(let blocks):
            MarkdownBlocks(blocks: blocks, streaming: streaming)
                .foregroundStyle(Appearance.muted)
                .padding(.leading, 15)
                .overlay(alignment: .leading) { Rectangle().fill(Appearance.line).frame(width: 3) }
        case .list(let start, let items):
            VStack(alignment: .leading, spacing: 3) {
                ForEach(items.indices, id: \.self) { index in
                    let item = items[index]
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let checked = item.checked {
                            Image(systemName: checked ? "checkmark.square" : "square")
                                .font(.system(size: 12)).foregroundStyle(Appearance.muted)
                                .frame(width: 16, alignment: .trailing)
                        } else {
                            Text(start.map { "\($0 + index)." } ?? "•")
                                .font(.system(size: 15))
                                .frame(minWidth: 15, alignment: .trailing)
                        }
                        MarkdownBlocks(blocks: item.blocks, streaming: streaming, tight: true)
                    }
                }
            }
        case .code(let content):
            ScrollView(.horizontal) {
                Text(content).font(.system(size: 13, design: .monospaced)).lineSpacing(5)
                    .fixedSize(horizontal: true, vertical: true).textSelection(.enabled)
                    .padding(12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Appearance.raised, in: RoundedRectangle(cornerRadius: 8))
        case .table(let columns, let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(rows.indices, id: \.self) { row in
                        GridRow {
                            ForEach(rows[row].indices, id: \.self) { column in
                                let alignment = columns.indices.contains(column) ? columns[column] : .leading
                                MarkdownText(spans: rows[row][column], bold: row == 0, streaming: streaming)
                                    .fixedSize(horizontal: true, vertical: true)
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: cellAlignment(alignment))
                                    .overlay { Rectangle().strokeBorder(Appearance.line, lineWidth: 0.5) }
                            }
                        }
                    }
                }
                .fixedSize(horizontal: true, vertical: true)
            }
        case .math(let latex):
            DisplayMath(latex: latex, streaming: streaming)
        case .divider:
            Rectangle().fill(Appearance.line).frame(height: 1).padding(.vertical, 3)
        }
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: 22.5
        case 2: 19.5
        case 3: 17.25
        default: 15
        }
    }

    private func cellAlignment(_ alignment: MarkdownDocument.Alignment) -> Alignment {
        switch alignment {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

private struct MarkdownText: View {
    let spans: [MarkdownDocument.Span]
    var size: CGFloat = 15
    var bold = false
    let streaming: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        spans.reduce(Text("")) { result, span in
            Text("\(result)\(makeText(span))")
        }
        .lineSpacing(6)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func makeText(_ span: MarkdownDocument.Span) -> Text {
        if span.math != nil {
            if let formula = NativeMathCache.shared.formula(span.value, size: size * 1.1, display: false, dark: colorScheme == .dark) {
                return Text(Image(nsImage: formula.image)).baselineOffset(-formula.descent)
            }
            return Text(span.value)
                .font(.system(size: size * 0.92, design: .monospaced))
                .foregroundColor(streaming ? Appearance.muted : Appearance.danger)
        }
        let code = span.styles.contains(.code)
        var attributed = AttributedString(span.value)
        attributed.font = .system(size: code ? size * 0.88 : size,
                                  weight: bold || span.styles.contains(.bold) ? .bold : .regular,
                                  design: code ? .monospaced : .default)
        if span.styles.contains(.italic) { attributed.inlinePresentationIntent = .emphasized }
        if span.styles.contains(.strike) { attributed.strikethroughStyle = .single }
        if code { attributed.backgroundColor = Appearance.raised }
        if let url = span.link.flatMap(URL.init(string:)) {
            attributed.link = url
            attributed.underlineStyle = .single
            attributed.foregroundColor = Appearance.ink
        }
        return Text(attributed)
    }
}

private struct DisplayMath: View {
    @Environment(\.colorScheme) private var colorScheme
    let latex: String
    let streaming: Bool

    var body: some View {
        let formula = NativeMathCache.shared.formula(latex, size: 16.5, display: true, dark: colorScheme == .dark)
        ViewThatFits(in: .horizontal) {
            expression(formula).fixedSize().frame(maxWidth: .infinity)
            ScrollView(.horizontal) { expression(formula).fixedSize() }
        }
        .padding(.vertical, 5)
    }

    @ViewBuilder private func expression(_ formula: NativeMathCache.Formula?) -> some View {
        if let formula {
            Image(nsImage: formula.image).accessibilityLabel(latex)
        } else {
            Text(latex).font(.system(size: 13, design: .monospaced))
                .foregroundStyle(streaming ? Appearance.muted : Appearance.danger)
                .textSelection(.enabled)
        }
    }
}

@MainActor
private final class NativeMathCache {
    static let shared = NativeMathCache()

    final class Formula {
        let image: NSImage
        let descent: CGFloat

        init(image: NSImage, descent: CGFloat) {
            self.image = image
            self.descent = descent
        }
    }

    private let cache = NSCache<NSString, Formula>()

    private init() { cache.countLimit = 256 }

    func formula(_ latex: String, size: CGFloat, display: Bool, dark: Bool) -> Formula? {
        let key = "\(dark):\(display):\(size):\(latex)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard latex.utf8.count <= 8_192 else { return nil }
        let color = Appearance.nativeInk(dark: dark)
        var renderer = MathImage(latex: latex, fontSize: size, textColor: color, labelMode: display ? .display : .text)
        let (_, image, metrics) = renderer.asImage()
        guard let image, image.size.width > 0, image.size.height > 0 else { return nil }
        let rendered = Formula(image: image, descent: metrics?.descent ?? 0)
        cache.setObject(rendered, forKey: key)
        return rendered
    }
}
