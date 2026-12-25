import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MessageJump: Equatable {
    let id: String
    let term: String
    private let request = UUID()
}

private struct SearchHighlightKey: EnvironmentKey { static let defaultValue = "" }

extension EnvironmentValues {
    var apertureSearchHighlight: String {
        get { self[SearchHighlightKey.self] }
        set { self[SearchHighlightKey.self] = newValue }
    }
}

func markedText(_ content: String, query: String) -> AttributedString {
    var output = AttributedString(content)
    guard !query.isEmpty else { return output }
    var start = content.startIndex
    while start < content.endIndex,
          let hit = content.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: start..<content.endIndex) {
        if let range = Range(hit, in: output) {
            output[range].backgroundColor = Color.yellow.opacity(0.29)
        }
        start = hit.upperBound
    }
    return output
}

@MainActor
enum MessageClipboard {
    static func copy(_ content: String, to pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(content, forType: .string)
    }

    static func copy(_ content: String, images: [Attachment], files: AttachmentFiles,
                     to pasteboard: NSPasteboard = .general) -> Bool {
        guard !images.isEmpty else { return copy(content, to: pasteboard) }
        var items: [NSPasteboardItem] = []
        for image in images {
            guard let type = UTType(mimeType: image.mediaType), ClipboardImage.keepsOriginal(type),
                  let data = try? files.data(for: image.id), !data.isEmpty else { return false }
            let item = NSPasteboardItem()
            guard item.setData(data, forType: .init(type.identifier)),
                  item.setString(image.name, forType: ComposerPasteboard.messageImageName) else { return false }
            items.append(item)
        }
        if !content.isEmpty, items.first?.setString(content, forType: .string) != true { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects(items)
    }

    static func richCopy(_ content: String) {
        let rich = NSMutableAttributedString(string: "")
        append(MarkdownDocument.parse(content).blocks, to: rich)
        if rich.length == 0 { rich.append(NSAttributedString(string: content)) }
        let range = NSRange(location: 0, length: rich.length)
        let rtf = try? rich.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(rich.string, forType: .string)
        if let rtf { pasteboard.setData(rtf, forType: .rtf) }
    }

    private static func append(_ blocks: [MarkdownDocument.Block], to text: NSMutableAttributedString) {
        for (index, block) in blocks.enumerated() {
            if index > 0 { text.append(NSAttributedString(string: "\n\n")) }
            switch block {
            case .paragraph(let spans): append(spans, size: 13, to: text)
            case .heading(let level, let spans):
                append(spans, size: max(14, 21 - CGFloat(level)), heading: true, to: text)
            case .quote(let quoted):
                text.append(NSAttributedString(string: "› "))
                append(quoted, to: text)
            case .list(let start, let items):
                for (offset, item) in items.enumerated() {
                    if offset > 0 { text.append(NSAttributedString(string: "\n")) }
                    let marker = item.checked.map { $0 ? "☑" : "☐" } ?? start.map { "\($0 + offset)." } ?? "•"
                    text.append(NSAttributedString(string: marker + " "))
                    append(item.blocks, to: text)
                }
            case .table(_, let rows):
                for (row, cells) in rows.enumerated() {
                    if row > 0 { text.append(NSAttributedString(string: "\n")) }
                    for (column, spans) in cells.enumerated() {
                        if column > 0 { text.append(NSAttributedString(string: "\t")) }
                        append(spans, size: 13, heading: row == 0, to: text)
                    }
                }
            case .code(let code): append([.init(value: code, styles: [.code])], size: 13, to: text)
            case .math(let latex): text.append(NSAttributedString(string: latex))
            case .divider: text.append(NSAttributedString(string: "—"))
            }
        }
    }

    private static func append(_ spans: [MarkdownDocument.Span], size: CGFloat, heading: Bool = false,
                               to text: NSMutableAttributedString) {
        for span in spans {
            let bold = heading || span.styles.contains(.bold)
            var font = span.styles.contains(.code) ? NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
                : NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
            if span.styles.contains(.italic) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            var attributes: [NSAttributedString.Key: Any] = [.font: font]
            if span.styles.contains(.strike) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = span.link.flatMap(URL.init(string:)) { attributes[.link] = link }
            text.append(NSAttributedString(string: span.value, attributes: attributes))
        }
    }

    static func selectedText(in message: Message) -> String? {
        let selected = selectedText()
        guard let selected else { return nil }
        if let prose = NSApp.keyWindow?.firstResponder as? SelectableProseTextView {
            return prose.messageID == message.id ? selected : nil
        }
        return message.content.localizedStandardContains(selected) ? selected : nil
    }

    static func selectedText() -> String? {
        if let text = NSApp.keyWindow?.firstResponder as? NSTextView,
           !text.isEditable, text.selectedRange().length > 0,
           let range = Range(text.selectedRange(), in: text.string) {
            return String(text.string[range]).trimmed
        }
        return nil
    }
}

struct MessageActions: View {
    let message: Message
    let chat: ChatStore
    let quote: (String) -> Void
    let find: () -> Void
    let segment: () -> Void
    let segmentStarted: Bool
    let remove: () -> Void

