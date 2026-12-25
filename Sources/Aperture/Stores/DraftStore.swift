import Foundation
import Observation

@MainActor @Observable
final class DraftStore {
    struct Item: Identifiable, Equatable {
        let id: String
        let name: String
        var attachment: Attachment?
    }

    enum Input {
        case file(URL)
        case clipboardImage(ClipboardImage)
        var name: String {
            switch self {
            case .file(let url): url.lastPathComponent
            case .clipboardImage(let image): image.name
            }
        }
    }

    @ObservationIgnored var didChange: ((String) -> Void)?
    private var closed = false
    private var texts: [String: String] = [:]
    private var transfers: [String: Int] = [:]
    private var files: [String: [Item]] = [:]
    @ObservationIgnored private var imports: [String: Task<Void, Never>] = [:]

    func text(for key: String) -> String { texts[key, default: ""] }
    func setText(_ text: String, for key: String) {
        guard !closed else { return }
        guard text != self.text(for: key) else { return }
        texts[key] = text.isEmpty ? nil : text
        didChange?(key)
    }
    func snapshot(for key: String) -> SavedDraft? {
        let text = text(for: key)
        let attachments = items(for: key).compactMap(\.attachment)
        return text.isEmpty && attachments.isEmpty ? nil : SavedDraft(text: text, attachments: attachments)
    }

    func restore(_ saved: [String: SavedDraft]) {
        for (key, draft) in saved where texts[key] == nil && files[key] == nil {
            texts[key] = draft.text
            files[key] = draft.attachments.map { Item(id: $0.id, name: $0.name, attachment: $0) }
        }
    }

    func items(for key: String) -> [Item] { files[key, default: []] }
    func preparing(_ key: String) -> Bool {
        transfers[key, default: 0] > 0 || items(for: key).contains { $0.attachment == nil }
    }

    func beginTransfer(_ key: String) { transfers[key, default: 0] += 1 }
    func endTransfer(_ key: String) {
        if transfers[key, default: 0] <= 1 { transfers.removeValue(forKey: key) }
        else { transfers[key, default: 0] -= 1 }
    }

    func clear(_ key: String, notify: Bool = true) {
        texts.removeValue(forKey: key)
        files.removeValue(forKey: key)
        if notify { didChange?(key) }
    }

    func discard(_ key: String, store: LocalStore) {
        let attachments = items(for: key).compactMap(\.attachment)
        clear(key)
        Task {
            for attachment in attachments { try? await store.removeAttachment(attachment.id) }
        }
    }

    func close(store: LocalStore) async {
        closed = true
        let attachments = files.values.flatMap { $0.compactMap(\.attachment) }
        files.removeAll()
        texts.removeAll()
        transfers.removeAll()
        let pending = Array(imports.values)
        for task in pending { task.cancel() }
        for task in pending { await task.value }
        for attachment in attachments { try? await store.removeAttachment(attachment.id) }
    }

    func remove(_ item: Item, from key: String, store: LocalStore) {
        files[key]?.removeAll { $0.id == item.id }
        didChange?(key)
        if let file = item.attachment { Task { try? await store.removeAttachment(file.id) } }
    }

    func add(_ inputs: [Input], to key: String, store: LocalStore, report: @escaping (String) -> Void) {
        guard !closed, !inputs.isEmpty else { return }
        let count = max(0, AttachmentFiles.maxCount - items(for: key).count)
        let pending = inputs.prefix(count).map { (Item(id: newID(), name: $0.name), $0) }
        files[key, default: []].append(contentsOf: pending.map(\.0))
        let limitError = inputs.count > count ? AppLanguage.current.text("每条消息最多添加 8 个附件。", "Each message can contain up to 8 attachments.",
            "1 件のメッセージに最大 8 個のファイルを添付できます。") : ""
        report(limitError)
        guard !pending.isEmpty else { return }
        let previous = imports[key]
        imports[key] = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            var errors = limitError.isEmpty ? [] : [limitError]
            for (item, input) in pending {
                guard self.items(for: key).contains(where: { $0.id == item.id }) else { continue }
                let used = self.items(for: key).compactMap(\.attachment).reduce(0) { $0 + $1.size }
                do {
                    let saved: Attachment
                    switch input {
                    case .file(let url):
                        saved = try await store.storeAttachment(url, maxSize: AttachmentFiles.maxMessage - used)
                    case .clipboardImage(let image):
                        let data = try await Task.detached(priority: .userInitiated) {
                            try image.prepare()
                        }.value
                        guard data.count <= AttachmentFiles.maxFile else { throw ApertureError("剪贴板图片超过 16 MB。", "The clipboard image exceeds 16 MB.",
                            "クリップボードの画像は 16 MB を超えています。") }
                        guard used + data.count <= AttachmentFiles.maxMessage else {
                            throw ApertureError("每条消息的附件合计最多 24 MB。", "Attachments can total up to 24 MB per message.",
                                "1 件のメッセージに添付できるファイルは合計 24 MB までです。")
                        }
                        saved = try await store.storeAttachment(data, name: item.name, mediaType: image.outputType.preferredMIMEType ?? "image/png")
                    }
                    if let index = self.files[key]?.firstIndex(where: { $0.id == item.id }) {
                        self.files[key]?[index].attachment = saved
                        self.didChange?(key)
                    } else {
                        try? await store.removeAttachment(saved.id)
                    }
                } catch {
                    self.remove(item, from: key, store: store)
                    errors.append(error.localizedDescription)
                }
            }
            if !errors.isEmpty { report(errors.joined(separator: " ")) }
        }
    }
}
