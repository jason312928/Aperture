import Foundation
import XCTest
@testable import Aperture

final class CompatibilityTests: XCTestCase {
    func testLargeModelCatalogSurvivesSaveAndReopen() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LocalStore(directory: folder)
        let ids = (1...557).map { "provider/model-\($0)" }
        let draft = ProfileDraft(baseURL: "https://api.example.com/v1", name: "目录", models: ids + [" \(ids[0]) "])
        let profile = try await store.saveProfile(draft)
        XCTAssertEqual(profile.models, ids)

        let reopened = LocalStore(directory: folder)
        let snapshot = try await reopened.snapshot()
        XCTAssertEqual(snapshot.profiles.first?.models, ids)
        let lastID = try XCTUnwrap(ids.last)
        let connection = try await reopened.connection(Selection(profileId: profile.id, model: lastID))
        XCTAssertEqual(connection.baseURL, draft.baseURL)
    }

    func testModelCapabilitiesPersistForSelectedIDs() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let draft = ProfileDraft(baseURL: "https://api.example.com/v1", name: "目录",
                                 models: ["google/gemini", "custom-model"],
                                 modelCapabilities: ["google/gemini": [.videoInput, .reasoning],
                                                     "anthropic/claude": [.imageInput], "custom-model": []])
        _ = try await LocalStore(directory: folder).saveProfile(draft)
        let reopened = try await LocalStore(directory: folder).snapshot()
        XCTAssertEqual(reopened.profiles.first?.modelCapabilities, ["google/gemini": [.videoInput, .reasoning]])
    }

    func testBrandGroupsIncludeAliasesAndSearchByBrand() throws {
        let ids = ["mistralai/pixtral", "~anthropic/claude-latest", "google/gemini", "anthropic/claude-sonnet", "local"]
        let groups = ModelGroup.groups(for: ids, fallback: "Local", terms: [])
        XCTAssertEqual(groups.map(\.name), ["Anthropic", "Google", "Local", "Mistral AI"])
        XCTAssertEqual(groups.first?.models, ["~anthropic/claude-latest", "anthropic/claude-sonnet"])
        let matching = ModelGroup.groups(for: ids, fallback: "Local", terms: ["mistral", "ai", "pixtral"])
        XCTAssertEqual(matching.flatMap(\.models), ["mistralai/pixtral"])
    }

    func testManualModelIDsAndCatalogSearch() {
        XCTAssertEqual(ModelIDs.parse(" first/model\nsecond/model， first/model,\r\n"), ["first/model", "second/model"])
        let terms = ModelIDs.searchTerms("  SONNET  anthropic ")
        XCTAssertTrue(ModelIDs.matches("anthropic/claude-sonnet", terms: terms))
        XCTAssertFalse(ModelIDs.matches("anthropic/claude-haiku", terms: terms))
    }

    func testLegacyHistoryAndAttachmentSurviveNativeWrite() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let attachments = folder.appending(path: "attachments")
        try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)
        let fileID = "85063c80-80e6-44fe-883c-cb396c907669"
        let metadata = """
        {"id":"\(fileID)","name":"旧附件.txt","size":3,"kind":"text","mediaType":"text/plain"}
        """
        try Data(metadata.utf8).write(to: attachments.appending(path: "\(fileID).json"))
        try Data("abc".utf8).write(to: attachments.appending(path: "\(fileID).bin"))
        let filename = folder.appending(path: "aperture.json")
        let legacy = """
        {
          "profiles":[{"id":"p","name":"旧连接","kind":"openai-compatible","baseURL":"https://api.example.com/v1","models":["test"],"secret":"old-encrypted-value"}],
          "conversations":[{"id":"c","title":"旧对话","updatedAt":1760000000000,
            "selection":{"profileId":"p","model":"test"},"messages":[
              {"id":"m","role":"user","content":"","attachments":[\(metadata)]}
            ]}
          ]
        }
        """
        try Data(legacy.utf8).write(to: filename)
        let firstStore = LocalStore(directory: folder)
        let original = try await firstStore.snapshot()
        XCTAssertEqual(original.profiles.first?.hasKey, true)
        var conversation = try XCTUnwrap(original.conversations.first)
        let prepared = try firstStore.attachments.modelMessages(conversation.messages)
        XCTAssertEqual(prepared.first?.parts?.first?.text, "附件「旧附件.txt」\nabc")

        try await firstStore.renameConversation("c", title: "已重命名")
        conversation.messages.append(Message(id: "r", role: .assistant, content: "回复", status: .complete))
        try await firstStore.conversation(conversation)
        let reopened = try await LocalStore(directory: folder).snapshot()
        XCTAssertEqual(reopened.conversations.first?.title, "已重命名")
        XCTAssertEqual(reopened.conversations.first?.messages.last?.content, "回复")
        XCTAssertEqual(reopened.conversations.first?.messages.first?.attachments?.first?.id, fileID)
        XCTAssertEqual(reopened.profiles, original.profiles)
    }

    func testMarkdownRendersFormulasTablesAndLiteralCode() throws {
        let source = #"""
        **数学** $x^2$ 与 \(a+b\)。

        \[
        \frac{1}{2}
        \]

        | 模型 | 结果 |
        | :--- | ---: |
        | Swift | $x$ |

        \x60not math $y$\x60
        """#.replacingOccurrences(of: #"\x60"#, with: String(UnicodeScalar(96)!))
        let document = MarkdownDocument.parse(source)
        XCTAssertEqual(document.blocks.count, 4)
        guard case .paragraph(let inline) = document.blocks[0],
              case .math(let display) = document.blocks[1],
              case .table(let alignment, let rows) = document.blocks[2],
              case .paragraph(let code) = document.blocks[3] else { return XCTFail("Markdown block types changed") }
        XCTAssertTrue(inline.contains { $0.value == "数学" && $0.styles.contains(.bold) })
        XCTAssertEqual(inline.filter { $0.math != nil }.map(\.value), ["x^2", "a+b"])
        XCTAssertEqual(display, #"\frac{1}{2}"#)
        XCTAssertEqual(alignment, [.leading, .trailing])
        XCTAssertEqual(rows.last?.last?.first?.math, false)
        XCTAssertEqual(code.first?.value, "not math $y$")
        XCTAssertTrue(code.first?.styles.contains(.code) == true)
    }
}
