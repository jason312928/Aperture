import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

struct AttachmentFiles: Sendable {
    static let maxCount = 8
    static let maxFile = 16 * 1024 * 1024
    static let maxMessage = 24 * 1024 * 1024
    private static let maxText = 512 * 1024
    private static let maxContext = 48 * 1024 * 1024
    private static let textExtensions: Set<String> = [
        "txt", "text", "md", "markdown", "csv", "tsv", "json", "jsonl", "xml", "html", "css",
        "yaml", "yml", "toml", "ini", "log", "tex", "sql", "js", "mjs", "ts", "tsx", "jsx",
        "vue", "svelte", "py", "rb", "sh", "zsh", "go", "rs", "swift", "java", "c", "cpp",
        "h", "hpp", "cs", "php", "kt", "r"
    ]

    let directory: URL
    var cipher: VaultCipher? = nil

    var isEncrypted: Bool { cipher != nil }

    func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    func url(for id: String) throws -> URL {
        guard UUID(uuidString: id) != nil else { throw ApertureError("附件 ID 有误。", "Invalid attachment ID.", "添付ファイルの ID が無効です。") }
        return directory.appendingPathComponent(id + ".bin")
    }

    private func metadataURL(for id: String) throws -> URL {
        try url(for: id).deletingPathExtension().appendingPathExtension("json")
    }

    func metadata(for id: String) throws -> Attachment {
        do {
            let data = try Data(contentsOf: metadataURL(for: id))
            return try JSONDecoder().decode(Attachment.self, from: cipher?.open(data, scope: "attachment-metadata:" + id) ?? data)
        } catch {
            throw ApertureError("本地找不到对话中的附件，请重新添加。", "An attachment could not be found locally. Add it again.", "端末に添付ファイルが見つかりません。追加し直してください。")
        }
    }

    func data(for id: String) throws -> Data {
        let data = try Data(contentsOf: url(for: id), options: .mappedIfSafe)
        return try cipher?.open(data, scope: "attachment-data:" + id) ?? data
    }

    func remove(_ id: String) {
        if let url = try? url(for: id) { try? FileManager.default.removeItem(at: url) }
        if let url = try? metadataURL(for: id) { try? FileManager.default.removeItem(at: url) }
    }

