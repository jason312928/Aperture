import AppKit
import SwiftUI

struct ConversationReader<Footer: View>: View {
    @Environment(\.apertureLanguage) private var language
    let history: Conversation?
    let reply: LiveReply?
    let waiting: Bool
    let canRetry: Bool
    let lane: CGFloat
    let wide: Bool
    let bottomRequest: Int
    let retry: () -> Void
    let prompt: (String) -> Void
    let preview: (Attachment) -> Void
    let attachments: AttachmentFiles
    @ViewBuilder let footer: ((() -> Void)?) -> Footer

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var pinned = true

    private struct Metrics: Equatable {
        let content: CGFloat
        let viewport: CGFloat
        let distance: CGFloat
    }

    private enum Row: Identifiable {
        case message(Message)
        case live(LiveReply)

        var message: Message? {
            if case .message(let value) = self { return value }
            return nil
        }

        var liveReply: LiveReply? {
            if case .live(let value) = self { return value }
            return nil
        }

        var id: String {
            switch self {
            case .message(let message): message.id
            case .live(let reply): reply.id
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let history, !history.messages.isEmpty {
                    reader(history)
                        .id(history.id)
                        .transition(Appearance.transition(y: 9))
                } else {
                    welcome
                        .transition(Appearance.transition(y: 9))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer(history?.messages.isEmpty == false && !pinned ? jump : nil)
                .zIndex(1)
        }
        .onChange(of: history?.id) { _, _ in resetPosition() }
        .onChange(of: bottomRequest) { _, _ in resetPosition() }
    }

    private func reader(_ history: Conversation) -> some View {
        let live = reply?.conversationId == history.id ? reply : nil
        let rows = history.messages.map(Row.message) + (live.map { [.live($0)] } ?? [])
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                ForEach(rows) { row in
                    switch row {
                    case .message(let message) where message.role == .user:
                        UserMessage(message: message, width: min(lane * 0.82, 620), files: attachments, preview: preview)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .transition(Appearance.transition(y: 8))
                    default:
                        AssistantMessage(message: row.message, live: row.liveReply,
                                         retry: !waiting && row.id == rows.last?.id && canRetry ? retry : nil)
                            .transition(Appearance.transition(y: 8))
                    }
                }
                if rows.last?.id == history.messages.last?.id, history.messages.last?.role == .user, !waiting && canRetry {
                    Button(action: retry) {
                        HStack(spacing: 7) {
                            Icon(.rotateCcw, size: 16)
                            Text(language.text("继续生成", "Continue generating", "生成を続ける"))
                        }
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 11).frame(height: 34)
                    }
                    .buttonStyle(ApertureButtonStyle(tone: .outline))
                }
            }
            .frame(width: lane)
            .frame(maxWidth: .infinity)
            .padding(.top, wide ? 38 : 25)
            .padding(.bottom, 28)

        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .scrollBounceBehavior(.basedOnSize)
        .contentMargins(.top, reduceTransparency ? 0 : 15, for: .scrollContent)
        .contentMargins(.bottom, reduceTransparency ? 0 : 30, for: .scrollContent)
        .onScrollGeometryChange(for: Metrics.self) { geometry in
            Metrics(content: geometry.contentSize.height,
                    viewport: geometry.containerSize.height,
                    distance: geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY)
        } action: { old, new in
            if old.content != new.content || old.viewport != new.viewport {
                if pinned && new.distance > 1 { position.scrollTo(edge: .bottom) }
            } else if pinned != (new.distance < 76) {
                pinned = new.distance < 76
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

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 3) {
            WelcomePrompt(icon: .pencil, title: language.text("写作灵感", "Writing ideas", "文章を考える"), delay: 0) { prompt(language.text("帮我构思一段文字，主题是", "Help me draft a passage about ",
                "次のテーマについて、文章の案を考えてください。")) }
            WelcomePrompt(icon: .bookOpen, title: language.text("解释概念", "Explain a concept", "概念を解説する"), delay: 0.028) { prompt(language.text("请用通俗的语言解释", "Explain in simple terms: ",
                "次の内容をわかりやすく説明してください。")) }
            WelcomePrompt(icon: .lightbulb, title: language.text("一起想办法", "Brainstorm together", "アイデアを出す"), delay: 0.056) { prompt(language.text("和我一起想想，怎样才能", "Help me brainstorm ways to ",
                "次のことを実現する方法を一緒に考えてください。")) }
        }
        .frame(width: lane, alignment: .leading)
        .padding(.bottom, wide ? 15 : 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)

    }

    private func resetPosition() {
        pinned = true
        position.scrollTo(edge: .bottom)
    }

    private func jump() {
        pinned = true
        withAnimation(reduceMotion ? nil : Appearance.enter) { position.scrollTo(edge: .bottom) }
    }
}

private struct WelcomePrompt: View {
    let icon: Glyph
    let title: String
    let delay: Double
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Icon(icon, size: 17)
                Text(title).foregroundStyle(Appearance.muted)
            }
            .font(.system(size: 14, weight: .regular))
            .padding(.horizontal, 14)
            .frame(height: 42)
        }
        .buttonStyle(ApertureButtonStyle())
        .offset(y: appeared || reduceMotion ? 0 : 5)
        .opacity(appeared || reduceMotion ? 1 : 0)
        .onAppear { withAnimation(reduceMotion ? nil : Appearance.enter.delay(delay)) { appeared = true } }
    }
}

