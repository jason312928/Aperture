import Foundation

enum ProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case compatible = "openai-compatible"
    case openAI = "openai"
    case anthropic
    case google

    var id: Self { self }

    func providerName(in language: AppLanguage) -> String {
        switch self {
        case .compatible: language.text("OpenAI 兼容", "OpenAI compatible", "OpenAI 互換")
        case .openAI: "OpenAI"
        case .anthropic: "Anthropic"
        case .google: "Gemini"
        }
    }

    func label(in language: AppLanguage) -> String {
        switch self {
        case .compatible: language.text("OpenAI 兼容（Chat Completions）", "OpenAI compatible (Chat Completions)", "OpenAI 互換（Chat Completions）")
        case .openAI: language.text("OpenAI（Responses）", "OpenAI (Responses)", "OpenAI（Responses）")
        case .anthropic: language.text("Anthropic（Messages）", "Anthropic (Messages)", "Anthropic（Messages）")
        case .google: language.text("Gemini（Generate Content）", "Gemini (Generate Content)", "Gemini（Generate Content）")
        }
    }
}

struct Profile: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    var kind: ProviderKind
    var baseURL: String
    var models: [String]
    var hasKey: Bool
    var modelCapabilities: [String: Set<ModelCapability>]? = nil
    var modelReasoning: [String: ReasoningHints]? = nil
    var modelContextWindows: [String: Int]? = nil
    var requireTouchID: Bool? = nil
    var hasLegacyBiometricKey: Bool? = nil

    func hints(for model: String) -> ReasoningHints? {
        modelReasoning?[model] ?? (modelCapabilities?[model]?.contains(.reasoning) == true ? ReasoningHints(enabled: true) : nil)
    }
}

struct ProfileDraft: Equatable, Sendable {
    var id: String?
    var kind: ProviderKind = .compatible
    var baseURL = ""
    var apiKey = ""
    var clearKey = false
    var name = "自定义连接"
    var models: [String] = []
    var modelCapabilities: [String: Set<ModelCapability>] = [:]
    var modelReasoning: [String: ReasoningHints] = [:]
    var modelContextWindows: [String: Int] = [:]
    var requireTouchID = false
}

enum ModelIDs {
    static let maximumLength = 200

    static func unique(_ ids: [String]) -> [String] {
        var seen: Set<String> = []
        return ids.map(\.trimmed).filter { seen.insert($0).inserted }
    }

    static func parse(_ text: String) -> [String] {
        unique(text.split { $0.isNewline || $0 == "," || $0 == "，" }.map(String.init))
            .filter { !$0.isEmpty }
    }

    static func searchTerms(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    static func matches(_ model: String, terms: [String]) -> Bool {
        terms.allSatisfy { model.localizedCaseInsensitiveContains($0) }
    }
}

struct Selection: Codable, Equatable, Hashable, Sendable {
    let profileId: String
    let model: String
}

struct Attachment: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case image, pdf, text, office }

    let id: String
    let name: String
    let size: Int
    let kind: Kind
    let mediaType: String

    var sizeLabel: String { Self.label(for: size) }
    static func label(for bytes: Int) -> String {
        if bytes >= 1_048_576 { return String(format: "%.1f MB", Double(bytes) / 1_048_576) }
        if bytes >= 1024 { return "\((bytes + 1023) / 1024) KB" }
        return "\(bytes) B"
    }
}

struct Message: Codable, Identifiable, Equatable, Sendable {
    enum Role: String, Codable, Sendable { case user, assistant }
    enum Status: String, Codable, Sendable { case complete, stopped, error }

    var id: String
    let role: Role
    var content: String
    var attachments: [Attachment]?
    var reasoning: String?
    var model: String?
    var status: Status?
    var error: String?
    var contextInput: ContextInput? = nil
    var sources: [WebSource]? = nil
    var rating: ReplyRating? = nil
    var otherVersions: [Message]? = nil
    var selectedVersion: Int? = nil
    var excludedFromContext: Bool? = nil
    var sentAt: Date? = nil
    var replyElapsed: Double? = nil
    var usageRecordID: String? = nil
    var edits: MessageEdits? = nil
}

struct MessageEdits: Codable, Equatable, Sendable {
    var selected: Int
    // Each alternative starts with the edited user message and ends at that branch's latest reply.
    var alternatives: [[Message]]
}

struct Conversation: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var title: String
    var updatedAt: Int64
    var selection: Selection?
    var messages: [Message]
    var unreadReplyID: String? = nil
    var reasoningSelection: ReasoningSelection? = nil
    var organization: ConversationOrganization? = nil
    var generationOptions: GenerationOptions? = nil
    var contextSummary: ContextSummary? = nil
    var searchEnabled: Bool? = nil
    var queued: [QueuedMessage]? = nil

    var date: Date { Date(timeIntervalSince1970: Double(updatedAt) / 1000) }
}

struct ApertureError: LocalizedError {
    let message: String

    init(_ message: String) { self.message = message }

    init(_ chinese: String, _ english: String, _ japanese: String) {
        message = AppLanguage.current.text(chinese, english, japanese)
    }

    var errorDescription: String? { message }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

func newID() -> String { UUID().uuidString.lowercased() }
