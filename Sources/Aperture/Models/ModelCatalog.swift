import Foundation

enum ModelCapability: String, Codable, CaseIterable, Sendable {
    case imageInput, videoInput, reasoning, tools, webSearch

    func label(in language: AppLanguage) -> String {
        switch self {
        case .imageInput: language.text("图片输入", "Image input", "画像入力")
        case .videoInput: language.text("视频输入", "Video input", "動画入力")
        case .reasoning: language.text("推理", "Reasoning", "推論")
        case .tools: language.text("工具调用", "Tool calling", "ツール呼び出し")
        case .webSearch: language.text("联网搜索", "Web search", "ウェブ検索")
        }
    }
}

struct CatalogModel: Decodable, Sendable {
    let id: String
    let capabilities: Set<ModelCapability>
    let contextWindow: Int?
    var reasoningHints: ReasoningHints? = nil
}

struct ReasoningHints: Codable, Hashable, Sendable {
    var enabled: Bool
    var efforts: [String]?
    var parameter: String?
}

struct ModelGroup: Identifiable {
    let name: String
    let models: [String]

    var id: String { name }

    static func groups(for models: [String], fallback: String, terms: [String]) -> [Self] {
        let grouped = Dictionary(grouping: models) { brand(of: $0) ?? fallback }
        return grouped.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.compactMap { name in
            let modelTerms = terms.filter { !name.localizedCaseInsensitiveContains($0) }
            let matching = grouped[name, default: []].filter { ModelIDs.matches($0, terms: modelTerms) }
            return matching.isEmpty ? nil : Self(name: name, models: matching)
        }
    }

    private static func brand(of model: String) -> String? {
        let id = model.drop(while: { $0 == "~" }).lowercased()
        if let slash = id.firstIndex(of: "/") {
            let namespace = String(id[..<slash])
            if !namespace.isEmpty && !["models", "accounts", "projects"].contains(namespace) {
                return organizationNames[namespace] ?? namespace
            }
        }
        let family = String(id.prefix(while: \.isLetter))
        return familyNames[family]
    }

    private static let organizationNames = [
        "alibaba": "Alibaba", "amazon": "Amazon", "anthropic": "Anthropic", "cohere": "Cohere",
        "deepseek": "DeepSeek", "deepseek-ai": "DeepSeek", "google": "Google", "meta": "Meta",
        "meta-llama": "Meta", "microsoft": "Microsoft", "mistralai": "Mistral AI", "moonshotai": "Moonshot AI",
        "nvidia": "NVIDIA", "openai": "OpenAI", "openrouter": "OpenRouter", "qwen": "Qwen",
        "x-ai": "xAI", "z-ai": "Z.ai"
    ]

    private static let familyNames = [
        "chatgpt": "OpenAI", "claude": "Anthropic", "codestral": "Mistral AI", "deepseek": "DeepSeek",
        "gemini": "Google", "gemma": "Google", "glm": "Z.ai", "gpt": "OpenAI", "grok": "xAI",
        "kimi": "Moonshot AI", "llama": "Meta", "mistral": "Mistral AI", "mixtral": "Mistral AI", "qwen": "Qwen"
    ]
}
