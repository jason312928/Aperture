import Foundation
import Markdown

struct MarkdownDocument: Equatable, Sendable {
    struct Span: Equatable, Sendable {
        enum Style: String, Equatable, Sendable { case bold, italic, strike, code }
        var value: String
        var styles: Set<Style> = []
        var link: String?
        var math: Bool?
    }

    struct Item: Equatable, Sendable {
        let checked: Bool?
        let blocks: [Block]
    }

    enum Alignment: Equatable, Sendable { case leading, center, trailing }

    indirect enum Block: Equatable, Sendable {
        case paragraph([Span])
        case heading(Int, [Span])
        case quote([Block])
        case list(Int?, [Item])
        case code(String)
        case table([Alignment], [[[Span]]])
        case math(String)
        case divider
    }

    let blocks: [Block]

    static func hasMath(_ content: String) -> Bool {
        guard content.contains("$") || content.contains("\\") else { return false }
        let range = NSRange(content.startIndex..., in: content)
        return tokens.matches(in: content, range: range).contains { $0.range(at: 3).location != NSNotFound }
    }

    static func parse(_ content: String) -> Self {
        let (source, formulas) = protectFormulas(content)
        let result = Parser(formulas: formulas).blocks(Document(parsing: source))
        return Self(blocks: result)
    }

    private struct Formula {
        let value: String
        let display: Bool
    }

    // Code spans and fenced code are consumed before looking for math delimiters.
    private static let tokens = try! NSRegularExpression(pattern:
        #"(?m)^[ ]{0,3}(\x60{3,}|~{3,})[^\n]*\n(?s:.*?)(?:^[ ]{0,3}\1[\x60~]*[ ]*(?:\n|$)|\z)|(\x60+)[^\n]*?\2|(?<!\\)(\$\$([\s\S]+?)\$\$|\\\[([\s\S]+?)\\\]|\\\(([^\n]+?)\\\)|\$(?!\$)((?:\\\$|[^\n$])+?)(?<!\\)\$)"#)
    private static let placeholder = try! NSRegularExpression(pattern: "\u{E000}([0-9]+)\u{E001}")

    private static func protectFormulas(_ content: String) -> (String, [Formula]) {
        guard content.contains("$") || content.contains("\\") else { return (content, []) }
        let source = content as NSString
        let range = NSRange(location: 0, length: source.length)
        var formulas: [Formula] = []
        var output = ""
        var offset = 0
        tokens.enumerateMatches(in: content, range: range) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let match, match.range(at: 3).location != NSNotFound,
                  let group = (4...7).first(where: { match.range(at: $0).location != NSNotFound }) else { return }
            let text = source.substring(with: match.range(at: group)).trimmed
            guard !text.isEmpty else { return }
            output += source.substring(with: NSRange(location: offset, length: match.range.location - offset))
            let display = group == 5 || (group == 4 && source.substring(with: match.range).contains("\n"))
            output += "\u{E000}\(formulas.count)\u{E001}"
            formulas.append(Formula(value: text, display: display))
            offset = NSMaxRange(match.range)
        }
        if formulas.isEmpty { return (content, []) }
        output += source.substring(from: offset)
        return (output, formulas)
    }

    private struct Parser {
        let formulas: [Formula]

        func blocks(_ root: any Markup) -> [Block] {
            root.children.flatMap(block)
        }

        private func block(_ element: any Markup) -> [Block] {
            if Task.isCancelled { return [] }
            switch element {
            case let paragraph as Paragraph:
                var result: [Block] = []
                var line: [Span] = []
                for span in spans(paragraph) {
                    if span.math == true {
                        if !line.isEmpty { result.append(.paragraph(line)); line = [] }
                        result.append(.math(span.value))
                    } else {
                        line.append(span)
                    }
                }
                if !line.isEmpty { result.append(.paragraph(line)) }
                return result
            case let heading as Heading:
                return [.heading(heading.level, spans(heading))]
            case let quote as BlockQuote:
                return [.quote(blocks(quote))]
            case let list as OrderedList:
                return [.list(Int(list.startIndex), items(list))]
            case let list as UnorderedList:
                return [.list(nil, items(list))]
            case let code as CodeBlock:
                let value = code.code
                return [.code(value.last == "\n" ? String(value.dropLast()) : value)]
            case let table as Table:
                let alignment: [Alignment] = table.columnAlignments.map {
                    switch $0 {
                    case .center: .center
                    case .right: .trailing
                    default: .leading
                    }
                }
                func row(_ value: any Markup) -> [[Span]] { value.children.map { spans($0) } }
                return [.table(alignment, [row(table.head)] + table.body.children.map(row))]
            case is ThematicBreak: return [.divider]
            case is HTMLBlock: return []
            default: return blocks(element)
            }
        }

