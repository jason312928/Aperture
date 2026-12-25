import CryptoKit
import Foundation
import XCTest
@testable import Aperture

final class WorkspacePrivacyTests: XCTestCase {
    func testPrivateSummaryAndDateRangeReadLegacySQLiteRecordsOnDemand() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = SymmetricKey(size: .bits256)
        let file = directory.appending(path: "conversations.sealed")
        let range = Date(timeIntervalSince1970: 10)..<Date(timeIntervalSince1970: 20)
        let record = UsageRecord(id: "private-usage", date: range.lowerBound, provider: .compatible,
                                 model: "private-model", status: .complete, tokens: nil)
        let writer = LocalStore(directory: directory, cipher: VaultCipher(key: key))
        try await writer.conversation(.init(id: "history", title: "Private", updatedAt: 1, selection: nil,
                                            messages: [.init(id: "message", role: .user, content: "Encrypted history")]))
        await writer.lock()

        let database = try LocalRecords(file: file, cipher: VaultCipher(key: key))
        let owner = try database.key(record.id)
        try database.write(record, kind: .usage, owner: owner, moveToEnd: true)
        let store = LocalStore(directory: directory, cipher: VaultCipher(key: key))
        let summary = try await store.workspaceSummary()
        XCTAssertEqual(summary.conversations.first?.messages, [])
        XCTAssertTrue(summary.hasUsage)
        XCTAssertFalse(try database.hasRows(.usageDate))