    @Environment(\.apertureLanguage) private var language

    var body: some View {
        Button(language.text("引用追问", "Quote in follow-up", "引用して質問")) {
            quote(MessageClipboard.selectedText(in: message) ?? message.content)
        }
        .disabled(message.content.isEmpty)
        Button(language.text("复制富文本", "Copy as rich text", "書式付きでコピー")) { MessageClipboard.richCopy(message.content) }
            .disabled(message.content.isEmpty)
        if message.role == .assistant {
            Menu(language.text("评价回复", "Rate reply", "回答を評価")) {
                Button(language.text("有帮助", "Helpful", "役に立った")) { rate(.helpful) }
                Button(language.text("没帮助", "Not helpful", "役に立たなかった")) { rate(.unhelpful) }
                if message.rating != nil {
                    Button(language.text("清除评价", "Clear rating", "評価を消去")) { rate(nil) }
                }
            }
            .disabled(chat.isGenerating || message.content.isEmpty)
        }
        Divider()
        Button(language.text("从这里重新生成", "Regenerate here", "ここから再生成")) { chat.regenerate(message.id) }
            .disabled(chat.isGenerating || chat.selection == nil)
        Button(language.text("从这里创建分支", "Branch from here", "ここから分岐")) { run { try await chat.fork(message.id) } }
            .disabled(chat.isGenerating)
        Button(segmentStarted ? language.text("复制到此消息", "Copy through this message", "このメッセージまでコピー")
               : language.text("从这里复制一段…", "Copy a range from here…", "ここから範囲をコピー…"), action: segment)
            .disabled(chat.isGenerating)
        Button(language.text("压缩到这里", "Compact to here", "ここまで圧縮")) {
            run { try await chat.compactThrough(message.id) }
        }
        .disabled(chat.isGenerating || chat.selection == nil)
        Button(message.excludedFromContext == true
               ? language.text("加入上下文", "Include in context", "コンテキストに含める")
               : language.text("从上下文排除", "Exclude from context", "コンテキストから除外")) {
            run {
                try await chat.changeMessage(message.id) { item, index in
                    item.invalidateSummary(at: index)
                    item.messages[index].excludedFromContext = item.messages[index].excludedFromContext == true ? nil : true
                }
            }
        }
        .disabled(chat.isGenerating)
        Button(language.text("在此对话中查找", "Find in conversation", "このチャット内を検索"), action: find)
        Divider()
        Button(language.text("删除消息", "Delete message", "メッセージを削除"), role: .destructive, action: remove)
            .disabled(chat.isGenerating)
    }

    private func rate(_ rating: ReplyRating?) {
        run { try await chat.changeMessage(message.id) { item, index in item.messages[index].rating = rating } }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        Task {
            do { try await action() }
            catch { chat.notice = error.localizedDescription }
        }
    }
}

struct MessageCopyButton: View {
    let content: String
    let title: String
    var size: CGFloat = 30
    var iconSize: CGFloat = 16
    var copyWithImages: (() -> Bool)?

    @Environment(\.apertureLanguage) private var language
    @State private var feedback: Feedback?
    @State private var reset: Task<Void, Never>?

    private enum Feedback { case copied, failed }

    var body: some View {
        let label = switch feedback {
        case .copied: language.text("已复制", "Copied", "コピーしました")
        case .failed: language.text("复制失败", "Copy failed", "コピーできませんでした")
        case nil: title
        }
        IconButton(icon: feedback == .copied ? .check : .copy, label: label,
                   size: iconSize, width: size, height: size) {
            feedback = (copyWithImages?() ?? MessageClipboard.copy(content)) ? .copied : .failed
            reset?.cancel()
            reset = Task {
                try? await Task.sleep(for: .milliseconds(1800))
                if !Task.isCancelled { feedback = nil }
            }
        }
        .disabled(content.isEmpty && copyWithImages == nil)
        .onDisappear { reset?.cancel() }
    }
}

struct ReplyElapsedView: View {
    let reply: LiveReply?
    let elapsed: Double?
    @Environment(\.apertureLanguage) private var language
    @AperturePalette private var palette

    var body: some View {
        Group {
            if let reply, reply.finishedElapsed == nil {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    label(reply.elapsed)
                }
            } else if let elapsed = reply?.finishedElapsed ?? elapsed {
                label(elapsed)
            }
        }
        .apertureFont(12)
        .foregroundStyle(palette.muted)
        .monospacedDigit()
        .padding(.bottom, 9)
    }

    private func label(_ seconds: Double) -> some View {
        let formatter = DateComponentsFormatter()
        var calendar = Calendar.current
        calendar.locale = language.locale
        formatter.calendar = calendar
        formatter.unitsStyle = .short
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.zeroFormattingBehavior = .dropLeading
        let value = formatter.string(from: seconds) ?? "\(Int(seconds)) s"
        return Text(language.text("用时 \(value)", "Elapsed \(value)", "経過時間 \(value)"))
    }
}