        private func items(_ root: any Markup) -> [Item] {
            root.children.compactMap { child in
                guard let item = child as? ListItem else { return nil }
                let checked = item.checkbox.map { $0 == .checked }
                return Item(checked: checked, blocks: blocks(item))
            }
        }

        private func spans(_ root: any Markup, styles: Set<Span.Style> = [], link: String? = nil) -> [Span] {
            root.children.flatMap { child -> [Span] in
                switch child {
                case let text as Markdown.Text: return plain(text.string, styles: styles, link: link)
                case let code as InlineCode: return [Span(value: code.code, styles: styles.union([.code]), link: link)]
                case is Strong: return spans(child, styles: styles.union([.bold]), link: link)
                case is Emphasis: return spans(child, styles: styles.union([.italic]), link: link)
                case is Strikethrough: return spans(child, styles: styles.union([.strike]), link: link)
                case let anchor as Markdown.Link:
                    return spans(anchor, styles: styles, link: anchor.destination.flatMap(safeLink))
                case let image as Markdown.Image:
                    let alt = image.plainText
                    return alt.isEmpty ? [] : [Span(value: "[\(alt)]", styles: styles, link: link)]
                case is SoftBreak: return [Span(value: " ", styles: styles, link: link)]
                case is LineBreak: return [Span(value: "\n", styles: styles, link: link)]
                case is InlineHTML: return []
                default: return spans(child, styles: styles, link: link)
                }
            }
        }

        private func plain(_ text: String, styles: Set<Span.Style>, link: String?) -> [Span] {
            guard !formulas.isEmpty, text.contains("\u{E000}") else {
                return [Span(value: text, styles: styles, link: link)]
            }
            let source = text as NSString
            var index = 0
            var runs: [Span] = []
            for match in placeholder.matches(in: text, range: NSRange(location: 0, length: source.length)) {
                guard let id = Int(source.substring(with: match.range(at: 1))), formulas.indices.contains(id) else { continue }
                if index < match.range.location {
                    runs.append(Span(value: source.substring(with: NSRange(location: index, length: match.range.location - index)),
                                     styles: styles, link: link))
                }
                let formula = formulas[id]
                runs.append(Span(value: formula.value, styles: styles, link: link, math: formula.display))
                index = NSMaxRange(match.range)
            }
            if index < source.length { runs.append(Span(value: source.substring(from: index), styles: styles, link: link)) }
            return runs
        }

        private func safeLink(_ destination: String) -> String? {
            guard let url = URL(string: destination), let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme) else { return nil }
            return destination
        }
    }
}

actor MarkdownCache {
    static let shared = MarkdownCache()
    private struct Entry {
        let content: String
        let document: MarkdownDocument
        let cost: Int
    }

    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private var cost = 0

    func document(id: String, content: String, streaming: Bool) -> MarkdownDocument {
        if let existing = entries[id], existing.content == content { return existing.document }
        let parsed = MarkdownDocument.parse(content)
        if !streaming && !Task.isCancelled {
            if let old = entries[id] { cost -= old.cost }
            let bytes = content.utf8.count
            entries[id] = Entry(content: content, document: parsed, cost: bytes)
            cost += bytes
            order.removeAll { $0 == id }
            order.append(id)
            while (order.count > 192 || cost > 4 * 1024 * 1024), let oldest = order.first {
                if let removed = entries.removeValue(forKey: oldest) { cost -= removed.cost }
                order.removeFirst()
            }
        }
        return parsed
    }
}
