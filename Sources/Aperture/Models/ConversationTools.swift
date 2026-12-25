import Foundation

enum ReplyRating: Int, Codable, Sendable {
    case helpful = 1, unhelpful = -1
}

struct ContextSummary: Codable, Equatable, Sendable {
    let through: String
    let text: String
}

struct ConversationOrganization: Codable, Equatable, Sendable {
    var pinned = false
    var archived = false
    var folder: String?
    var tags: [String] = []
    var trashedAt: Date?
}

enum HistoryChange: Sendable {
    case pin(Bool), archive(Bool), trash, restore, purge

    func apply(to item: inout Conversation) {
        var organization = item.organization ?? ConversationOrganization()
        switch self {
        case .pin(let pinned): organization.pinned = pinned
        case .archive(let archived): organization.archived = archived
        case .trash: organization.trashedAt = .now
        case .restore: organization.trashedAt = nil
        case .purge: break
        }
        item.organization = organization
    }
}

struct GenerationOptions: Codable, Equatable, Sendable {
    var system: String?
    var temperature: Double?
    var topP: Double?
    var maxOutputTokens: Int?
    var stopSequences: [String]?
    var customJSON: String?
    var automaticCompaction: Bool?
}

struct WebSource: Codable, Equatable, Identifiable, Sendable {
    let id: Int
    let url: String
    let title: String
    var snippet: String?
}

enum SearchEngine: String, CaseIterable, Codable, Identifiable, Sendable {
    case pageOnly, brave, tavily, searxng
    var id: Self { self }
    var title: String {
        switch self {
        case .pageOnly: "URL"
        case .brave: "Brave"
        case .tavily: "Tavily"
        case .searxng: "SearXNG"
        }
    }
}

struct WebSearchConnection: Encodable, Sendable {
    let engine: SearchEngine
    let endpoint: String?
    let apiKey: String?
}

struct WebSearchPreferences: Codable, Equatable, Sendable {
    var engine = SearchEngine.pageOnly
    var endpoint = ""
    var hasKey = false
}

struct ChatRequestOptions: Encodable, Sendable {
    var generation: GenerationOptions?
    var search: WebSearchConnection?
    var continuation: String?
    var priorSources: [WebSource]?
    var allowsReplyFiles: Bool = true
}

struct SavedDraft: Codable, Equatable, Sendable {
    let text: String
    let attachments: [Attachment]
}

struct QueuedMessage: Codable, Equatable, Sendable {
    let message: Message
    let selection: Selection
    let reasoning: ReasoningSelection?
}

struct ConversationTransfer: Sendable {
    var conversation: Conversation
    var draft: SavedDraft?
    let usage: [UsageRecord]
    var removedUsageIDs: Set<String> = []
}

extension Message {
    private var alternateMessages: [Message] {
        (otherVersions ?? []) + (edits?.alternatives.flatMap { $0 } ?? [])
    }

    var allAttachments: [Attachment] { (attachments ?? []) + alternateMessages.flatMap(\.allAttachments) }
    var usageIDs: Set<String> {
        Set([usageRecordID].compactMap { $0 }).union(alternateMessages.flatMap(\.usageIDs))
    }

    mutating func replaceAttachments(_ replacements: [String: Attachment]) {
        attachments = attachments?.map { replacements[$0.id] ?? $0 }
        for index in otherVersions?.indices ?? 0..<0 {
            otherVersions?[index].replaceAttachments(replacements)
        }
        if var history = edits {
            for branch in history.alternatives.indices {
                for index in history.alternatives[branch].indices {
                    history.alternatives[branch][index].replaceAttachments(replacements)
                }
            }
            edits = history
        }
    }
}

extension Conversation {
    var allAttachments: [Attachment] {
        messages.flatMap(\.allAttachments) + (queued ?? []).flatMap { $0.message.allAttachments }
    }

    var usageIDs: Set<String> { Set(messages.flatMap(\.usageIDs)) }

    mutating func replaceAttachments(_ replacements: [String: Attachment]) {
        for index in messages.indices { messages[index].replaceAttachments(replacements) }
        queued = queued?.map { entry in
            var message = entry.message
            message.replaceAttachments(replacements)
            return QueuedMessage(message: message, selection: entry.selection, reasoning: entry.reasoning)
        }
    }
}

struct HistorySearchHit: Equatable, Sendable {
    let messageID: String?
    let snippet: String?
}

struct ConversationHistoryIndex: Codable, Equatable, Sendable {
    let models: Set<String>
    let hasAttachment: Bool
    let attachmentIDs: Set<String>
    let usageIDs: Set<String>

    init(_ item: Conversation) {
        models = Set(item.messages.compactMap(\.model))
        attachmentIDs = Set(item.messages.flatMap { $0.allAttachments.map(\.id) })
        hasAttachment = !attachmentIDs.isEmpty
        usageIDs = item.usageIDs
    }
}