    func readSource(_ source: URL, maxSize: Int) throws -> (Data, String) {
        let filename = source.lastPathComponent
        let accessed = source.startAccessingSecurityScopedResource()
        defer { if accessed { source.stopAccessingSecurityScopedResource() } }
        let fd = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw ApertureError("「\(filename)」无法读取。", "Could not read “\(filename)”.", "「\(filename)」を読み込めませんでした。") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw ApertureError("「\(filename)」请选择文件。", "“\(filename)” must be a file.", "「\(filename)」を追加できません。ファイルを選んでください。")
        }
        guard info.st_size <= Self.maxFile else { throw ApertureError("「\(filename)」超过 16 MB。", "“\(filename)” exceeds 16 MB.",
            "「\(filename)」は 16 MB を超えています。") }
        guard info.st_size <= maxSize else { throw ApertureError("每条消息的附件合计最多 24 MB。", "Attachments can total up to 24 MB per message.",
            "1 件のメッセージに添付できるファイルは合計 24 MB までです。") }
        let expectedSize = Int(info.st_size)
        let data = expectedSize > 0 ? try handle.read(upToCount: expectedSize) ?? Data() : Data()
        guard data.count == info.st_size else { throw ApertureError("「\(filename)」刚刚发生变化，请重新添加。", "“\(filename)” changed. Add it again.",
            "「\(filename)」が変更されました。追加し直してください。") }
        let mediaType = UTType(filenameExtension: source.pathExtension)?.preferredMIMEType ?? ""
        return (data, mediaType)
    }

    func save(_ data: Data, name original: String, mediaType hint: String) throws -> Attachment {
        let name = String(String.UnicodeScalarView(original.unicodeScalars.filter {
            $0.value >= 32 && $0.value != 127
        }).description.trimmed.prefix(160))
        let filename = name.isEmpty ? AppLanguage.current.text("附件", "Attachment", "添付ファイル") : name
        guard !data.isEmpty else { throw ApertureError("「\(filename)」是空文件。", "“\(filename)” is empty.", "「\(filename)」は空のファイルです。") }
        guard data.count <= Self.maxFile else { throw ApertureError("「\(filename)」超过 16 MB。", "“\(filename)” exceeds 16 MB.",
            "「\(filename)」は 16 MB を超えています。") }
        let format = try classify(data, name: filename, hint: hint)
        let item = Attachment(id: newID(), name: filename, size: data.count, kind: format.0, mediaType: format.1)
        let path = try url(for: item.id)
        let metadata = try metadataURL(for: item.id)
        do {
            let encoded = try JSONEncoder().encode(item)
            try write(cipher?.seal(data, scope: "attachment-data:" + item.id) ?? data, to: path)
            try write(cipher?.seal(encoded, scope: "attachment-metadata:" + item.id) ?? encoded, to: metadata)
        } catch {
            remove(item.id)
            throw error
        }
        return item
    }

    func contextText(for file: Attachment) throws -> String {
        let metadata = try metadata(for: file.id)
        let data = try data(for: file.id)
        return try Self.textPart(metadata, data: data)
    }

    private static func textPart(_ file: Attachment, data: Data) throws -> String {
        let text = try file.kind == .office ? OfficeDocument.text(data, ext: (file.name as NSString).pathExtension.lowercased()) : decodeText(data)
        return "附件「\(file.name)」\n\(text)"
    }

    func modelMessages(_ messages: [Message]) throws -> [AIMessage] {
        var bytes = 0
        return try messages.compactMap { message in
            try Task.checkCancellation()
            if message.content.trimmed.isEmpty && (message.attachments ?? []).isEmpty { return nil }
            guard message.role == .user, let attachments = message.attachments, !attachments.isEmpty else {
                let names = (message.attachments ?? []).map { "[Attachment: " + $0.name + "]" }
                return AIMessage(role: message.role, content: ([message.content] + names).joined(separator: "\n"))
            }
            var parts: [AIMessage.Part] = message.content.trimmed.isEmpty ? [] : [.init(type: "text", text: message.content)]
            for file in attachments {
                try Task.checkCancellation()
                let metadata = try metadata(for: file.id)
                bytes += metadata.size
                guard bytes <= Self.maxContext else {
                    throw ApertureError("这条对话的附件超过 48 MB，请新建对话后继续。", "This conversation exceeds 48 MB of attachments. Start a new conversation to continue.",
                        "このチャットの添付ファイルは合計 48 MB を超えています。新規チャットを作成してください。")
                }
                let data = try data(for: file.id)
                switch metadata.kind {
                case .text, .office:
                    parts.append(try .init(type: "text", text: Self.textPart(metadata, data: data)))
                case .image:
                    parts.append(.init(type: "image", data: data, mediaType: metadata.mediaType))
                case .pdf:
                    parts.append(.init(type: "file", data: data, mediaType: metadata.mediaType, filename: metadata.name))
                }
            }
            return AIMessage(role: message.role, parts: parts)
        }
    }

    static func pdfTextFallback(_ messages: [AIMessage]) throws -> [AIMessage] {
        try messages.map { message in
            var result = message
            result.parts = try message.parts?.map { part in
                guard part.mediaType == "application/pdf", let data = part.data else { return part }
                let unreadable = ApertureError("服务商不接受 PDF，且部分页面无法提取文字。请改用支持 PDF 的模型或上传页面截图。",
                    "PDF rejected and some pages have no readable text. Use a PDF model or attach screenshots.",
                    "PDF が拒否され、一部のページからテキストを抽出できません。PDF 対応モデルまたはスクリーンショットを使用してください。")
                guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.pageCount > 0, pdf.allowsCopying else { throw unreadable }
                var value = "PDF (text only, graphics and layout omitted): " + (part.filename ?? "") + "\n"
                var remaining = maxText
                for index in 0..<pdf.pageCount {
                    try Task.checkCancellation()
                    guard let text = pdf.page(at: index)?.string?.trimmed, !text.isEmpty else { throw unreadable }
                    remaining -= text.utf8.count + 1
                    guard remaining >= 0 else { throw ApertureError("PDF 提取文字超过 512 KB，请拆分。", "PDF text exceeds 512 KB. Split the file.", "PDF テキストが 512 KB を超えています。分割してください。") }
                    value += text + "\n"
                }
                return AIMessage.Part(type: "text", text: value)
            }
            return result
        }
    }

    static func png(from data: Data) throws -> Data {
        let output = NSMutableData()
        let error = ApertureError("无法读取剪贴板图片。", "Could not read the image from the clipboard.", "クリップボードの画像を読み込めませんでした。")
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { throw error }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw error }
        return output as Data
    }

    static func decodeText(_ data: Data) throws -> String {
        guard data.count <= maxText else { throw ApertureError("文本附件每份最多 512 KB。", "Each text attachment can be up to 512 KB.",
            "テキストファイルは 1 件あたり 512 KB まで添付できます。") }
        let text: String?
        if data.starts(with: [0xff, 0xfe]) { text = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) }
        else if data.starts(with: [0xfe, 0xff]) { text = String(data: data.dropFirst(2), encoding: .utf16BigEndian) }
        else { text = String(data: data.starts(with: [0xef, 0xbb, 0xbf]) ? data.dropFirst(3) : data, encoding: .utf8) }
        guard let text else { throw ApertureError("文本附件需要使用 UTF-8 或带 BOM 的 UTF-16 编码。", "Text attachments must use UTF-8 or UTF-16 with a byte order mark.",
            "テキストファイルは UTF-8 または BOM 付き UTF-16 で保存してください。") }
        guard !text.contains("\0") else { throw ApertureError("无法读取此文本附件。", "Could not read this text attachment.", "このテキストファイルを読み込めませんでした。") }
        return text
    }

    private func classify(_ data: Data, name: String, hint: String) throws -> (Attachment.Kind, String) {
        if data.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) { return (.image, "image/png") }
        if data.starts(with: [0xff, 0xd8, 0xff]) { return (.image, "image/jpeg") }
        if data.starts(with: "RIFF".utf8), data.dropFirst(8).starts(with: "WEBP".utf8) { return (.image, "image/webp") }
        if data.starts(with: "GIF87a".utf8) || data.starts(with: "GIF89a".utf8) { return (.image, "image/gif") }
        let ext = (name as NSString).pathExtension.lowercased()
        if (hint == "application/pdf" || ext == "pdf"), data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil {
            return (.pdf, "application/pdf")
        }
        if let type = OfficeDocument.types[ext] {
            _ = try OfficeDocument.text(data, ext: ext)
            return (.office, type)
        }
        if Self.textExtensions.contains(ext) || hint.hasPrefix("text/") {
            _ = try Self.decodeText(data)
            return (.text, "text/plain")
        }
        throw ApertureError("「\(name)」格式暂不支持。可以添加 PNG、JPEG、WebP、GIF、XLSX、DOCX、PPTX、PDF 或纯文本文件。", "“\(name)” has an unsupported format. Use PNG, JPEG, WebP, GIF, XLSX, DOCX, PPTX, PDF, or plain text.",
            "「\(name)」の形式には対応していません。PNG、JPEG、WebP、GIF、XLSX、DOCX、PPTX、PDF、またはテキストファイルを追加してください。")
    }

    private func write(_ bytes: Data, to url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw ApertureError("无法保存附件。", "Could not save the attachment.", "添付ファイルを保存できませんでした。") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: bytes)
        try handle.close()
    }
}
