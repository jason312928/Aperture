import Foundation

// The app holds this lease across both the regular and private stores.
final class DataDirectoryWriter {
    private let descriptor: Int32

    init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lock = directory.appendingPathComponent(".writer.lock")
        let descriptor = open(lock.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            close(descriptor)
            if code == .EWOULDBLOCK {
                throw ApertureError("此数据目录已由另一个 Aperture 实例打开。请使用该实例，或关闭它后重试。",
                                    "Another Aperture instance has this data folder open. Use that instance or close it and try again.",
                                    "このデータフォルダは別の Aperture で開かれています。そのインスタンスを使うか、閉じてから再試行してください。")
            }
            throw POSIXError(code)
        }
        self.descriptor = descriptor
    }

    deinit { close(descriptor) }
}

actor LocalStore {
    private struct StoredProfile: Codable, Equatable {
        var id: String
        var name: String
        var kind: ProviderKind
        var baseURL: String
        var models: [String]
        var secret: String?
        var modelCapabilities: [String: Set<ModelCapability>]?
        var modelReasoning: [String: ReasoningHints]?
        var modelContextWindows: [String: Int]?
        var requireTouchID: Bool?

        var profile: Profile {
            Profile(id: id, name: name, kind: kind, baseURL: baseURL, models: models,
                    hasKey: !(secret?.isEmpty ?? true), modelCapabilities: modelCapabilities,
                    modelReasoning: modelReasoning, modelContextWindows: modelContextWindows, requireTouchID: requireTouchID,
                    hasLegacyBiometricKey: requireTouchID != true && Credentials.holdsBiometricKey(secret))
        }
    }

    private struct State: Codable {
        var profiles: [StoredProfile] = []
        var conversations: [Conversation] = []
        var usage: [UsageRecord]?
        var lastModel: Selection?
        var drafts: [String: SavedDraft]?
        var newChatOptions: GenerationOptions?
        var webSearch: WebSearchPreferences?
        var webSearchSecret: String?
    }

    private struct Settings: Codable, Equatable {
        let profiles: [StoredProfile]
        let lastModel: Selection?
        let newChatOptions: GenerationOptions?
        let webSearch: WebSearchPreferences?
        let webSearchSecret: String?

        init(_ state: State) {
            profiles = state.profiles
            lastModel = state.lastModel
            newChatOptions = state.newChatOptions
            webSearch = state.webSearch
            webSearchSecret = state.webSearchSecret
        }
    }

    private struct DraftRecord: Codable {
        let key: String
        let draft: SavedDraft
    }

    private struct ConversationRecord: Codable {
        let summary: Conversation
        let index: ConversationHistoryIndex?

        private enum CodingKeys: String, CodingKey { case historyIndex }

        init(_ item: Conversation, index: ConversationHistoryIndex?) {
            var summary = item
            summary.messages = []
            self.summary = summary
            self.index = index
        }

        init(from decoder: Decoder) throws {
            summary = try Conversation(from: decoder)
            index = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(ConversationHistoryIndex.self, forKey: .historyIndex)
        }

        func encode(to encoder: Encoder) throws {
            try summary.encode(to: encoder)
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encodeIfPresent(index, forKey: .historyIndex)
        }
    }

    nonisolated let attachments: AttachmentFiles
    private let directory: URL
    private let file: URL
    private var loaded: State?
    private var records: LocalRecords?
    private var summariesByID: [String: Conversation] = [:]
    private var historyIndexes: [String: ConversationHistoryIndex] = [:]
    private var recentMessages: (id: String, messages: [Message])?
    private let credentials: Credentials
    private let cipher: VaultCipher?

    init(directory: URL = LocalStore.defaultDirectory, cipher: VaultCipher? = nil) {
        self.directory = directory
        self.cipher = cipher
        file = directory.appendingPathComponent(cipher == nil ? "aperture.json" : "conversations.sealed")
        attachments = AttachmentFiles(directory: directory.appendingPathComponent("attachments", isDirectory: true), cipher: cipher)
        credentials = Credentials(directory: directory)
    }

    static let defaultDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Aperture", isDirectory: true)

    func snapshot() throws -> (profiles: [Profile], conversations: [Conversation], usage: [UsageRecord], lastModel: Selection?) {
        let state = try state()
        let database = try database()
        let items = try state.conversations.map { try withMessages($0, in: database) }
        return (state.profiles.map(\.profile), items, try usageRecords(), state.lastModel)
    }

    func workspaceSummary() throws -> (profiles: [Profile], conversations: [Conversation], lastModel: Selection?,
                                       options: GenerationOptions?, search: WebSearchPreferences, newDraft: SavedDraft?, hasUsage: Bool) {
        let state = try state()
        return (state.profiles.map(\.profile), state.conversations, state.lastModel, state.newChatOptions,
                state.webSearch ?? WebSearchPreferences(), try draft(for: "new"), try database().hasRows(.usage))
    }

    func chatPreferences() throws -> (drafts: [String: SavedDraft], options: GenerationOptions?, search: WebSearchPreferences) {
        let value = try state()
        var drafts: [String: SavedDraft] = [:]
        let decoder = JSONDecoder()
        try database().readRows(.draft) { row in
            let item = try decoder.decode(DraftRecord.self, from: row.data)
            drafts[item.key] = item.draft
        }
        return (drafts, value.newChatOptions, value.webSearch ?? WebSearchPreferences())
    }

    func conversation(_ id: String, cacheMessages: Bool = false, cancellable: Bool = false) throws -> Conversation? {
        let database = try database()
        guard let summary = summariesByID[id] else { return nil }
        let item = try withMessages(summary, in: database, cancellable: cancellable)
        if cacheMessages { recentMessages = (id, item.messages) }
        return item
    }

    func draft(for key: String) throws -> SavedDraft? {
        let database = try database()
        return try read(DraftRecord.self, kind: .draft, owner: database.key(key), in: database)?.draft
    }

    func openConversation(_ id: String) throws -> (Conversation?, SavedDraft?) {
        (try conversation(id, cacheMessages: true, cancellable: true), try draft(for: id))
    }

    func hasUsage() throws -> Bool { try database().hasRows(.usage) }

    func historyIndex(for id: String) throws -> ConversationHistoryIndex? {
        _ = try state()
        if let index = historyIndexes[id] { return index }
        guard let item = try conversation(id) else { return nil }
        let index = ConversationHistoryIndex(item)
        historyIndexes[id] = index
        return index
    }

    func usageRecord(_ id: String) throws -> UsageRecord? {
        let database = try database()
        return try usageEntry(owner: database.key(id), in: database)?.record
    }

    private func usageEntry(owner: String, in database: LocalRecords) throws -> (record: UsageRecord, position: Int64)? {
        var entry: (UsageRecord, Int64)?
        try database.readRows(.usage, owner: owner) { row in
            entry = (try JSONDecoder().decode(UsageRecord.self, from: row.data), row.position)
        }
        return entry
    }

    func usageRecords(in range: Range<Date>? = nil) throws -> [UsageRecord] {
        let database = try database()
        if let range, cipher != nil {
            return try database.privateUsageOwners(in: range).compactMap { owner in
                try Task.checkCancellation()
                return try usageEntry(owner: owner, in: database)
            }.sorted { $0.position < $1.position }.map(\.record)
        }
        if range != nil { try database.prepareUsageIndex() }
        let decoder = JSONDecoder()
        var result: [UsageRecord] = []
        try database.readRows(.usage, usageRange: range) { row in
            try Task.checkCancellation()
            result.append(try decoder.decode(UsageRecord.self, from: row.data))
        }
        return result
    }

    func saveDraft(_ draft: SavedDraft?, for key: String) throws {
        let value = try state()
        let old = try self.draft(for: key)
        guard old != draft else { return }
        try persist(value, removingDrafts: draft == nil ? [key] : [], savingDraft: draft.map { (key, $0) })
        removeUnreferenced(Set((old?.attachments ?? []).map(\.id)).subtracting((draft?.attachments ?? []).map(\.id)))
    }

    func saveChatDefaults(_ options: GenerationOptions?) throws {
        var value = try state()
        value.newChatOptions = options
        try persist(value)
    }

    func saveWebSearch(engine: SearchEngine, endpoint: String, apiKey: String, clearKey: Bool) async throws -> WebSearchPreferences {
        let old = try state()
        let previous = old.webSearch
        let oldSecret = old.webSearchSecret
        let address = engine == .searxng ? try normalizedEndpoint(endpoint) : ""
        let key = apiKey.trimmed
        guard key.utf8.count <= 12_000 else { throw ApertureError("API Key 太长。", "The API key is too long.", "API キーが長すぎます。") }
        let fresh = !key.isEmpty && engine != .searxng && engine != .pageOnly && !clearKey
            ? try await credentials.seal(key, profileID: "web-search", requireTouchID: false) : nil
        var value = try state()
        guard value.webSearchSecret == oldSecret, value.webSearch == previous else {
            await credentials.remove(fresh)
            throw connectionChanged
        }
        let keep = !clearKey && previous?.engine == engine && engine != .searxng && engine != .pageOnly
        let secret = fresh ?? (keep ? oldSecret : nil)
        let settings = WebSearchPreferences(engine: engine, endpoint: address, hasKey: secret != nil)
        value.webSearch = settings
        value.webSearchSecret = secret
        do { try persist(value) }
        catch {
            await credentials.remove(fresh)
            throw error
        }
        if let oldSecret, oldSecret != secret { await credentials.remove(oldSecret) }
        return settings
    }

    func webSearchConnection() async throws -> WebSearchConnection {
        let current = try state()
        let settings = current.webSearch ?? WebSearchPreferences()
        if settings.engine == .pageOnly { return WebSearchConnection(engine: .pageOnly, endpoint: nil, apiKey: nil) }
        if settings.engine == .searxng, !settings.endpoint.isEmpty {
            return WebSearchConnection(engine: .searxng, endpoint: settings.endpoint, apiKey: nil)
        }
        guard let secret = current.webSearchSecret else {
            throw ApertureError("请先在设置中配置搜索服务。", "Configure a search provider in Settings first.", "設定で検索サービスを構成してください。")
        }
        let opened = try await credentials.read(secret, profileID: "web-search", requireTouchID: false)
        guard try state().webSearchSecret == secret else { throw connectionChanged }
        return WebSearchConnection(engine: settings.engine, endpoint: nil, apiKey: opened.key)
    }

    func rememberModel(_ selection: Selection) throws {
        var value = try state()
        value.lastModel = selection
        try persist(value)
    }

    func lock() {
        cipher?.lock()
        loaded = nil
        records = nil
        recentMessages = nil
        summariesByID.removeAll()
        historyIndexes.removeAll()
    }

    func lockCredentials() async { await credentials.lock() }

    func conversation(_ item: Conversation, recording usage: UsageRecord? = nil, consumingDraft key: String? = nil, consumingQueue queuedID: String? = nil) throws {
        var state = try state()
        let incomingAttachments = attachmentIDs(in: [item])
        for id in incomingAttachments { _ = try attachments.metadata(for: id) }
        var updated = item
        let current = try conversation(item.id)
        if let current {
            updated.title = current.title
            updated.organization = current.organization
            updated.queued = current.queued?.filter { $0.message.id != queuedID }
        }
        state.conversations.removeAll { $0.id == item.id }
        state.conversations.insert(ConversationRecord(updated, index: nil).summary, at: 0)
        let oldDraft = try key.flatMap { try draft(for: $0) }
        try persist(state, changing: [item.id], writing: (updated, current), removingDrafts: Set([key].compactMap { $0 }),
                    addingUsage: [usage].compactMap { $0 }, promote: item.id)
        let oldAttachments = current.map { attachmentIDs(in: [$0]) } ?? []
        let candidates = oldAttachments.union((oldDraft?.attachments ?? []).map(\.id))
        removeUnreferenced(candidates.subtracting(attachmentIDs(in: [updated])))
    }

    func enqueue(_ entry: QueuedMessage, in id: String, consumingDraft key: String) throws {
        var value = try state()
        guard let index = value.conversations.firstIndex(where: { $0.id == id }) else { throw connectionChanged }
        for attachment in entry.message.attachments ?? [] { _ = try attachments.metadata(for: attachment.id) }
        var queue = value.conversations[index].queued ?? []
        if !queue.contains(where: { $0.message.id == entry.message.id }) { queue.append(entry) }
        let old = try draft(for: key)?.attachments ?? []
        value.conversations[index].queued = queue
        try persist(value, changing: [id], removingDrafts: [key])
        removeUnreferenced(Set(old.map(\.id)).subtracting((entry.message.attachments ?? []).map(\.id)))
    }

    func cancelQueued(_ messageID: String, in id: String) throws {
        var value = try state()
        guard let index = value.conversations.firstIndex(where: { $0.id == id }),
              let entry = value.conversations[index].queued?.first(where: { $0.message.id == messageID }) else { return }
        value.conversations[index].queued?.removeAll { $0.message.id == messageID }
        try persist(value, changing: [id])
        removeUnreferenced(Set(entry.message.allAttachments.map(\.id)))
    }

    func record(_ usage: UsageRecord) throws {
        try persist(state(), addingUsage: [usage])
    }

    func changeHistory(_ ids: Set<String>, _ change: HistoryChange, summariesOnly: Bool = false) throws -> [Conversation] {
        var value = try state()
        if case .purge = change {
            var candidates = Set<String>()
            for id in ids {
                candidates.formUnion(try historyIndex(for: id)?.attachmentIDs ?? [])
                candidates.formUnion(try draft(for: id)?.attachments.map(\.id) ?? [])
            }
            for summary in value.conversations where ids.contains(summary.id) {
                candidates.formUnion(summary.allAttachments.map(\.id))
            }
            value.conversations.removeAll { ids.contains($0.id) }
            try persist(value, changing: ids, removingDrafts: ids)
            removeUnreferenced(candidates)
        } else {
            for index in value.conversations.indices where ids.contains(value.conversations[index].id) {
                change.apply(to: &value.conversations[index])
            }
            try persist(value, changing: ids)
        }
        let changed = value.conversations.filter { ids.contains($0.id) }
        if summariesOnly || changed.isEmpty { return changed }
        let database = try database()
        return try changed.map { try withMessages($0, in: database) }
    }

    func renameConversation(_ id: String, title: String) throws {
        var state = try state()
        guard let index = state.conversations.firstIndex(where: { $0.id == id }),
              state.conversations[index].title != title else { return }
        state.conversations[index].title = title
        try persist(state, changing: [id])
    }

    func markReplyRead(_ replyID: String, in conversationID: String) throws {
        var state = try state()
        guard let index = state.conversations.firstIndex(where: { $0.id == conversationID }),
              state.conversations[index].unreadReplyID == replyID else { return }
        state.conversations[index].unreadReplyID = nil
        try persist(state, changing: [conversationID])
    }

    func deleteConversation(_ id: String) throws { _ = try changeHistory([id], .purge) }

    func moveConversation(_ id: String, to destination: LocalStore) async throws -> ConversationTransfer {
        guard let item = try conversation(id), !item.isTrashed else { throw Self.moveConflict }
        let draft = try draft(for: id)
        let database = try database()
        let relatedUsage = try item.usageIDs.compactMap { try usageEntry(owner: database.key($0), in: database) }
            .sorted { $0.position < $1.position }.map(\.record)
        let transfer = ConversationTransfer(conversation: item, draft: draft, usage: relatedUsage)
        let (received, insertedUsage) = try await destination.receive(transfer, files: attachments)

        do {
            var latest = try state()
            guard try conversation(id) == item, try self.draft(for: id) == draft else { throw Self.moveConflict }
            latest.conversations.removeAll { $0.id == id }
            var removedUsage = Set(relatedUsage.map(\.id))
            for other in latest.conversations where !removedUsage.isEmpty {
                removedUsage.subtract(try historyIndex(for: other.id)?.usageIDs ?? [])
            }
            try persist(latest, changing: [id], removingDrafts: [id], removingUsage: removedUsage)
            removeUnreferenced(Set((item.allAttachments + (draft?.attachments ?? [])).map(\.id)))
            var result = received
            result.removedUsageIDs = removedUsage
            return result
        } catch {
            try await destination.rollbackTransfer(received, insertedUsage: insertedUsage)
            throw error
        }
    }

    private func receive(_ source: ConversationTransfer, files: AttachmentFiles) throws -> (ConversationTransfer, Set<String>) {
        try Task.checkCancellation()
        let id = source.conversation.id
        var value = try state()
        guard !value.conversations.contains(where: { $0.id == id }), try draft(for: id) == nil else {
            throw Self.moveConflict
        }
        var remapped: [String: Attachment] = [:]
        var committed = false
        defer {
            if !committed { for file in remapped.values { attachments.remove(file.id) } }
        }
        for file in source.conversation.allAttachments + (source.draft?.attachments ?? []) where remapped[file.id] == nil {
            try Task.checkCancellation()
            let metadata = try files.metadata(for: file.id)
            remapped[file.id] = try attachments.save(files.data(for: file.id), name: metadata.name, mediaType: metadata.mediaType)
        }
        var incoming = source
        incoming.conversation.replaceAttachments(remapped)
        if let draft = source.draft {
            incoming.draft = SavedDraft(text: draft.text, attachments: draft.attachments.map { remapped[$0.id] ?? $0 })
        }
        let inserted = try Set(incoming.usage.map(\.id).filter { try usageRecord($0) == nil })
        value.conversations.insert(ConversationRecord(incoming.conversation, index: nil).summary, at: 0)
        try Task.checkCancellation()
        try persist(value, changing: [id], writing: (incoming.conversation, nil),
                    savingDraft: incoming.draft.map { (id, $0) }, addingUsage: incoming.usage, promote: id)
        committed = true
        return (incoming, inserted)
    }

    private func rollbackTransfer(_ incoming: ConversationTransfer, insertedUsage: Set<String>) throws {
        var value = try state()
        let id = incoming.conversation.id
        value.conversations.removeAll { $0.id == id }
        try persist(value, changing: [id], removingDrafts: [id], removingUsage: insertedUsage)
        removeUnreferenced(Set((incoming.conversation.allAttachments + (incoming.draft?.attachments ?? [])).map(\.id)))
    }

    private static var moveConflict: ApertureError {
        ApertureError("会话暂时无法移动，请稍后重试。", "This conversation cannot be moved right now. Try again shortly.",
                      "現在このチャットを移動できません。しばらくしてから再度お試しください。")
    }

    func removeAttachment(_ id: String) throws {
        _ = try state()
        removeUnreferenced([id])
    }

    private func removeUnreferenced(_ candidates: Set<String>) {
        guard !candidates.isEmpty else { return }
        do {
            var remaining = candidates
            for summary in try state().conversations where !remaining.isEmpty {
                remaining.subtract(try historyIndex(for: summary.id)?.attachmentIDs ?? [])
                remaining.subtract((summary.queued ?? []).flatMap { $0.message.allAttachments.map(\.id) })
            }
            if !remaining.isEmpty {
                let decoder = JSONDecoder()
                try database().readRows(.draft) { row in
                    guard !remaining.isEmpty else { return }
                    let item = try decoder.decode(DraftRecord.self, from: row.data)
                    remaining.subtract(item.draft.attachments.map(\.id))
                }
            }
            for id in remaining { attachments.remove(id) }
        } catch {
            // If a reference cannot be checked, retain the file.
        }
    }

    func saveReplyFiles(_ descriptions: [String]) throws -> [Attachment] {
        _ = try state()
        return try attachments.saveReplyFiles(descriptions)
    }

    func storeAttachment(_ data: Data, name: String, mediaType: String) throws -> Attachment {
        _ = try state()
        return try attachments.save(data, name: name, mediaType: mediaType)
    }

    func storeAttachment(_ url: URL, maxSize: Int) throws -> Attachment {
        _ = try state()
        let name = url.lastPathComponent
        let (data, mediaType) = try attachments.readSource(url, maxSize: maxSize)
        if ["heic", "heif", "tiff", "tif"].contains(url.pathExtension.lowercased()) {
            let png = try AttachmentFiles.png(from: data)
            guard png.count <= maxSize else { throw ApertureError("转换后的图片太大。", "Converted image is too large.", "変換後の画像が大きすぎます。") }
            return try attachments.save(png, name: url.deletingPathExtension().lastPathComponent + ".png", mediaType: "image/png")
        }
        return try attachments.save(data, name: name, mediaType: mediaType)
    }

    func saveProfile(_ draft: ProfileDraft) async throws -> Profile {
        let name = draft.name.trimmed
        let baseURL = try normalizedEndpoint(draft.baseURL)
        let models = ModelIDs.unique(draft.models)
        let key = draft.apiKey.trimmed
        guard !name.isEmpty, name.utf16.count <= 80 else { throw ApertureError("请输入连接名称，最多 80 个字符。", "Enter a connection name of up to 80 characters.",
            "接続名を 80 文字以内で入力してください。") }
        guard !models.isEmpty,
              models.allSatisfy({ !$0.isEmpty && $0.utf16.count <= ModelIDs.maximumLength }) else {
            throw ApertureError("至少填写一个模型 ID，每个最多 \(ModelIDs.maximumLength) 个字符。", "Enter at least one model ID, with up to \(ModelIDs.maximumLength) characters each.",
                "モデル ID を 1 件以上入力してください。各 ID は \(ModelIDs.maximumLength) 文字以内です。")
        }
        guard key.utf16.count <= 12_000 else { throw ApertureError("API Key 太长。", "The API key is too long.", "API キーが長すぎます。") }

        let profileID = draft.id ?? newID()
        let original = try state().profiles.first { $0.id == profileID }
        let changingProtection = key.isEmpty && !draft.clearKey && original?.secret != nil &&
            original?.baseURL == baseURL && original?.kind == draft.kind && (original?.requireTouchID == true) != draft.requireTouchID
        let created: String?
        if !draft.clearKey && !key.isEmpty {
            created = try await credentials.seal(key, profileID: profileID, requireTouchID: draft.requireTouchID)
        } else if changingProtection {
            let opened = try await credentials.read(original?.secret, profileID: profileID, requireTouchID: draft.requireTouchID,
                                                    allowBiometricMigration: true)
            created = opened.replacement
        } else {
            created = nil
        }
        let updated: StoredProfile
        let oldReference: String?
        let reference: String?
        do {
            try Task.checkCancellation()
            var state = try state()
            let index = state.profiles.firstIndex { $0.id == profileID }
            let old = index.map { state.profiles[$0] }
            if changingProtection && (old?.secret != original?.secret || old?.requireTouchID != original?.requireTouchID ||
                                      old?.kind != original?.kind || old?.baseURL != original?.baseURL) {
                throw connectionChanged
            }
            oldReference = old?.secret
            let sameEndpoint = old?.baseURL == baseURL && old?.kind == draft.kind
            reference = draft.clearKey ? nil : created ?? (sameEndpoint ? oldReference : nil)
            let modelIDs = Set(models)
            let capabilities = draft.modelCapabilities.filter { modelIDs.contains($0.key) && !$0.value.isEmpty }
            let hints = draft.modelReasoning.filter { modelIDs.contains($0.key) }
            let contextWindows = draft.modelContextWindows.filter { modelIDs.contains($0.key) && $0.value > 0 }
            updated = StoredProfile(id: profileID, name: name, kind: draft.kind,
                                    baseURL: baseURL, models: models, secret: reference,
                                    modelCapabilities: capabilities.isEmpty ? nil : capabilities,
                                    modelReasoning: hints.isEmpty ? nil : hints,
                                    modelContextWindows: contextWindows.isEmpty ? nil : contextWindows,
                                    requireTouchID: draft.requireTouchID ? true : nil)
            if let index { state.profiles[index] = updated } else { state.profiles.append(updated) }
            try persist(state)
        } catch {
            await credentials.remove(created)
            throw error
        }
        if oldReference != reference { await credentials.remove(oldReference) }
        return updated.profile
    }

    func deleteProfile(_ id: String) async throws {
        var state = try state()
        let old = state.profiles.first { $0.id == id }
        state.profiles.removeAll { $0.id == id }
        try persist(state)
        await credentials.remove(old?.secret)
    }

    func connection(_ draft: ProfileDraft) async throws -> AIConnection {
        let baseURL = try normalizedEndpoint(draft.baseURL)
        let stored = try state().profiles.first { $0.id == draft.id }
        let sameEndpoint = stored?.kind == draft.kind && stored?.baseURL == baseURL
        var key = draft.apiKey.trimmed
        guard key.utf16.count <= 12_000 else { throw ApertureError("API Key 太长。", "The API key is too long.", "API キーが長すぎます。") }
        if draft.clearKey { key = "" }
        else if key.isEmpty && sameEndpoint, let stored { key = try await keyForProfile(stored) }
        return AIConnection(kind: draft.kind, baseURL: baseURL, apiKey: key)
    }

    func connection(_ selection: Selection) async throws -> AIConnection {
        guard let profile = try state().profiles.first(where: { $0.id == selection.profileId }),
              profile.models.contains(selection.model) else {
            throw ApertureError("所选模型已失效，请重新选择。", "The selected model is unavailable. Select a model again.", "選択したモデルは利用できません。別のモデルを選択してください。")
        }
        return AIConnection(kind: profile.kind, baseURL: profile.baseURL, apiKey: try await keyForProfile(profile),
                            reasoningHints: profile.profile.hints(for: selection.model))
    }

    func migrateLegacyBiometricKey(_ id: String) async throws -> Profile {
        guard let profile = try state().profiles.first(where: { $0.id == id }) else { throw connectionChanged }
        if profile.requireTouchID != true && Credentials.holdsBiometricKey(profile.secret) {
            _ = try await keyForProfile(profile, allowBiometricMigration: true)
        }
        guard let updated = try state().profiles.first(where: { $0.id == id }) else { throw connectionChanged }
        return updated.profile
    }

    private var connectionChanged: ApertureError {
        ApertureError("连接设置已更改，请重试。", "Connection settings changed. Try again.", "接続設定が変わりました。もう一度お試しください。")
    }

    private func keyForProfile(_ profile: StoredProfile, allowBiometricMigration: Bool = false) async throws -> String {
        let result = try await credentials.read(profile.secret, profileID: profile.id, requireTouchID: profile.requireTouchID == true,
                                                allowBiometricMigration: allowBiometricMigration)
        try Task.checkCancellation()
        var value = try state()
        guard let index = value.profiles.firstIndex(where: { $0.id == profile.id }),
              value.profiles[index].baseURL == profile.baseURL,
              value.profiles[index].kind == profile.kind else {
            throw connectionChanged
        }
        if value.profiles[index].secret != profile.secret || value.profiles[index].requireTouchID != profile.requireTouchID {
            let changed = value.profiles[index]
            return try await keyForProfile(changed)
        }
        if let replacement = result.replacement {
            value.profiles[index].secret = replacement
            try persist(value)
            await credentials.remove(profile.secret)
        }
        return result.key
    }

    private func normalizedEndpoint(_ value: String) throws -> String {
        let input = value.trimmed
        let error = ApertureError("请输入 API 根地址，例如 https://api.openai.com/v1。", "Enter an API base URL such as https://api.openai.com/v1.",
            "API のベース URL を入力してください（例：https://api.openai.com/v1）。")
        guard input.utf16.count <= 1500, var url = URLComponents(string: input),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { throw error }
        url.scheme = scheme
        url.host = host.lowercased()
        while url.percentEncodedPath.last == "/" { url.percentEncodedPath.removeLast() }
        guard !["/chat/completions", "/responses", "/messages", "/models"].contains(where: { url.path.hasSuffix($0) }),
              let result = url.url?.absoluteString else { throw error }
        return result
    }

    private func state() throws -> State {
        try cipher?.requireUnlocked()
        if let loaded, records != nil { return loaded }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try attachments.prepare()
        let initial = try openRecords()
        loaded = initial
        return initial
    }

    private func database() throws -> LocalRecords {
        _ = try state()
        guard let records else { throw CocoaError(.fileReadUnknown) }
        return records
    }

    private func read<T: Decodable>(_ type: T.Type, kind: LocalRecords.Kind, owner: String,
                                    in database: LocalRecords) throws -> T? {
        var value: T?
        try database.readRows(kind, owner: owner) { row in value = try JSONDecoder().decode(type, from: row.data) }
        return value
    }

    private func withMessages(_ summary: Conversation, in database: LocalRecords, cancellable: Bool = false) throws -> Conversation {
        var item = summary
        if let recentMessages, recentMessages.id == summary.id {
            item.messages = recentMessages.messages
        } else {
            let decoder = JSONDecoder()
            try database.readRows(.message, owner: database.key(summary.id)) { row in
                if cancellable { try Task.checkCancellation() }
                guard row.slot == item.messages.count else { throw CocoaError(.fileReadCorruptFile) }
                item.messages.append(try decoder.decode(Message.self, from: row.data))
            }
        }
        return item
    }

    private func openRecords() throws -> State {
        let legacy: State
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let header = try handle.read(upToCount: 16)
            if header == Data("SQLite format 3\0".utf8) {
                let database = try LocalRecords(file: file, cipher: cipher)
                let value = try read(database)
                records = database
                return value
            }
            try handle.seek(toOffset: 0)
            let data = try handle.readToEnd() ?? Data()
            legacy = try JSONDecoder().decode(State.self, from: cipher?.open(data, scope: "conversations") ?? data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            legacy = State()
        }
        let temporary = directory.appendingPathComponent("\(newID()).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try seed(legacy, at: temporary)
        guard rename(temporary.path, file.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let database = try LocalRecords(file: file, cipher: cipher)
        let value = try read(database)
        records = database
        return value
    }

    private func seed(_ state: State, at file: URL) throws {
        let database = try LocalRecords(file: file, cipher: cipher, create: true)
        try database.transaction {
            try database.write(Settings(state), kind: .settings)
            for item in state.conversations.reversed() {
                let record = ConversationRecord(item, index: ConversationHistoryIndex(item))
                try database.write(record, kind: .conversation, owner: database.key(item.id), moveToEnd: true)
                try writeMessages(item, replacing: nil, in: database)
            }
            for (key, draft) in state.drafts ?? [:] {
                try database.write(DraftRecord(key: key, draft: draft), kind: .draft, owner: database.key(key))
            }
            for usage in state.usage ?? [] {
                try database.writeUsage(usage)
            }
        }
    }

    private func read(_ database: LocalRecords) throws -> State {
        let decoder = JSONDecoder()
        var config: Settings?
        try database.readRows(.settings) { row in config = try decoder.decode(Settings.self, from: row.data) }
        guard let config else { throw CocoaError(.fileReadCorruptFile) }
        var conversations: [Conversation] = []
        var indexes: [String: ConversationHistoryIndex] = [:]
        try database.readRows(.conversation, newestFirst: true) { row in
            let item = try decoder.decode(ConversationRecord.self, from: row.data)
            conversations.append(item.summary)
            indexes[item.summary.id] = item.index
        }
        historyIndexes = indexes
        summariesByID = Dictionary(conversations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        recentMessages = nil
        return State(profiles: config.profiles, conversations: conversations, lastModel: config.lastModel,
                     newChatOptions: config.newChatOptions, webSearch: config.webSearch, webSearchSecret: config.webSearchSecret)
    }

    private func persist(_ value: State, changing ids: Set<String> = [],
                         writing change: (item: Conversation, previous: Conversation?)? = nil,
                         removingDrafts: Set<String> = [], savingDraft: (key: String, draft: SavedDraft)? = nil,
                         addingUsage: [UsageRecord] = [], removingUsage: Set<String> = [], promote: String? = nil) throws {
        let database = try database()
        guard let old = loaded else { throw CocoaError(.fileWriteUnknown) }
        let config = Settings(value)
        let changedSettings = config != Settings(old)
        if !changedSettings && ids.isEmpty && removingDrafts.isEmpty && savingDraft == nil &&
            addingUsage.isEmpty && removingUsage.isEmpty { return }
        let index = change.map { ConversationHistoryIndex($0.item) }
        let updated = value.conversations.filter { ids.contains($0.id) }
        let removed = ids.subtracting(updated.map(\.id))
        let previous = Dictionary(old.conversations.filter { ids.contains($0.id) }.map { ($0.id, $0) },
                                  uniquingKeysWith: { first, _ in first })
        do {
            try database.transaction {
                if changedSettings { try database.write(config, kind: .settings) }
                for item in updated {
                    let promote = item.id == promote && old.conversations.first?.id != promote
                    let newIndex = item.id == change?.item.id ? index : historyIndexes[item.id]
                    if promote || item != previous[item.id] || newIndex != historyIndexes[item.id] {
                        let record = ConversationRecord(item, index: newIndex)
                        try database.write(record, kind: .conversation, owner: database.key(item.id), moveToEnd: promote)
                    }
                }
                if let change { try writeMessages(change.item, replacing: change.previous, in: database) }
                for id in removed {
                    let owner = try database.key(id)
                    try database.remove(.message, owner: owner)
                    try database.remove(.conversation, owner: owner)
                }
                for key in removingDrafts { try database.remove(.draft, owner: database.key(key)) }
                if let (key, draft) = savingDraft {
                    try database.write(DraftRecord(key: key, draft: draft), kind: .draft, owner: database.key(key))
                }
                for record in addingUsage { try database.writeUsage(record) }
                for id in removingUsage { try database.removeUsage(id) }
            }
        } catch {
            // Reopen after an I/O failure. SQLite may keep a renamed file read-only.
            records = nil
            recentMessages = nil
            throw error
        }
        loaded = value
        for item in updated { summariesByID[item.id] = item }
        if let change {
            recentMessages = (change.item.id, change.item.messages)
            historyIndexes[change.item.id] = index
        }
        for id in removed {
            summariesByID[id] = nil
            historyIndexes[id] = nil
            if recentMessages?.id == id { recentMessages = nil }
        }
    }

    private func writeMessages(_ item: Conversation, replacing previous: Conversation?, in database: LocalRecords) throws {
        let owner = try database.key(item.id)
        let oldMessages = previous?.messages ?? []
        if item.messages != oldMessages {
            for index in item.messages.indices where index >= oldMessages.count || item.messages[index] != oldMessages[index] {
                try database.write(item.messages[index], kind: .message, owner: owner, slot: index)
            }
            if item.messages.count < oldMessages.count {
                try database.remove(.message, owner: owner, from: item.messages.count)
            }
        }
    }

    private func attachmentIDs(in conversations: [Conversation]) -> Set<String> {
        Set(conversations.flatMap(\.allAttachments).map(\.id))
    }
}
