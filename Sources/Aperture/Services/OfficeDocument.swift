import Foundation
import ZIPFoundation

/// Read only document content in memory. Never unpack archive paths or evaluate formulas.
enum OfficeDocument {
    static let types = [
        "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation"
    ]
    static var invalid: ApertureError {
        ApertureError("无法读取 Office 文件，请检查格式、加密或文件大小。", "Check the Office file format, encryption or size.", "Office ファイルの形式、暗号化、サイズを確認してください。")
    }

    static func text(_ data: Data, ext: String) throws -> String {
        let archive = try Archive(data: data, accessMode: .read)
        var entries = [String: Entry]()
        for entry in archive {
            guard entries.count < 4096, entries[entry.path] == nil else { throw invalid }
            entries[entry.path] = entry
        }
        var remaining = 16 * 1024 * 1024
        func xml(_ path: String) throws -> XMLElement {
            guard let entry = entries[path], entry.type == .file, entry.uncompressedSize <= remaining else { throw invalid }
            var bytes = Data()
            let crc = try archive.extract(entry) { chunk in
                remaining -= chunk.count
                guard remaining >= 0 else { throw invalid }
                bytes.append(chunk)
            }
            guard crc == entry.checksum, bytes.count == entry.uncompressedSize,
                  !bytes.contains(0), bytes.range(of: Data("<!DOCTYPE".utf8)) == nil,
                  let root = try XMLDocument(data: bytes, options: [.nodeLoadExternalEntitiesNever, .nodePreserveWhitespace]).rootElement()
            else { throw invalid }
            return root
        }
        var result = ""
        var remainingText = 512 * 1024
        func append(_ value: String) throws {
            remainingText -= value.utf8.count
            guard remainingText >= 0 else {
                throw ApertureError("提取的文字超过 512 KB，请拆分文件。", "Extracted text exceeds 512 KB. Split the file.", "抽出テキストが 512 KB を超えています。ファイルを分割してください。")
            }
            result += value
        }
        func descendants(_ node: XMLNode, _ tag: String) -> [XMLElement] {
            var matches = [XMLElement]()
            var stack = [node]
            while let next = stack.popLast() {
                if let element = next as? XMLElement, element.localName == tag { matches.append(element) }
                if let children = next.children { stack.append(contentsOf: children.reversed()) }
            }
            return matches
        }
        func runs(_ node: XMLNode) -> String {
            descendants(node, "t").compactMap(\.stringValue).joined()
        }
        if ext == "xlsx" {
            var strings = [String]()
            if entries["xl/sharedStrings.xml"] != nil {
                strings = try xml("xl/sharedStrings.xml").elements(forName: "si").map(runs)
            }
            let workbook = try xml("xl/workbook.xml")
            let relations = try xml("xl/_rels/workbook.xml.rels")
            var targets = [String: String]()
            for link in relations.elements(forName: "Relationship") {
                if let id = link.attribute(forName: "Id")?.stringValue, let path = link.attribute(forName: "Target")?.stringValue,
                   link.attribute(forName: "TargetMode")?.stringValue != "External" {
                    targets[id] = path.hasPrefix("/") ? String(path.dropFirst()) : "xl/" + path
                }
            }
            for sheet in descendants(workbook, "sheet") {
                guard let id = sheet.attributes?.first(where: { $0.localName == "id" })?.stringValue,
                      let target = targets[id], target.hasPrefix("xl/worksheets/") else { continue }
                try append("[\(sheet.attribute(forName: "name")?.stringValue ?? target)]\n")
                let root = try xml(target)
                for row in descendants(root, "row") {
                    for cell in row.elements(forName: "c") {
                        var value = cell.elements(forName: "v").first?.stringValue ?? ""
                        switch cell.attribute(forName: "t")?.stringValue {
                        case "inlineStr": value = runs(cell)
                        case "s":
                            guard let i = Int(value), strings.indices.contains(i) else { throw invalid }
                            value = strings[i]
                        case "b": value = value == "1" ? "TRUE" : "FALSE"
                        default:
                            if value.isEmpty, let formula = cell.elements(forName: "f").first?.stringValue { value = "=" + formula }
                        }
                        if !value.isEmpty { try append((cell.attribute(forName: "r")?.stringValue ?? "") + "=" + value + "\t") }
                    }
                    try append("\n")
                }
            }
        } else {
            let paths = ext == "docx" ? ["word/document.xml"] : entries.keys.filter {
                $0.range(of: #"^ppt/slides/slide[0-9]+\.xml$"#, options: .regularExpression) != nil
            }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            for path in paths {
                let root = try xml(path)
                for paragraph in descendants(root, "p") {
                    try append(runs(paragraph) + "\n")
                }
            }
        }
        guard !result.trimmed.isEmpty else { throw invalid }
        return result
    }

    static func workbook(rows: [[Any]]) throws -> Data {
        guard !rows.isEmpty, rows.count <= 10000 else { throw invalid }
        let archive = try Archive(accessMode: .create)
        func add(_ path: String, _ content: String) throws {
            let bytes = Data(content.utf8)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(bytes.count), compressionMethod: .deflate) { offset, count in
                bytes.subdata(in: Int(offset)..<(Int(offset) + count))
            }
        }
        let ns = "http://schemas.openxmlformats.org"
        let rel = ns + "/officeDocument/2006/relationships"
        let sheet = ns + "/spreadsheetml/2006/main"
        try add("[Content_Types].xml", """
        <Types xmlns="\(ns)/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>
        """)
        func relationship(_ type: String, _ target: String) -> String {
            """
            <Relationships xmlns="\(ns)/package/2006/relationships"><Relationship Id="rId1" Type="\(rel)/\(type)" Target="\(target)"/></Relationships>
            """
        }
        try add("_rels/.rels", relationship("officeDocument", "xl/workbook.xml"))
        try add("xl/_rels/workbook.xml.rels", relationship("worksheet", "worksheets/sheet1.xml"))
        try add("xl/workbook.xml", """
        <workbook xmlns="\(sheet)" xmlns:r="\(rel)"><sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>
        """)
        var body = ""
        for (index, row) in rows.enumerated() {
            guard row.count <= 16384 else { throw invalid }
            body += "<row r=\"\(index + 1)\">"
            for (column, cell) in row.enumerated() {
                if cell is NSNull { continue }
                var n = column + 1, label = ""
                while n > 0 {
                    label = String(UnicodeScalar(65 + (n - 1) % 26)!) + label
                    n = (n - 1) / 26
                }
                body += "<c r=\"\(label)\(index + 1)\""
                if let number = cell as? NSNumber {
                    let bool = CFGetTypeID(number) == CFBooleanGetTypeID()
                    body += " t=\"\(bool ? "b" : "n")\"><v>\(number.stringValue)</v></c>"
                } else if let text = cell as? String, text.utf16.count <= 32767 {
                    let escaped = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                    body += " t=\"inlineStr\"><is><t xml:space=\"preserve\">\(escaped)</t></is></c>"
                } else { throw invalid }
            }
            body += "</row>"
        }
        try add("xl/worksheets/sheet1.xml", "<worksheet xmlns=\"\(sheet)\"><sheetData>\(body)</sheetData></worksheet>")
        guard let data = archive.data else { throw invalid }
        return data
    }
}
