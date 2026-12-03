import Foundation
import Observation

@MainActor @Observable
final class LiveReply {
    private(set) var content = ""
    private(set) var reasoning = ""
    let id = newID()
    let conversationId: String
    let model: String
    @ObservationIgnored private(set) var usage: TokenUsage?

    @ObservationIgnored private var pendingText = ""
    @ObservationIgnored private var pendingReasoning = ""
    @ObservationIgnored private var flushTask: Task<Void, Never>?

    init(conversationId: String, model: String) {
        self.conversationId = conversationId
        self.model = model
    }

    func append(_ event: AIWorker.Event) {
        if let usage = event.usage { self.usage = usage }
        guard let value = event.value else { return }
        if event.type == .text { pendingText += value }
        if event.type == .reasoning { pendingReasoning += value }
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(32))
            if !Task.isCancelled { self?.flush() }
        }
    }

    func finish(status: Message.Status, error: String?) -> Message {
        flush()
        return Message(id: id, role: .assistant, content: content, reasoning: reasoning.isEmpty ? nil : reasoning,
                       model: model, status: status, error: error)
    }

    private func flush() {
        flushTask?.cancel()
        flushTask = nil
        if !pendingText.isEmpty { content += pendingText; pendingText = "" }
        if !pendingReasoning.isEmpty { reasoning += pendingReasoning; pendingReasoning = "" }
    }
}

@MainActor @Observable
final class ChatStore {
    private(set) var profiles: [Profile] = []
    private(set) var conversations: [Conversation] = []
    private(set) var usage: [UsageRecord] = []
    private(set) var activeID: String?
    private(set) var reply: LiveReply?
    private(set) var generatingID: String?
    private(set) var loading = true
    var chosen: Selection?
    var notice = ""

    let local: LocalStore
    let worker = AIWorker()
    let drafts = DraftStore()
    @ObservationIgnored private var generation: Task<Void, Never>?
    @ObservationIgnored private var deleting: Set<String> = []
    @ObservationIgnored private var didLoad = false

    init(local: LocalStore = LocalStore()) { self.local = local }

    var active: Conversation? { conversations.first { $0.id == activeID } }
    var draftKey: String { activeID ?? "new" }

    var selection: Selection? {
        if let candidate = chosen ?? active?.selection, profiles.contains(where: {
            $0.id == candidate.profileId && $0.models.contains(candidate.model)
        }) { return candidate }
        guard let profile = profiles.first(where: { !$0.models.isEmpty }), let model = profile.models.first else { return nil }
        return Selection(profileId: profile.id, model: model)
    }

    func load() async {
        guard !didLoad else { return }
        didLoad = true
        defer { loading = false }
        do {
            let snapshot = try await local.snapshot()
            profiles = snapshot.profiles
            usage = snapshot.usage
            conversations = snapshot.conversations.sorted { $0.updatedAt > $1.updatedAt }
        } catch {
            notice = error.localizedDescription
        }
    }

    func select(_ id: String? = nil) {
        activeID = id
        chosen = nil
        notice = ""
    }

    @discardableResult func send() -> Bool {
        guard let selection, generation == nil, !loading else { return false }
        let key = draftKey
        let text = drafts.text(for: key).trimmed
        let items = drafts.items(for: key)
        guard !drafts.preparing(key), !text.isEmpty || !items.isEmpty else { return false }
        let current = active
        if let current, deleting.contains(current.id) { return false }
        guard (current?.messages.count ?? 0) <= 198 else {
            notice = AppLanguage.current.text("这条对话已达到长度上限，请开始新对话。", "This conversation has reached its length limit. Start a new conversation.",
                "このチャットは長さの上限に達しました。新規チャットを作成してください。")
            return false
        }
        let attachments = items.compactMap(\.attachment)
        let user = Message(id: newID(), role: .user, content: text, attachments: attachments.isEmpty ? nil : attachments)
        let title = (text.isEmpty ? attachments.first?.name ?? AppLanguage.current.text("新对话", "New conversation", "新規チャット") : text)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let history = Conversation(id: current?.id ?? newID(), title: current?.title ?? String(title.prefix(34)),
                                   updatedAt: timestamp(), selection: selection, messages: (current?.messages ?? []) + [user])
        drafts.clear(key)
        activeID = history.id
        generate(history, selection: selection)
        return true
    }

