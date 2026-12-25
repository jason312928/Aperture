import Foundation

enum UsagePurpose: String, Codable, Sendable {
    case chat, compaction, evaluation
}

struct ResponseTelemetry: Codable, Equatable, Sendable {
    let remainingRequests: Int?
    let remainingTokens: Int?
    let statusCode: Int?
}

struct UsageMetrics: Codable, Equatable, Sendable {
    let duration: Double
    let firstToken: Double?
    let attempts: Int
    var response: ResponseTelemetry?

    func tokensPerSecond(_ tokens: TokenUsage?) -> Double? {
        guard let tokens = tokens?.outputTokens, let firstToken, duration > firstToken else { return nil }
        return Double(tokens) / (duration - firstToken)
    }
}

struct UsageRate: Codable, Equatable, Sendable {
    let input: Double
    let output: Double
    var cachedInput: Double?
    var cacheWrite: Double?

    func estimate(_ usage: TokenUsage) -> Double? {
        guard let inputTokens = usage.inputTokens, let outputTokens = usage.outputTokens else { return nil }
        let cached = min(inputTokens, usage.cacheReadTokens ?? 0)
        let written = min(inputTokens - cached, usage.cacheWriteTokens ?? 0)
        return (Double(inputTokens - cached - written) * input +
                Double(cached) * (cachedInput ?? input) +
                Double(written) * (cacheWrite ?? input) + Double(outputTokens) * output) / 1_000_000
    }
}

extension Selection {
    var pricingKey: String { profileId + "/" + model }
}

extension UsageRecord {
    func cost(rates: [String: UsageRate]) -> Double? {
        guard let tokens else { return nil }
        if let reported = tokens.costUSD { return reported }
        guard let profileID else { return nil }
        return rates[Selection(profileId: profileID, model: model).pricingKey]?.estimate(tokens)
    }

    static func csv(_ records: [Self], rates: [String: UsageRate]) -> String {
        let header = "date,connection_id,provider,model,status,purpose,input_tokens,output_tokens,total_tokens,cached_input_tokens,cache_write_tokens,reasoning_tokens,cost_usd,cost_source,duration_s,first_token_s,output_tokens_per_s,attempts,http_status,remaining_requests,remaining_tokens"
        let formatter = ISO8601DateFormatter()
        let rows = records.map { record -> String in
            let cost = record.cost(rates: rates)
            let fields = [
                formatter.string(from: record.date), record.profileID ?? "", record.provider.rawValue,
                record.model, record.status.rawValue, record.purpose?.rawValue ?? "chat",
                text(record.tokens?.inputTokens), text(record.tokens?.outputTokens), text(record.tokens?.totalTokens),
                text(record.tokens?.cacheReadTokens), text(record.tokens?.cacheWriteTokens), text(record.tokens?.reasoningTokens),
                text(cost), cost == nil ? "" : record.tokens?.costUSD != nil ? "reported" : "estimated",
                text(record.metrics?.duration), text(record.metrics?.firstToken), text(record.metrics?.tokensPerSecond(record.tokens)),
                text(record.metrics?.attempts), text(record.metrics?.response?.statusCode),
                text(record.metrics?.response?.remainingRequests), text(record.metrics?.response?.remainingTokens)
            ]
            return fields.map(csvCell).joined(separator: ",")
        }
        return ([header] + rows).joined(separator: "\r\n") + "\r\n"
    }

    private static func text<T>(_ value: T?) -> String { value.map { String(describing: $0) } ?? "" }

    private static func csvCell(_ value: String) -> String {
        let safe = value.first.map { "=+-@\t\r\n".contains($0) } == true ? "'" + value : value
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

struct EvaluationResult: Identifiable, Sendable {
    var id: String { usage.id }
    let prompt: String
    let selection: Selection
    let reply: String
    let error: String?
    let usage: UsageRecord
}

extension Duration {
    var secondsValue: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