extension Message {
    /// Versions are flat snapshots. The message ID stays stable for search, links and context.
    var versionCount: Int { (otherVersions?.count ?? 0) + 1 }
    var versionIndex: Int { selectedVersion ?? 0 }

    mutating func appendVersion(_ response: Message) {
        let versions = allVersions
        let stableID = id
        self = response.snapshot
        id = stableID
        otherVersions = versions
        selectedVersion = versions.count
    }

    mutating func continueVersion(with response: Message) {
        let versions = otherVersions
        let index = selectedVersion
        let stableID = id
        self = response.snapshot
        id = stableID
        otherVersions = versions
        selectedVersion = index
    }

    mutating func chooseVersion(_ index: Int) {
        guard index != versionIndex, (0..<versionCount).contains(index) else { return }
        var versions = allVersions
        let stableID = id
        self = versions.remove(at: index)
        id = stableID
        otherVersions = versions
        selectedVersion = index
    }

    private var allVersions: [Message] {
        var versions = otherVersions ?? []
        versions.insert(snapshot, at: min(versionIndex, versions.count))
        return versions
    }

    private var snapshot: Self {
        var value = self
        value.otherVersions = nil
        value.selectedVersion = nil
        return value
    }
}

extension Conversation {
    var isTrashed: Bool { organization?.trashedAt != nil }
    var isArchived: Bool { organization?.archived == true }
    var isPinned: Bool { organization?.pinned == true }

    mutating func appendEdit(at index: Int, text: String) {
        var revised = messages[index]
        var history = revised.edits ?? MessageEdits(selected: 0, alternatives: [])
        history.alternatives.insert(editSnapshot(at: index), at: history.selected)
        history.selected = history.alternatives.count
        revised.edits = history
        revised.content = text
        revised.sentAt = .now
        revised.excludedFromContext = nil
        replaceEdit(at: index, with: [revised])
    }

    mutating func chooseEdit(_ selected: Int, at index: Int) {
        guard var history = messages[index].edits, selected != history.selected,
              (0...history.alternatives.count).contains(selected) else { return }
        history.alternatives.insert(editSnapshot(at: index), at: history.selected)
        var restored = history.alternatives.remove(at: selected)
        guard !restored.isEmpty else { return }
        history.selected = selected
        restored[0].edits = history
        replaceEdit(at: index, with: restored)
    }

    private func editSnapshot(at index: Int) -> [Message] {
        var snapshot = Array(messages[index...])
        snapshot[0].edits = nil
        return snapshot
    }

    private mutating func replaceEdit(at index: Int, with branch: [Message]) {
        invalidateSummary(at: index)
        messages.replaceSubrange(index..., with: branch)
        invalidateContextCounts(startingAt: index)
        unreadReplyID = nil
    }

    func search(_ query: String) -> HistorySearchHit? {
        let needle = query.trimmed
        guard !needle.isEmpty else { return nil }
        for message in messages.reversed() {
            if Task.isCancelled { return nil }
            guard let range = message.content.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
            let lower = message.content.index(range.lowerBound, offsetBy: -36, limitedBy: message.content.startIndex) ?? message.content.startIndex
            let upper = message.content.index(range.upperBound, offsetBy: 55, limitedBy: message.content.endIndex) ?? message.content.endIndex
            let excerpt = message.content[lower..<upper].split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return HistorySearchHit(messageID: message.id, snippet: (lower == message.content.startIndex ? "" : "…") + excerpt + (upper == message.content.endIndex ? "" : "…"))
        }
        guard !Task.isCancelled else { return nil }
        if title.localizedCaseInsensitiveContains(needle) {
            return HistorySearchHit(messageID: nil, snippet: nil)
        }
        return nil
    }

    func contextMessages(through end: Int? = nil) -> [Message] {
        Self.contextMessages(in: messages.prefix(end ?? messages.count), after: contextSummary)
    }

    static func contextMessages(in prefix: ArraySlice<Message>, after summary: ContextSummary?) -> [Message] {
        let offset = summary.flatMap { summary in prefix.firstIndex(where: { $0.id == summary.through }) }
        let remaining = offset.map { prefix.dropFirst($0 + 1) } ?? prefix[...]
        return remaining.filter { $0.excludedFromContext != true }
    }

    mutating func invalidateContextCounts(startingAt index: Int) {
        for position in messages.indices.dropFirst(max(0, index)) { messages[position].contextInput = nil }
    }

    mutating func invalidateSummary(at index: Int) {
        invalidateContextCounts(startingAt: index)
        if let through = contextSummary?.through,
           let last = messages.firstIndex(where: { $0.id == through }), index <= last {
            contextSummary = nil
            invalidateContextCounts(startingAt: 0)
        }
    }
}
