import Foundation
import XCTest
@testable import Aperture

final class UsageReportTests: XCTestCase {
    func testUsageRangeIncludesLowerBoundAcrossBackfillWritesAndReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let begin = Date(timeIntervalSince1970: 2_000)
        let end = begin.addingTimeInterval(60)
        let range = begin..<end
        func record(_ id: String, at date: Date) -> UsageRecord {
            UsageRecord(id: id, date: date, provider: .compatible, model: "fixture", status: .complete, tokens: nil)
        }
        let writer = LocalStore(directory: directory)
        let first = record("first", at: begin)
        try await writer.record(record("outside", at: end))
        try await writer.record(first)
        let store = LocalStore(directory: directory)
        let initial = try await store.usageRecords(in: range)
        XCTAssertEqual(initial, [first])
        let second = record("second", at: begin.addingTimeInterval(30))
        try await store.record(second)
        try await store.record(second)
        let reopened = LocalStore(directory: directory)
        let results = try await reopened.usageRecords(in: range)
        XCTAssertEqual(results, [first, second])
        let detail = try await reopened.usageRecord(second.id)
        XCTAssertEqual(detail, second)
    }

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

    func testContextUsesReportedInputOnlyForTheSelectedModel() {
        let profile = Selection(profileId: "connection", model: "reasoning-model")
        let other = Selection(profileId: "connection", model: "another-model")
        let files = AttachmentFiles(directory: FileManager.default.temporaryDirectory)
        let image = Attachment(id: "file", name: "photo.png", size: 8_000, kind: .image, mediaType: "image/png")
        let history = [
            Message(id: "user", role: .user, content: "test", attachments: [image]),
            Message(id: "answer", role: .assistant, content: "Okay", reasoning: "hidden",
                    contextInput: ContextInput(selection: profile, tokens: 1000))
        ]

        let calibrated = ContextUsage.history(history, selection: profile, files: files)
        XCTAssertEqual(calibrated.tokens, 1005)
        XCTAssertTrue(calibrated.isEstimated)
        XCTAssertFalse(calibrated.excludedAttachments)

        let estimated = ContextUsage.history(history, selection: other, files: files)
        XCTAssertEqual(estimated.tokens, 10)
        XCTAssertTrue(estimated.excludedAttachments)
    }

    @MainActor func testPreferencesDefaultToAutomaticLanguageAndPersistEdits() {
        let suite = "ApertureTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let preferences = AppPreferences(defaults: defaults)
        XCTAssertEqual(preferences.languageOption, .automatic)
        XCTAssertEqual(preferences.language, AppLanguage.detect(Locale.preferredLanguages))
        XCTAssertEqual(AppLanguage.detect(["fr-FR", "ja-JP", "en-US"]), .japanese)
        XCTAssertEqual(AppLanguage.detect(["zh-Hant-TW", "en-US"]), .chinese)
        XCTAssertEqual(AppLanguage.detect(["de-DE"]), .english)
        XCTAssertFalse(preferences.showContextUsage)
        XCTAssertEqual(preferences.style, InterfaceStyle())
        XCTAssertEqual(preferences.theme, .light)
        XCTAssertTrue(preferences.showSidebarOnLaunch)
        preferences.languageOption = .japanese
        preferences.showContextUsage = true
        preferences.style.accent = .orange
        preferences.style.font = .serif
        preferences.style.textSize = .large
        preferences.style.background["light"] = 0xf7f4ee
        preferences.style.foreground["dark"] = 0xf2ead9
        preferences.theme = .system
        preferences.showSidebarOnLaunch = false
        preferences.displayName = " Lin "

        let reopened = AppPreferences(defaults: defaults)
        XCTAssertEqual(reopened.languageOption, .japanese)
        XCTAssertEqual(reopened.language, .japanese)
        XCTAssertTrue(reopened.showContextUsage)
        XCTAssertEqual(reopened.style, preferences.style)
        XCTAssertEqual(reopened.style.backgroundHex(dark: true), 0x202023)
        XCTAssertEqual(reopened.style.foregroundHex(dark: false), 0x171719)
        XCTAssertEqual(reopened.language.text("设置", "Settings", "設定"), "設定")
        XCTAssertEqual(reopened.theme, .system)
        XCTAssertFalse(reopened.showSidebarOnLaunch)
        XCTAssertEqual(reopened.profileName, "Lin")
    }
}
