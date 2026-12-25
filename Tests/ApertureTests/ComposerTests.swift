import AppKit
import UniformTypeIdentifiers
import XCTest
@testable import Aperture

final class ComposerTests: XCTestCase {
    @MainActor
    func testCopiedMessagePastesTextAndMultipleOriginalImages() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = AttachmentFiles(directory: folder)
        try files.prepare()
        let png = try bitmap(.png)
        let jpeg = try bitmap(.jpeg)
        let images = [try files.save(png, name: "截图.png", mediaType: "image/png"),
                      try files.save(jpeg, name: "photo.jpg", mediaType: "image/jpeg")]

        XCTAssertTrue(MessageClipboard.copy("图文消息\n第二行", images: images, files: files, to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "图文消息\n第二行")

        let text = makeInput()
        text.input.replaceDraft(with: "前缀待替换后缀")
        text.input.setSelectedRange(NSRange(location: 2, length: 3))
        var pasted: [ClipboardImage] = []
        text.input.onFiles = { inputs in
            pasted = inputs.compactMap {
                guard case .clipboardImage(let image) = $0 else { return nil }
                return image
            }
        }
        XCTAssertTrue(text.input.pasteAttachments(from: pasteboard))
        XCTAssertEqual(text.input.string, "前缀图文消息\n第二行后缀")
        XCTAssertEqual(pasted.map(\.name), images.map(\.name))
        XCTAssertEqual(try pasted.map { try $0.prepare() }, [png, jpeg])

        XCTAssertTrue(MessageClipboard.copy("", images: [images[0]], files: files, to: pasteboard))
        XCTAssertNil(pasteboard.string(forType: .string))
        XCTAssertTrue(text.input.pasteAttachments(from: pasteboard))
        XCTAssertEqual(text.input.string, "前缀图文消息\n第二行后缀")
        XCTAssertEqual(pasted.map(\.name), [images[0].name])
        withExtendedLifetime(text.storage) {}
    }

    @MainActor
    func testMixedClipboardItemImportsImageOnceAndKeepsExistingDraft() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        let jpeg = try bitmap(.jpeg)
        XCTAssertTrue(item.setData(try bitmap(.tiff), forType: .tiff))
        XCTAssertTrue(item.setString("https://example.com/image.jpg", forType: .string))
        XCTAssertTrue(item.setData(jpeg, forType: .init(UTType.jpeg.identifier)))
        XCTAssertTrue(pasteboard.writeObjects([item]))

        let text = makeInput()
        text.input.replaceDraft(with: "请看这张图")
        text.input.setSelectedRange(NSRange(location: 0, length: 2))

        var pasted: [DraftStore.Input] = []
        text.input.onFiles = { pasted = $0 }
        XCTAssertTrue(ComposerPasteboard.hasAttachments(pasteboard))
        XCTAssertTrue(text.input.pasteAttachments(from: pasteboard))
        XCTAssertEqual(text.input.string, "请看这张图")
        XCTAssertEqual(text.input.selectedRange(), NSRange(location: 0, length: 2))
        XCTAssertEqual(pasted.count, 1)
        guard case .clipboardImage(let image) = try XCTUnwrap(pasted.first) else { return XCTFail("Expected an image") }
        XCTAssertEqual(image.type, .jpeg)
        XCTAssertEqual(try image.prepare(), jpeg)

        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LocalStore(directory: folder)
        let drafts = DraftStore()
        drafts.add(pasted, to: "draft", store: store) { XCTAssertTrue($0.isEmpty) }
        let deadline = ContinuousClock.now + .seconds(2)
        while drafts.preparing("draft") && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let attachment = try XCTUnwrap(drafts.items(for: "draft").first?.attachment)
        XCTAssertEqual(attachment.kind, .image)
        XCTAssertEqual(attachment.mediaType, "image/jpeg")
        XCTAssertEqual(try Data(contentsOf: store.attachments.url(for: attachment.id)), jpeg)
    }

    @MainActor
    func testScreenshotTIFFBecomesPNGAndPlainTextRemainsText() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let screenshot = NSPasteboardItem()
        XCTAssertTrue(screenshot.setData(try bitmap(.tiff), forType: .tiff))
        XCTAssertTrue(pasteboard.writeObjects([screenshot]))
        let contents = ComposerPasteboard.attachments(from: pasteboard)
        guard case .clipboardImage(let image) = try XCTUnwrap(contents.first) else { return XCTFail("Expected an image") }
        XCTAssertEqual(image.outputType, .png)
        let png = try image.prepare()
        XCTAssertEqual(png.prefix(8), Data([137, 80, 78, 71, 13, 10, 26, 10]))

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("普通文字", forType: .string))
        XCTAssertFalse(ComposerPasteboard.hasAttachments(pasteboard))
        XCTAssertFalse(makeInput().input.pasteAttachments(from: pasteboard))
    }

    @MainActor
    func testMarkedTextHidesPlaceholderAndPublishesOnlyOnCommit() async {
        let text = makeInput()
        let input = text.input
        let automaticRange = NSRange(location: NSNotFound, length: 0)
        var composing = false
        var commits: [String] = []
        input.onEdit = { active, committed in
            composing = active
            if let committed { commits.append(committed) }
        }

        XCTAssertTrue(input.showsPlaceholder)
        input.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: automaticRange)
        XCTAssertTrue(input.hasMarkedText())
        XCTAssertTrue(composing)
        XCTAssertFalse(input.showsPlaceholder)
        XCTAssertTrue(commits.isEmpty)

        input.insertText("你", replacementRange: automaticRange)
        XCTAssertFalse(input.hasMarkedText())
        XCTAssertFalse(composing)
        XCTAssertEqual(commits.last, "你")
        XCTAssertFalse(input.showsPlaceholder)

        input.replaceDraft(with: "")
        XCTAssertTrue(input.showsPlaceholder)
        input.setMarkedText("hao", selectedRange: NSRange(location: 3, length: 0), replacementRange: automaticRange)
        input.replaceDraft(with: "切换后的草稿")
        XCTAssertFalse(input.hasMarkedText())
        XCTAssertEqual(input.string, "切换后的草稿")
        XCTAssertEqual(commits.last, "你")
        withExtendedLifetime(text.storage) {}
    }

    @MainActor
    private func bitmap(_ format: NSBitmapImageRep.FileType) throws -> Data {
        let image = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
                                                   bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
                                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for y in 0..<2 {
            for x in 0..<2 { image.setColor(.systemBlue, atX: x, y: y) }
        }
        return try XCTUnwrap(image.representation(using: format, properties: [:]))
    }

    @MainActor
    private func makeInput() -> (input: ComposerInput, storage: NSTextStorage) {
        _ = NSApplication.shared
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 340, height: 200))
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        let input = ComposerInput(frame: NSRect(x: 0, y: 0, width: 340, height: 60), textContainer: container)
        return (input, storage)
    }
}
