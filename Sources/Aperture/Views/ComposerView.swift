import SwiftUI
import UniformTypeIdentifiers

struct ComposerView: View {
    @Environment(\.apertureLanguage) private var language
    let chat: ChatStore
    let draftKey: String
    let focusRequest: Int
    let jump: (() -> Void)?
    let send: () -> Void
    let preview: (Attachment) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var inputHeight = ComposerMetrics.rowHeight
    @State private var typing = false
    @State private var composing = false
    @State private var dragging = false
    @State private var nativeDrag = false
    @State private var hoveringSend = false

    private var text: Binding<String> {
        Binding(get: { chat.drafts.text(for: draftKey) }, set: { chat.drafts.setText($0, for: draftKey) })
    }

    var body: some View {
        let generating = chat.generatingID != nil
        let items = chat.drafts.items(for: draftKey)
        let enabled = generating || (!composing && !chat.loading && !chat.drafts.preparing(draftKey) &&
                                       (!text.wrappedValue.trimmed.isEmpty || !items.isEmpty))
        let active = typing || dragging || nativeDrag
        VStack(spacing: 0) {
            if !chat.notice.isEmpty {
                Text(chat.notice)
                    .font(.system(size: 13)).foregroundStyle(Appearance.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 5).padding(.bottom, 10)
                    .transition(Appearance.transition(y: 4))
            }
            VStack(alignment: .leading, spacing: 0) {
                if !items.isEmpty {
                    AttachmentCards(items: items, files: chat.local.attachments, preview: preview) { item in
                        chat.drafts.remove(item, from: draftKey, store: chat.local)
                    }
                    .padding(.horizontal, 2).padding(.top, 2).padding(.bottom, 8)
                    .transition(.opacity)
                }
                HStack(alignment: .bottom, spacing: 8) {
                    NativeComposer(text: text, key: draftKey, focusRequest: focusRequest, send: send,
                                   focus: { typing = $0 }, composition: { composing = $0 },
                                   dropTarget: { nativeDrag = $0 }, measure: { inputHeight = $0 },
                                   receive: add, report: { chat.notice = $0 })
                        .frame(height: inputHeight)
                        .layoutPriority(1)
                    sendButton(generating: generating, enabled: enabled)
                }
            }
            .padding(.leading, 22)
            .padding(.trailing, 6)
            .padding(.vertical, 7)
            .background {
                RoundedRectangle(cornerRadius: 27)
                    .fill(dragging || nativeDrag ? Appearance.composerDrop : Appearance.canvas.opacity(0.96))
                    .shadow(color: Color(hex: 0x18191e, alpha: 0.055), radius: 7, y: 4)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 27)
                    .strokeBorder(active ? Appearance.composerFocusedOutline : Appearance.composerOutline)
                    .allowsHitTesting(false)
            }
            .background {
                RoundedRectangle(cornerRadius: 27)
                    .stroke(Appearance.composerHalo, lineWidth: 3)
                    .opacity(active ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .onDrop(of: [.fileURL], isTargeted: $dragging, perform: accept)
            .animation(reduceMotion || composing ? nil : Appearance.composer, value: inputHeight)
            .animation(reduceMotion || composing ? nil : Appearance.composer, value: items.map(\.id))
            .animation(reduceMotion ? nil : Appearance.quick, value: active)
        }
        .overlay(alignment: .top) {
            if let jump {
                IconButton(icon: .arrowDown, label: language.text("跳到最新消息", "Jump to latest message", "最新のメッセージへ移動"), size: 18, tone: .glass, radius: 17, action: jump)
                    .offset(y: -38)
                    .transition(Appearance.transition(y: 6, scale: 0.75))
            }
        }
        .animation(reduceMotion ? nil : Appearance.spring, value: jump != nil)
        .animation(reduceMotion ? nil : Appearance.quick, value: chat.notice)
    }

    private func sendButton(generating: Bool, enabled: Bool) -> some View {
        Button {
            if generating { chat.stop() } else { send() }
        } label: {
            ZStack {
                Circle().fill(Appearance.surface)
                Circle().fill(LinearGradient(colors: hoveringSend ? [Color(hex: 0x414146), Color(hex: 0x1c1c20), Color(hex: 0x111117)]
                                                   : [Color(hex: 0x353539), Color(hex: 0x171719), Color(hex: 0x0e0e13)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                    .opacity(enabled ? 1 : 0)
                Circle().strokeBorder(enabled ? Color.black.opacity(0.30) : Appearance.line)
                Icon(generating ? .square : .arrowUp, size: generating ? 14 : 20)
                    .foregroundStyle(enabled ? Color(hex: 0xfbfbfc) : Appearance.muted)
                    .id(generating)
                    .transition(Appearance.transition(y: 3, scale: 0.60))
            }
            .frame(width: ComposerMetrics.rowHeight, height: ComposerMetrics.rowHeight)
            .background {
                if generating {
                    Circle().stroke(Appearance.pulse.opacity(0.17), lineWidth: 3).padding(-1.5)
                }
            }
            .shadow(color: Color.black.opacity(enabled && !generating ? 0.18 : 0), radius: 4, y: 3)
            .contentShape(Circle())
        }
        .buttonStyle(SendStyle())
        .onHover { hoveringSend = $0 }
        .disabled(!enabled)
        .animation(reduceMotion ? nil : Appearance.quick, value: enabled)
        .animation(reduceMotion ? nil : Appearance.quick, value: hoveringSend)
        .animation(reduceMotion ? nil : Appearance.spring, value: generating)
        .accessibilityLabel(generating ? language.text("停止生成", "Stop generating", "生成を停止") : language.text("发送消息", "Send message", "メッセージを送信"))
        .help(generating ? language.text("停止生成", "Stop generating", "生成を停止") : language.text("发送消息", "Send message", "メッセージを送信"))
    }

    private func accept(_ providers: [NSItemProvider]) -> Bool {
        let files = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !files.isEmpty else { return false }
        chat.drafts.beginTransfer(draftKey)
        let limit = AttachmentFiles.maxCount
        Task {
            defer { chat.drafts.endTransfer(draftKey) }
            let urls = await withTaskGroup(of: (Int, URL?).self, returning: [URL].self) { group in
                for (index, provider) in files.prefix(limit).enumerated() {
                    group.addTask {
                        let url: URL? = await withCheckedContinuation { continuation in
                            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                                if let url = item as? URL { continuation.resume(returning: url) }
                                else if let data = item as? Data {
                                    continuation.resume(returning: URL(dataRepresentation: data, relativeTo: nil))
                                } else { continuation.resume(returning: nil) }
                            }
                        }
                        return (index, url)
                    }
                }
                var results: [(Int, URL?)] = []
                for await result in group { results.append(result) }
                return results.sorted { $0.0 < $1.0 }.compactMap(\.1)
            }
            add(urls.filter(\.isFileURL).map(DraftStore.Input.file))
            if urls.count < min(limit, files.count) { chat.notice = language.text("无法读取部分拖入的附件。", "Some dropped attachments could not be read.",
                "ドラッグしたファイルの一部を読み込めませんでした。") }
            else if files.count > limit { chat.notice = language.text("每条消息最多添加 8 个附件。", "Each message can contain up to 8 attachments.",
                "1 件のメッセージに最大 8 個のファイルを添付できます。") }
        }
        return true
    }

    private func add(_ inputs: [DraftStore.Input]) {
        chat.drafts.add(inputs, to: draftKey, store: chat.local) {
            if chat.draftKey == draftKey { chat.notice = $0 }
        }
    }
}

private struct SendStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.955 : 1)
            .animation(reduceMotion ? nil : Appearance.quick, value: configuration.isPressed)
    }
}
