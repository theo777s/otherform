import Foundation

enum DataEngine {
    // MARK: - Public entry point

    static func convert(_ input: URL, to target: String, workspace: URL, cancellation: Cancellation, output: URL, sheetIndex: Int? = nil) throws -> [(URL, String)] {
        try cancellation.check()
        let ext = input.pathExtension.lowercased()
        let rows: [[String]]

        switch ext {
        case "csv":
            rows = try parseDelimited(try loadUTF8(input), separator: 0x2C) // ','
        case "tsv":
            rows = try parseDelimited(try loadUTF8(input), separator: 0x09) // '\t'
        case "json":
            rows = try parseJSON(try Data(contentsOf: input))
        case "yaml", "yml":
            rows = try parseYAML(try loadUTF8(input))
        case "xml":
            rows = try parseXMLTable(try Data(contentsOf: input))
        case "plist":
            rows = try parsePlist(try Data(contentsOf: input))
        case "xlsx":
            return try exportWorkbook(input, workspace: workspace, cancellation: cancellation, sheetIndex: sheetIndex) { rows, index, suffix in
                let file = workspace.appendingPathComponent("sheet-\(index)." + target)
                try write(rows, input: input, target: target, workspace: workspace, cancellation: cancellation, output: file)
                return (file, suffix)
            }
        default:
            throw OtherformError("Unsupported data input format: \(ext.uppercased()).")
        }

        try cancellation.check()

        try write(rows, input: input, target: target, workspace: workspace, cancellation: cancellation, output: output)
        return [(output, "")]
    }

    private static func write(_ rows: [[String]], input: URL, target: String, workspace: URL, cancellation: Cancellation, output: URL) throws {
        switch target {
        case "csv":
            try writeDelimited(rows, separator: ",", to: output)
        case "tsv":
            try writeDelimited(rows, separator: "\t", to: output)
        case "json":
            try JSONSerialization.data(
                withJSONObject: rows,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            ).write(to: output)
        case "yaml":
            try writeYAML(rows, to: output)
        case "xml":
            try writeXMLTable(rows, to: output)
        case "plist":
            try PropertyListSerialization.data(fromPropertyList: rows, format: .xml, options: 0).write(to: output)
        case "md":
            let width = rows.map(\.count).max() ?? 0
            guard width > 0 else { throw OtherformError("No table to export.") }
            guard rows.count <= 5_000_000 / width else { throw OtherformError("Table too large for Markdown.") }
            var table = ""
            for (index, row) in rows.enumerated() {
                try cancellation.check()
                table += "|"
                for column in 0..<width {
                    let cell = column < row.count ? row[column] : ""
                    let text = cell.replacingOccurrences(of: "&", with: "&amp;")
                        .replacingOccurrences(of: "<", with: "&lt;")
                        .replacingOccurrences(of: ">", with: "&gt;")
                        .replacingOccurrences(of: "\\", with: "\\\\")
                        .replacingOccurrences(of: "|", with: "\\|")
                        .replacingOccurrences(of: "`", with: "\\`")
                        .replacingOccurrences(of: "*", with: "\\*")
                        .replacingOccurrences(of: "_", with: "\\_")
                        .replacingOccurrences(of: "[", with: "\\[")
                        .replacingOccurrences(of: "]", with: "\\]")
                        .replacingOccurrences(of: "\r\n", with: "\n")
                        .replacingOccurrences(of: "\r", with: "\n")
                        .replacingOccurrences(of: "\n", with: "<br>")
                    table += " " + text + " |"
                }
                table += "\n"
                if index == 0 { table += "|" + String(repeating: " --- |", count: width) + "\n" }
            }
            try table.write(to: output, atomically: false, encoding: .utf8)
        case "html":
            try writeHTMLTable(rows, title: input.deletingPathExtension().lastPathComponent, to: output)
        case "xlsx":
            try writeXLSX(rows, workspace: workspace, cancellation: cancellation, to: output)
        default:
            throw OtherformError("Unsupported data output format: \(target.uppercased()).")
        }
    }

    // MARK: - Fast UTF-8 RFC 4180 CSV/TSV

