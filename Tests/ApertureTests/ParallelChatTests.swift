import XCTest
@testable import Aperture

final class ParallelChatTests: XCTestCase {
    func testTwoInstancesCannotInterleaveDraftWritesInOneDirectory() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var writer: DataDirectoryWriter? = try DataDirectoryWriter(directory: directory)
        let first = LocalStore(directory: directory)
        let draftA = SavedDraft(text: "First conversation", attachments: [])
        let draftB = SavedDraft(text: "Second conversation", attachments: [])
        try await first.saveDraft(draftA, for: "conversation-a")

        let alias = directory.appending(path: "alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: directory)
        XCTAssertThrowsError(try DataDirectoryWriter(directory: alias)) { error in
            XCTAssertTrue(error is ApertureError)
        }
        let revised = SavedDraft(text: "First conversation, revised", attachments: [])
        try await first.saveDraft(revised, for: "conversation-a")
        withExtendedLifetime(writer) {}
        writer = nil

        let secondWriter = try DataDirectoryWriter(directory: alias)
        defer { withExtendedLifetime(secondWriter) {} }
        let second = LocalStore(directory: alias)
        try await second.saveDraft(draftB, for: "conversation-b")
        let drafts = try await second.chatPreferences().drafts
        XCTAssertEqual(drafts, ["conversation-a": revised, "conversation-b": draftB])
    }

