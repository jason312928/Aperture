import AppKit
import UniformTypeIdentifiers

@MainActor
enum ComposerPasteboard {
    static let messageImageName = NSPasteboard.PasteboardType("local.aperture.chat.message-image-name")
    private static let fileOptions: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]

    static func hasAttachments(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: fileOptions) ||
            pasteboard.types?.contains(where: { imageType(for: $0) != nil }) == true
    }

    static func attachments(from pasteboard: NSPasteboard) -> [DraftStore.Input] {
        let urls = fileURLs(from: pasteboard)
        if !urls.isEmpty { return urls.map(DraftStore.Input.file) }
        // One item can advertise several formats for the same image.
        return (pasteboard.pasteboardItems ?? []).prefix(AttachmentFiles.maxCount + 1).compactMap { item in
            let images = item.types.compactMap { type -> (NSPasteboard.PasteboardType, UTType)? in
                imageType(for: type).map { (type, $0) }
            }
            let candidates = images.filter { ClipboardImage.keepsOriginal($0.1) } +
                images.filter { !ClipboardImage.keepsOriginal($0.1) }
            for (representation, type) in candidates {
                if let data = item.data(forType: representation), !data.isEmpty {
                    return .clipboardImage(ClipboardImage(data: data, type: type, filename: item.string(forType: messageImageName)))
                }
            }
            return nil
        }
    }

    static func messageText(from pasteboard: NSPasteboard) -> String? {
        guard pasteboard.types?.contains(messageImageName) == true else { return nil }
        return pasteboard.string(forType: .string)
    }

    static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: fileOptions) as? [URL] ?? []
    }

    private static func imageType(for representation: NSPasteboard.PasteboardType) -> UTType? {
        guard let type = UTType(representation.rawValue), type.conforms(to: .image) else { return nil }
        return type
    }
}

struct ClipboardImage: Sendable {
    let data: Data
    let type: UTType
    var filename: String? = nil

    var outputType: UTType { Self.keepsOriginal(type) ? type : .png }
    var name: String {
        filename ?? AppLanguage.current.text("剪贴板图片", "Clipboard image", "クリップボード画像") + "." + (outputType.preferredFilenameExtension ?? "png")
    }

    static func keepsOriginal(_ type: UTType) -> Bool {
        [.png, .jpeg, .gif, .webP].contains(type)
    }

    func prepare() throws -> Data {
        if outputType == type { return data }
        return try AttachmentFiles.png(from: data)
    }
}