struct ReplyDetailsPopover: View {
    let message: Message
    let actions: MessageActions
    let rates: [String: UsageRate]
    @Environment(\.apertureLanguage) private var language
    @AperturePalette private var palette
    @State private var loadedRecord: UsageRecord?

    var body: some View {
        let record = loadedRecord?.id == message.usageRecordID ? loadedRecord : nil
        VStack(alignment: .leading, spacing: 9) {
            Text(language.text("回复详情", "Reply details", "回答の詳細")).apertureFont(13, weight: .semibold)
            if let model = record?.model ?? message.model {
                Text(model).foregroundStyle(palette.muted).lineLimit(1).truncationMode(.middle)
            }
            if let record {
                UsageRequestMetrics(record: record, rates: rates)
            } else if let input = message.contextInput?.tokens {
                LabeledContent(language.text("输入 Token", "Input tokens", "入力トークン"), value: input.formatted())
                unavailable
            } else {
                unavailable
            }
            Divider()
            Menu(language.text("对话操作", "Conversation actions", "チャット操作")) { actions }
                .menuStyle(.borderlessButton).fixedSize()
        }
        .apertureFont(12)
        .frame(width: 260, alignment: .leading)
        .padding(13)
        .task(id: message.usageRecordID) {
            guard let id = message.usageRecordID else { loadedRecord = nil; return }
            let result = try? await actions.chat.local.usageRecord(id)
            if !Task.isCancelled { loadedRecord = result }
        }
    }

    private var unavailable: some View {
        Text(language.text("这条回复没有记录完整用量。", "Detailed usage is unavailable for this reply.", "この回答の詳細な使用量はありません。"))
            .foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
    }
}

struct MessageVersionPicker: View {
    let index: Int
    let count: Int
    let enabled: Bool
    let select: (Int) -> Void

    @Environment(\.apertureLanguage) private var language
    @AperturePalette private var palette

    var body: some View {
        HStack(spacing: 2) {
            arrow(.chevronLeft, label: language.text("上一版", "Previous version", "前のバージョン"), target: index - 1)
            Text("\(index + 1)/\(count)")
                .apertureFont(12).monospacedDigit().foregroundStyle(palette.muted)
            arrow(.chevronRight, label: language.text("下一版", "Next version", "次のバージョン"), target: index + 1)
        }
        .padding(.horizontal, 3)
    }

    private func arrow(_ icon: Glyph, label: String, target: Int) -> some View {
        IconButton(icon: icon, label: label, size: 12, width: 21, height: 25) { select(target) }
            .disabled(!enabled || !(0..<count).contains(target))
    }
}

struct SearchSourcesView: View {
    let sources: [WebSource]
    @Environment(\.apertureLanguage) private var language
    @Environment(\.openURL) private var openURL
    @State private var expanded = false

    var body: some View {
        if !sources.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Button {
                    expanded.toggle()
                } label: {
                    Label(language.text("来源（\(sources.count)）", "Sources (\(sources.count))", "情報源（\(sources.count)）"),
                          systemImage: expanded ? "chevron.down" : "chevron.right")
                        .apertureFont(12, weight: .medium)
                        .foregroundStyle(Appearance.muted)
                }
                .buttonStyle(.plain)
                if expanded {
                    ForEach(sources) { source in
                        if let url = source.webURL {
                            Button { openURL(url) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("[\(source.id)] \(source.title)").lineLimit(1)
                                    Text(url.host() ?? source.url).apertureFont(10).foregroundStyle(Appearance.muted)
                                }
                                .apertureFont(12)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                            }
                            .buttonStyle(ApertureButtonStyle())
                            .help(source.url)
                        }
                    }
                }
            }
            .padding(.top, 8)
        }
    }
}

extension WebSource {
    var webURL: URL? {
        guard let address = URL(string: url), let scheme = address.scheme?.lowercased(),
              ["http", "https"].contains(scheme), address.host() != nil,
              address.user() == nil, address.password() == nil else { return nil }
        return address
    }

    static func linkingCitations(in text: String, sources: [WebSource]) -> String {
        guard !sources.isEmpty else { return text }
        guard let citation = try? NSRegularExpression(pattern: #"(?s)`{3,}.*?`{3,}|~{3,}.*?~{3,}|`[^`]*`|(\[(\d{1,2})\])(?!\s*\(|\[)"#) else { return text }
        let input = text as NSString
        let result = NSMutableString(string: text)
        let matches = citation.matches(in: text, range: NSRange(location: 0, length: input.length))
        for match in matches.reversed() {
            guard match.range(at: 2).location != NSNotFound,
                  let id = Int(input.substring(with: match.range(at: 2))),
                  let url = sources.first(where: { $0.id == id })?.webURL else { continue }
            result.replaceCharacters(in: match.range, with: "[\\[\(id)\\]](<\(url.absoluteString)>)")
        }
        return result as String
    }
}
