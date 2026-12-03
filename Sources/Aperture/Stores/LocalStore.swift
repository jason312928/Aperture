import Foundation

actor LocalStore {
    private struct StoredProfile: Codable {
        var id: String
        var name: String
        var kind: ProviderKind
        var baseURL: String
        var models: [String]
        var secret: String?
        var modelCapabilities: [String: Set<ModelCapability>]?

        var profile: Profile {
            Profile(id: id, name: name, kind: kind, baseURL: baseURL, models: models,
                    hasKey: !(secret?.isEmpty ?? true), modelCapabilities: modelCapabilities)
        }
    }

    private struct State: Codable {
        var profiles: [StoredProfile] = []
        var conversations: [Conversation] = []
        var usage: [UsageRecord]?
    }

    nonisolated let attachments: AttachmentFiles
    private let directory: URL
    private let file: URL
    private var loaded: State?
    private var credentials = Credentials()

    init(directory: URL = LocalStore.defaultDirectory) {
        self.directory = directory
        file = directory.appendingPathComponent("aperture.json")
        attachments = AttachmentFiles(directory: directory.appendingPathComponent("attachments", isDirectory: true))
    }

    static let defaultDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Aperture", isDirectory: true)

    func snapshot() throws -> (profiles: [Profile], conversations: [Conversation], usage: [UsageRecord]) {
        let state = try state()
        return (state.profiles.map(\.profile), state.conversations, state.usage ?? [])
    }

    func conversation(_ item: Conversation, recording usage: UsageRecord? = nil) throws {
        var state = try state()
        for attachment in item.messages.flatMap({ $0.attachments ?? [] }) {
            _ = try attachments.metadata(for: attachment.id)
        }
        var updated = item
        if let current = state.conversations.first(where: { $0.id == item.id }) { updated.title = current.title }
        state.conversations.removeAll { $0.id == item.id }
        state.conversations.insert(updated, at: 0)
        if let usage {
            var records = state.usage ?? []
            if !records.contains(where: { $0.id == usage.id }) { records.append(usage) }
            state.usage = records
        }
        try persist(state)
    }

    func renameConversation(_ id: String, title: String) throws {
        var state = try state()
        guard let index = state.conversations.firstIndex(where: { $0.id == id }) else { return }
        state.conversations[index].title = title
        try persist(state)
    }

    func deleteConversation(_ id: String) throws {
        var state = try state()
        let removed = state.conversations.filter { $0.id == id }
        state.conversations.removeAll { $0.id == id }
        try persist(state)
        let retained = attachmentIDs(in: state.conversations)
        for attachmentID in attachmentIDs(in: removed).subtracting(retained) {
            attachments.remove(attachmentID)
        }
    }

    func removeAttachment(_ id: String) throws {
        if try !attachmentIDs(in: state().conversations).contains(id) { attachments.remove(id) }
    }

    func storeAttachment(_ data: Data, name: String, mediaType: String) throws -> Attachment {
        _ = try state()
        return try attachments.save(data, name: name, mediaType: mediaType)
    }

    func storeAttachment(_ url: URL, maxSize: Int) throws -> Attachment {
        _ = try state()
        let name = url.lastPathComponent
        let (data, mediaType) = try attachments.readSource(url, maxSize: maxSize)
        return try attachments.save(data, name: name, mediaType: mediaType)
    }

    func saveProfile(_ draft: ProfileDraft) throws -> Profile {
        var state = try state()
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

        let index = state.profiles.firstIndex { $0.id == draft.id }
        let old = index.map { state.profiles[$0] }
        let oldReference = old?.secret
        let sameEndpoint = old?.baseURL == baseURL && old?.kind == draft.kind
        let created = draft.clearKey || key.isEmpty ? nil : try credentials.seal(key)
        let reference = draft.clearKey ? nil : created ?? (sameEndpoint ? oldReference : nil)
        let modelIDs = Set(models)
        let capabilities = draft.modelCapabilities.filter { modelIDs.contains($0.key) && !$0.value.isEmpty }
        let updated = StoredProfile(id: old?.id ?? newID(), name: name, kind: draft.kind,
                                    baseURL: baseURL, models: models, secret: reference,
                                    modelCapabilities: capabilities.isEmpty ? nil : capabilities)
        if let index { state.profiles[index] = updated } else { state.profiles.append(updated) }
        do {
            try persist(state)
        } catch {
            credentials.remove(created)
            throw error
        }
        if oldReference != reference { credentials.remove(oldReference) }
        return updated.profile
    }

    func deleteProfile(_ id: String) throws {
        var state = try state()
        let old = state.profiles.first { $0.id == id }
        state.profiles.removeAll { $0.id == id }
        try persist(state)
        credentials.remove(old?.secret)
    }

    func connection(_ draft: ProfileDraft) throws -> AIConnection {
        let baseURL = try normalizedEndpoint(draft.baseURL)
        let stored = try state().profiles.first { $0.id == draft.id }
        let sameEndpoint = stored?.kind == draft.kind && stored?.baseURL == baseURL
        var key = draft.apiKey.trimmed
        guard key.utf16.count <= 12_000 else { throw ApertureError("API Key 太长。", "The API key is too long.", "API キーが長すぎます。") }
        if draft.clearKey { key = "" }
        else if key.isEmpty && sameEndpoint { key = try credentials.read(stored?.secret) }
        return AIConnection(kind: draft.kind, baseURL: baseURL, apiKey: key)
    }

    func connection(_ selection: Selection) throws -> AIConnection {
        guard let profile = try state().profiles.first(where: { $0.id == selection.profileId }),
              profile.models.contains(selection.model) else {
            throw ApertureError("所选模型已失效，请重新选择。", "The selected model is unavailable. Select a model again.", "選択したモデルは利用できません。別のモデルを選択してください。")
        }
        return AIConnection(kind: profile.kind, baseURL: profile.baseURL, apiKey: try credentials.read(profile.secret))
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
        if let loaded { return loaded }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let initial: State
        do {
            initial = try JSONDecoder().decode(State.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            initial = State()
        }
        try attachments.prepare()
        loaded = initial
        return initial
    }

    private func persist(_ value: State) throws {
        let data = try JSONEncoder().encode(value)
        let temporary = directory.appendingPathComponent("\(newID()).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw ApertureError("无法写入 Aperture 本地数据。", "Could not write Aperture’s local data.", "Aperture のローカルデータを保存できませんでした。") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        guard rename(temporary.path, file.path) == 0 else {
            throw ApertureError("无法写入 Aperture 本地数据。", "Could not write Aperture’s local data.", "Aperture のローカルデータを保存できませんでした。")
        }
        loaded = value
    }

    private func attachmentIDs(in conversations: [Conversation]) -> Set<String> {
        Set(conversations.flatMap(\.messages).flatMap { ($0.attachments ?? []).map(\.id) })
    }
}