    static func loadUTF8(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        guard var text = String(data: data, encoding: .utf8) else {
            throw OtherformError("Input text must use UTF-8 encoding.")
        }
        if text.first == "\u{feff}" { text.removeFirst() }
        return text
    }

    static func parseDelimited(_ text: String, separator: UInt8) throws -> [[String]] {
        let bytes = Array(text.utf8)
        let count = bytes.count
        var rows: [[String]] = []
        var row: [String] = []
        var cellBytes: [UInt8] = []
        cellBytes.reserveCapacity(64)

        var i = 0
        var quoted = false
        var closed = false

        let quote: UInt8 = 0x22 // '"'
        let lf: UInt8 = 0x0A    // '\n'
        let cr: UInt8 = 0x0D    // '\r'

        while i < count {
            let b = bytes[i]
            if quoted {
                if b == quote {
                    if i + 1 < count && bytes[i + 1] == quote {
                        cellBytes.append(quote)
                        i += 1
                    } else {
                        quoted = false
                        closed = true
                    }
                } else {
                    cellBytes.append(b)
                }
            } else if b == separator {
                row.append(String(decoding: cellBytes, as: UTF8.self))
                cellBytes.removeAll(keepingCapacity: true)
                closed = false
            } else if b == lf || b == cr {
                row.append(String(decoding: cellBytes, as: UTF8.self))
                rows.append(row)
                row = []
                cellBytes.removeAll(keepingCapacity: true)
                closed = false
                if b == cr && i + 1 < count && bytes[i + 1] == lf { i += 1 }
            } else if b == quote && cellBytes.isEmpty && !closed {
                quoted = true
            } else {
                if closed || b == quote {
                    throw OtherformError("Malformed quoted CSV/TSV cell near byte \(i + 1).")
                }
                cellBytes.append(b)
            }
            i += 1
        }
        if quoted { throw OtherformError("Unclosed quote in CSV/TSV input.") }
        if !row.isEmpty || !cellBytes.isEmpty || closed {
            row.append(String(decoding: cellBytes, as: UTF8.self))
            rows.append(row)
        }
        return rows
    }

    static func writeDelimited(_ rows: [[String]], separator: String, to output: URL) throws {
        var result = String()
        result.reserveCapacity(rows.count * 48)
        for row in rows {
            for (idx, cell) in row.enumerated() {
                if idx > 0 { result.append(separator) }
                if cell.contains(separator) || cell.contains("\"") || cell.contains("\n") || cell.contains("\r") {
                    result.append("\"")
                    result.append(cell.replacingOccurrences(of: "\"", with: "\"\""))
                    result.append("\"")
                } else {
                    result.append(cell)
                }
            }
            result.append("\r\n")
        }
        try result.write(to: output, atomically: false, encoding: .utf8)
    }

    // MARK: - JSON

