import Foundation
import Observation

@MainActor @Observable
final class ChatStore {
    typealias ReplyStream = @Sendable (AIConnection, String, [AIMessage], ReasoningSelection?) async throws -> AsyncThrowingStream<AIWorker.Event, Error>

    typealias AdvancedReplyStream = @Sendable (AIConnection, String, [AIMessage], ReasoningSelection?, ChatRequestOptions) async throws -> AsyncThrowingStream<AIWorker.Event, Error>
    enum GenerationMode { case new, regenerate(Message), resume(Message) }

    struct UnsavedReply {
        let messageID: String
        let usage: UsageRecord?
        let completed: Bool
    }

    private var storedProfiles: [Profile] = []
    var profiles: [Profile] { providerSource?.profiles ?? storedProfiles }
    let providerSource: ChatStore?
    var isPrivate: Bool { providerSource != nil }
    private(set) var conversations: [Conversation] = []
    private(set) var usage: [UsageRecord] = []
    private(set) var hasUsage = false
    private(set) var usageRevision = 0
    private var openedHistory: Set<String> = []
    private(set) var activeLoadFailed = false
    @ObservationIgnored private var selectionLoad: Task<Void, Never>?
    @ObservationIgnored private var windowVisible = true
    @ObservationIgnored private var workspaceVisible = true
    private(set) var activeID: String?
    private var replies: [String: LiveReply] = [:]
    private(set) var loading = true
    private(set) var historyLoadFailed = false
    private(set) var unsavedReplies: [String: UnsavedReply] = [:]
    private var replySaveTasks: [String: Task<Void, Never>] = [:]
    private var chosen: Selection?
    private var lastModel: Selection?
    @ObservationIgnored private var modelSave: Task<Void, Never>?
    private var modelSettingsCache: [ModelSettingsKey: ModelSettings] = [:]
    private var reasoningOverrides: [String: [Selection: ReasoningSelection]] = [:]
    var notice = ""
    var usageNotice = ""

    let local: LocalStore
    let worker: AIWorker
    let drafts = DraftStore()
    let mathCache: NativeMathCache
    let streamReply: AdvancedReplyStream
    @ObservationIgnored var onUsage: ((UsageRecord, Bool) -> Void)?
    @ObservationIgnored var onCompletion: ((Bool, Bool) -> Void)?
    var webSearchPreferences: WebSearchPreferences { providerSource?.webSearchPreferences ?? storedWebSearch }
    private var storedWebSearch = WebSearchPreferences()
    private(set) var newChatOptions: GenerationOptions?
    private var newSearchEnabled = false
    @ObservationIgnored private var draftSaves: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var initialWrites: [String: Task<Void, Error>] = [:]
    @ObservationIgnored private var draftCommits: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var queueSaves: [String: Task<Void, Never>] = [:]
    private var mutating: Set<String> = []
    private var moving: Set<String> = []
    private var compacting: Set<String> = []
    var isCompacting: Bool { activeID.map { compacting.contains($0) } ?? false }
    @ObservationIgnored private var generations: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var closing = false
    @ObservationIgnored private var deleting: Set<String> = []
    @ObservationIgnored private var didLoad = false

    init(local: LocalStore = LocalStore(), providerSource: ChatStore? = nil, streamReply: ReplyStream? = nil, advancedReplyStream: AdvancedReplyStream? = nil) {
        let worker = AIWorker()
        self.local = local
        self.providerSource = providerSource
        self.mathCache = providerSource == nil ? .shared : NativeMathCache()
        self.worker = worker
        self.streamReply = advancedReplyStream ?? { profile, model, messages, reasoning, options in
            if let streamReply { return try await streamReply(profile, model, messages, reasoning) }
            return try await worker.stream(.chat, profile: profile, model: model, messages: messages,
                                           reasoning: reasoning, options: options)
        }
        drafts.didChange = { [weak self] key in self?.saveDraft(key) }
    }

    var active: Conversation? { conversations.first { $0.id == activeID && !$0.isTrashed } }
    var activeHistoryReady: Bool { activeID.map { openedHistory.contains($0) } ?? true }
    var reply: LiveReply? { activeID.flatMap { replies[$0] } }
    var isGenerating: Bool { (activeID.map { isGenerating(in: $0) } ?? (reply != nil)) }
    var hasActiveWork: Bool { !generations.isEmpty }
    var draftKey: String { activeID ?? "new" }
    var searchEnabled: Bool { active.map { $0.searchEnabled == true } ?? newSearchEnabled }
    var options: GenerationOptions? { active.map { $0.generationOptions } ?? newChatOptions }
    var activeReplyIsUnsaved: Bool { unsavedReplies[draftKey] != nil }
    func isSavingReply(in id: String) -> Bool { replySaveTasks[id] != nil }
    var unavailableSelection: Selection? {
        guard selection == nil, let active else { return nil }
        return chosen ?? active.selection
    }

    func isGenerating(in id: String) -> Bool { replies[id] != nil || compacting.contains(id) }

