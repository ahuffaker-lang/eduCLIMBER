import Foundation

/// The part of an element name after any namespace prefix: "x:sheet" -> "sheet".
///
/// Real Excel always binds the spreadsheetML namespace as the *default*
/// (unprefixed) namespace, so every element name is already bare. Not every
/// generator does: an Aeries "Print Query to Excel" export binds it to an
/// explicit `x:` prefix instead and uses it on every single element, which is
/// valid XML but means a bare-name match like `elementName == "sheet"` never
/// fires. `XMLParser` (with namespace processing off, the default used
/// everywhere here) hands back the qualified name including that prefix, so
/// comparing by local name instead means it doesn't matter which prefix -- or
/// none -- a given export happens to use.
private func localName(_ elementName: String) -> String {
    guard let colon = elementName.lastIndex(of: ":") else { return elementName }
    return String(elementName[elementName.index(after: colon)...])
}

/// Small XMLParser helpers for the handful of parts an .xlsx export needs.
enum SimpleXML {
    /// Attributes of every element with the given name, in document order.
    static func elements(in data: Data, named name: String) -> [[String: String]] {
        let collector = ElementCollector(name: name)
        let parser = XMLParser(data: data)
        parser.delegate = collector
        parser.parse()
        return collector.found
    }

    /// The workbook's shared string table, one entry per <si>.
    static func sharedStrings(in data: Data) -> [String] {
        let collector = SharedStringCollector()
        let parser = XMLParser(data: data)
        parser.delegate = collector
        parser.parse()
        return collector.strings
    }

    /// The worksheet as a grid of strings, with blank rows and gaps preserved so
    /// row numbers still line up with what the user sees in Excel.
    ///
    /// `dateStyleIndices` (cellXfs positions whose number format is a date --
    /// see `dateStyleIndices(in:)`) tells a plain numeric cell styled that way
    /// to come out as a formatted date instead of Excel's raw day-number, the
    /// same thing visibly happening on screen when the file is open in Excel.
    static func sheetGrid(
        in data: Data, sharedStrings: [String], dateStyleIndices: Set<Int> = []
    ) -> [[String]] {
        let collector = SheetCollector(sharedStrings: sharedStrings, dateStyleIndices: dateStyleIndices)
        let parser = XMLParser(data: data)
        parser.delegate = collector
        parser.parse()
        return collector.grid
    }

    /// Which `cellXfs` positions (the "s" attribute on a `<c>` cell) format
    /// their number as a date -- a built-in id (14-22, 45-47) or a custom
    /// `<numFmt>` whose code looks like one.
    static func dateStyleIndices(in stylesData: Data) -> Set<Int> {
        let collector = StylesCollector()
        let parser = XMLParser(data: stylesData)
        parser.delegate = collector
        parser.parse()
        return collector.dateStyleIndices()
    }
}

/// Built-in number format ids the OOXML spec reserves for a calendar date (14-
/// 17) or a date with a time of day attached (22). Deliberately excludes the
/// built-in *time-only* and elapsed-duration ids (18-21, 45-47): those
/// serials are typically a fraction under 1 with no real date component, and
/// running one through "Excel epoch + N days" would produce a nonsense date
/// instead of the time or duration it actually represents.
private let builtInDateNumFmtIds: Set<Int> = [14, 15, 16, 17, 22]