    private static func scalarToString(_ value: Any) throws -> String {
        if value is NSNull { return "" }
        if let s = value as? String { return s }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            return n.stringValue
        }
        throw OtherformError("Nested values cannot be represented as flat table cells.")
    }

    private static func parseJSON(_ data: Data) throws -> [[String]] {
        let value = try JSONSerialization.jsonObject(with: data)
        if let arrays = value as? [[Any]] {
            return try arrays.map { row in try row.map { try scalarToString($0) } }
        }
        if let objects = value as? [[String: Any]], !objects.isEmpty {
            var keySet = Set<String>()
            var orderedKeys: [String] = []
            for obj in objects {
                for k in obj.keys.sorted() where !keySet.contains(k) {
                    keySet.insert(k)
                    orderedKeys.append(k)
                }
            }
            let body = try objects.map { obj in
                try orderedKeys.map { k in
                    if let v = obj[k] { return try scalarToString(v) }
                    return ""
                }
            }
            return [orderedKeys] + body
        }
        if let dict = value as? [String: Any] {
            let keys = dict.keys.sorted()
            return [["key", "value"]] + (try keys.map { [$0, try scalarToString(dict[$0]!)] })
        }
        throw OtherformError("JSON tables must be an array of arrays, an array of flat objects, or a flat object.")
    }

    // MARK: - Plist

    private static func parsePlist(_ data: Data) throws -> [[String]] {
        let obj = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        if let arrays = obj as? [[Any]] {
            return try arrays.map { row in try row.map { try scalarToString($0) } }
        }
        if let objects = obj as? [[String: Any]], !objects.isEmpty {
            let keys = Array(Set(objects.flatMap(\.keys))).sorted()
            return [keys] + (try objects.map { row in try keys.map { try row[$0].map(scalarToString) ?? "" } })
        }
        if let dict = obj as? [String: Any] {
            let keys = dict.keys.sorted()
            return [["key", "value"]] + (try keys.map { [$0, try scalarToString(dict[$0]!)] })
        }
        throw OtherformError("Plist input must be an array of rows or a flat dictionary.")
    }

    // MARK: - YAML (lightweight tabular / flat records)

    private static func yamlEscape(_ value: String) -> String {
        if value.isEmpty { return "\"\"" }
        let needsQuote = value.contains(":") || value.contains("#") || value.contains("\n")
            || value.contains("\r") || value.contains("\"") || value.contains("'")
            || value.hasPrefix(" ") || value.hasSuffix(" ")
            || value.hasPrefix("-") || value.hasPrefix("[") || value.hasPrefix("{")
            || ["true", "false", "null", "~", "yes", "no"].contains(value.lowercased())
        if !needsQuote { return value }
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\"\(escaped)\""
    }

    private static func yamlUnquote(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.count >= 2 && trimmed.first == "\"" && trimmed.last == "\"" {
            let inner = String(trimmed.dropFirst().dropLast())
            return inner
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\r", with: "\r")
                .replacingOccurrences(of: "\\t", with: "\t")
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }
        if trimmed.count >= 2 && trimmed.first == "'" && trimmed.last == "'" {
            return String(trimmed.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        return trimmed
    }

    private static func writeYAML(_ rows: [[String]], to output: URL) throws {
        var out = ""
        if rows.count >= 2, let header = rows.first, Set(header).count == header.count, header.allSatisfy({ !$0.isEmpty }) {
            for row in rows.dropFirst() {
                for (i, key) in header.enumerated() {
                    let val = i < row.count ? row[i] : ""
                    let prefix = i == 0 ? "- " : "  "
                    out += "\(prefix)\(yamlEscape(key)): \(yamlEscape(val))\n"
                }
            }
        } else {
            for row in rows {
                let items = row.map { yamlEscape($0) }.joined(separator: ", ")
                out += "- [\(items)]\n"
            }
        }
        try out.write(to: output, atomically: false, encoding: .utf8)
    }

    private static func parseYAML(_ text: String) throws -> [[String]] {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var records: [[String: String]] = []
        var current: [String: String]? = nil
        var listRows: [[String]] = []
        var flatDict: [(String, String)] = []

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed == "---" || trimmed == "..." { continue }
            if trimmed.hasPrefix("- [") && trimmed.hasSuffix("]") {
                let inner = String(trimmed.dropFirst(3).dropLast())
                let parsed = try parseDelimited(inner, separator: 0x2C)
                if let first = parsed.first { listRows.append(first.map { yamlUnquote($0) }) }
            } else if trimmed.hasPrefix("- ") {
                if let cur = current { records.append(cur) }
                current = [:]
                let rest = String(trimmed.dropFirst(2))
                if let colon = rest.firstIndex(of: ":") {
                    let k = yamlUnquote(String(rest[..<colon]))
                    let v = yamlUnquote(String(rest[rest.index(after: colon)...]))
                    current?[k] = v
                }
            } else if current != nil, rawLine.hasPrefix(" "), let colon = trimmed.firstIndex(of: ":") {
                let k = yamlUnquote(String(trimmed[..<colon]))
                let v = yamlUnquote(String(trimmed[trimmed.index(after: colon)...]))
                current?[k] = v
            } else if let colon = trimmed.firstIndex(of: ":") {
                let k = yamlUnquote(String(trimmed[..<colon]))
                let v = yamlUnquote(String(trimmed[trimmed.index(after: colon)...]))
                flatDict.append((k, v))
            }
        }
        if let cur = current { records.append(cur) }

        if !records.isEmpty {
            var keys: [String] = []
            var seen = Set<String>()
            for rec in records {
                for k in rec.keys.sorted() where !seen.contains(k) { seen.insert(k); keys.append(k) }
            }
            return [keys] + records.map { rec in keys.map { rec[$0] ?? "" } }
        }
        if !listRows.isEmpty { return listRows }
        if !flatDict.isEmpty { return [["key", "value"]] + flatDict.map { [$0.0, $0.1] } }
        throw OtherformError("Could not parse tabular data from YAML input.")
    }

    // MARK: - XML Table

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func writeXMLTable(_ rows: [[String]], to output: URL) throws {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<table>\n"
        for row in rows {
            xml += "  <row>\n"
            for cell in row {
                xml += "    <cell>\(xmlEscape(cell))</cell>\n"
            }
            xml += "  </row>\n"
        }
        xml += "</table>\n"
        try xml.write(to: output, atomically: false, encoding: .utf8)
    }

    private static func parseXMLTable(_ data: Data) throws -> [[String]] {
        final class TableXMLDelegate: NSObject, XMLParserDelegate {
            var rows: [[String]] = []
            var currentRow: [String]? = nil
            var currentCell: String? = nil
            var depth = 0
            var rowTag: String? = nil

            func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
                depth += 1
                if depth == 2 {
                    rowTag = elementName
                    currentRow = []
                } else if depth == 3, currentRow != nil {
                    currentCell = ""
                }
            }
            func parser(_ parser: XMLParser, foundCharacters string: String) {
                currentCell?.append(string)
            }
            func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
                if depth == 3, let cell = currentCell {
                    currentRow?.append(cell)
                    currentCell = nil
                } else if depth == 2, let row = currentRow {
                    rows.append(row)
                    currentRow = nil
                }
                depth -= 1
            }
        }
        let delegate = TableXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), !delegate.rows.isEmpty else {
            throw OtherformError("Could not extract table rows from XML input.")
        }
        return delegate.rows
    }

    // MARK: - HTML Table

    private static func writeHTMLTable(_ rows: [[String]], title: String, to output: URL) throws {
        var html = """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><title>\(xmlEscape(title))</title>
        <style>body{font-family:-apple-system,BlinkMacSystemFont,sans-serif;padding:24px;color:#111}table{border-collapse:collapse;width:100%}th,td{border:1px solid #d4d4d8;padding:8px 12px;text-align:left}th{background:#f4f4f5;font-weight:600}tr:nth-child(even) td{background:#fafafa}</style>
        </head><body><table>
        """
        for (i, row) in rows.enumerated() {
            let tag = i == 0 ? "th" : "td"
            html += "<tr>" + row.map { "<\(tag)>\(xmlEscape($0))</\(tag)>" }.joined() + "</tr>\n"
        }
        html += "</table></body></html>\n"
        try html.write(to: output, atomically: false, encoding: .utf8)
    }

    // MARK: - Native XLSX Reader & Writer (Zero LibreOffice!)

    private static func columnIndex(fromCellRef ref: String) -> Int {
        var index = 0
        for scalar in ref.unicodeScalars {
            if index > 16384 { return 16384 }
            if scalar.value >= 65 && scalar.value <= 90 {
                index = index * 26 + Int(scalar.value - 64)
            } else if scalar.value >= 97 && scalar.value <= 122 {
                index = index * 26 + Int(scalar.value - 96)
            } else {
                break
            }
        }
        return max(0, index - 1)
    }

    private static func columnLetters(for zeroBasedIndex: Int) -> String {
        var n = zeroBasedIndex + 1
        var result = ""
        while n > 0 {
            let rem = (n - 1) % 26
            result = String(UnicodeScalar(65 + rem)!) + result
            n = (n - 1) / 26
        }
        return result
    }

    static func sheetNames(_ input: URL) -> [String] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = directory.appendingPathComponent("workbook.xml")
            try Engine.run(URL(fileURLWithPath: "/usr/bin/unzip"), ["-p", input.path, "xl/workbook.xml"],
                           workspace: directory, cancellation: Cancellation(), stdout: file)
            let xml = try XMLDocument(contentsOf: file, options: [.nodeLoadExternalEntitiesNever])
            return try xml.nodes(forXPath: "//*[local-name()='sheets']/*[local-name()='sheet']").map {
                ($0 as? XMLElement)?.attribute(forName: "name")?.stringValue ?? "Sheet"
            }
        } catch { return [] }
    }

    private static func exportWorkbook(_ input: URL, workspace: URL, cancellation: Cancellation, sheetIndex: Int?,
        emit: ([[String]], Int, String) throws -> (URL, String)) throws -> [(URL, String)] {
        let extractDir = workspace.appendingPathComponent("xlsx-in", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        try Engine.run(
            URL(fileURLWithPath: "/usr/bin/unzip"),
            ["-qq", "-o", input.path, "-d", extractDir.path],
            workspace: workspace,
            cancellation: cancellation
        )

        // 1. Parse sharedStrings.xml if present
        var sharedStrings: [String] = []
        let sharedURL = extractDir.appendingPathComponent("xl/sharedStrings.xml")
        if let sharedData = try? Data(contentsOf: sharedURL) {
            final class SharedStringsDelegate: NSObject, XMLParserDelegate {
                var strings: [String] = []
                var inSI = false
                var inT = false
                var current = ""
                func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
                    if name == "si" { inSI = true; current = "" }
                    else if inSI && name == "t" { inT = true }
                }
                func parser(_ parser: XMLParser, foundCharacters string: String) {
                    if inT { current.append(string) }
                }
                func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
                    if name == "t" { inT = false }
                    else if name == "si" { inSI = false; strings.append(current) }
                }
            }
            let delegate = SharedStringsDelegate()
            let parser = XMLParser(data: sharedData)
            parser.delegate = delegate
            parser.parse()
            guard parser.parserError == nil else { throw OtherformError("Cannot read workbook text.") }
            sharedStrings = delegate.strings
        }

        let xl = extractDir.appendingPathComponent("xl")
        let book = try XMLDocument(contentsOf: xl.appendingPathComponent("workbook.xml"), options: [.nodeLoadExternalEntitiesNever])
        let links = try XMLDocument(contentsOf: xl.appendingPathComponent("_rels/workbook.xml.rels"), options: [.nodeLoadExternalEntitiesNever])
        var paths = [String: String]()
        for case let rel as XMLElement in links.rootElement()?.children ?? [] {
            if let id = rel.attribute(forName: "Id")?.stringValue, let path = rel.attribute(forName: "Target")?.stringValue,
               rel.attribute(forName: "Type")?.stringValue?.hasSuffix("/worksheet") == true {
                paths[id] = path.hasPrefix("/xl/") ? String(path.dropFirst(4)) : path
            }
        }
        let sheets = try book.nodes(forXPath: "//*[local-name()='sheets']/*[local-name()='sheet']").compactMap { $0 as? XMLElement }
        var results = [(URL,String)]()
        for (idx, sheet) in sheets.enumerated() {
            try cancellation.check()
            if let sheetIndex, idx + 1 != sheetIndex { continue }
            guard let id = sheet.attributes?.first(where: { $0.localName == "id" })?.stringValue,
                  let path = paths[id], path.hasPrefix("worksheets/"), !path.contains("..") else {
                throw OtherformError("Cannot resolve worksheet \(idx+1). Choose a data sheet.")
            }
            let sheetURL = xl.appendingPathComponent(path)
            let name = sheet.attribute(forName: "name")?.stringValue ?? "Sheet"
            let safe = String(name.prefix(32)).components(separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters)).joined(separator: "-")
            let rows = try readSheet(sheetURL, sharedStrings: sharedStrings)
            results.append(try emit(rows, idx, sheets.count > 1 ? "-\(idx+1)-\(safe)" : ""))
        }
        guard !results.isEmpty else { throw OtherformError("That worksheet does not exist. Choose All sheets.") }
        return results
    }

    private static func readSheet(_ sheetURL: URL, sharedStrings: [String]) throws -> [[String]] {
        guard let sheetData = try? Data(contentsOf: sheetURL) else {
            throw OtherformError("Could not locate worksheet data inside XLSX file.")
        }

        final class SheetDelegate: NSObject, XMLParserDelegate {
            let shared: [String]
            init(shared: [String]) { self.shared = shared }
            var rows: [[String]] = []
            var currentRow: [Int: String] = [:]
            var maxCol = -1
            var cellType = ""
            var cellCol = 0
            var inValue = false
            var inInlineText = false
            var buffer = ""

            func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
                if name == "row" {
                    currentRow = [:]
                    maxCol = -1
                } else if name == "c" {
                    cellType = attributes["t"] ?? ""
                    cellCol = attributes["r"].map(DataEngine.columnIndex(fromCellRef:)) ?? (maxCol + 1)
                    buffer = ""
                } else if name == "v" {
                    inValue = true
                    buffer = ""
                } else if name == "t" {
                    inInlineText = true
                }
            }
            func parser(_ parser: XMLParser, foundCharacters string: String) {
                if inValue || inInlineText { buffer.append(string) }
            }
            func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
                if name == "v" {
                    inValue = false
                } else if name == "t" {
                    inInlineText = false
                } else if name == "c" {
                    let value: String
                    if cellType == "s", let idx = Int(buffer), idx >= 0, idx < shared.count {
                        value = shared[idx]
                    } else if cellType == "b" {
                        value = buffer == "1" ? "true" : "false"
                    } else {
                        value = buffer
                    }
                    guard cellCol < 16384 else { parser.abortParsing(); return }
                    currentRow[cellCol] = value
                    if cellCol > maxCol { maxCol = cellCol }
                } else if name == "row" {
                    if maxCol >= 0 {
                        let arr = (0...maxCol).map { currentRow[$0] ?? "" }
                        rows.append(arr)
                    } else {
                        rows.append([])
                    }
                }
            }
        }

        let sheetDelegate = SheetDelegate(shared: sharedStrings)
        let sheetParser = XMLParser(data: sheetData)
        sheetParser.delegate = sheetDelegate
        guard sheetParser.parse() else {
            throw OtherformError("Failed to parse XLSX worksheet XML.")
        }
        return sheetDelegate.rows
    }

    static func writeXLSX(_ rows: [[String]], workspace: URL, cancellation: Cancellation, to output: URL) throws {
        let fm = FileManager.default
        let root = workspace.appendingPathComponent("xlsx-out", isDirectory: true)
        let relsDir = root.appendingPathComponent("_rels", isDirectory: true)
        let xlDir = root.appendingPathComponent("xl", isDirectory: true)
        let xlRelsDir = xlDir.appendingPathComponent("_rels", isDirectory: true)
        let sheetsDir = xlDir.appendingPathComponent("worksheets", isDirectory: true)
        for dir in [relsDir, xlRelsDir, sheetsDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
          <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
        </Types>
        """
        try contentTypes.write(to: root.appendingPathComponent("[Content_Types].xml"), atomically: false, encoding: .utf8)

        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
        </Relationships>
        """
        try rootRels.write(to: relsDir.appendingPathComponent(".rels"), atomically: false, encoding: .utf8)

        let workbook = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets>
        </workbook>
        """
        try workbook.write(to: xlDir.appendingPathComponent("workbook.xml"), atomically: false, encoding: .utf8)

        let workbookRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
        </Relationships>
        """
        try workbookRels.write(to: xlRelsDir.appendingPathComponent("workbook.xml.rels"), atomically: false, encoding: .utf8)

        var sheetXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
        """
        for (rIdx, row) in rows.enumerated() {
            let rNum = rIdx + 1
            sheetXML += "<row r=\"\(rNum)\">"
            for (cIdx, cell) in row.enumerated() {
                let ref = "\(columnLetters(for: cIdx))\(rNum)"
                if cell.filter({ $0.isNumber }).count <= 15, let num = Double(cell), !cell.isEmpty, !cell.hasPrefix("0") || cell == "0" || cell.hasPrefix("0."), !num.isNaN, !num.isInfinite {
                    sheetXML += "<c r=\"\(ref)\"><v>\(cell)</v></c>"
                } else {
                    sheetXML += "<c r=\"\(ref)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(xmlEscape(cell))</t></is></c>"
                }
            }
            sheetXML += "</row>"
        }
        sheetXML += "</sheetData></worksheet>"
        try sheetXML.write(to: sheetsDir.appendingPathComponent("sheet1.xml"), atomically: false, encoding: .utf8)

        try Engine.run(
            URL(fileURLWithPath: "/usr/bin/zip"),
            ["-q", "-r", output.path, "."],
            workspace: workspace,
            workingDirectory: root,
            cancellation: cancellation
        )
    }
}