    func waitForWork() async {
        while !generations.isEmpty {
            for task in Array(generations.values) { await task.value }
        }
    }

    private func saveDraft(_ key: String, immediate: Bool = false) {
        guard !closing else { return }
        let previous = draftSaves[key]
        previous?.cancel()
        let commit = draftCommits[key]
        draftSaves[key] = Task { [weak self, local] in
            await previous?.value
            await commit?.value
            if !immediate { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled, let self else { return }
            do { try await local.saveDraft(drafts.snapshot(for: key), for: key) }
            catch { if self.draftKey == key { self.notice = error.localizedDescription } }
        }
    }

    private func drainDraft(_ key: String) -> Task<Void, Never>? {
        let pending = draftSaves.removeValue(forKey: key)
        pending?.cancel()
        return pending
    }

    private func flushDrafts() -> [Task<Void, Never>] {
        for key in Array(draftSaves.keys) { saveDraft(key, immediate: true) }
        return Array(draftSaves.values)
    }

    var selection: Selection? {
        if let chosen { return isAvailable(chosen) ? chosen : nil }
        if let active { return active.selection.flatMap { isAvailable($0) ? $0 : nil } }
        for candidate in [lastModel, providerSource?.selection].compactMap({ $0 }) where isAvailable(candidate) {
            return candidate
        }
        guard let profile = profiles.first(where: { !$0.models.isEmpty }), let model = profile.models.first else { return nil }
        return Selection(profileId: profile.id, model: model)
    }

    private func isAvailable(_ selection: Selection) -> Bool {
        profiles.contains { $0.id == selection.profileId && $0.models.contains(selection.model) }
    }

    func chooseModel(_ selection: Selection) {
        guard isAvailable(selection) else { return }
        chosen = selection
        remember(selection)
    }

    private func remember(_ selection: Selection) {
        guard selection != lastModel else { return }
        lastModel = selection
        let previous = modelSave
        modelSave = Task { [weak self, local] in
            await previous?.value
            do { try await local.rememberModel(selection) }
            catch { self?.notice = error.localizedDescription }
        }
    }

    var modelSettingsKey: ModelSettingsKey? {
        guard let selection, let profile = profiles.first(where: { $0.id == selection.profileId }) else { return nil }
        return ModelSettingsKey(selection: selection, kind: profile.kind, baseURL: profile.baseURL,
                                reasoningHints: profile.hints(for: selection.model))
    }

    var modelSettings: ModelSettings? { modelSettingsKey.flatMap { modelSettingsCache[$0] } }

    var contextWindow: Int? {
        guard let selection else { return nil }
        return profiles.first { $0.id == selection.profileId }?.modelContextWindows?[selection.model] ?? modelSettings?.contextWindow
    }

    var reasoningSelection: ReasoningSelection? {
        guard let selection, let modelSettings else { return nil }
        let saved = active.flatMap { $0.selection == selection ? $0.reasoningSelection : nil }
        let value = reasoningOverrides[draftKey]?[selection] ?? saved
        return value.flatMap { modelSettings.supports($0) ? $0 : nil }
    }

    func loadModelSettings(_ key: ModelSettingsKey) async {
        guard modelSettingsCache[key] == nil else { return }
        if let settings = try? await worker.modelSettings(key), !Task.isCancelled {
            modelSettingsCache[key] = settings
        }
    }

    func chooseReasoning(_ value: ReasoningSelection) {
        guard let selection, !isGenerating else { return }
        reasoningOverrides[draftKey, default: [:]][selection] = value
    }

    func load() async {
        guard !didLoad else { return }
        didLoad = true
        await readHistory()
    }

    func retryHistoryLoad() async {
        guard historyLoadFailed, !loading else { return }
        await readHistory()
    }

    private func readHistory() async {
        loading = true
        defer { loading = false }
        do {
            try await loadHistory()
            historyLoadFailed = false
        }
        catch { historyLoadFailed = true }
    }

    func loadPrivateHistory() async throws {
        try await loadHistory()
        didLoad = true
        loading = false
    }

    private func loadHistory() async throws {
        let summary = try await local.workspaceSummary()
        storedProfiles = summary.profiles
        conversations = summary.conversations.sorted { $0.updatedAt > $1.updatedAt }
        newChatOptions = summary.options
        storedWebSearch = summary.search
        hasUsage = summary.hasUsage
        if let draft = summary.newDraft { drafts.restore(["new": draft]) }
        lastModel = summary.lastModel ?? conversations.lazy.compactMap(\.selection).first { selection in
            isAvailable(selection)
        }
    }

    func setWindowVisible(_ visible: Bool) {
        windowVisible = visible
        reply?.setVisible(visible && workspaceVisible)
    }

    func setWorkspaceVisible(_ visible: Bool) {
        workspaceVisible = visible
        reply?.setVisible(windowVisible && visible)
    }

    func select(_ id: String? = nil) {
        if let id, moving.contains(id) { return }
        if activeID != id {
            reply?.setVisible(false)
            selectionLoad?.cancel()
            activeID = id
            reply?.setVisible(windowVisible && workspaceVisible)
        }
        chosen = nil
        notice = ""
        activeLoadFailed = false
        if let id, !openedHistory.contains(id) {
            selectionLoad?.cancel()
            selectionLoad = Task { [weak self] in await self?.openHistory(id) }
        }
        markActiveReplyRead()
    }

    private func openHistory(_ id: String) async {
        do {
            let (item, draft) = try await local.openConversation(id)
            guard !Task.isCancelled, activeID == id, !closing,
                  let index = conversations.firstIndex(where: { $0.id == id && !$0.isTrashed }), let item else { return }
            conversations[index].messages = item.messages
            if let draft { drafts.restore([id: draft]) }
            openedHistory.insert(id)
        } catch {
            guard !Task.isCancelled, activeID == id else { return }
            activeLoadFailed = true
            notice = error.localizedDescription
        }
    }

    func historySearch(_ query: String, in items: [Conversation]) async throws -> [String: HistorySearchHit] {
        let opened = openedHistory
        let local = self.local
        let scan = Task.detached(priority: .userInitiated) {
            var matches: [String: HistorySearchHit] = [:]
            for item in items {
                try Task.checkCancellation()
                let history = opened.contains(item.id) ? item : try await local.conversation(item.id, cancellable: true)
                matches[item.id] = history?.search(query)
            }
            return matches
        }
        return try await withTaskCancellationHandler { try await scan.value } onCancel: { scan.cancel() }
    }

    func historyFilters(for items: [Conversation]) async throws -> [String: ConversationHistoryIndex] {
        var result: [String: ConversationHistoryIndex] = [:]
        for item in items {
            try Task.checkCancellation()
            if openedHistory.contains(item.id) { result[item.id] = ConversationHistoryIndex(item) }
            else { result[item.id] = try await local.historyIndex(for: item.id) }
        }
        return result
    }

    private func markActiveReplyRead() {
        let id = activeID
        if let id, let index = conversations.firstIndex(where: { $0.id == id }),
           let unread = conversations[index].unreadReplyID {
            conversations[index].unreadReplyID = nil
            Task {
                do { try await local.markReplyRead(unread, in: id) }
                catch { if activeID == id { notice = error.localizedDescription } }
            }
        }
    }

    @discardableResult func send() -> Bool {
        guard let selection, !closing, !loading, !historyLoadFailed, activeHistoryReady, !activeReplyIsUnsaved else { return false }
        let key = draftKey
        guard !drafts.preparing(key), let draft = drafts.snapshot(for: key) else { return false }
        let content = draft.text.trimmed
        guard !content.isEmpty || !draft.attachments.isEmpty else { return false }
        let current = active
        if let current, deleting.contains(current.id) || mutating.contains(current.id) { return false }
        var user = Message(id: newID(), role: .user, content: content,
                           attachments: draft.attachments.isEmpty ? nil : draft.attachments)
        if let current, generations[current.id] != nil {
            return enqueue(user, selection: selection, reasoning: reasoningSelection, in: current)
        }
        let reasoning = reasoningSelection
        var history: Conversation
        if let current {
            history = current
        } else {
            let title = content.isEmpty ? (user.attachments?.first?.name ??
                AppLanguage.current.text("新对话", "New conversation", "新規チャット")) : content
            history = Conversation(id: newID(), title: Self.initialTitle(title), updatedAt: timestamp(),
                                   selection: selection, messages: [], generationOptions: newChatOptions,
                                   searchEnabled: newSearchEnabled ? true : nil)
        }
        user.sentAt = .now
        history.messages.append(user)
        history.updatedAt = timestamp()
        history.selection = selection
        history.reasoningSelection = reasoning
        prepareDraftForSend(key, selection: selection)
        activeID = history.id
        generate(history, selection: selection, consumingDraft: key, originalDraft: draft)
        return true
    }

    private static func initialTitle(_ text: String) -> String {
        var title = ""
        var count = 0
        var needsSpace = false
        for character in text {
            if character.isWhitespace {
                needsSpace = count > 0
                continue
            }
            if needsSpace {
                title.append(" ")
                count += 1
                if count == 34 { break }
            }
            title.append(character)
            count += 1
            if count == 34 { break }
            needsSpace = false
        }
        return title
    }

    private func prepareDraftForSend(_ key: String, selection: Selection) {
        remember(selection)
        reasoningOverrides[key] = nil
        drafts.clear(key, notify: false)
    }

    private func enqueue(_ message: Message, selection: Selection, reasoning: ReasoningSelection?, in item: Conversation) -> Bool {
        guard (item.queued?.count ?? 0) < 20, reply != nil else { return false }
        let key = item.id
        let draft = drafts.snapshot(for: key)
        let entry = QueuedMessage(message: message, selection: selection, reasoning: reasoning)
        var updated = item
        updated.queued = (item.queued ?? []) + [entry]
        updateInPlace(updated)
        let previous = queueSaves[key]
        let initial = initialWrites[key]
        let draftSave = drainDraft(key)
        prepareDraftForSend(key, selection: selection)
        let commit = Task { [weak self, local] in
            await previous?.value
            await draftSave?.value
            guard let self else { return }
            do {
                try await initial?.value
                try await local.enqueue(entry, in: key, consumingDraft: key)
            }
            catch {
                if let index = self.conversations.firstIndex(where: { $0.id == key }) {
                    self.conversations[index].queued?.removeAll { $0.message.id == message.id }
                }
                if let draft {
                    self.drafts.restore([key: draft])
                    self.saveDraft(key, immediate: true)
                }
                if activeID == key { notice = error.localizedDescription }
            }
        }
        queueSaves[key] = commit
        draftCommits[key] = commit
        return true
    }

    func cancelQueued(_ messageID: String) async throws {
        guard let id = activeID else { return }
        await queueSaves[id]?.value
        try await local.cancelQueued(messageID, in: id)
        if let index = conversations.firstIndex(where: { $0.id == id }) {
            conversations[index].queued?.removeAll { $0.message.id == messageID }
        }
    }

    func resumeQueue() {
        guard let id = activeID else { return }
        startNextQueued(in: id, explicit: chosen)
    }

    func queueNeedsModel(_ item: Conversation) -> Bool {
        guard let next = item.queued?.first else { return false }
        return item.selection.map(isAvailable) != true || !isAvailable(next.selection)
    }

    var canResumeQueue: Bool {
        guard activeHistoryReady, let active, !activeReplyIsUnsaved, !mutating.contains(active.id) else { return false }
        return !queueNeedsModel(active) || chosen.map(isAvailable) == true
    }

    private func startNextQueued(in id: String, explicit: Selection? = nil) {
        guard !closing, openedHistory.contains(id), generations[id] == nil, !deleting.contains(id), !mutating.contains(id), unsavedReplies[id] == nil,
              var history = conversations.first(where: { $0.id == id && !$0.isTrashed }),
              let entry = history.queued?.first else { return }
        let selection: Selection
        if queueNeedsModel(history) {
            guard let explicit, isAvailable(explicit) else { return }
            selection = explicit
        } else {
            selection = entry.selection
        }
        history.queued?.removeFirst()
        var message = entry.message
        message.sentAt = .now
        history.messages.append(message)
        history.updatedAt = timestamp()
        history.selection = selection
        history.reasoningSelection = selection == entry.selection ? entry.reasoning : reasoningSelection
        generate(history, selection: selection, consumingQueue: entry.message.id)
    }

    func retry() {
        guard let history = active, let last = history.messages.last else { return }
        regenerate(last.id)
    }

    func continueReply() {
        guard var history = active, let last = history.messages.last, last.role == .assistant,
              last.status == .stopped || last.status == .error, let selection,
              !isGenerating, !closing, !activeReplyIsUnsaved, !mutating.contains(history.id) else { return }
        history.reasoningSelection = reasoningSelection
        history.selection = selection
        generate(history, selection: selection, mode: .resume(last))
    }

    func regenerate(_ messageID: String) {
        guard var history = active, let selection, !closing, !isGenerating, !activeReplyIsUnsaved, !mutating.contains(history.id),
              let index = history.messages.firstIndex(where: { $0.id == messageID }) else { return }
        let original = history.messages[index]
        let reasoning = reasoningSelection
        if index != history.messages.count - 1 {
            history = branch(from: history, count: index + 1)
            activateBranch(history)
        }
        history.selection = selection
        history.reasoningSelection = reasoning ?? history.reasoningSelection
        history.updatedAt = timestamp()
        remember(selection)
        reasoningOverrides[history.id] = nil
        generate(history, selection: selection, mode: original.role == .assistant ? .regenerate(original) : .new)
    }

    func stop() {
        if let activeID { generations[activeID]?.cancel() }
    }

    func finishBeforeTermination() -> Task<Void, Never>? {
        let drafts = flushDrafts()
        closing = true
        let tasks = Array(generations.values)
        let queues = Array(queueSaves.values)
        let modelSave = self.modelSave
        guard !tasks.isEmpty || modelSave != nil || !drafts.isEmpty || !queues.isEmpty || !unsavedReplies.isEmpty else { return nil }
        for task in tasks { task.cancel() }
        return Task {
            for task in drafts + queues + tasks { await task.value }
            await modelSave?.value
            for id in Array(unsavedReplies.keys) { await retrySavingReply(in: id) }
        }
    }

    func cancelTermination() { closing = false }

    func closePrivateSession() async {
        mathCache.close()
        selectionLoad?.cancel()
        let finish = finishBeforeTermination()
        await selectionLoad?.value
        await worker.shutdown()
        await finish?.value
        await drafts.close(store: local)
        await local.lock()
        conversations.removeAll()
        openedHistory.removeAll()
        unsavedReplies.removeAll()
        usage.removeAll()
        chosen = nil
        lastModel = nil
        modelSettingsCache.removeAll()
        reasoningOverrides.removeAll()
        activeID = nil
        notice = ""
    }

    func rename(_ id: String, title: String) async throws {
        let title = title.trimmed
        guard !moving.contains(id), !title.isEmpty, title.utf16.count <= 100 else { return }
        try await local.renameConversation(id, title: title)
        if let index = conversations.firstIndex(where: { $0.id == id }) { conversations[index].title = title }
    }

    func delete(_ id: String) async throws {
        try requireSavedReplies([id])
        guard !moving.contains(id), generations[id] == nil, deleting.insert(id).inserted else { return }
        defer { deleting.remove(id) }
        try await local.deleteConversation(id)
        conversations.removeAll { $0.id == id }
        openedHistory.remove(id)
        drafts.discard(id, store: local)
        reasoningOverrides[id] = nil
        if activeID == id { select() }
    }

    @discardableResult
    func saveProfile(_ draft: ProfileDraft) async throws -> Profile {
        let profile = try await local.saveProfile(draft)
        if let index = storedProfiles.firstIndex(where: { $0.id == profile.id }) { storedProfiles[index] = profile }
        else { storedProfiles.append(profile) }
        notice = ""
        return profile
    }

    func migrateLegacyBiometricKey(_ id: String) async throws {
        let profile = try await local.migrateLegacyBiometricKey(id)
        if let index = storedProfiles.firstIndex(where: { $0.id == id }) { storedProfiles[index] = profile }
    }

    func deleteProfile(_ id: String) async throws {
        try await local.deleteProfile(id)
        storedProfiles.removeAll { $0.id == id }
    }

    func moveConversation(_ id: String, to destination: LocalStore) async throws -> ConversationTransfer {
        try requireSavedReplies([id])
        guard !closing, !loading, !isGenerating(in: id), !deleting.contains(id), !drafts.preparing(id),
              mutating.insert(id).inserted else {
            throw ApertureError("请等这条会话完成当前操作再移动。", "Wait for this conversation to finish its current operation.",
                                "このチャットの処理が完了してから移動してください。")
        }
        moving.insert(id)
        defer { moving.remove(id); mutating.remove(id) }
        let wasActive = activeID == id
        if wasActive { select() }
        do {
            await queueSaves[id]?.value
            await drainDraft(id)?.value
            try Task.checkCancellation()
            if openedHistory.contains(id) { try await local.saveDraft(drafts.snapshot(for: id), for: id) }
            let result = try await local.moveConversation(id, to: destination)
            conversations.removeAll { $0.id == id }
            openedHistory.remove(id)
            drafts.clear(id, notify: false)
            usage.removeAll { result.removedUsageIDs.contains($0.id) }
            if !result.removedUsageIDs.isEmpty {
                hasUsage = (try? await local.hasUsage()) ?? hasUsage
                usageRevision += 1
            }
            reasoningOverrides[id] = nil
            queueSaves[id] = nil
            draftCommits[id] = nil
            return result
        } catch {
            moving.remove(id)
            if wasActive && activeID == nil && !closing { select(id) }
            throw error
        }
    }

    func acceptMovedConversation(_ transfer: ConversationTransfer) {
        replace(transfer.conversation)
        if let draft = transfer.draft { drafts.restore([transfer.conversation.id: draft]) }
        let existing = Set(usage.map(\.id))
        usage.append(contentsOf: transfer.usage.filter { !existing.contains($0.id) })
        if !transfer.usage.isEmpty {
            hasUsage = true
            usageRevision += 1
        }
    }

    func changeHistory(_ ids: Set<String>, _ change: HistoryChange) async throws {
        try requireSavedReplies(ids)
        let ids = ids.filter { id in !isGenerating(in: id) && !mutating.contains(id) }
        guard !ids.isEmpty else { return }
        mutating.formUnion(ids)
        defer { mutating.subtract(ids) }
        if case .purge = change {
            for id in ids { await drainDraft(id)?.value }
        }
        let changed = try await local.changeHistory(ids, change, summariesOnly: true)
        if case .purge = change {
            conversations.removeAll { ids.contains($0.id) }
            openedHistory.subtract(ids)
            for id in ids { drafts.clear(id, notify: false) }
        } else {
            for item in changed {
                if let index = conversations.firstIndex(where: { $0.id == item.id }) {
                    conversations[index].organization = item.organization
                }
            }
        }
        if let activeID, !conversations.contains(where: { $0.id == activeID && !$0.isTrashed }) { select() }
    }

    func fork(_ messageID: String? = nil, in conversationID: String? = nil) async throws {
        guard let summary = conversations.first(where: { $0.id == (conversationID ?? activeID) && !$0.isTrashed }),
              !isGenerating(in: summary.id), !closing,
              let source = openedHistory.contains(summary.id) ? summary : try await local.conversation(summary.id),
              !isGenerating(in: summary.id), !closing,
              conversations.contains(where: { $0.id == summary.id && !$0.isTrashed }) else { return }
        let count: Int
        if let messageID {
            guard let index = source.messages.firstIndex(where: { $0.id == messageID }) else { return }
            count = index + 1
        } else { count = source.messages.count }
        let item = branch(from: source, count: count, includeEdits: messageID == nil)
        try await local.conversation(item)
        replace(item)
        activateBranch(item)
    }

    func copyRange(from first: String, through last: String) async throws {
        guard let source = active, !isGenerating, !closing,
              let start = source.messages.firstIndex(where: { $0.id == first }),
              let end = source.messages.firstIndex(where: { $0.id == last }) else { return }
        let item = branch(from: source, count: max(start, end) + 1, startingAt: min(start, end))
        try await local.conversation(item)
        replace(item)
        activateBranch(item)
    }

    @discardableResult
    func edit(_ id: String, text: String) -> Bool {
        guard var item = active, !isGenerating, !closing, !activeReplyIsUnsaved, !mutating.contains(item.id),
              let index = item.messages.firstIndex(where: { $0.id == id && $0.role == .user }),
              let selection else { return false }
        let text = text.trimmed
        guard text != item.messages[index].content, !text.isEmpty || item.messages[index].attachments?.isEmpty == false else { return false }
        let reasoning = reasoningSelection
        item.appendEdit(at: index, text: text)
        item.updatedAt = timestamp()
        item.selection = selection
        item.reasoningSelection = reasoning
        generate(item, selection: selection)
        return true
    }

    func changeMessage(_ id: String, _ change: (inout Conversation, Int) -> Void) async throws {
        try requireSavedReplies([draftKey])
        guard var item = active, !closing, !isGenerating, mutating.insert(item.id).inserted else { return }
        let conversationID = item.id
        defer { mutating.remove(conversationID) }
        guard let index = item.messages.firstIndex(where: { $0.id == id }) else { return }
        change(&item, index)
        try await local.conversation(item)
        if let latest = conversations.first(where: { $0.id == conversationID }) {
            item.organization = latest.organization
            item.title = latest.title
            item.queued = latest.queued
        }
        updateInPlace(item)
    }

    func compactThrough(_ messageID: String) async throws {
        try requireSavedReplies([draftKey])
        guard let item = active, let selection, !isGenerating, !closing,
              let index = item.messages.firstIndex(where: { $0.id == messageID }),
              mutating.insert(item.id).inserted else { return }
        if index == item.messages.count - 1, item.messages.last?.role == .user {
            mutating.remove(item.id)
            throw ApertureError("请选最后一条用户消息之前的位置。", "Choose a point before the last user message.", "最後のユーザーメッセージより前を選んでください。")
        }
        compacting.insert(item.id)
        defer { mutating.remove(item.id); compacting.remove(item.id) }
        let connection = try await (providerSource?.local ?? local).connection(selection)
        let compacted = try await compact(item, through: index, connection: connection, selection: selection)
        try await local.conversation(compacted)
        applySummary(compacted.contextSummary, in: item.id)
    }

    func clearSummary() async throws {
        if let id = active?.messages.first?.id {
            try await changeMessage(id) { item, _ in
                item.contextSummary = nil
                item.invalidateContextCounts(startingAt: 0)
            }
        }
    }

    func setOptions(_ value: GenerationOptions?) async throws {
        guard activeHistoryReady else { return }
        if let current = active, let message = current.messages.first {
            try await changeMessage(message.id) { item, _ in item.generationOptions = value }
        } else if activeID == nil {
            try await local.saveChatDefaults(value)
            newChatOptions = value
        } else if let current = active, !isGenerating, mutating.insert(current.id).inserted {
            defer { mutating.remove(current.id) }
            var item = current
            item.generationOptions = value
            try await local.conversation(item)
            updateInPlace(item)
        }
    }

    func toggleSearch() async throws {
        guard activeHistoryReady else { return }
        if let current = active, let message = current.messages.first {
            try await changeMessage(message.id) { item, _ in item.searchEnabled = item.searchEnabled != true }
        } else if let current = active, !isGenerating, mutating.insert(current.id).inserted {
            defer { mutating.remove(current.id) }
            var item = current
            item.searchEnabled = item.searchEnabled != true
            try await local.conversation(item)
            updateInPlace(item)
        } else if activeID == nil {
            newSearchEnabled.toggle()
        }
    }

    func saveWebSearch(_ engine: SearchEngine, endpoint: String, apiKey: String, clearKey: Bool) async throws {
        storedWebSearch = try await local.saveWebSearch(engine: engine, endpoint: endpoint, apiKey: apiKey, clearKey: clearKey)
    }

    func exactInputCount() async throws -> Int? {
        let key = draftKey
        guard let selection, activeHistoryReady, !isGenerating, !drafts.preparing(key) else { return nil }
        var history = active ?? Conversation(id: newID(), title: "", updatedAt: 0, selection: selection, messages: [],
                                             generationOptions: newChatOptions)
        if let draft = drafts.snapshot(for: key) {
            history.messages.append(Message(id: newID(), role: .user, content: draft.text, attachments: draft.attachments))
        }
        let input = try await modelInput(for: history)
        guard !input.messages.isEmpty else { return nil }
        let connection = try await (providerSource?.local ?? local).connection(selection)
        return try await worker.count(connection, model: selection.model, messages: input.messages, generation: input.generation)
    }

    func quote(_ text: String) {
        guard !text.trimmed.isEmpty, !closing, activeHistoryReady else { return }
        let quote = text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
        let existing = drafts.text(for: draftKey)
        drafts.setText(existing.isEmpty ? quote + "\n\n" : existing + "\n\n" + quote + "\n\n", for: draftKey)
    }

    func record(_ usage: UsageRecord) async {
        do {
            try await local.record(usage)
            appendUsage(usage)
        } catch { notice = error.localizedDescription }
    }

    private func appendUsage(_ usage: UsageRecord) {
        if !self.usage.contains(where: { $0.id == usage.id }) {
            self.usage.append(usage)
            hasUsage = true
            usageRevision += 1
            (onUsage ?? providerSource?.onUsage)?(usage, isPrivate)
        }
    }

    private func applySummary(_ summary: ContextSummary?, in id: String) {
        if let index = conversations.firstIndex(where: { $0.id == id }) {
            conversations[index].contextSummary = summary
            conversations[index].invalidateContextCounts(startingAt: 0)
        }
    }

    private func updateInPlace(_ item: Conversation) {
        if let index = conversations.firstIndex(where: { $0.id == item.id }) { conversations[index] = item }
    }

    private func branch(from source: Conversation, count: Int, startingAt start: Int = 0, includeEdits: Bool = false) -> Conversation {
        let messages = source.messages[start..<count].map { message in
            guard !includeEdits else { return message }
            var copy = message
            copy.edits = nil
            return copy
        }
        let summary = (start == 0 ? source.contextSummary : nil).flatMap { summary in messages.contains(where: { $0.id == summary.through }) ? summary : nil }
        let title = AppLanguage.current.text("分支", "Branch", "分岐")
        return Conversation(id: newID(), title: "\(title) · \(source.title)", updatedAt: timestamp(), selection: source.selection,
                            messages: messages, reasoningSelection: source.reasoningSelection,
                            organization: source.organization.map { ConversationOrganization(folder: $0.folder, tags: $0.tags) },
                            generationOptions: source.generationOptions, contextSummary: summary, searchEnabled: source.searchEnabled)
    }

    private func activateBranch(_ item: Conversation) {
        reply?.setVisible(false)
        activeID = item.id
        chosen = nil
        notice = ""
    }

    func timestamp() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    func replace(_ item: Conversation) {
        openedHistory.insert(item.id)
        conversations.removeAll { $0.id == item.id }
        let index = conversations.firstIndex { $0.updatedAt <= item.updatedAt } ?? conversations.endIndex
        conversations.insert(item, at: index)
    }

    private func generate(_ history: Conversation, selection: Selection, mode: GenerationMode = .new,
                          consumingDraft draftKey: String? = nil, originalDraft: SavedDraft? = nil,
                          consumingQueue queueID: String? = nil) {
        let id = history.id
        let target: Message?
        let continuing: Bool
        switch mode {
        case .new: target = nil; continuing = false
        case .regenerate(let message): target = message; continuing = false
        case .resume(let message): target = message; continuing = true
        }
        let live = LiveReply(model: selection.model, target: target, continuing: continuing)
        live.setVisible(activeID == id && windowVisible && workspaceVisible)
        replies[id] = live
        if activeID == id { notice = "" }
        let previous = conversations.first { $0.id == id }
        replace(history)
        let pendingDraft = draftKey.flatMap(drainDraft)
        let persist = Task<Void, Error> { [local] in
            await pendingDraft?.value
            try await local.conversation(history, consumingDraft: draftKey, consumingQueue: queueID)
        }
        initialWrites[id] = persist
        if let draftKey {
            draftCommits[draftKey] = Task { _ = try? await persist.value }
        }
        let limit = (activeID == id ? contextWindow : nil) ?? profiles.first { $0.id == selection.profileId }?.modelContextWindows?[selection.model]
        generations[id] = Task {
            var started = false
            var completed = false
            defer {
                replies[id] = nil
                initialWrites[id] = nil
                generations[id] = nil
                if completed { startNextQueued(in: id) }
            }
            do {
                try await persist.value
                started = true
                let connection = try await (providerSource?.local ?? local).connection(selection)
                try Task.checkCancellation()
                var effective = history
                let contextEnd = effective.messages.count - (target != nil ? 1 : 0)
                if effective.generationOptions?.automaticCompaction != false,
                   let cutoff = try await compactionIndex(in: effective, end: contextEnd, limit: limit) {
                    effective = try await compact(effective, through: cutoff, connection: connection, selection: selection)
                    applySummary(effective.contextSummary, in: id)
                }
                let search = effective.searchEnabled == true && (!continuing || live.receivedSources.isEmpty)
                    ? try await (providerSource?.local ?? local).webSearchConnection() : nil
                var result = await stream(live, connection: connection, selection: selection, reasoning: history.reasoningSelection,
                    history: effective, end: contextEnd, search: search, purpose: .chat)
                if result.contextLimit, effective.generationOptions?.automaticCompaction != false,
                   live.partialText.isEmpty, let cutoff = try await compactionIndex(in: effective, end: contextEnd, limit: limit, force: true) {
                    effective = try await compact(effective, through: cutoff, connection: connection, selection: selection)
                    applySummary(effective.contextSummary, in: id)
                    if let usage = result.record { await record(usage) }
                    result = await stream(live, connection: connection, selection: selection, reasoning: history.reasoningSelection,
                        history: effective, end: contextEnd, search: search, purpose: .chat)
                }
                var answer = live.finish(status: result.status, error: result.detail)
                if !result.files.isEmpty { answer.attachments = result.files }
                answer.usageRecordID = result.record?.id
                if result.status == .complete, let tokens = live.usage?.inputTokens {
                    answer.contextInput = ContextInput(selection: selection, tokens: tokens)
                }
                let saved = await finish(history, selection: selection, answer: answer, mode: mode, recording: result.record)
                await queueSaves[id]?.value
                completed = saved && result.status == .complete
            } catch {
                if started {
                    let status: Message.Status = Task.isCancelled ? .stopped : .error
                    let answer = live.finish(status: status, error: status == .error ? error.localizedDescription : nil)
                    _ = await finish(history, selection: selection, answer: answer, mode: mode, recording: nil)
                } else {
                    if let previous { replace(previous) }
                    else {
                        conversations.removeAll { $0.id == id }
                        if activeID == id { select() }
                    }
                    if let draftKey, let originalDraft {
                        drafts.restore([draftKey: originalDraft])
                        saveDraft(draftKey, immediate: true)
                    }
                    if activeID == id || activeID == nil { notice = error.localizedDescription }
                }
            }
        }
    }

    private func finish(_ initial: Conversation, selection: Selection, answer: Message, mode: GenerationMode,
                        recording usage: UsageRecord?) async -> Bool {
        let id = initial.id
        var finished = conversations.first { $0.id == id } ?? initial
        finished.selection = selection
        switch mode {
        case .new:
            finished.messages.append(answer)
        case .regenerate, .resume:
            let index = finished.messages.count - 1
            finished.invalidateSummary(at: index)
            if case .resume = mode { finished.messages[index].continueVersion(with: answer) }
            else { finished.messages[index].appendVersion(answer) }
        }
        finished.unreadReplyID = answer.status == .complete && activeID != id ? finished.messages.last?.id : nil
        do {
            try await local.conversation(finished, recording: usage)
        } catch {
            mergeFinishedReply(&finished)
            let messageID = finished.messages.last?.id ?? answer.id
            unsavedReplies[id] = UnsavedReply(messageID: messageID, usage: usage, completed: answer.status == .complete)
            return false
        }
        let pendingRead = finished.unreadReplyID
        mergeFinishedReply(&finished)
        if let pendingRead, finished.unreadReplyID == nil { try? await local.markReplyRead(pendingRead, in: id) }
        didSaveReply(in: id, usage: usage, completed: answer.status == .complete)
        return true
    }

    private func mergeFinishedReply(_ finished: inout Conversation) {
        // Sidebar metadata and queue entries can change while the reply is being written.
        if let latest = conversations.first(where: { $0.id == finished.id }) {
            finished.organization = latest.organization
            finished.title = latest.title
            finished.queued = latest.queued
        }
        if activeID == finished.id { finished.unreadReplyID = nil }
        replace(finished)
    }

    func retrySavingReply(in id: String) async {
        if let save = replySaveTasks[id] { await save.value; return }
        guard let pending = unsavedReplies[id], let item = conversations.first(where: { $0.id == id }) else { return }
        let save = Task {
            defer { replySaveTasks[id] = nil }
            do {
                try await local.conversation(item, recording: pending.usage)
            } catch { return }
            unsavedReplies[id] = nil
            if let unread = item.unreadReplyID, activeID == id || conversations.first(where: { $0.id == id })?.unreadReplyID != unread {
                try? await local.markReplyRead(unread, in: id)
            }
            didSaveReply(in: id, usage: pending.usage, completed: pending.completed)
        }
        replySaveTasks[id] = save
        await save.value
    }

    private func requireSavedReplies(_ ids: Set<String>) throws {
        guard ids.allSatisfy({ unsavedReplies[$0] == nil }) else {
            throw ApertureError("请先重试保存未保存的回复。", "Retry saving the unsaved reply first.", "先に未保存の回答の保存を再試行してください。")
        }
    }

    private func didSaveReply(in id: String, usage: UsageRecord?, completed: Bool) {
        if let usage { appendUsage(usage) }
        if completed {
            (onCompletion ?? providerSource?.onCompletion)?(isPrivate, activeID != id)
        }
    }
}
