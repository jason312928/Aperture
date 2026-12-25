import Foundation
import CoreText
import CoreGraphics
import ImageIO
import PDFKit

extension AttachmentFiles {
    func saveReplyFiles(_ descriptions: [String]) throws -> [Attachment] {
        var saved = [Attachment]()
        var total = 0
        let error = ApertureError("无法生成附件，请让模型重新生成或拆分文件。", "Could not create the attachment. Ask for a new or smaller file.", "添付ファイルを生成できません。再生成または分割してください。")
        do {
            guard descriptions.count <= Self.maxCount else { throw error }
            for description in descriptions {
                guard let spec = try JSONSerialization.jsonObject(with: Data(description.utf8)) as? [String: Any],
                      let name = spec["name"] as? String, name.utf16.count <= 140,
                      !name.hasPrefix("."), !name.contains(where: { "/\\:".contains($0) || $0.unicodeScalars.contains { $0.properties.isBidiControl || $0.properties.generalCategory == .control } })
                else { throw error }
                let ext = (name as NSString).pathExtension.lowercased()
                let bytes: Data
                if let base64 = spec["base64"] as? String {
                    guard let data = Data(base64Encoded: base64) else { throw error }
                    switch ext {
                    case "png", "jpg", "jpeg", "webp", "gif":
                        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { throw error }
                    case "pdf": guard let pdf = PDFDocument(data: data), pdf.pageCount > 0 else { throw error }
                    case "xlsx", "docx", "pptx": break
                    default: throw error
                    }
                    bytes = data
                } else if ext == "xlsx", let rows = spec["rows"] as? [[Any]] {
                    bytes = try OfficeDocument.workbook(rows: rows)
                } else if let text = spec["text"] as? String, !text.isEmpty {
                    switch ext {
                    case "pdf": bytes = try Self.renderPDF(text)
                    case "txt", "md", "csv", "tsv", "json": bytes = Data(text.utf8)
                    default: throw error
                    }
                } else { throw error }
                total += bytes.count
                guard total <= Self.maxMessage else { throw error }
                saved.append(try save(bytes, name: name, mediaType: ""))
            }
            return saved
        } catch {
            for item in saved { remove(item.id) }
            throw error
        }
    }

    private static func renderPDF(_ text: String) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { throw OfficeDocument.invalid }
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 12, nil)
        let string = NSAttributedString(string: text, attributes: [.font: font])
        let setter = CTFramesetterCreateWithAttributedString(string)
        let path = CGPath(rect: box.insetBy(dx: 44, dy: 48), transform: nil)
        var offset = 0, pages = 0
        while offset < string.length {
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: offset, length: 0), path, nil)
            let length = CTFrameGetVisibleStringRange(frame).length
            guard length > 0, pages < 200 else { throw OfficeDocument.invalid }
            context.beginPDFPage(nil)
            context.textMatrix = .identity
            CTFrameDraw(frame, context)
            context.endPDFPage()
            offset += length
            pages += 1
        }
        context.closePDF()
        return data as Data
    }
}