private final class StylesCollector: NSObject, XMLParserDelegate {
    /// numFmtId -> whether a workbook-defined custom format looks like a date.
    private var customDateFormats: Set<Int> = []
    /// Each `<xf>` under `<cellXfs>`, in document order -- that position is
    /// exactly the style index a cell's "s" attribute references.
    private var cellXfNumFmtIds: [Int] = []
    private var insideCellXfs = false

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes: [String: String] = [:]
    ) {
        switch localName(elementName) {
        case "cellXfs":
            insideCellXfs = true
        case "numFmt":
            if let id = attributes["numFmtId"].flatMap(Int.init), let code = attributes["formatCode"],
               Self.looksLikeADate(code) {
                customDateFormats.insert(id)
            }
        case "xf" where insideCellXfs:
            cellXfNumFmtIds.append(attributes["numFmtId"].flatMap(Int.init) ?? 0)
        default:
            break
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?
    ) {
        if localName(elementName) == "cellXfs" { insideCellXfs = false }
    }

    func dateStyleIndices() -> Set<Int> {
        var result: Set<Int> = []
        for (index, numFmtId) in cellXfNumFmtIds.enumerated()
        where builtInDateNumFmtIds.contains(numFmtId) || customDateFormats.contains(numFmtId) {
            result.insert(index)
        }
        return result
    }

    /// A deliberately loose heuristic: strip quoted literals and bracketed
    /// locale/color directives, then look for "y" (year) or "d" (day) -- the
    /// tokens unique to a real calendar-date format. Checking for "m"/"h"/"s"
    /// too would also catch a pure time-of-day or elapsed-duration format,
    /// whose serial has no real date in it (see `builtInDateNumFmtIds`).
    private static func looksLikeADate(_ code: String) -> Bool {
        var cleaned = ""
        var insideQuote = false
        var insideBracket = false
        for character in code {
            if character == "\"" { insideQuote.toggle(); continue }
            if character == "[" { insideBracket = true; continue }
            if character == "]" { insideBracket = false; continue }
            if insideQuote || insideBracket { continue }
            cleaned.append(character)
        }
        let lowered = cleaned.lowercased()
        guard !lowered.contains("%"), !lowered.contains("e+"), !lowered.contains("e-") else {
            return false
        }
        return lowered.contains("y") || lowered.contains("d")
    }
}

private final class ElementCollector: NSObject, XMLParserDelegate {
    let name: String
    var found: [[String: String]] = []

    init(name: String) { self.name = name }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes: [String: String] = [:]
    ) {
        if localName(elementName) == name {
            found.append(attributes)
        }
    }
}

private final class SharedStringCollector: NSObject, XMLParserDelegate {
    var strings: [String] = []
    private var current = ""
    private var insideItem = false
    private var insideText = false

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes: [String: String] = [:]
    ) {
        switch localName(elementName) {
        case "si":
            insideItem = true
            current = ""
        case "t":
            insideText = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideItem && insideText { current += string }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?
    ) {
        switch localName(elementName) {
        case "si":
            strings.append(current)
            insideItem = false
        case "t":
            insideText = false
        default:
            break
        }
    }
}

private final class SheetCollector: NSObject, XMLParserDelegate {
    private let sharedStrings: [String]
    private let dateStyleIndices: Set<Int>
    private(set) var grid: [[String]] = []

    private var row: [String] = []
    private var expectedRowNumber = 1
    private var cellIndex = 0
    private var cellType = ""
    private var cellStyle: Int?
    private var value = ""
    private var insideValue = false
    private var insideInlineText = false

    init(sharedStrings: [String], dateStyleIndices: Set<Int> = []) {
        self.sharedStrings = sharedStrings
        self.dateStyleIndices = dateStyleIndices
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes: [String: String] = [:]
    ) {
        switch localName(elementName) {
        case "row":
            row = []
            if let reference = attributes["r"], let number = Int(reference) {
                // Excel omits empty rows; re-insert them so row numbers match.
                while expectedRowNumber < number {
                    grid.append([])
                    expectedRowNumber += 1
                }
            }
        case "c":
            cellType = attributes["t"] ?? ""
            cellStyle = attributes["s"].flatMap(Int.init)
            value = ""
            cellIndex = attributes["r"].map(XLSXReader.columnIndex(fromReference:)) ?? row.count
        case "v":
            insideValue = true
        case "t":
            insideInlineText = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideValue || insideInlineText { value += string }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?
    ) {
        switch localName(elementName) {
        case "v":
            insideValue = false
        case "t":
            insideInlineText = false
        case "c":
            while row.count < cellIndex { row.append("") }
            row.append(resolve())
        case "row":
            grid.append(row)
            expectedRowNumber += 1
            row = []
        default:
            break
        }
    }

    /// Turn a raw cell value into display text.
    private func resolve() -> String {
        switch cellType {
        case "s":
            guard let index = Int(value), sharedStrings.indices.contains(index) else { return "" }
            return sharedStrings[index]
        case "inlineStr", "str":
            return value
        case "b":
            return value == "1" ? "TRUE" : "FALSE"
        default:
            // A plain number is Excel's actual storage for a date -- "styled
            // to look like a date" is the only way to tell them apart, since
            // the XML itself carries no date type of its own.
            if let cellStyle, dateStyleIndices.contains(cellStyle), let serial = Double(value),
               let dateString = XLSXReader.excelSerialDateString(serial) {
                return dateString
            }
            return XLSXReader.formatNumber(value)
        }
    }
}
