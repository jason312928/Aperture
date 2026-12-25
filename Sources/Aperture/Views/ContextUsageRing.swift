import SwiftUI

struct ContextUsageRing: View {
    let chat: ChatStore

    @State private var result: (Request, ContextUsage)?

    private struct Request: Equatable, Sendable {
        let selection: Selection?
        let conversationID: String?
        let messages: [Message]
        let summary: ContextSummary?
        let attachments: [Attachment]
    }

    var body: some View {
        let active = chat.active
        let key = chat.draftKey
        let request = Request(selection: chat.selection, conversationID: active?.id, messages: active?.messages ?? [],
                              summary: active?.contextSummary, attachments: chat.drafts.items(for: key).compactMap(\.attachment))
        let count = result.flatMap { $0.0 == request ? $0.1 : nil }
        let draft = chat.drafts.text(for: key).trimmed
        let draftTokens = draft.isEmpty ? 0 : ContextUsage.estimate(draft) + (request.attachments.isEmpty ? 4 : 0)
        Indicator(chat: chat, reply: chat.reply, count: count, draftTokens: draftTokens,
                  limit: chat.contextWindow, hasSelection: request.selection != nil)
            .task(id: request) {
                let files = chat.local.attachments
                let task = Task.detached(priority: .utility) {
                    let messages = Conversation.contextMessages(in: request.messages[...], after: request.summary)
                    var usage = ContextUsage.history(messages, selection: request.selection, files: files, summary: request.summary?.text)
                    usage.include("", attachments: request.attachments, files: files)
                    return usage
                }
                let usage = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
                if !Task.isCancelled { result = (request, usage) }
            }
    }

    private struct Indicator: View {
        @Environment(\.apertureLanguage) private var language
        @AperturePalette private var palette
        @State private var showDetails = false
        let chat: ChatStore
        let reply: LiveReply?
        let count: ContextUsage?
        let draftTokens: Int
        let limit: Int?
        let hasSelection: Bool

        var body: some View {
            let replyBytes = reply?.contextTextBytes ?? 0
            let replyTokens = replyBytes > 0 ? (replyBytes + 3) / 4 + 4 : 0
            let tokens = count.map { $0.tokens + draftTokens + replyTokens }
            let fraction = tokens.flatMap { tokens in limit.map { Double(tokens) / Double($0) } }
            let title = language.text("上下文使用情况", "Context usage", "コンテキスト使用量")
            let detail = summary(tokens, limit: limit, fraction: fraction, estimated: count?.isEstimated == true || draftTokens > 0 || replyTokens > 0)

            Button { showDetails.toggle() } label: {
                ZStack {
                    Circle().strokeBorder(palette.muted.opacity(0.32), lineWidth: 1.5)
                    if let fraction, fraction > 0 {
                        Circle().trim(from: 0, to: min(1, fraction))
                            .stroke(fraction >= 0.9 ? Appearance.danger : palette.tint,
                                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .padding(0.75)
                    }
                }
                .frame(width: 15, height: 15)
                .frame(width: 25, height: WorkspaceChrome.controlSize)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(title)
            .accessibilityValue(detail)
            .help("\(title) · \(detail)")
            .popover(isPresented: $showDetails, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).apertureFont(13, weight: .semibold)
                    Text(detail).apertureFont(12).monospacedDigit()
                    ExactTokenCount(chat: chat)
                    if count?.excludedAttachments == true {
                        Text(language.text("估算未包含部分附件。", "Some attachments are excluded from the estimate.",
                                           "一部の添付ファイルは推定に含まれません。"))
                            .apertureFont(11)
                            .foregroundStyle(Appearance.muted)
                    }
                }
                .foregroundStyle(Appearance.ink)
                .frame(minWidth: 182, alignment: .leading)
                .padding(13)
            }
        }

        private func summary(_ tokens: Int?, limit: Int?, fraction: Double?, estimated: Bool) -> String {
            guard hasSelection else {
                return language.text("请先选择模型", "Select a model first", "先にモデルを選択してください")
            }
            guard let tokens else { return language.text("正在计算…", "Calculating…", "計算中…") }
            let count = (estimated ? "≈ " : "") + tokens.formatted()
            if let limit, let fraction {
                return "\(count) / \(limit.formatted()) tokens · \(fraction.formatted(.percent.precision(.fractionLength(0...1))))"
            }
            let unknown = language.text("上限未知", "Context window unknown", "上限不明")
            return "\(count) tokens · \(unknown)"
        }
    }
}
