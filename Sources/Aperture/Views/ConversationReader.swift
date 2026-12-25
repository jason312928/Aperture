import SwiftUI

struct ConversationReader<Footer: View>: View {
    @Environment(\.aperturePrivate) private var privateSpace
    @Environment(\.apertureLanguage) private var language
    let chat: ChatStore
    let history: Conversation?
    let usageRates: [String: UsageRate]
    let searchJump: MessageJump?
    let findRequest: Int
    let focusComposer: () -> Void
    let reply: LiveReply?
    let canRetry: Bool
    let lane: CGFloat
    let wide: Bool
    let bottomRequest: Int
    let retry: () -> Void
    let preview: (Attachment) -> Void
    let attachments: AttachmentFiles
    let editingID: String?
    let editJump: MessageJump?
    let edit: (Message) -> Void
    @ViewBuilder let footer: ((() -> Void)?) -> Footer

    @State private var showJump = false
    @State private var jumpRequest = 0

    var body: some View {
        let hasMessages = history?.messages.isEmpty == false
        VStack(spacing: 0) {
            if let history, hasMessages {
                ConversationScrollView(
                    chat: chat, messages: history.messages, usageRates: usageRates,
                    searchJump: searchJump, findRequest: findRequest,
                    focusComposer: focusComposer, live: reply, canRetry: canRetry && !chat.isGenerating, lane: lane, wide: wide, bottomRequest: bottomRequest,
                    jumpRequest: jumpRequest, retry: retry, preview: preview, attachments: attachments,
                    editingID: editingID, editJump: editJump, edit: edit, showJump: $showJump
                )
                    .id(history.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            } else {
                Spacer(minLength: 0)
                if !chat.activeHistoryReady {
                    if chat.activeLoadFailed {
                        Button(language.text("重新读取会话", "Retry loading conversation", "チャットを再読み込み")) {
                            chat.select(chat.activeID)
                        }
                    } else {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel(language.text("正在读取会话", "Loading conversation", "チャットを読み込み中"))
                    }
                }
            }

            if privateSpace && !hasMessages && chat.activeHistoryReady {
                PrivateSpaceWelcome()
                    .frame(width: min(390, lane))
                    .padding(.bottom, 24)
            }

            footer(hasMessages && showJump ? { jumpRequest += 1 } : nil)
                .frame(width: hasMessages ? lane : min(580, lane))
                .padding(.top, hasMessages ? 5 : 0)
                .padding(.bottom, hasMessages ? 8 : 0)
                .zIndex(1)

            if !hasMessages {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: history?.id) { _, _ in showJump = false }
    }
}

private struct ConversationScrollView: View {
    let chat: ChatStore
    let messages: [Message]
    let usageRates: [String: UsageRate]
    let searchJump: MessageJump?
    let findRequest: Int
    let focusComposer: () -> Void
    let live: LiveReply?
    let canRetry: Bool
    let lane: CGFloat
    let wide: Bool
    let bottomRequest: Int
    let jumpRequest: Int
    let retry: () -> Void
    let preview: (Attachment) -> Void
    let attachments: AttachmentFiles
    let editingID: String?
    let editJump: MessageJump?
    let edit: (Message) -> Void
    @Binding var showJump: Bool

    @Environment(\.apertureLanguage) private var language
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var phase = ScrollPhase.idle
    @State private var following = true
    @State private var endVisible = false
    @State private var deleting: Message?
    @State private var findOpen = false
    @State private var segmentStart: String?
    @State private var query = ""
    @State private var findResults: (term: String, ids: [String])?
    @State private var highlighted: MessageJump?
    @FocusState private var findFocused: Bool

    private enum Target: Hashable { case end }

    private struct FindRequest: Equatable, Sendable {
        let term: String
        let messages: [Message]
    }

    private struct Row: Identifiable {
        let id: String
        let message: Message?
        let live: LiveReply?
    }

    private struct TranscriptRows: RandomAccessCollection {
        let messages: [Message]
        let live: LiveReply?
        let replaced: Int?

        init(messages: [Message], live: LiveReply?) {
            self.messages = messages
            self.live = live
            replaced = live?.targetMessageID.flatMap { id in messages.lastIndex { $0.id == id } }
        }

        var startIndex: Int { 0 }
        var endIndex: Int { messageCount + (live == nil ? 0 : 1) }
        private var messageCount: Int { messages.count - (replaced == nil ? 0 : 1) }

        subscript(index: Int) -> Row {
            if index == messageCount, let live { return Row(id: live.id, message: nil, live: live) }
            let position = replaced.map { index >= $0 ? index + 1 : index } ?? index
            let message = messages[position]
            return Row(id: message.id, message: message, live: nil)
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if findOpen { findBar(proxy) }
                if segmentStart != nil { segmentBar }
                transcript
            }
            .onChange(of: bottomRequest) { _, _ in
                if !following || !endVisible || editingID != nil { goToEnd(proxy) }
            }
            .onChange(of: jumpRequest) { _, _ in
                withAnimation(reduceMotion ? nil : Appearance.slide) { goToEnd(proxy) }
            }
            .onChange(of: findRequest) { _, _ in
                findOpen = true
                findFocused = true
            }
            .task(id: searchJump) {
                guard let jump = searchJump, messages.contains(where: { $0.id == jump.id }) else { return }
                await Task.yield()
                reveal(jump, proxy: proxy)
            }
            .onChange(of: editJump) { _, jump in
                guard let jump else { return }
                following = false
                withAnimation(reduceMotion ? nil : Appearance.slide) { proxy.scrollTo(jump.id, anchor: .center) }
            }
            .onExitCommand {
                if segmentStart != nil { segmentStart = nil }
                else if findOpen { closeFind() }
            }
            .alert(language.text("删除这条消息？", "Delete this message?", "このメッセージを削除しますか？"),
                   isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { message in
                Button(language.text("删除", "Delete", "削除"), role: .destructive) {
                    run {
                        try await chat.changeMessage(message.id) { item, index in
                            item.invalidateSummary(at: index)
                            item.messages.remove(at: index)
                        }
                    }
                }
                Button(language.text("取消", "Cancel", "キャンセル"), role: .cancel) { deleting = nil }
            }
        }
    }

    private func findBar(_ proxy: ScrollViewProxy) -> some View {
        let term = query.trimmed
        let request = FindRequest(term: term, messages: messages)
        let hits = findResults?.term == term ? findResults?.ids ?? [] : []
        let selected = highlighted.flatMap { hits.firstIndex(of: $0.id) }
        return HStack(spacing: 5) {
            let title = language.text("在此对话中查找", "Find in this conversation", "このチャット内を検索")
            Icon(.search, size: 13).foregroundStyle(Appearance.muted)
            TextField(title, text: $query)
                .textFieldStyle(.plain)
                .focused($findFocused)
                .onSubmit { move(1, hits: hits, selected: selected, proxy: proxy) }
                .onChange(of: term) { _, _ in highlighted = nil }
            if !query.isEmpty { Text("\(selected.map { $0 + 1 } ?? 0)/\(hits.count)").monospacedDigit().foregroundStyle(Appearance.muted) }
            IconButton(icon: .chevronLeft, label: language.text("上一处", "Previous match", "前の一致"), size: 12, width: 23, height: 24) {
                move(-1, hits: hits, selected: selected, proxy: proxy)
            }
            .disabled(hits.isEmpty)
            IconButton(icon: .chevronRight, label: language.text("下一处", "Next match", "次の一致"), size: 12, width: 23, height: 24) {
                move(1, hits: hits, selected: selected, proxy: proxy)
            }
            .disabled(hits.isEmpty)
            IconButton(icon: .x, label: language.text("关闭查找", "Close find", "検索を閉じる"), size: 12, width: 23, height: 24, action: closeFind)
        }
        .apertureFont(12)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .modifier(SettingsFieldStyle())
        .frame(maxWidth: min(lane, 405))
        .padding(.bottom, 5)
        .task(id: request) {
            guard !term.isEmpty else { findResults = nil; return }
            let scan = Task.detached(priority: .userInitiated) {
                var ids: [String] = []
                for message in request.messages {
                    if Task.isCancelled { break }
                    if message.content.localizedStandardContains(request.term) { ids.append(message.id) }
                }
                return ids
            }
            let ids = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
            guard !Task.isCancelled, query.trimmed == term else { return }
            findResults = (term, ids)
            if let first = ids.first, highlighted?.term != term || highlighted.map({ !ids.contains($0.id) }) == true {
                reveal(MessageJump(id: first, term: term), proxy: proxy)
            }
        }
    }

    private var segmentBar: some View {
        HStack(spacing: 7) {
            Text(language.text("选择结束消息，再点「复制到此消息」", "Choose an end message, then select Copy through this message.", "終了メッセージで「このメッセージまでコピー」を選びます。"))
                .apertureFont(11).foregroundStyle(Appearance.muted)
            Spacer()
            IconButton(icon: .x, label: language.text("取消选段", "Cancel range", "範囲選択を取り消す"),
                       size: 11, width: 22, height: 23) { segmentStart = nil }
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .modifier(SettingsFieldStyle())
        .frame(maxWidth: min(lane, 405))
        .padding(.bottom, 5)
    }

    private func chooseRange(_ id: String) {
        if let first = segmentStart {
            segmentStart = nil
            run { try await chat.copyRange(from: first, through: id) }
        } else {
            segmentStart = id
        }
    }

    private func move(_ delta: Int, hits: [String], selected: Int?, proxy: ScrollViewProxy) {
        guard !hits.isEmpty else { return }
        let index = ((selected ?? (delta > 0 ? -1 : 0)) + delta + hits.count) % hits.count
        reveal(MessageJump(id: hits[index], term: query.trimmed), proxy: proxy)
    }

    private func closeFind() {
        findOpen = false
        query = ""
        findResults = nil
        highlighted = nil
        focusComposer()
    }

    private func reveal(_ jump: MessageJump, proxy: ScrollViewProxy) {
        following = false
        highlighted = jump
        withAnimation(reduceMotion ? nil : Appearance.slide) { proxy.scrollTo(jump.id, anchor: .center) }
    }

    private func quote(_ text: String) { chat.quote(text); focusComposer() }

    private func run(_ action: @escaping () async throws -> Void) {
        Task {
            do { try await action() }
            catch { chat.notice = error.localizedDescription }
        }
    }

    private var transcript: some View {
        let rows = TranscriptRows(messages: messages, live: live)
        let retryID = canRetry ? rows.last?.id : nil
        return ScrollView {
            VStack(spacing: 0) {
                LazyVStack(alignment: .leading, spacing: 26) {
                    ForEach(rows) { row in
                        VStack(alignment: .leading, spacing: 0) {
                            if let message = row.message, message.role == .user {
                                userRow(message)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            } else {
                                AssistantMessage(message: row.message, live: row.live, chat: chat, usageRates: usageRates, files: attachments, preview: preview,
                                                 retry: row.id == retryID ? retry : nil,
                                                 quote: quote, find: { findOpen = true; findFocused = true },
                                                 segment: chooseRange, segmentStarted: segmentStart != nil,
                                                 remove: { deleting = row.message })
                            }
                        }
                        .environment(\.apertureSearchHighlight, highlighted?.id == row.id ? highlighted?.term ?? "" : "")
                        .id(row.id)
                    }
                    if live == nil, messages.last?.role == .user, canRetry {
                        Button(action: retry) {
                            HStack(spacing: 7) {
                                Icon(.rotateCcw, size: 16)
                                Text(language.text("继续生成", "Continue generating", "生成を続ける"))
                            }
                            .apertureFont(13, weight: .medium)
                            .padding(.horizontal, 11).frame(height: 34)
                        }
                        .buttonStyle(ApertureButtonStyle(tone: .outline))
                    }
                }

                Color.clear.frame(height: 28)
                    .accessibilityHidden(true)
                    .id(Target.end)
                    .onScrollVisibilityChange { visible in
                        endVisible = visible
                        if visible && phase == .idle { following = true }
                    }
            }
            .frame(width: lane)
            .frame(maxWidth: .infinity)
            .padding(.top, wide ? 29 : 22)
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(following && editingID == nil ? .bottom : nil, for: .sizeChanges)
        .onChange(of: following || endVisible, initial: true) { _, atEnd in showJump = !atEnd }
        .scrollBounceBehavior(.basedOnSize)
        .contentMargins(.top, reduceTransparency ? 0 : 15, for: .scrollContent)
        .contentMargins(.bottom, reduceTransparency ? 0 : 30, for: .scrollContent)
        .onScrollPhaseChange { oldPhase, newPhase in
            phase = newPhase
            switch newPhase {
            case .tracking, .interacting, .decelerating:
                following = false
            case .idle:
                if oldPhase != .animating { following = endVisible }
            default:
                break
            }
        }
        .mask {
            if reduceTransparency { Rectangle() }
            else {
                GeometryReader { proxy in
                    let height = max(46, proxy.size.height)
                    LinearGradient(stops: [.init(color: .clear, location: 0),
                                           .init(color: .black, location: 15 / height),
                                           .init(color: .black, location: 1 - 30 / height),
                                           .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
            }
        }
        .padding(.top, reduceTransparency ? 0 : -15)
        .padding(.bottom, reduceTransparency ? 0 : -30)
    }

    private func userRow(_ message: Message) -> some View {
        let canEdit = chat.selection != nil && !chat.isGenerating && !chat.activeReplyIsUnsaved
        return UserMessage(message: message, width: min(lane * 0.82, 620), files: attachments, preview: preview,
                           canEdit: canEdit, editing: editingID == message.id, edit: { edit(message) },
                           canSwitch: editingID == nil && !chat.isGenerating && !chat.activeReplyIsUnsaved) { index in
            following = false
            run { try await chat.changeMessage(message.id) { $0.chooseEdit(index, at: $1) } }
        }
    }

    private func goToEnd(_ proxy: ScrollViewProxy) {
        following = true
        proxy.scrollTo(Target.end, anchor: .bottom)
    }
}

private struct UserMessage: View {
    @Environment(\.apertureLanguage) private var language
    @Environment(\.apertureSearchHighlight) private var highlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AperturePalette private var palette
    @State private var hovering = false
    let message: Message
    let width: CGFloat
    let files: AttachmentFiles
    let preview: (Attachment) -> Void
    let canEdit: Bool
    let editing: Bool
    let edit: () -> Void
    let canSwitch: Bool
    let switchEdit: (Int) -> Void

    private var copyTitle: String { language.text("复制消息", "Copy message", "メッセージをコピー") }
    private var editTitle: String { language.text("编辑消息", "Edit message", "メッセージを編集") }
    private var images: [Attachment] { (message.attachments ?? []).filter { $0.kind == .image } }

    var body: some View {
        let visible = hovering && !editing
        VStack(alignment: .trailing, spacing: 1) {
            bubble
            HStack(spacing: 2) {
                if let sentAt = message.sentAt {
                    Text(sentAt.formatted(.dateTime.hour().minute().locale(language.locale)))
                        .apertureFont(12)
                        .monospacedDigit()
                        .padding(.trailing, 3)
                }
                if let edits = message.edits, !edits.alternatives.isEmpty {
                    MessageVersionPicker(index: edits.selected, count: edits.alternatives.count + 1,
                                         enabled: canSwitch, select: switchEdit)
                }
                MessageCopyButton(content: message.content, title: copyTitle, size: 25, iconSize: 14,
                                  copyWithImages: images.isEmpty ? nil : copyMessage)
                IconButton(icon: .pencil, label: editTitle, size: 14, width: 25, height: 25, action: edit)
                    .disabled(!canEdit)
            }
            .foregroundStyle(palette.muted)
            .padding(.trailing, 4)
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
            .animation(reduceMotion ? nil : Appearance.quick, value: visible)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityAction(named: Text(copyTitle)) {
            if !message.content.isEmpty || !images.isEmpty { _ = copyMessage() }
        }
        .accessibilityAction(named: Text(editTitle)) { if canEdit { edit() } }
        .frame(maxWidth: width, alignment: .trailing)
    }

    private func copyMessage() -> Bool {
        MessageClipboard.copy(message.content, images: images, files: files)
    }

    private var bubble: some View {
        let shape = RoundedRectangle(cornerRadius: ComposerMetrics.cornerRadius)
        return VStack(alignment: .leading, spacing: 7) {
            if let attachments = message.attachments, !attachments.isEmpty {
                AttachmentCards(items: attachments.map { .init(id: $0.id, name: $0.name, attachment: $0) },
                                files: files, preview: preview)
            }
            if !message.content.isEmpty {
                if MarkdownDocument.hasMath(message.content) {
                    MarkdownView(id: message.id, content: message.content)
                } else {
                    Text(markedText(message.content, query: highlight))
                        .apertureFont(15).lineSpacing(6).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(palette.bubble, in: shape)
        .overlay {
            shape.strokeBorder(editing ? Appearance.composerFocusedOutline : Appearance.edge.opacity(0.63))
                .allowsHitTesting(false)
        }
    }
}

private struct AssistantMessage: View {
    @AperturePalette private var palette
    @Environment(\.apertureLanguage) private var language
    let message: Message?
    let live: LiveReply?
    let chat: ChatStore
    let usageRates: [String: UsageRate]
    let files: AttachmentFiles
    let preview: (Attachment) -> Void
    let retry: (() -> Void)?
    let quote: (String) -> Void
    let find: () -> Void
    let segment: (String) -> Void
    let segmentStarted: Bool
    let remove: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showReasoning = false
    @State private var hovering = false
    @State private var detailsOpen = false

    private var sources: [WebSource] { live?.sources ?? message?.sources ?? [] }

    var body: some View {
        let content = message?.content ?? ""
        let hasContent = live?.hasContent ?? !content.isEmpty
        let hasReasoning = live?.hasReasoning ?? (message?.reasoning?.isEmpty == false)
        let streaming = live != nil

        VStack(alignment: .leading, spacing: 0) {
            if live != nil || message?.replyElapsed != nil {
                ReplyElapsedView(reply: live, elapsed: message?.replyElapsed)
            }
            if streaming && !hasContent && !hasReasoning {
                HStack(spacing: 6) {
                    PulseDots(count: 3)
                    Text(live?.searching == true ? language.text("正在查找网页…", "Searching the web…", "ウェブを検索中…")
                         : language.text("正在生成…", "Generating…", "生成中…")).apertureFont(13).foregroundStyle(palette.muted)
                }
                .transition(Appearance.transition(y: -4))
            }
            if hasReasoning {
                reasoningDetails(waiting: streaming && !hasContent)
            }
            if hasContent, let id = live?.id ?? message?.id {
                MarkdownView(id: id, content: content, live: live, sources: sources)
                    .equatable()
                    .foregroundStyle(palette.replyInk)
                    .environment(\.apertureReplyForeground, true)
            }
            if let items = message?.attachments, !items.isEmpty {
                AttachmentCards(items: items.map { .init(id: $0.id, name: $0.name, attachment: $0) },
                                files: files, preview: preview).padding(.vertical, 6)
            }
            if live?.reconnecting == true {
                Text(language.text("正在重新连接…", "Reconnecting…", "再接続中…"))
                    .apertureFont(12).foregroundStyle(palette.muted).padding(.top, 4)
            }
            SearchSourcesView(sources: sources)
            if message?.status == .stopped {
                Text(language.text("已停止生成", "Generation stopped", "生成を停止しました")).apertureFont(13).foregroundStyle(palette.muted)
                    .transition(Appearance.transition(y: 4))
            }
            if let error = message?.error {
                Text(error).apertureFont(13).foregroundStyle(Appearance.danger)
                    .padding(.top, 4)
                    .transition(Appearance.transition(y: 4))
            }
            if let id = chat.activeID, let pending = chat.unsavedReplies[id], pending.messageID == message?.id {
                HStack(spacing: 8) {
                    Text(language.text("此回复尚未保存", "This reply is not saved", "この回答は未保存です"))
                        .foregroundStyle(Appearance.danger)
                    Button(language.text("重试保存", "Retry save", "保存を再試行")) {
                        Task { await chat.retrySavingReply(in: id) }
                    }
                    .buttonStyle(ApertureButtonStyle(tone: .outline))
                    .disabled(chat.isSavingReply(in: id))
                }
                .apertureFont(12)
                .padding(.top, 5)
            }
            if !streaming && message != nil {
                ZStack {
                    Color.clear
                    actions(content)
                        .opacity(hovering || detailsOpen ? 1 : 0)
                        .allowsHitTesting(hovering || detailsOpen)
                        .accessibilityHidden(!hovering && !detailsOpen)
                }
                .fixedSize()
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : Appearance.quick, value: hovering || detailsOpen)
                .transition(Appearance.transition(y: 4))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func reasoningDetails(waiting: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Button {
                withAnimation(reduceMotion ? nil : Appearance.quick) { showReasoning.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Icon(showReasoning ? .chevronDown : .chevronRight, size: 12)
                    Text(waiting ? language.text("正在推理", "Reasoning", "推論中") : language.text("查看推理过程", "View reasoning", "推論の過程を表示"))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showReasoning {
                ReasoningText(content: message?.reasoning ?? "", live: live)
                .frame(maxHeight: 260)
                .padding(.vertical, 4).padding(.leading, 11)
                .overlay(alignment: .leading) { Rectangle().fill(Appearance.line).frame(width: 2) }
            }
        }
        .apertureFont(13).foregroundStyle(palette.muted)
        .padding(.top, 3).padding(.bottom, 8)
    }

    private func actions(_ content: String) -> some View {
        HStack(spacing: 1) {
            if !content.isEmpty {
                MessageCopyButton(content: content, title: language.text("复制回复", "Copy response", "回答をコピー"))
            }
            if let message, message.versionCount > 1 {
                MessageVersionPicker(index: message.versionIndex, count: message.versionCount,
                                     enabled: !chat.isGenerating && !chat.activeReplyIsUnsaved) { index in
                    Task {
                        do {
                            try await chat.changeMessage(message.id) { item, position in
                                item.messages[position].chooseVersion(index)
                                item.invalidateSummary(at: position)
                            }
                        } catch { chat.notice = error.localizedDescription }
                    }
                }
            }
            if let retry {
                IconButton(icon: .rotateCcw, label: language.text("重新生成", "Regenerate", "再生成"), size: 16, width: 30, height: 30, action: retry)
            }
            if let message {
                if retry != nil, message.status == .stopped || message.status == .error, !content.isEmpty {
                    IconButton(icon: .chevronRight, label: language.text("续写回复", "Continue reply", "回答の続きを読む"),
                               size: 15, width: 28, height: 30, action: chat.continueReply)
                }
                IconButton(icon: .ellipsis, label: language.text("回复详情", "Reply details", "回答の詳細"),
                           size: 16, width: 30, height: 30) {
                    detailsOpen.toggle()
                }
                .popover(isPresented: $detailsOpen, arrowEdge: .bottom) {
                    ReplyDetailsPopover(message: message, actions: MessageActions(
                        message: message, chat: chat, quote: quote, find: find, segment: { segment(message.id) },
                        segmentStarted: segmentStarted, remove: remove), rates: usageRates)
                }
            }
        }
        .padding(.top, 6)
    }

}

private struct PulseDots: View {
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            HStack(spacing: 3) {
                ForEach(0..<count, id: \.self) { index in
                    let time = context.date.timeIntervalSinceReferenceDate - Double(index) * 0.13
                    let phase = time.truncatingRemainder(dividingBy: 1)
                    let intensity = reduceMotion ? 0 : pow(sin(.pi * phase), 2)
                    Circle().fill(Appearance.pulse)
                        .frame(width: 5, height: 5)
                        .opacity(0.38 + 0.62 * intensity)
                        .offset(y: -2 * intensity)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
