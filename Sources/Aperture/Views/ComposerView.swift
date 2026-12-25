import SwiftUI
import UniformTypeIdentifiers

struct ComposerEdit {
    let conversationID: String
    let message: Message
    var text: String
}

struct ComposerView: View {
    @AperturePalette private var palette
    @Environment(\.apertureLanguage) private var language
    let chat: ChatStore
    let draftKey: String
    let focusRequest: Int
    let available: Bool
    let sendKey: SendKey
    let restoreFocus: () -> Void
    let jump: (() -> Void)?
    let send: () -> Void
    let preview: (Attachment) -> Void
    @Binding var editing: ComposerEdit?
    let locateEdit: () -> Void
    let cancelEdit: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var inputHeight = ComposerMetrics.rowHeight
    @State private var typing = false
    @State private var composing = false
    @State private var dragging = false
    @State private var nativeDrag = false
    @State private var hoveringSend = false
    @State private var choosingFiles = false

    private var text: Binding<String> {
        if let edit = editing {
            return Binding(get: { editing?.text ?? edit.text }, set: {
                if editing?.message.id == edit.message.id { editing?.text = $0 }
            })
        }
        return Binding(get: { chat.drafts.text(for: draftKey) }, set: { chat.drafts.setText($0, for: draftKey) })
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ComposerMetrics.cornerRadius)
        let isEditing = editing != nil
        let generating = !isEditing && chat.reply != nil
        let items = isEditing ? (editing?.message.attachments ?? []).map {
            DraftStore.Item(id: $0.id, name: $0.name, attachment: $0)
        } : chat.drafts.items(for: draftKey)
        let ready = !chat.isCompacting && !composing && !chat.loading && chat.activeHistoryReady &&
            !chat.activeReplyIsUnsaved && (chat.active == nil || chat.selection != nil)
        let revised = text.wrappedValue.trimmed
        let enabled = generating || (ready && (!revised.isEmpty || !items.isEmpty) &&
            (editing.map { !chat.isGenerating && revised != $0.message.content } ?? !chat.drafts.preparing(draftKey)))
        let receivingFiles = !isEditing && (dragging || nativeDrag)
        let active = typing || receivingFiles || isEditing
        let submit = { if enabled { send() } }
        VStack(spacing: 0) {
            if chat.activeHistoryReady, let queued = chat.active?.queued, !queued.isEmpty { queueBar(queued) }
            if chat.isCompacting {
                Text(language.text("正在压缩上下文…", "Compacting context…", "コンテキストを圧縮中…"))
                    .apertureFont(12).foregroundStyle(palette.muted).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 6)
            }
            if !chat.usageNotice.isEmpty {
                HStack {
                    Text(chat.usageNotice).apertureFont(12).foregroundStyle(palette.muted)
                    Spacer()
                    IconButton(icon: .x, label: language.text("关闭", "Dismiss", "閉じる"), size: 11, width: 22, height: 22) {
                        chat.usageNotice = ""
                    }
                }
                .padding(.bottom, 4)
            }
            if !chat.notice.isEmpty {
                Text(chat.notice)
                    .apertureFont(13).foregroundStyle(Appearance.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 5).padding(.bottom, 10)
                    .transition(Appearance.transition(y: 4))
            }
            VStack(alignment: .leading, spacing: 0) {
                if isEditing { editBar(enabled: enabled, submit: submit) }
                if !items.isEmpty {
                    AttachmentCards(items: items, files: chat.local.attachments, preview: preview, remove: isEditing ? nil : { item in
                        chat.drafts.remove(item, from: draftKey, store: chat.local)
                    })
                    .padding(.leading, 5).padding(.top, 2).padding(.bottom, 8)
                    .transition(.opacity)
                }
                HStack(alignment: .bottom, spacing: 7) {
                    if !isEditing {
                        IconButton(icon: .paperclip, label: language.text("添加附件", "Attach files", "ファイルを添付"),
                                   size: 17, width: 33, height: 33) { choosingFiles = true }
                        .padding(.bottom, (ComposerMetrics.rowHeight - 33) / 2)
                        .disabled(chat.loading || !chat.activeHistoryReady || items.count >= AttachmentFiles.maxCount)
                    }
                    NativeComposer(text: text, key: editing.map { "edit:\($0.message.id)" } ?? draftKey,
                                   focusRequest: focusRequest, available: available, sendKey: sendKey, allowsAttachments: !isEditing,
                                   send: isEditing ? submit : send,
                                   focus: { typing = $0 }, composition: { composing = $0 },
                                   dropTarget: { nativeDrag = $0 }, measure: { inputHeight = $0 },
                                   receive: add, report: { chat.notice = $0 })
                        .frame(height: max(isEditing ? 72 : ComposerMetrics.rowHeight, inputHeight), alignment: .top)
                        .padding(.leading, isEditing ? 8 : 0)
                        .layoutPriority(1)
                    sendButton(generating: generating, enabled: enabled)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .background {
                shape
                    .fill(receivingFiles ? Appearance.composerDrop : palette.canvas.opacity(0.96))
                    .shadow(color: Color(hex: 0x18191e, alpha: 0.055), radius: 7, y: 4)
            }
            .overlay {
                shape
                    .strokeBorder(active ? Appearance.composerFocusedOutline : Appearance.composerOutline)
                    .allowsHitTesting(false)
            }
            .background {
                shape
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
                IconButton(icon: .arrowDown, label: language.text("跳到最新消息", "Jump to latest message", "最新のメッセージへ移動"),
                           size: 16, tone: .glass, radius: 17, action: jump)
                    .offset(y: -40)
                    .transition(Appearance.transition(y: 6, scale: 0.75))
            }
        }
        .animation(reduceMotion ? nil : Appearance.spring, value: jump != nil)
        .animation(reduceMotion ? nil : Appearance.quick, value: chat.notice)
        .fileImporter(isPresented: $choosingFiles,
                      allowedContentTypes: [.png, .jpeg, .webP, .gif, .pdf, .text, .sourceCode, .json, .heic, .tiff] + OfficeDocument.types.keys.compactMap { UTType(filenameExtension: $0) },
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): add(urls.map(DraftStore.Input.file))
            case .failure(let error): chat.notice = error.localizedDescription
            }
            restoreFocus()
        }
    }

    private func editBar(enabled: Bool, submit: @escaping () -> Void) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 4) {
                Icon(.pencil, size: 14)
                Text(language.text("编辑中", "Editing message", "メッセージを編集中"))
                    .apertureFont(12, weight: .medium)
                Spacer()
                IconButton(icon: .search, label: language.text("定位原消息", "Show original message", "元のメッセージを表示"),
                           size: 15, width: 28, height: 26, action: locateEdit)
                IconButton(icon: .check, label: language.text("发送编辑", "Send edited message", "編集したメッセージを送信"),
                           size: 15, width: 28, height: 26, action: submit)
                    .disabled(!enabled)
                IconButton(icon: .x, label: language.text("取消编辑", "Cancel edit", "編集をキャンセル"),
                           size: 14, width: 28, height: 26, action: cancelEdit)
            }
            .padding(.horizontal, 8)
            Rectangle().fill(Appearance.line).frame(height: 1).padding(.horizontal, 3)
        }
        .foregroundStyle(palette.muted)
    }

    private func queueBar(_ queued: [QueuedMessage]) -> some View {
        HStack(spacing: 7) {
            let title = language.text("待发送（\(queued.count)）", "Queued (\(queued.count))", "送信待ち（\(queued.count)）")
            Menu {
                ForEach(queued, id: \.message.id) { item in
                    let excerpt = String((item.message.content.isEmpty ? item.message.attachments?.first?.name ?? "" :
                        item.message.content).prefix(46))
                    Button(language.text("移除 · \(excerpt)", "Remove · \(excerpt)", "取り消す · \(excerpt)")) {
                        Task {
                            do { try await chat.cancelQueued(item.message.id) }
                            catch { chat.notice = error.localizedDescription }
                        }
                    }
                }
            } label: { Label(title, systemImage: "clock").apertureFont(11) }
            .menuStyle(.borderlessButton).fixedSize()
            if !chat.isGenerating {
                Button(language.text("继续发送", "Resume queue", "送信を再開"), action: chat.resumeQueue)
                    .buttonStyle(ApertureButtonStyle())
                    .apertureFont(11, weight: .medium)
                    .disabled(!chat.canResumeQueue)
            }
            if let history = chat.active, chat.queueNeedsModel(history), !chat.canResumeQueue, !chat.activeReplyIsUnsaved {
                Text(language.text("请选择替代模型", "Select a replacement model", "代わりのモデルを選択"))
                    .apertureFont(11)
                    .foregroundStyle(Appearance.danger)
            }
            Spacer()
        }
        .foregroundStyle(palette.muted)
        .padding(.leading, 3).padding(.bottom, 4)
    }

    private func sendButton(generating: Bool, enabled: Bool) -> some View {
        Button {
            if generating { chat.stop() } else { send() }
        } label: {
            ZStack {
                Circle().fill(enabled ? (hoveringSend ? palette.primaryHover : palette.primary) : Appearance.field)
                Circle().strokeBorder(Appearance.line)
                Icon(generating ? .square : .arrowUp, size: generating ? 14 : 20)
                    .foregroundStyle(enabled ? Appearance.primaryLabel : palette.muted)
                    .id(generating)
                    .transition(Appearance.transition(y: 3, scale: 0.60))
            }
            .frame(width: ComposerMetrics.rowHeight, height: ComposerMetrics.rowHeight)
            .background {
                if generating {
                    Circle().stroke(Appearance.pulse.opacity(0.17), lineWidth: 3).padding(-1.5)
                }
            }
            .shadow(color: Color.black.opacity(enabled && !generating ? 0.10 : 0), radius: 4, y: 3)
            .contentShape(Circle())
        }
        .contextMenu {
            if generating && !chat.isCompacting {
                Button(language.text("将草稿加入队列", "Queue follow-up", "下書きを送信待ちに追加"), action: send)
                    .disabled(text.wrappedValue.trimmed.isEmpty && chat.drafts.items(for: draftKey).isEmpty)
            }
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
        guard editing == nil else { return false }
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
        guard chat.activeHistoryReady else { return }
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
