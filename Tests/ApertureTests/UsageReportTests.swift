import Foundation
import XCTest
@testable import Aperture

final class UsageReportTests: XCTestCase {
    func testReportKeepsMissingTokenFieldsAndRealZerosDistinct() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        calendar.firstWeekday = 2
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 10))!
        func record(_ offset: Int, _ provider: ProviderKind, _ status: Message.Status, _ tokens: TokenUsage?) -> UsageRecord {
            UsageRecord(id: UUID().uuidString, date: calendar.date(byAdding: .day, value: offset, to: now)!,
                        provider: provider, model: "same-name", status: status, tokens: tokens)
        }
        let records = [
            record(0, .compatible, .complete, TokenUsage(inputTokens: 11, outputTokens: 0, totalTokens: 11)),
            record(-1, .compatible, .error, nil),
            record(-1, .openAI, .stopped, TokenUsage(inputTokens: 7, outputTokens: nil, totalTokens: nil)),
            record(-7, .openAI, .complete, TokenUsage(inputTokens: 100, outputTokens: 30, totalTokens: 130)),
            record(1, .openAI, .complete, TokenUsage(inputTokens: 100, outputTokens: 50, totalTokens: 150))
        ]

        let report = UsageReport(records: records, days: 7, now: now, calendar: calendar)
        XCTAssertEqual(report.totals.requests, 3)
        XCTAssertEqual(report.totals.completed, 1)
        XCTAssertEqual(report.totals.stopped, 1)
        XCTAssertEqual(report.totals.failed, 1)
        XCTAssertEqual(report.totals.reported, 1)
        XCTAssertEqual(report.totals.input, 18)
        XCTAssertEqual(report.totals.output, 0)
        XCTAssertEqual(report.totals.tokens, 11)
        XCTAssertEqual(report.activeDays, 2)
        XCTAssertEqual(report.models.map(\.id.provider), [.compatible, .openAI])
        XCTAssertNil(report.daily[5].totals.tokens)
        XCTAssertEqual(report.activity.flatMap { $0 }.map(\.totals.requests).reduce(0, +), 4)

        let yearlyActivity = UsageReport(records: records, days: 7, activityWeeks: 52, now: now, calendar: calendar)
        XCTAssertEqual(yearlyActivity.activity.count, 52)
        XCTAssertTrue(yearlyActivity.activity.allSatisfy { $0.count == 7 })
        XCTAssertEqual(yearlyActivity.totals, report.totals)
    }

    func testUsagePersistsOnceAndSurvivesConversationDeletion() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = LocalStore(directory: folder)
        let firstRecord = UsageRecord(id: "first", date: .now, provider: .compatible, model: "test",
                                      status: .complete, tokens: TokenUsage(inputTokens: 5, outputTokens: 3, totalTokens: 8))
        let retry = UsageRecord(id: "retry", date: .now, provider: .compatible, model: "test",
                                status: .stopped, tokens: nil)
        let conversation = Conversation(id: "c", title: "Test", updatedAt: 0, messages: [])
        try await local.conversation(conversation, recording: firstRecord)
        try await local.conversation(conversation, recording: firstRecord)
        try await local.conversation(conversation, recording: retry)
        try await local.deleteConversation(conversation.id)

        let snapshot = try await LocalStore(directory: folder).snapshot()
        XCTAssertTrue(snapshot.conversations.isEmpty)
        XCTAssertEqual(snapshot.usage, [firstRecord, retry])
    }

    @MainActor func testPreferencesPersistAndKeepOriginalDefaults() {
        let suite = "ApertureTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let preferences = AppPreferences(defaults: defaults)
        XCTAssertEqual(preferences.language, .chinese)
        XCTAssertEqual(preferences.theme, .light)
        XCTAssertTrue(preferences.showSidebarOnLaunch)
        preferences.language = .japanese
        preferences.theme = .system
        preferences.showSidebarOnLaunch = false
        preferences.displayName = " Lin "

        let reopened = AppPreferences(defaults: defaults)
        XCTAssertEqual(reopened.language, .japanese)
        XCTAssertEqual(reopened.language.text("设置", "Settings", "設定"), "設定")
        XCTAssertEqual(reopened.theme, .system)
        XCTAssertFalse(reopened.showSidebarOnLaunch)
        XCTAssertEqual(reopened.profileName, "Lin")
    }
}
