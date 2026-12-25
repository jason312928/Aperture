import XCTest
import PDFKit
import ZIPFoundation
@testable import Aperture

final class ReplyFilesTests: XCTestCase {
    func testReplyRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AttachmentFiles(directory: dir)
        try store.prepare()
        let descriptions = [
            #"{"name":"第一行.xlsx","rows":[[1]]}"#,
            #"{"name":"数据.xlsx","rows":[["中文 & <x>",null,true],["=1+1",2.5]]}"#,
            #"{"name":"报告.pdf","text":"你好 PDF"}"#,
            #"{"name":"test.png","base64":"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="}"#
        ]
        let items = try store.saveReplyFiles(descriptions)
        XCTAssertEqual(items.map(\.kind), [.office, .office, .pdf, .image])
        let data = try store.data(for: items[0].id)
        let archive = try Archive(data: data, accessMode: .read)
        var xml = Data()
        _ = try archive.extract(XCTUnwrap(archive["xl/worksheets/sheet1.xml"])) { xml.append($0) }
        XCTAssertTrue(String(decoding: xml, as: UTF8.self).contains(#"<sheetData><row r="1"><c r="A1" t="n"><v>1</v></c></row></sheetData>"#))
        let pdf = try XCTUnwrap(PDFDocument(data: store.data(for: items[2].id)))
        XCTAssertTrue(pdf.string?.contains("你好") == true)
        let message = Message(id: newID(), role: .user, content: "查看", attachments: items)
        let parts = try XCTUnwrap(store.modelMessages([message]).first?.parts)
        XCTAssertEqual(parts.map(\.type), ["text","text","text","file","image"])
        let fallback = try AttachmentFiles.pdfTextFallback([AIMessage(role: .user, parts: parts)])
        XCTAssertTrue(fallback[0].parts?[3].text?.contains("你好") == true)
        XCTAssertEqual(fallback[0].parts?[4].type, "image")
        XCTAssertTrue(parts[1].text?.contains("A1=1") == true)
        XCTAssertTrue(parts[2].text?.contains("A1=中文 & <x>") == true)
        XCTAssertTrue(parts[2].text?.contains("C1=TRUE") == true)
        XCTAssertTrue(parts[2].text?.contains("A2==1+1") == true)
    }

    func testUnsafeOrMalformedFilesAreRejectedAtomically() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AttachmentFiles(directory: dir)
        try store.prepare()
        for bad in [#"{"name":"../x.txt","text":"a"}"#, #"{"name":"x.xlsx","base64":"YWJj"}"#,
                    #"{"name":"x.command","text":"test"}"#, #"{"name":"x.pdf","base64":"YWJj"}"#] {
            XCTAssertThrowsError(try store.saveReplyFiles([#"{"name":"ok.txt","text":"ok"}"#, bad]))
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
        }
    }
}