    func retry() {
        guard var history = active, let selection, generation == nil, !deleting.contains(history.id) else { return }
        if history.messages.last?.role == .assistant { history.messages.removeLast() }
        guard history.messages.last?.role == .user else { return }
        history.updatedAt = timestamp()
        history.selection = selection
        generate(history, selection: selection)
    }

    func stop() { generation?.cancel() }

    func finishBeforeTermination() -> Task<Void, Never>? {
        stop()
        return generation
    }

    func rename(_ id: String, title: String) async throws {
        let title = title.trimmed
        guard !title.isEmpty, title.utf16.count <= 100 else { return }
        try await local.renameConversation(id, title: title)
        if let index = conversations.firstIndex(where: { $0.id == id }) { conversations[index].title = title }
    }

    func delete(_ id: String) async throws {
        guard generatingID != id, deleting.insert(id).inserted else { return }
        defer { deleting.remove(id) }
        try await local.deleteConversation(id)
        conversations.removeAll { $0.id == id }
        drafts.discard(id, store: local)
        if activeID == id { select() }
    }

    func saveProfile(_ draft: ProfileDraft) async throws {
        let profile = try await local.saveProfile(draft)
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index] = profile }
        else { profiles.append(profile) }
        if let first = profile.models.first { chosen = Selection(profileId: profile.id, model: first) }
        notice = ""
    }

    func deleteProfile(_ id: String) async throws {
        try await local.deleteProfile(id)
        profiles.removeAll { $0.id == id }
    }

    private func timestamp() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    private func replace(_ item: Conversation) {
        conversations.removeAll { $0.id == item.id }
        let index = conversations.firstIndex { $0.updatedAt <= item.updatedAt } ?? conversations.endIndex
        conversations.insert(item, at: index)
    }

    private func generate(_ history: Conversation, selection: Selection) {
        let live = LiveReply(conversationId: history.id, model: selection.model)
        reply = live
        generatingID = history.id
        notice = ""
        replace(history)
        generation = Task {
            defer { generation = nil; generatingID = nil }
            var status: Message.Status = .complete
            var detail: String?
            var request: (date: Date, provider: ProviderKind)?
            do {
                try await local.conversation(history)
                try Task.checkCancellation()
                let profile = try await local.connection(selection)
                let files = local.attachments
                let messages = try await Task.detached(priority: .userInitiated) {
                    try files.modelMessages(history.messages)
                }.value
                let stream = try await worker.stream(.chat, profile: profile, model: selection.model, messages: messages)
                request = (.now, profile.kind)
                for try await event in stream { live.append(event) }
                try Task.checkCancellation()
            } catch {
                status = Task.isCancelled ? .stopped : .error
                if status == .error { detail = error.localizedDescription }
            }
            var finished = conversations.first { $0.id == history.id } ?? history
            finished.messages.append(live.finish(status: status, error: detail))
            replace(finished)
            reply = nil
            let record = request.map {
                UsageRecord(id: live.id, date: $0.date, provider: $0.provider, model: selection.model,
                            status: status, tokens: live.usage)
            }
            do {
                try await local.conversation(finished, recording: record)
                if let record { usage.append(record) }
            } catch {
                notice = AppLanguage.current.text("对话写入失败。 \(error.localizedDescription)", "Could not save the conversation. \(error.localizedDescription)",
                    "チャットを保存できませんでした。\(error.localizedDescription)")
            }
        }
    }
}
