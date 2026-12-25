import Foundation
import XCTest
@testable import Aperture

@MainActor
final class ConversationToolsTests: XCTestCase {
    func testVersionAndBranchKeepOriginalHistory() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let worker = TestStream()
        let chat = try await workspace(directory, worker: worker)
        chat.drafts.setText("First question", for: chat.draftKey)
        XCTAssertTrue(chat.send())
        try await eventually { await worker.count == 1 }
        await worker.complete(0, "First answer")
        try await eventually { !chat.isGenerating }
        let originalID = try XCTUnwrap(chat.activeID)
        let replyID = try XCTUnwrap(chat.active?.messages.last?.id)
        let originalUsage = try XCTUnwrap(chat.active?.messages.last?.usageRecordID)
        let originalElapsed = try XCTUnwrap(chat.active?.messages.last?.replyElapsed)
        XCTAssertNotNil(chat.active?.messages.first?.sentAt)
        XCTAssertEqual(chat.usage.last?.id, originalUsage)

        chat.retry()
        try await eventually { await worker.count == 2 }
        XCTAssertEqual(chat.active?.messages.last?.id, replyID)
        await worker.complete(1, "Second answer")
        try await eventually { !chat.isGenerating }
        let selected = try XCTUnwrap(chat.active?.messages.last)
        XCTAssertEqual(selected.id, replyID)
        XCTAssertEqual(selected.content, "Second answer")
        XCTAssertEqual(selected.versionCount, 2)
        XCTAssertEqual(selected.usageRecordID, chat.usage.last?.id)
        XCTAssertNotEqual(selected.usageRecordID, originalUsage)
        try await chat.changeMessage(replyID) { item, index in item.messages[index].chooseVersion(0) }
        XCTAssertEqual(chat.active?.messages.last?.content, "First answer")
        XCTAssertEqual(chat.active?.messages.last?.usageRecordID, originalUsage)
        XCTAssertEqual(chat.active?.messages.last?.replyElapsed, originalElapsed)

        let user = try XCTUnwrap(chat.active?.messages.first)
        let file = try await chat.local.storeAttachment(Data("Follow-up document".utf8), name: "notes.txt", mediaType: "text/plain")
        let followUp = Message(id: newID(), role: .user, content: "Original follow-up", attachments: [file])
        try await chat.changeMessage(replyID) { item, _ in item.messages.append(followUp) }
        chat.drafts.setText("Unsent draft", for: originalID)

        XCTAssertTrue(chat.edit(user.id, text: "Edited question"))
        try await eventually { await worker.count == 3 }
        let request = await worker.request(at: 2)
        XCTAssertEqual(request.0.compactMap(\.content), ["Edited question"])
        await worker.complete(2, "Edited answer")
        try await eventually { !chat.isGenerating }
        XCTAssertEqual(chat.activeID, originalID)
        XCTAssertEqual(chat.conversations.count, 1)
        XCTAssertEqual(chat.drafts.text(for: originalID), "Unsent draft")
        XCTAssertEqual(chat.active?.messages.map(\.content), ["Edited question", "Edited answer"])
        XCTAssertEqual(try chat.local.attachments.data(for: file.id), Data("Follow-up document".utf8))
        let storedIndex = try await chat.local.historyIndex(for: originalID)
        XCTAssertTrue(storedIndex?.usageIDs.contains(originalUsage) == true)
        XCTAssertTrue(storedIndex?.attachmentIDs.contains(file.id) == true)