private struct UserMessage: View {
    let message: Message
    let width: CGFloat
    let files: AttachmentFiles
    let preview: (Attachment) -> Void

    var body: some View {
        let bubble = UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14,
                                            bottomTrailingRadius: 5, topTrailingRadius: 14)
        VStack(alignment: .leading, spacing: 7) {
            if let attachments = message.attachments, !attachments.isEmpty {
                AttachmentCards(items: attachments.map { .init(id: $0.id, name: $0.name, attachment: $0) },
                                files: files, preview: preview)

            }
            if !message.content.isEmpty {
                if MarkdownDocument.hasMath(message.content) {
                    MarkdownView(id: message.id, content: message.content)
                } else {
                    Text(message.content)
                        .font(.system(size: 15)).lineSpacing(6).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Appearance.messageBubble, in: bubble)
        .overlay { bubble.strokeBorder(Appearance.edge.opacity(0.63)) }
        .frame(maxWidth: width, alignment: .trailing)

    }
}

private struct AssistantMessage: View {
    @Environment(\.apertureLanguage) private var language
    let message: Message?
    let live: LiveReply?
    let retry: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showReasoning = false
    @State private var copyStatus: CopyStatus = .idle
    @State private var copyReset: Task<Void, Never>?

    private enum CopyStatus { case idle, copied, error }

    var body: some View {
        let content = live?.content ?? message?.content ?? ""
        let reasoning = live?.reasoning ?? message?.reasoning ?? ""
        let streaming = live != nil

        HStack(alignment: .top, spacing: 11) {
            ApertureMark(size: 24).padding(.top, 1)
            VStack(alignment: .leading, spacing: 0) {
                Text(live?.model ?? message?.model ?? "Aperture")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Appearance.muted)
                    .frame(height: 24, alignment: .leading)
                if streaming && content.isEmpty && reasoning.isEmpty {
                    HStack(spacing: 6) {
                        PulseDots(count: 3)
                        Text(language.text("正在生成…", "Generating…", "生成中…")).font(.system(size: 13)).foregroundStyle(Appearance.muted)
                    }
                    .transition(Appearance.transition(y: -4))
                }
                if !reasoning.isEmpty {
                    reasoningDetails(reasoning, waiting: streaming && content.isEmpty)
                }
                if !content.isEmpty, let id = live?.id ?? message?.id {
                    MarkdownView(id: id, content: content, streaming: streaming)
                        .transition(Appearance.transition(y: 4))
                    if streaming { PulseDots(count: 1).padding(.leading, 3).padding(.top, 4) }
                }
                if message?.status == .stopped {
                    Text(language.text("已停止生成", "Generation stopped", "生成を停止しました")).font(.system(size: 13)).foregroundStyle(Appearance.muted)
                        .transition(Appearance.transition(y: 4))
                }
                if let error = message?.error {
                    Text(error).font(.system(size: 13)).foregroundStyle(Appearance.danger)
                        .padding(.top, 4)
                        .transition(Appearance.transition(y: 4))
                }
                if !streaming && (!content.isEmpty || retry != nil) {
                    actions(content)
                        .transition(Appearance.transition(y: 4))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(reduceMotion ? nil : Appearance.enter, value: content.isEmpty)
            .animation(reduceMotion ? nil : Appearance.enter, value: streaming)
        }

        .onDisappear { copyReset?.cancel() }
    }

    private func reasoningDetails(_ reasoning: String, waiting: Bool) -> some View {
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
                ViewThatFits(in: .vertical) {
                    Text(reasoning).lineSpacing(5).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    ScrollView {
                        Text(reasoning).lineSpacing(5).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxHeight: 260)
                .padding(.vertical, 4).padding(.leading, 11)
                .overlay(alignment: .leading) { Rectangle().fill(Appearance.line).frame(width: 2) }
            }
        }
        .font(.system(size: 13)).foregroundStyle(Appearance.muted)
        .padding(.top, 3).padding(.bottom, 8)
    }

    private func actions(_ content: String) -> some View {
        HStack(spacing: 1) {
            if !content.isEmpty {
                Button { copy(content) } label: {
                    Icon(copyStatus == .copied ? .check : .copy, size: 16)
                        .foregroundStyle(Appearance.muted)
                        .id(copyStatus == .copied)
                        .transition(Appearance.transition(scale: 0.72))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(ApertureButtonStyle())
                .accessibilityLabel(copyStatus == .copied ? language.text("已复制", "Copied", "コピーしました") : language.text("复制回复", "Copy response", "回答をコピー"))
                .help(copyStatus == .copied ? language.text("已复制", "Copied", "コピーしました") : language.text("复制回复", "Copy response", "回答をコピー"))
            }
            if let retry {
                IconButton(icon: .rotateCcw, label: language.text("重新生成", "Regenerate", "再生成"), size: 16, width: 30, height: 30, action: retry)
            }
            if copyStatus == .error {
                Text(language.text("无法访问剪贴板", "Clipboard unavailable", "クリップボードを利用できません")).font(.system(size: 12)).foregroundStyle(Appearance.danger)
            }
        }
        .padding(.top, 6).padding(.leading, -6)
        .animation(reduceMotion ? nil : Appearance.enter, value: copyStatus)
    }

    private func copy(_ content: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        copyStatus = pasteboard.setString(content, forType: .string) ? .copied : .error
        copyReset?.cancel()
        copyReset = Task {
            try? await Task.sleep(for: .milliseconds(1800))
            if !Task.isCancelled { copyStatus = .idle }
        }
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
