import Foundation

struct TokenUsage: Codable, Equatable, Sendable {
    let inputTokens: Int?
    let outputTokens: Int?
    let totalTokens: Int?
    var cacheReadTokens: Int? = nil
    var cacheWriteTokens: Int? = nil
    var reasoningTokens: Int? = nil
    var costUSD: Double? = nil
}

struct UsageRecord: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let date: Date
    let provider: ProviderKind
    let model: String
    let status: Message.Status
    let tokens: TokenUsage?
    var profileID: String? = nil
    var purpose: UsagePurpose? = nil
    var metrics: UsageMetrics? = nil
}

struct UsageReport {
    struct Totals: Equatable {
        private(set) var requests = 0
        private(set) var completed = 0
        private(set) var stopped = 0
        private(set) var failed = 0
        private(set) var reported = 0
        private(set) var input: Int?
        private(set) var output: Int?
        private(set) var tokens: Int?

        mutating func add(_ record: UsageRecord) {
            requests += 1
            switch record.status {
            case .complete: completed += 1
            case .stopped: stopped += 1
            case .error: failed += 1
            }
            guard let usage = record.tokens else { return }
            if let count = usage.inputTokens { input = (input ?? 0) + count }
            if let count = usage.outputTokens { output = (output ?? 0) + count }
            if let count = usage.totalTokens {
                tokens = (tokens ?? 0) + count
                reported += 1
            }
        }
    }

    struct Day: Identifiable {
        let date: Date
        let totals: Totals
        var id: Date { date }
    }

    struct Model: Identifiable {
        struct Key: Hashable {
            let provider: ProviderKind
            let name: String
        }

        let id: Key
        let totals: Totals
    }

    let today: Date
    let calendar: Calendar
    let totals: Totals
    let daily: [Day]
    let activity: [[Day]]
    let models: [Model]
    let activeDays: Int

    init(records: [UsageRecord], days: Int, activityWeeks: Int = 13,
         now: Date = .now, calendar: Calendar = .current) {
        self.calendar = calendar
        today = calendar.startOfDay(for: now)
        let reportStart = calendar.date(byAdding: .day, value: 1 - days, to: today) ?? today
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        let activityStart = calendar.date(byAdding: .weekOfYear, value: 1 - activityWeeks, to: weekStart) ?? weekStart
        var totals = Totals()
        var byDay: [Date: Totals] = [:]
        var byModel: [Model.Key: Totals] = [:]
        for record in records where record.date >= min(reportStart, activityStart) && record.date <= now {
            let date = calendar.startOfDay(for: record.date)
            byDay[date, default: Totals()].add(record)
            if date >= reportStart {
                totals.add(record)
                byModel[.init(provider: record.provider, name: record.model), default: Totals()].add(record)
            }
        }

        func day(from start: Date, offset: Int) -> Day {
            let date = calendar.date(byAdding: .day, value: offset, to: start) ?? start
            return Day(date: date, totals: byDay[date] ?? Totals())
        }

        self.totals = totals
        daily = (0..<days).map { day(from: reportStart, offset: $0) }
        activeDays = daily.count { $0.totals.requests > 0 }
        activity = (0..<activityWeeks).map { week in
            (0..<7).map { day(from: activityStart, offset: week * 7 + $0) }
        }
        models = byModel.map(Model.init).sorted { lhs, rhs in
            if lhs.totals.requests != rhs.totals.requests { return lhs.totals.requests > rhs.totals.requests }
            if lhs.id.name != rhs.id.name { return lhs.id.name < rhs.id.name }
            return lhs.id.provider.rawValue < rhs.id.provider.rawValue
        }
    }
}