        let reopened = ChatStore(local: LocalStore(directory: directory))
        await reopened.load()
        reopened.select(originalID)
        try await eventually { reopened.activeHistoryReady }
        XCTAssertEqual(reopened.active?.messages.first?.edits?.selected, 1)
        try await reopened.changeMessage(user.id) { $0.chooseEdit(0, at: $1) }
        XCTAssertEqual(reopened.active?.messages.map(\.content), ["First question", "First answer", "Original follow-up"])
        XCTAssertEqual(reopened.active?.messages[1].versionCount, 2)
        XCTAssertEqual(reopened.active?.messages[1].usageRecordID, originalUsage)
        XCTAssertEqual(reopened.active?.messages.last?.attachments, [file])
        try await reopened.changeMessage(user.id) { $0.chooseEdit(1, at: $1) }
        XCTAssertEqual(reopened.active?.messages.map(\.content), ["Edited question", "Edited answer"])
        try await reopened.changeMessage(user.id) { $0.chooseEdit(0, at: $1) }
        try await reopened.copyRange(from: replyID, through: replyID)
        XCTAssertEqual(reopened.active?.messages.map(\.content), ["First answer"])
        XCTAssertNotEqual(reopened.activeID, originalID)
    }

    func testQueueDrainsInOrderAndDraftSurvivesRelaunch() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let worker = TestStream()
        let chat = try await workspace(directory, worker: worker)
        chat.drafts.setText("Alpha", for: chat.draftKey)
        XCTAssertTrue(chat.send())
        let id = try XCTUnwrap(chat.activeID)
        chat.drafts.setText("Beta", for: id)
        XCTAssertTrue(chat.send())
        chat.drafts.setText("Gamma", for: id)
        XCTAssertTrue(chat.send())
        chat.drafts.setText("Unsent", for: id)
        try await eventually { await worker.count == 1 }
        try await eventually {
            (try? await chat.local.snapshot().conversations.first?.queued?.count) == 2
        }
        await worker.complete(0, "Alpha result")
        try await eventually { await worker.count == 2 }
        await worker.complete(1, "Beta result")
        try await eventually { await worker.count == 3 }
        await worker.complete(2, "Gamma result")
        try await eventually { !chat.isGenerating }
        XCTAssertTrue(chat.active?.queued?.isEmpty == true)
        XCTAssertEqual(chat.active?.messages.filter { $0.role == .user }.map(\.content), ["Alpha", "Beta", "Gamma"])
        await chat.finishBeforeTermination()?.value
        let reopened = ChatStore(local: LocalStore(directory: directory))
        await reopened.load()
        XCTAssertEqual(reopened.conversations.first(where: { $0.id == id })?.messages, [])
        XCTAssertEqual(reopened.drafts.text(for: id), "")
        reopened.select(id)
        try await eventually { reopened.activeHistoryReady }
        XCTAssertEqual(reopened.drafts.text(for: id), "Unsent")
        let sentMessages = reopened.active?.messages.filter { $0.role == .user } ?? []
        XCTAssertEqual(sentMessages.compactMap(\.sentAt).count, 3)
    }

    func testStorageKeepsSharedAttachmentsAcrossTrashAndPurge() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let local = LocalStore(directory: directory)
        let file = try await local.storeAttachment(Data("Shared document".utf8), name: "source.txt", mediaType: "text/plain")
        let message = Message(id: newID(), role: .user, content: "Find a highlighted term", attachments: [file])
        let original = Conversation(id: "original", title: "Title", updatedAt: 1, selection: nil, messages: [message],
                                    organization: ConversationOrganization(folder: "Work/Project", tags: ["research"]))
        try await local.conversation(original)
        _ = try await local.changeHistory(["original"], .pin(true))
        let copy = Conversation(id: "copy", title: "Copy", updatedAt: 2, selection: nil, messages: [message])
        try await local.conversation(copy)
        let trashed = try await local.changeHistory(["original"], .trash)
        XCTAssertEqual(trashed.first?.search("highlighted")?.messageID, message.id)
        XCTAssertEqual(trashed.first?.organization?.folder, "Work/Project")
        XCTAssertTrue(trashed.first?.isTrashed == true)
        let restored = try await local.changeHistory(["original"], .restore)
        XCTAssertTrue(restored.first?.isPinned == true)
        _ = try await local.changeHistory(["original"], .purge)
        XCTAssertEqual(try local.attachments.data(for: file.id), Data("Shared document".utf8))
        _ = try await local.changeHistory(["copy"], .purge)
        XCTAssertThrowsError(try local.attachments.data(for: file.id))
    }

    func testTransientFailureContinuesFromExistingText() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let worker = TestStream()
        let chat = try await workspace(directory, worker: worker)
        chat.drafts.setText("Start", for: chat.draftKey)
        XCTAssertTrue(chat.send())
        try await eventually { await worker.count == 1 }
        await worker.interrupt(0, "A useful partial answer")
        try await eventually { await worker.count == 2 }
        let second = await worker.continuation(at: 1)
        XCTAssertEqual(second, "A useful partial answer")
        await worker.complete(1, "partial answer continued.")
        try await eventually { !chat.isGenerating }
        XCTAssertEqual(chat.active?.messages.last?.content, "A useful partial answer continued.")
        XCTAssertEqual(chat.usage.last?.metrics?.attempts, 2)
    }

    func testCompactionRetainsTranscriptAndOmitsOldTurnsFromNextRequest() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let worker = TestStream()
        let chat = try await workspace(directory, worker: worker)
        let selection = try XCTUnwrap(chat.selection)
        let messages = [
            Message(id: "one", role: .user, content: "Original instruction"),
            Message(id: "two", role: .assistant, content: "Original answer"),
            Message(id: "three", role: .user, content: "Still active context")
        ]
        try await chat.local.conversation(Conversation(id: "existing", title: "Existing", updatedAt: 4,
                                                       selection: selection, messages: messages))
        let reopened = ChatStore(local: chat.local, advancedReplyStream: { _, _, messages, _, options in
            await worker.start(messages: messages, options: options)
        })
        await reopened.load()
        reopened.select("existing")
        try await eventually { reopened.activeHistoryReady }
        let compacting = Task { try await reopened.compactThrough("two") }
        try await eventually { await worker.count == 1 }
        await worker.complete(0, "Useful summary")
        try await compacting.value
        XCTAssertEqual(reopened.active?.messages.count, 3)
        XCTAssertEqual(reopened.active?.contextSummary?.through, "two")
        reopened.drafts.setText("New message", for: "existing")
        XCTAssertTrue(reopened.send())
        try await eventually { await worker.count == 2 }
        let request = await worker.request(at: 1)
        XCTAssertEqual(request.0.compactMap(\.content), ["Still active context", "New message"])
        XCTAssertTrue(request.1.generation?.system?.contains("Useful summary") == true)
        await worker.complete(1, "Done")
        try await eventually { !reopened.isGenerating }
    }

    func testUsagePricingAndCSVSeparateReportedAndEstimatedCosts() {
        let rate = UsageRate(input: 2, output: 10, cachedInput: 1, cacheWrite: 3)
        let rates = ["connection/model": rate]
        let tokens = TokenUsage(inputTokens: 100, outputTokens: 50, totalTokens: 150,
                                cacheReadTokens: 20, cacheWriteTokens: 10, reasoningTokens: 8)
        var record = UsageRecord(id: "request", date: Date(timeIntervalSince1970: 0), provider: .compatible,
            model: "model", status: .complete, tokens: tokens, profileID: "connection",
            metrics: UsageMetrics(duration: 3, firstToken: 1, attempts: 2))
        XCTAssertEqual(record.cost(rates: rates) ?? 0, 0.00069, accuracy: 0.000001)
        XCTAssertEqual(record.metrics?.tokensPerSecond(tokens), 25)
        XCTAssertTrue(UsageRecord.csv([record], rates: rates).contains("\"estimated\""))
        record = UsageRecord(id: "new-request", date: record.date, provider: .compatible, model: "=formula",
            status: .complete, tokens: TokenUsage(inputTokens: 100, outputTokens: 50, totalTokens: 150, costUSD: 0))
        let csv = UsageRecord.csv([record], rates: rates)
        XCTAssertTrue(csv.contains("\"reported\""))
        XCTAssertTrue(csv.contains("\"'=formula\""))
    }

    private func workspace(_ directory: URL, worker: TestStream) async throws -> ChatStore {
        let chat = ChatStore(local: LocalStore(directory: directory), advancedReplyStream: { _, _, messages, _, options in
            await worker.start(messages: messages, options: options)
        })
        await chat.load()
        try await chat.saveProfile(ProfileDraft(kind: .compatible, baseURL: "http://127.0.0.1:11434/v1",
                                                name: "Fixture", models: ["fixture-model"]))
        return chat
    }

    private func temporaryDirectory() -> URL { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString) }

    private func eventually(_ condition: () async -> Bool) async throws {
        for _ in 0..<250 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for the chat state")
        throw ApertureError("Test timed out")
    }
}

private actor TestStream {
    private typealias Stream = AsyncThrowingStream<AIWorker.Event, Error>
    private var calls: [([AIMessage], ChatRequestOptions)] = []
    private var streams: [Stream.Continuation] = []
    var count: Int { calls.count }

    func start(messages: [AIMessage], options: ChatRequestOptions) -> AsyncThrowingStream<AIWorker.Event, Error> {
        let (stream, pipe) = Stream.makeStream()
        calls.append((messages, options))
        streams.append(pipe)
        return stream
    }

    func request(at index: Int) -> ([AIMessage], ChatRequestOptions) { calls[index] }
    func continuation(at index: Int) -> String? { calls[index].1.continuation }

    func complete(_ index: Int, _ response: String) {
        streams[index].yield(AIWorker.Event(id: "test", type: .text, value: response, models: nil, usage: nil))
        streams[index].finish()
    }

    func interrupt(_ index: Int, _ response: String) {
        streams[index].yield(AIWorker.Event(id: "test", type: .text, value: response, models: nil, usage: nil))
        streams[index].finish(throwing: AIWorker.Failure(detail: "Connection dropped", retryable: true))
    }
}