    @MainActor
    func testCorruptHistoryKeepsTheOriginalFileAndCanBeRetried() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "aperture.json")
        let corrupted = Data("{\"conversations\": [".utf8)
        try corrupted.write(to: file)
        let local = LocalStore(directory: directory)
        let chat = ChatStore(local: local)
        await chat.load()
        XCTAssertTrue(chat.historyLoadFailed)
        XCTAssertEqual(chat.notice, "")
        XCTAssertFalse(chat.send())
        do {
            try await local.saveDraft(.init(text: "Should not overwrite", attachments: []), for: "new")
            XCTFail("Expected a decode error")
        } catch is DecodingError {}
        XCTAssertEqual(try Data(contentsOf: file), corrupted)

        try Data(#"{"profiles":[],"conversations":[{"id":"restored","title":"Restored","updatedAt":1,"messages":[]}]}"#.utf8)
            .write(to: file, options: .atomic)
        await chat.retryHistoryLoad()
        XCTAssertFalse(chat.historyLoadFailed)
        XCTAssertEqual(chat.conversations.map(\.id), ["restored"])
    }

    @MainActor
    func testUnavailableModelPausesHistoryAndQueueUntilExplicitReplacement() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let local = LocalStore(directory: directory)
        let removed = try await local.saveProfile(.init(baseURL: "https://original.example/v1", models: ["old"]))
        let backup = try await local.saveProfile(.init(baseURL: "https://replacement.example/v1", models: ["other"]))
        let oldSelection = Selection(profileId: removed.id, model: "old")
        let replacement = Selection(profileId: backup.id, model: "other")
        try await local.rememberModel(replacement)
        let original = Message(id: "user", role: .user, content: "Original prompt")
        let stopped = Message(id: "reply", role: .assistant, content: "Partial reply", status: .stopped)
        let queued = QueuedMessage(message: Message(id: "queued", role: .user, content: "Queued prompt"),
                                   selection: oldSelection, reasoning: nil)
        try await local.conversation(.init(id: "history", title: "History", updatedAt: 1, selection: oldSelection,
                                           messages: [original, stopped], queued: [queued]))
        let streams = ControlledStreams()
        let chat = ChatStore(local: local) { connection, model, messages, _ in
            XCTAssertEqual(connection.baseURL, "https://replacement.example/v1")
            XCTAssertEqual(model, "other")
            XCTAssertEqual(messages.first?.content, "Original prompt")
            return await streams.start(messages.last?.content ?? "")
        }
        await chat.load()
        chat.select("history")
        XCTAssertEqual(chat.selection, oldSelection)
        try await waitUntil { chat.activeHistoryReady }
        try await chat.deleteProfile(removed.id)
        XCTAssertNil(chat.selection)
        XCTAssertEqual(chat.unavailableSelection, oldSelection)
        chat.drafts.setText("Unsent draft", for: "history")
        XCTAssertFalse(chat.send())
        chat.continueReply()
        chat.regenerate("reply")
        chat.resumeQueue()
        XCTAssertFalse(chat.hasActiveWork)
        XCTAssertEqual(chat.active?.queued?.map(\.message.id), ["queued"])
        XCTAssertEqual(chat.drafts.text(for: "history"), "Unsent draft")

        chat.select()
        XCTAssertEqual(chat.selection, replacement)
        chat.select("history")
        XCTAssertNil(chat.selection)
        chat.chooseModel(replacement)
        chat.resumeQueue()
        try await waitUntil { await streams.hasStarted(["Queued prompt"]) }
        await streams.complete("Queued prompt", text: "Reply")
        await chat.waitForWork()
        XCTAssertEqual(chat.active?.selection, replacement)
        XCTAssertEqual(chat.active?.queued, [])
    }

    @MainActor
    func testUnopenedHistoryCanBeSearchedAndUsedAsGenerationContext() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let local = LocalStore(directory: directory)
        let profile = try await local.saveProfile(.init(baseURL: "https://example.com/v1", models: ["test"]))
        let item = Conversation(id: "unopened", title: "Old chat", updatedAt: 1,
                                selection: .init(profileId: profile.id, model: "test"),
                                messages: [.init(id: "previous", role: .user, content: "历史里独有的关键词")])
        try await local.conversation(item)
        let streams = ControlledStreams()
        let chat = ChatStore(local: LocalStore(directory: directory)) { _, _, messages, _ in
            XCTAssertEqual(messages.compactMap(\.content), ["历史里独有的关键词", "Follow-up"])
            return await streams.start("Follow-up")
        }
        await chat.load()
        XCTAssertEqual(chat.conversations.first?.messages, [])
        let results = try await chat.historySearch("独有的关键词", in: chat.conversations)
        XCTAssertEqual(results[item.id]?.messageID, "previous")
        XCTAssertEqual(chat.conversations.first?.messages, [])
        chat.select(item.id)
        try await waitUntil { chat.activeHistoryReady }
        chat.drafts.setText("Follow-up", for: item.id)
        XCTAssertTrue(chat.send())
        try await waitUntil { await streams.hasStarted(["Follow-up"]) }

        let live = try XCTUnwrap(chat.reply)
        chat.setWindowVisible(false)
        await streams.emit("Follow-up", text: "后台还在接收")
        try await waitUntil { live.partialText == "后台还在接收" }
        XCTAssertEqual(live.content, "")
        chat.setWorkspaceVisible(false)
        chat.setWindowVisible(true)
        XCTAssertEqual(live.content, "")
        chat.setWorkspaceVisible(true)
        XCTAssertEqual(live.content, "后台还在接收")

        chat.setWindowVisible(false)
        await streams.complete("Follow-up", text: "并保存。")
        await chat.waitForWork()
        let saved = try await LocalStore(directory: directory).conversation(item.id)
        XCTAssertEqual(saved?.messages.last?.content, "后台还在接收并保存。")
    }

    @MainActor
    func testBackgroundReplyRemainsUnsavedUntilItsWriteCanBeRetried() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let local = LocalStore(directory: directory)
        _ = try await local.saveProfile(.init(baseURL: "https://example.com/v1", models: ["test"]))
        let streams = ControlledStreams()
        let chat = ChatStore(local: local) { _, _, messages, _ in
            await streams.start(messages.last?.content ?? "")
        }
        await chat.load()
        chat.drafts.setText("First", for: chat.draftKey)
        XCTAssertTrue(chat.send())
        let id = try XCTUnwrap(chat.activeID)
        try await waitUntil { await streams.hasStarted(["First"]) }
        chat.select()

        let file = directory.appending(path: "aperture.json")
        let saved = directory.appending(path: "saved.json")
        try FileManager.default.moveItem(at: file, to: saved)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        await streams.complete("First", text: "Keep this reply.")
        await chat.waitForWork()
        let pending = try XCTUnwrap(chat.unsavedReplies[id])
        XCTAssertTrue(chat.usage.isEmpty)
        chat.select(id)
        XCTAssertEqual(chat.active?.messages.last?.id, pending.messageID)
        XCTAssertEqual(chat.active?.messages.last?.content, "Keep this reply.")
        XCTAssertEqual(chat.notice, "")
        await chat.retrySavingReply(in: id)
        XCTAssertNotNil(chat.unsavedReplies[id])
        chat.select()

        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: saved, to: file)
        await chat.retrySavingReply(in: id)
        await chat.retrySavingReply(in: id)
        XCTAssertNil(chat.unsavedReplies[id])
        let stored = try await LocalStore(directory: directory).snapshot()
        XCTAssertEqual(stored.conversations.first?.messages.last?.content, "Keep this reply.")
        XCTAssertNil(stored.conversations.first?.unreadReplyID)
        XCTAssertEqual(stored.usage.count, 1)
    }

    @MainActor
    func testConversationsGenerateIndependentlyAndUnreadClearsOnOpen() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let local = LocalStore(directory: directory)
        _ = try await local.saveProfile(.init(baseURL: "https://example.com/v1", models: ["test"]))
        let streams = ControlledStreams()
        let chat = ChatStore(local: local) { _, _, messages, _ in
            await streams.start(messages.last?.content ?? "")
        }
        await chat.load()

        chat.drafts.setText("First", for: chat.draftKey)
        XCTAssertTrue(chat.send())
        let first = try XCTUnwrap(chat.activeID)
        XCTAssertTrue(chat.isGenerating)
        chat.select()
        XCTAssertFalse(chat.isGenerating)
        chat.drafts.setText("Second", for: chat.draftKey)
        XCTAssertTrue(chat.send())
        let second = try XCTUnwrap(chat.activeID)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(chat.isGenerating)
        XCTAssertTrue(chat.isGenerating(in: first))
        try await waitUntil { await streams.hasStarted(["First", "Second"]) }

        chat.stop()
        try await waitUntil { !chat.isGenerating(in: second) }
        XCTAssertEqual(chat.active?.messages.last?.status, .stopped)
        XCTAssertTrue(chat.isGenerating(in: first))

        await streams.complete("First", text: "Finished in the background.")
        try await waitUntil { chat.usage.count == 2 }
        XCTAssertFalse(chat.isGenerating(in: first))
        let stored = try await LocalStore(directory: directory).snapshot()
        let completed = try XCTUnwrap(stored.conversations.first { $0.id == first })
        XCTAssertEqual(completed.messages.last?.content, "Finished in the background.")
        XCTAssertEqual(completed.unreadReplyID, completed.messages.last?.id)

        chat.select(first)
        XCTAssertNil(chat.active?.unreadReplyID)
        try await waitUntil {
            let latest = try await local.snapshot()
            return latest.conversations.first { $0.id == first }?.unreadReplyID == nil
        }
    }

    @MainActor
    private func waitUntil(_ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while try await !condition() {
            guard ContinuousClock.now < deadline else { throw ApertureError("Timed out waiting for chat state") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

private actor ControlledStreams {
    typealias Stream = AsyncThrowingStream<AIWorker.Event, Error>
    private var replies: [String: Stream.Continuation] = [:]

    func start(_ prompt: String) -> Stream {
        let (stream, continuation) = Stream.makeStream()
        replies[prompt] = continuation
        return stream
    }

    func hasStarted(_ prompts: [String]) -> Bool { prompts.allSatisfy { replies[$0] != nil } }

    func emit(_ prompt: String, text: String) {
        replies[prompt]?.yield(.init(id: prompt, type: .text, value: text, models: nil, usage: nil))
    }

    func complete(_ prompt: String, text: String) {
        guard let continuation = replies.removeValue(forKey: prompt) else { return }
        continuation.yield(.init(id: prompt, type: .text, value: text, models: nil, usage: nil))
        continuation.finish()
    }
}
