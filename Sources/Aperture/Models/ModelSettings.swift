import Foundation

enum ReasoningEffort: String, Codable, Sendable {
    case none, minimal, low, medium, high, xhigh, max, ultra, auto

    func title(in language: AppLanguage) -> String {
        switch self {
        case .none: language.text("关闭", "Off", "オフ")
        case .minimal: language.text("极低", "Minimal", "最小")
        case .low: language.text("低", "Low", "低")
        case .medium: language.text("中", "Medium", "中")
        case .high: language.text("高", "High", "高")
        case .xhigh: language.text("极高", "Extra high", "最高")
        case .max: language.text("最大", "Maximum", "最大")
        case .ultra: language.text("超高", "Ultra", "ウルトラ")
        case .auto: language.text("自动", "Automatic", "自動")
        }
    }
}

struct ReasoningSelection: Codable, Equatable, Sendable {
    var effort: ReasoningEffort?
    var tokens: Int?

    func title(in language: AppLanguage) -> String {
        if let effort { return effort.title(in: language) }
        if let tokens { return "\(tokens.formatted()) tokens" }
        return language.text("默认", "Default", "デフォルト")
    }
}

struct ModelSettings: Decodable, Sendable {
    struct Budget: Decodable, Sendable {
        let min: Int
        let max: Int
    }

    let contextWindow: Int?
    let efforts: [ReasoningEffort]
    let budget: Budget?

    func supports(_ selection: ReasoningSelection) -> Bool {
        if let effort = selection.effort { return efforts.contains(effort) }
        if let tokens = selection.tokens, let budget { return tokens >= budget.min && tokens <= budget.max }
        return false
    }
}

struct ModelSettingsKey: Hashable, Sendable {
    let selection: Selection
    let kind: ProviderKind
    let baseURL: String
    var reasoningHints: ReasoningHints? = nil
}
