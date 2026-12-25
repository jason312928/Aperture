import Foundation
import Markdown
import Synchronization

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

        var canJoinTextSelection: Bool {
            switch self {
            case .paragraph, .heading, .divider:
                true
            case .quote(let blocks):
                blocks.allSatisfy(\.canJoinTextSelection)
            case .list(_, let items):
                items.allSatisfy { $0.blocks.allSatisfy(\.canJoinTextSelection) }
            case .table(let columns, let rows):
                // Larger tables keep the viewport-based renderer.
                !columns.isEmpty && columns.count <= 8 && rows.count < 48
            case .code, .math:
                false
            }
        }
    }

    let blocks: [Block]

    struct PreviewPrefix: Sendable {
        let blocks: [Block]
        let bytes: Int
        fileprivate var fence: OpenFence? = nil
        fileprivate var table: OpenTable? = nil
    }

    fileprivate struct OpenFence: Sendable {
        let marker: UInt8
        let length: Int
        let body: Int
        var scanned: Int
        var indent = 0
        var markers = 0
        var padding = false
        var possibleClose = true

        init?(_ tail: Substring) {
            let bytes = tail.utf8
            guard let marker = bytes.first, marker == 96 || marker == 126,
                  let newline = bytes.firstIndex(of: 10) else { return nil }
            let offset = bytes[..<newline].prefix { $0 == marker }.count
            guard offset >= 3 else { return nil }
            let info = bytes[bytes.index(bytes.startIndex, offsetBy: offset)..<newline]
            guard !info.contains(13), !info.contains(0), marker != 96 || !info.contains(96) else { return nil }
            self.marker = marker
            length = offset
            body = bytes.distance(from: bytes.startIndex, to: bytes.index(after: newline))
            scanned = body
        }

        mutating func advance(in tail: Substring) -> Bool {
            let bytes = tail.utf8
            for byte in bytes.dropFirst(scanned) {
                if byte == 0 || byte == 13 { return false }
                if byte == 10 {
                    if possibleClose && markers >= length { return false }
                    indent = 0
                    markers = 0
                    padding = false
                    possibleClose = true
                } else if possibleClose {
                    if byte == marker && !padding {
                        markers += 1
                    } else if byte == 32 && markers == 0 && indent < 3 {
                        indent += 1
                    } else if (byte == 32 || byte == 9) && markers >= length {
                        padding = true
                    } else {
                        possibleClose = false
                    }
                }
            }
            scanned = bytes.count
            return !possibleClose || markers < length
        }

        func block(in tail: Substring) -> Block {
            let bytes = tail.utf8
            let end = bytes.last == 10 && bytes.count > body ? bytes.index(before: bytes.endIndex) : bytes.endIndex
            return .code(String(decoding: bytes[bytes.index(bytes.startIndex, offsetBy: body)..<end], as: UTF8.self))
        }
    }

    fileprivate struct OpenTable: Sendable {
        let leadingBlocks: [Block]
        let alignment: [Alignment]
        var rows: [[[Span]]]
        var scanned: Int
        let sampleHeader: String

        init(leadingBlocks: [Block], alignment: [Alignment], rows: [[[Span]]], scanned: Int) {
            self.leadingBlocks = leadingBlocks
            self.alignment = alignment
            self.rows = rows
            self.scanned = scanned
            sampleHeader = String(repeating: "| h ", count: alignment.count) + "|\n" +
                String(repeating: "| --- ", count: alignment.count) + "|\n"
        }

        mutating func preview(in tail: Substring) -> [Block]? {
            let bytes = tail.utf8
            let appended = bytes.dropFirst(scanned)
            var partial: [[Span]]?
            var start = appended.startIndex
            while start < appended.endIndex {
                let newline = appended[start...].firstIndex(of: 10)
                let end = newline ?? appended.endIndex
                let line = appended[start..<end]
                if let newline {
                    guard let row = plainRow(line) else { return nil }
                    rows.append(row)
                    start = appended.index(after: newline)
                } else {
                    guard let row = plainRow(line) ?? incompleteRow(line) else { return nil }
                    partial = row
                    break
                }
            }
            scanned = bytes.distance(from: bytes.startIndex, to: start)
            return leadingBlocks + [.table(alignment, partial.map { rows + [$0] } ?? rows)]
        }

        private func plainRow(_ line: Substring.UTF8View) -> [[Span]]? {
            // Only consume pipe-led rows whose cells need no Markdown interpretation.
            // The general parser owns incomplete and structurally ambiguous lines.
            guard line.first == 124 else { return nil }
            let body = line.dropFirst()
            let cells = (body.last == 124 ? body.dropLast() : body)
                .split(separator: 124, omittingEmptySubsequences: false)
            guard cells.count == alignment.count else { return nil }
            var row: [[Span]] = []
            for cell in cells {
                let value = cell.drop(while: { $0 == 32 }).reversed().drop(while: { $0 == 32 }).reversed()
                guard value.allSatisfy({ byte in
                    switch byte {
                    case 32, 44, 48...57, 65...90, 97...122, 128...255: true
                    default: false
                    }
                }) else { return nil }
                row.append(value.isEmpty ? [] : [Span(value: String(decoding: value, as: UTF8.self))])
            }
            return row
        }

        private func incompleteRow(_ line: Substring.UTF8View) -> [[Span]]? {
            guard line.first == 124,
                  !line.contains(where: { $0 == 0 || $0 == 13 || $0 == 36 || $0 == 91 || $0 == 92 }) else { return nil }
            let document = MarkdownDocument.parse(sampleHeader + String(decoding: line, as: UTF8.self))
            guard document.blocks.count == 1, case .table(_, let rows) = document.blocks[0], rows.count == 2 else { return nil }
            return rows.last
        }
    }

    static func hasMath(_ content: String) -> Bool {
        guard content.contains("$") || content.contains("\\") else { return false }
        let range = NSRange(content.startIndex..., in: content)
        return tokens.matches(in: content, range: range).contains { $0.range(at: 4).location != NSNotFound }
    }

    static func parse(_ content: String) -> Self {
        let (source, formulas, _) = protectFormulas(content)
        let result = Parser(formulas: formulas).blocks(Document(parsing: source))
        return Self(blocks: result)
    }

    static func preview(_ content: String, after prefix: PreviewPrefix?) -> (Self, PreviewPrefix?) {
        let prefixBytes = prefix?.bytes ?? 0
        let tailStart = content.utf8.index(content.utf8.startIndex, offsetBy: prefixBytes)
        let tail = content[tailStart...]
        let settled = prefix?.blocks ?? []
        var stable = PreviewPrefix(blocks: settled, bytes: prefixBytes)
        if var table = prefix?.table, let blocks = table.preview(in: tail) {
            stable.table = table
            return (Self(blocks: settled + blocks), stable)
        }
        if var fence = prefix?.fence ?? OpenFence(tail), fence.advance(in: tail) {
            var next = stable
            next.fence = fence
            return (Self(blocks: settled + [fence.block(in: tail)]), next)
        }
        if isPlainParagraph(tail) {
            return (Self(blocks: settled + [.paragraph([Span(value: String(tail))])]), prefix)
        }
        let (source, formulas, substitutions) = protectFormulas(String(tail))
        let children = Array(Document(parsing: source).children)
        let parser = Parser(formulas: formulas)
        let split = previewBoundary(in: source, children: children)
        let child = split?.child ?? 0
        if let split {
            let adjustment = substitutions.prefix { $0.end <= split.bytes }.reduce(0) { $0 + $1.delta }
            stable = PreviewPrefix(blocks: settled + children[..<child].flatMap(parser.block),
                                   bytes: prefixBytes + split.bytes + adjustment)
        }
        let remainder = children[child...].flatMap(parser.block)
        if substitutions.isEmpty, source.utf8.last == 10, let table = children.last as? Table,
           let end = table.range?.upperBound.line,
           case .table(let alignment, let rows) = remainder.last,
           !source.utf8.contains(where: { $0 == 0 || $0 == 13 || $0 == 36 || $0 == 91 || $0 == 92 }),
           source.utf8.reduce(0, { $0 + ($1 == 10 ? 1 : 0) }) == end {
            stable.table = OpenTable(leadingBlocks: Array(remainder.dropLast()), alignment: alignment,
                                     rows: rows, scanned: content.utf8.count - stable.bytes)
        }
        if stable.table == nil, stable.bytes == prefixBytes, let table = prefix?.table,
           !tail.utf8.dropFirst(table.scanned).contains(10) {
            // An unfinished row can require the general parser while it is being typed.
            // Try the saved rows again on the next frame.
            stable.table = table
        }
        let next = stable.bytes == 0 && stable.table == nil ? nil : stable
        return (Self(blocks: stable.blocks + remainder), next)
    }

    private static func isPlainParagraph(_ text: Substring) -> Bool {
        // A single line with no Markdown punctuation, escapes or autolinks can be rendered directly.
        let bytes = text.utf8
        guard let first = bytes.first, first != 32, bytes.last != 32, !text.hasPrefix("\u{FEFF}") else { return false }
        return bytes.allSatisfy {
            switch $0 {
            case 32, 33, 34, 39, 44, 58, 59, 63, 48...57, 65...90, 97...122, 128...255: return true
            default: return false
            }
        }
    }

    private static func previewBoundary(in source: String, children: [any Markup]) -> (child: Int, bytes: Int)? {
        // Track the last eligible block boundary while walking the source once.
        // A reference label or unfinished math delimiter makes all later cuts unsafe.
        let bytes = source.utf8
        var cursor = bytes.startIndex
        var line = 1
        var offset = 0
        var best: (child: Int, bytes: Int)?
        for index in children.indices.dropFirst() {
            let previous = children[index - 1]
            guard previous is Paragraph || previous is Heading || previous is ThematicBreak || previous is CodeBlock,
                  let end = previous.range?.upperBound.line,
                  let target = children[index].range?.lowerBound.line, target > end + 1 else { continue }
            while line < target, cursor < bytes.endIndex {
                let byte = bytes[cursor]
                if byte == 13 || byte == 36 || byte == 92 { return best }
                if byte == 91 && !isClosedInlineLink(bytes[cursor...]) { return best }
                if byte == 10 { line += 1 }
                offset += 1
                bytes.formIndex(after: &cursor)
            }
            guard line == target else { return best }
            if !bytes[cursor...].starts(with: [0xEF, 0xBB, 0xBF]) { best = (index, offset) }
        }
        return best
    }

    private static func isClosedInlineLink(_ source: String.UTF8View.SubSequence) -> Bool {
        // Only allow simple, explicitly closed inline links. A reference or
        // footnote, nested label, title or ambiguous destination takes the full path.
        let label = source.dropFirst().prefix { byte in
            switch byte {
            case 32, 45, 48...57, 65...90, 97...122, 128...255: true
            default: false
            }
        }
        let rest = source[label.endIndex...]
        guard !label.isEmpty, rest.starts(with: [93, 40]) else { return false }
        let destination = rest.dropFirst(2)
        guard destination.starts(with: "https://".utf8) || destination.starts(with: "http://".utf8) else { return false }
        let url = destination.prefix { byte in
            switch byte {
            case 35, 37, 43...47, 48...58, 61, 63...90, 95, 97...122, 126: true
            default: false
            }
        }
        return destination[url.endIndex...].first == 41
    }

    private struct Formula {
        let value: String
        let display: Bool
    }

    // Code spans and fenced code are consumed before looking for math delimiters.
    private static let tokens = try! NSRegularExpression(pattern:
        #"(?m)^[ ]{0,3}(\x60{3,})[^\x60\n]*\n(?s:.*?)(?:^[ ]{0,3}\1\x60*[ \t]*\r?(?:\n|\z)|\z)|^[ ]{0,3}(~{3,})[^\n]*\n(?s:.*?)(?:^[ ]{0,3}\2~*[ \t]*\r?(?:\n|\z)|\z)|(\x60+)[^\n]*?\3|(?<!\\)(\$\$([\s\S]+?)\$\$|\\\[([\s\S]+?)\\\]|\\\(([^\n]+?)\\\)|\$(?!\$)((?:\\\$|[^\n$])+?)(?<!\\)\$)"#)
    private static let placeholder = try! NSRegularExpression(pattern: "\u{E000}([0-9]+)\u{E001}")

    private struct FormulaSubstitution {
        let end: Int
        let delta: Int
    }

    private static func protectFormulas(_ content: String) -> (String, [Formula], [FormulaSubstitution]) {
        guard content.utf8.contains(36) || content.utf8.contains(92) else { return (content, [], []) }
        let source = content as NSString
        let range = NSRange(location: 0, length: source.length)
        var formulas: [Formula] = []
        var substitutions: [FormulaSubstitution] = []
        var outputBytes = 0
        var output = ""
        var offset = 0
        tokens.enumerateMatches(in: content, range: range) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let match, match.range(at: 4).location != NSNotFound,
                  let group = (5...8).first(where: { match.range(at: $0).location != NSNotFound }) else { return }
            let text = source.substring(with: match.range(at: group)).trimmed
            guard !text.isEmpty else { return }
            let preceding = source.substring(with: NSRange(location: offset, length: match.range.location - offset))
            let original = source.substring(with: match.range)
            let display = group == 6 || (group == 5 && original.contains("\n"))
            let replacement = "\u{E000}\(formulas.count)\u{E001}"
            output += preceding
            output += replacement
            outputBytes += preceding.utf8.count + replacement.utf8.count
            substitutions.append(FormulaSubstitution(end: outputBytes, delta: original.utf8.count - replacement.utf8.count))
            formulas.append(Formula(value: text, display: display))
            offset = NSMaxRange(match.range)
        }
        if formulas.isEmpty { return (content, [], []) }
        output += source.substring(from: offset)
        return (output, formulas, substitutions)
    }

    private struct Parser {
        let formulas: [Formula]

        func blocks(_ root: any Markup) -> [Block] {
            root.children.flatMap(block)
        }

        func block(_ element: any Markup) -> [Block] {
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

struct MarkdownLayout: Sendable {
    enum ReadingSection: Sendable {
        case prose([MarkdownDocument.Block])
        case block(MarkdownDocument.Block)
    }

    private static let groupSize = 12
    let groups: [[MarkdownDocument.Block]]
    let readingSections: [ReadingSection]
    private let completeGroups: Int

    init(_ document: MarkdownDocument, settled: Int = 0, reusing previous: Self? = nil) {
        completeGroups = settled / Self.groupSize
        let reusable = min(completeGroups, previous?.completeGroups ?? 0)
        var groups = previous.map { Array($0.groups.prefix(reusable)) } ?? []
        for lower in stride(from: reusable * Self.groupSize, to: document.blocks.count, by: Self.groupSize) {
            let upper = min(lower + Self.groupSize, document.blocks.count)
            groups.append(Array(document.blocks[lower..<upper]))
        }
        self.groups = groups
        if settled == 0 && previous == nil {
            var sections: [ReadingSection] = []
            var prose: [MarkdownDocument.Block] = []
            for block in document.blocks {
                if block.canJoinTextSelection {
                    prose.append(block)
                } else {
                    if !prose.isEmpty { sections.append(.prose(prose)); prose = [] }
                    sections.append(.block(block))
                }
            }
            if !prose.isEmpty { sections.append(.prose(prose)) }
            readingSections = sections
        } else {
            readingSections = []
        }
    }
}

actor MarkdownCache {
    static let shared = MarkdownCache()

    private struct Entry {
        let content: String
        let sources: [WebSource]
        let layout: MarkdownLayout
        let cost: Int
    }

    private struct Storage {
        var entries: [String: Entry] = [:]
        var order: [String] = []
        var cost = 0
    }

    private nonisolated let storage = Mutex(Storage())

    nonisolated func cachedLayout(id: String, content: String, sources: [WebSource]) -> MarkdownLayout? {
        storage.withLock { storage in
            guard let entry = storage.entries[id], entry.content == content, entry.sources == sources else { return nil }
            return entry.layout
        }
    }

    func layout(id: String, content: String, sources: [WebSource], cache: Bool) -> MarkdownLayout? {
        if cache, let cached = cachedLayout(id: id, content: content, sources: sources) { return cached }
        guard !Task.isCancelled else { return nil }
        let linked = WebSource.linkingCitations(in: content, sources: sources)
        let layout = MarkdownLayout(MarkdownDocument.parse(linked))
        guard !Task.isCancelled else { return nil }
        guard cache else { return layout }
        storage.withLock { storage in
            let bytes = content.utf8.count
            let entry = Entry(content: content, sources: sources, layout: layout, cost: bytes)
            if let old = storage.entries.updateValue(entry, forKey: id) { storage.cost -= old.cost }
            storage.cost += bytes
            storage.order.removeAll { $0 == id }
            storage.order.append(id)
            while (storage.order.count > 192 || storage.cost > 4 * 1024 * 1024), let oldest = storage.order.first {
                if let removed = storage.entries.removeValue(forKey: oldest) { storage.cost -= removed.cost }
                storage.order.removeFirst()
            }
        }
        return layout
    }
}

actor MarkdownPreviewParser {
    private var prefix: MarkdownDocument.PreviewPrefix?
    private var previous: MarkdownLayout?

    func preview(_ content: String) -> MarkdownLayout? {
        guard !Task.isCancelled else { return nil }
        let (document, next) = MarkdownDocument.preview(content, after: prefix)
        guard !Task.isCancelled else { return nil }
        prefix = next
        let layout = MarkdownLayout(document, settled: next?.blocks.count ?? 0, reusing: previous)
        previous = layout
        return layout
    }
}