        let results = try await store.usageRecords(in: range)
        XCTAssertEqual(results, [record])
        XCTAssertTrue(try database.hasRows(.usageDate, owner: owner))
        let disk = try Data(contentsOf: file)
        XCTAssertNil(disk.range(of: Data("private-usage".utf8)))
        XCTAssertNil(disk.range(of: Data("private-model".utf8)))
        let opened = try await store.openConversation("history")
        XCTAssertEqual(opened.0?.messages.first?.content, "Encrypted history")
    }

    @MainActor func testNewChatRemembersLastModelAcrossRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let local = LocalStore(directory: directory)
        let profile = try await local.saveProfile(ProfileDraft(baseURL: "https://example.test/v1", name: "Models",
                                                               models: ["deepseek", "gemini", "other"]))
        let original = Selection(profileId: profile.id, model: "deepseek")
        let selected = Selection(profileId: profile.id, model: "gemini")
        try await local.conversation(Conversation(id: "old", title: "Older chat", updatedAt: 1,
                                                   selection: original, messages: []))
        let workspace = ChatStore(local: local)
        await workspace.load()
        workspace.chooseModel(Selection(profileId: profile.id, model: "other"))
        workspace.chooseModel(selected)
        workspace.select()
        XCTAssertEqual(workspace.selection, selected)
        workspace.select("old")
        XCTAssertEqual(workspace.selection, original)
        workspace.select()
        XCTAssertEqual(workspace.selection, selected)
        await workspace.finishBeforeTermination()?.value

        let reopened = ChatStore(local: LocalStore(directory: directory))
        await reopened.load()
        XCTAssertEqual(reopened.selection, selected)
    }

    func testPrivateHistoryAndAttachmentsAreSealedAndStayOutOfPublicStore() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let privateDirectory = directory.appending(path: "private")
        let key = SymmetricKey(size: .bits256)
        let privateStore = LocalStore(directory: privateDirectory, cipher: VaultCipher(key: key))
        let title = "private-test-chat-title"
        let body = "private-test-message-body"
        let bytes = Data("private-test-attachment-bytes".utf8)
        let file = try await privateStore.storeAttachment(bytes, name: "private-test-file.txt", mediaType: "text/plain")
        let message = Message(id: "test", role: .user, content: body, attachments: [file])
        try await privateStore.conversation(Conversation(id: "private-chat", title: title, updatedAt: 2,
                                                          selection: nil, messages: [message]))

        let encrypted = try Data(contentsOf: privateDirectory.appending(path: "conversations.sealed"))
        XCTAssertNil(encrypted.range(of: Data(title.utf8)))
        XCTAssertNil(encrypted.range(of: Data(body.utf8)))
        for suffix in ["bin", "json"] {
            let data = try Data(contentsOf: privateDirectory.appending(path: "attachments/\(file.id).\(suffix)"))
            XCTAssertNil(data.range(of: bytes))
            XCTAssertNil(data.range(of: Data(file.name.utf8)))
        }
        let publicSnapshot = try await LocalStore(directory: directory).snapshot()
        XCTAssertTrue(publicSnapshot.conversations.isEmpty)

        await privateStore.lock()
        XCTAssertThrowsError(try privateStore.attachments.data(for: file.id))
        let reopened = LocalStore(directory: privateDirectory, cipher: VaultCipher(key: key))
        let snapshot = try await reopened.snapshot()
        XCTAssertEqual(snapshot.conversations.first?.title, title)
        XCTAssertEqual(try reopened.attachments.data(for: file.id), bytes)
        XCTAssertEqual(try reopened.attachments.metadata(for: file.id), file)

        let wrongKey = LocalStore(directory: privateDirectory, cipher: VaultCipher(key: SymmetricKey(size: .bits256)))
        do {
            _ = try await wrongKey.snapshot()
            XCTFail("Private state decrypted without its key")
        } catch CryptoKitError.authenticationFailure {}
    }

    func testLegacyPrivateHistoryMigratesAndKeepsRecordsEncrypted() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let key = SymmetricKey(size: .bits256)
        let file = directory.appending(path: "conversations.sealed")
        let fixture = Data("""
        {"profiles":[],"conversations":[
          {"id":"private-record-1","title":"Migration title","updatedAt":2,"messages":[
            {"id":"first","role":"user","content":"Migration message"},
            {"id":"second","role":"assistant","content":"Previous answer"}
          ]},
          {"id":"private-record-2","title":"Other chat","updatedAt":1,"messages":[]}
        ],"drafts":{"private-record-1":{"text":"Migration draft","attachments":[]}}}
        """.utf8)
        try VaultCipher(key: key).seal(fixture, scope: "conversations").write(to: file)

        let store = LocalStore(directory: directory, cipher: VaultCipher(key: key))
        let migrated = try await store.snapshot().conversations
        XCTAssertEqual(migrated.map(\.id), ["private-record-1", "private-record-2"])
        var edited = try XCTUnwrap(migrated.first)
        edited.messages.removeLast()
        edited.messages[0].content = "Edited private message"
        try await store.conversation(edited, consumingDraft: edited.id)
        await store.lock()

        let reopened = LocalStore(directory: directory, cipher: VaultCipher(key: key))
        let snapshot = try await reopened.snapshot()
        let drafts = try await reopened.chatPreferences().drafts
        XCTAssertEqual(snapshot.conversations.first, edited)
        XCTAssertTrue(drafts.isEmpty)
        let database = try Data(contentsOf: file)
        XCTAssertTrue(database.starts(with: Data("SQLite format 3\0".utf8)))
        for text in [edited.id, edited.title, edited.messages[0].content, "Migration draft"] {
            XCTAssertNil(database.range(of: Data(text.utf8)))
        }
    }

    func testConversationMovesBetweenStoresWithDraftQueueAndUsage() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let publicStore = LocalStore(directory: directory)
        let privateDirectory = directory.appending(path: "private")
        let privateStore = LocalStore(directory: privateDirectory, cipher: VaultCipher(key: SymmetricKey(size: .bits256)))
        let bytes = Data("transfer attachment text".utf8)
        let attachment = try await publicStore.storeAttachment(bytes, name: "move.txt", mediaType: "text/plain")
        let user = Message(id: "user", role: .user, content: "transfer message text", attachments: [attachment])
        let answer = Message(id: "answer", role: .assistant, content: "Reply", usageRecordID: "usage")
        let usage = UsageRecord(id: "usage", date: .now, provider: .compatible, model: "fixture",
                                status: .complete, tokens: TokenUsage(inputTokens: 2, outputTokens: 5, totalTokens: 7))
        let conversation = Conversation(id: "move", title: "transfer private title", updatedAt: 3, selection: nil,
            messages: [user, answer], organization: ConversationOrganization(pinned: true, archived: true))
        try await publicStore.conversation(conversation, recording: usage)
        let queued = QueuedMessage(message: Message(id: "queued", role: .user, content: "Queued", attachments: [attachment]),
                                   selection: Selection(profileId: "fixture", model: "fixture"), reasoning: nil)
        try await publicStore.enqueue(queued, in: conversation.id, consumingDraft: conversation.id)
        try await publicStore.saveDraft(SavedDraft(text: "transfer draft text", attachments: [attachment]), for: conversation.id)

        let transferred = try await publicStore.moveConversation(conversation.id, to: privateStore)
        let hiddenAttachment = try XCTUnwrap(transferred.conversation.messages.first?.attachments?.first)
        XCTAssertNotEqual(hiddenAttachment.id, attachment.id)
        XCTAssertEqual(transferred.draft?.attachments, [hiddenAttachment])
        XCTAssertEqual(transferred.conversation.queued?.first?.message.attachments, [hiddenAttachment])
        XCTAssertEqual(transferred.usage, [usage])
        XCTAssertTrue(transferred.conversation.isPinned && transferred.conversation.isArchived)
        XCTAssertThrowsError(try publicStore.attachments.data(for: attachment.id))
        let publicSnapshot = try await publicStore.snapshot()
        XCTAssertTrue(publicSnapshot.conversations.isEmpty)
        XCTAssertTrue(publicSnapshot.usage.isEmpty)

        let publicFile = try Data(contentsOf: directory.appending(path: "aperture.json"))
        let privateFile = try Data(contentsOf: privateDirectory.appending(path: "conversations.sealed"))
        for text in ["transfer private title", "transfer message text", "transfer draft text"] {
            XCTAssertNil(publicFile.range(of: Data(text.utf8)))
            XCTAssertNil(privateFile.range(of: Data(text.utf8)))
        }
        let encrypted = try Data(contentsOf: privateDirectory.appending(path: "attachments/\(hiddenAttachment.id).bin"))
        XCTAssertNil(encrypted.range(of: bytes))
        XCTAssertEqual(try privateStore.attachments.data(for: hiddenAttachment.id), bytes)

        let restored = try await privateStore.moveConversation(conversation.id, to: publicStore)
        let publicAttachment = try XCTUnwrap(restored.conversation.messages.first?.attachments?.first)
        XCTAssertEqual(try publicStore.attachments.data(for: publicAttachment.id), bytes)
        XCTAssertEqual(restored.draft?.text, "transfer draft text")
        XCTAssertEqual(restored.conversation.messages.last?.usageRecordID, usage.id)
        let privateSnapshot = try await privateStore.snapshot()
        XCTAssertTrue(privateSnapshot.conversations.isEmpty)
        XCTAssertTrue(privateSnapshot.usage.isEmpty)
        XCTAssertThrowsError(try privateStore.attachments.data(for: hiddenAttachment.id))
    }

    func testFailedTransferPreservesOriginalAndRemovesPartialCopies() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = LocalStore(directory: directory)
        let privateDirectory = directory.appending(path: "private")
        let destination = LocalStore(directory: privateDirectory, cipher: VaultCipher(key: SymmetricKey(size: .bits256)))
        let file = try await source.storeAttachment(Data("Readable attachment".utf8), name: "one.txt", mediaType: "text/plain")
        let missing = try await source.storeAttachment(Data("Missing after save".utf8), name: "two.txt", mediaType: "text/plain")
        let conversation = Conversation(id: "move", title: "Original", updatedAt: 3, selection: nil,
                                        messages: [Message(id: "one", role: .user, content: "Keep it", attachments: [file, missing])])
        try await source.conversation(conversation)
        source.attachments.remove(missing.id)

        do {
            _ = try await source.moveConversation(conversation.id, to: destination)
            XCTFail("Transfer should fail when an attachment is missing")
        } catch {}
        let sourceSnapshot = try await source.snapshot()
        let destinationSnapshot = try await destination.snapshot()
        XCTAssertEqual(sourceSnapshot.conversations, [conversation])
        XCTAssertTrue(destinationSnapshot.conversations.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: privateDirectory.appending(path: "attachments").path).isEmpty)
    }

    func testDefaultAPIKeyStorageWorksAcrossRelaunchWithoutAuthentication() async throws {
        guard BiometricVault.deviceStorageAvailable else { throw XCTSkip("Secure Enclave is unavailable.") }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalStore(directory: directory)
        let token = "fixture-api-token"
        let draft = ProfileDraft(baseURL: "https://example.test/v1", apiKey: token, name: "Example", models: ["example"])
        let profile = try await store.saveProfile(draft)
        XCTAssertNotEqual(profile.requireTouchID, true)
        let state = try Data(contentsOf: directory.appending(path: "aperture.json"))
        XCTAssertNotNil(state.range(of: Data("device-key:".utf8)))
        XCTAssertNil(state.range(of: Data(token.utf8)))

        let reopened = LocalStore(directory: directory)
        let fromSettings = try await reopened.connection(ProfileDraft(id: profile.id, baseURL: draft.baseURL))
        let fromChat = try await reopened.connection(Selection(profileId: profile.id, model: "example"))
        XCTAssertEqual(fromSettings.apiKey, token)
        XCTAssertEqual(fromChat.apiKey, token)
    }

    func testOldBiometricKeyRequiresAnExplicitConversionOrReplacement() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = """
        {"profiles":[{"id":"old","name":"Old","kind":"openai-compatible","baseURL":"https://example.test/v1",
         "models":["example"],"secret":"touch-id:fixture"}],"conversations":[]}
        """
        try Data(fixture.utf8).write(to: directory.appending(path: "aperture.json"))
        let store = LocalStore(directory: directory)
        let profile = try await store.snapshot().profiles.first
        XCTAssertEqual(profile?.hasLegacyBiometricKey, true)
        do {
            _ = try await store.connection(Selection(profileId: "old", model: "example"))
            XCTFail("A legacy biometric key was read without explicit authorization")
        } catch let error as ApertureError {
            XCTAssertTrue(error.localizedDescription.contains("Touch ID") || error.localizedDescription.contains("指纹"))
        }
    }

    func testVaultRejectsModifiedOrRelocatedCiphertext() throws {
        let cipher = VaultCipher(key: SymmetricKey(size: .bits256))
        let content = Data("private attachment".utf8)
        var sealed = try cipher.seal(content, scope: "attachment-data:first")
        XCTAssertThrowsError(try cipher.open(sealed, scope: "attachment-data:second"))
        sealed[sealed.index(before: sealed.endIndex)] ^= 1
        XCTAssertThrowsError(try cipher.open(sealed, scope: "attachment-data:first"))
    }
}
