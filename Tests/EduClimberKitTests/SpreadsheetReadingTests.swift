import XCTest
@testable import EduClimberKit

/// Reading the two source formats: CSV quirks and real .xlsx files.
final class SpreadsheetReadingTests: XCTestCase {
    let converter = RunningRecordsConverter()
    let answers = ["assessment_window": "Trimester 2", "school_year": "2026-2027",
                   "language": "English"]

    var fixtureURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // EduClimberKitTests
            .deletingLastPathComponent()   // Tests
            .appendingPathComponent("Fixtures/sample_export.xlsx")
    }

    /// An Aeries "Print Query to Excel" export: a real .xlsx, but one that
    /// binds the spreadsheetML namespace to an explicit "x:" prefix on every
    /// element instead of leaving it as the default namespace the way real
    /// Excel always does. Built synthetically (not from a real district
    /// export) but byte-for-byte the same part layout and naming -- a lone
    /// `xl/worksheets/sheet.xml` rather than `sheet1.xml`, chosen via
    /// workbook.xml's own relationship rather than the conventional name.
    var namespacePrefixedFixtureURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/aeries_print_query_export.xlsx")
    }

    // MARK: - CSV

    func testQuotedFieldsAndEmbeddedCommas() {
        let rows = CSVReader.parse("a,\"b,c\",d\n1,\"say \"\"hi\"\"\",3\n")
        XCTAssertEqual(rows[0], ["a", "b,c", "d"])
        XCTAssertEqual(rows[1], ["1", "say \"hi\"", "3"])
    }

    func testCarriageReturnLineEndings() {
        XCTAssertEqual(CSVReader.parse("a,b\r\n1,2\r\n"), [["a", "b"], ["1", "2"]])
        XCTAssertEqual(CSVReader.parse("a,b\r1,2"), [["a", "b"], ["1", "2"]])
    }

    func testQuotedFieldFollowedByCRLF() {
        // The closing quote is followed by the CRLF grapheme, which must still
        // end the row rather than land inside the next field.
        XCTAssertEqual(
            CSVReader.parse("\"a\",\"b\"\r\n\"c\",\"d\"\r\n"), [["a", "b"], ["c", "d"]])
    }

    func testEmbeddedNewlineInsideQuotes() {
        XCTAssertEqual(CSVReader.parse("a,\"line1\nline2\"\n"), [["a", "line1\nline2"]])
    }

    func testTabDelimitedIsDetected() {
        let text = "Student\tStudent ID\nGomez, Maria\t123\n"
        XCTAssertEqual(CSVReader.detectDelimiter(in: text), "\t")
    }

    func testBOMIsStripped() {
        XCTAssertEqual(CSVReader.stripBOM("\u{FEFF}Student"), "Student")
    }

    // MARK: - XLSX

    func testReadsRealExcelFile() throws {
        let table = try XLSXReader.read(contentsOf: fixtureURL)
        XCTAssertEqual(
            table.headers,
            ["Student", "Student ID", "Grade Level", "Reading Level (A-Z)", "Proficiency Level"])
        XCTAssertEqual(table.rows.count, 3)  // the blank spacer row is dropped
        XCTAssertEqual(table.value(table.rows[0], "Student"), "Gomez, Maria")
        // A numeric cell must not arrive as "100234.0".
        XCTAssertEqual(table.value(table.rows[0], "Student ID"), "100234")
        XCTAssertEqual(table.value(table.rows[0], "Grade Level"), "K")
        XCTAssertEqual(table.value(table.rows[1], "Grade Level"), "2")
    }

    func testExcelRowNumbersSurviveBlankRows() throws {
        let table = try XLSXReader.read(contentsOf: fixtureURL)
        let result = try Pipeline.convertFile(
            converter: converter, url: fixtureURL, answers: answers)
        XCTAssertEqual(result.rows.count, 2)
        XCTAssertEqual(result.errors.count, 1)
        // "Ray, Jo" is on spreadsheet row 5, counting the blank row 3.
        XCTAssertEqual(result.errors.first?.rowNumber, 5)
        XCTAssertTrue(
            result.errors[0].message.contains("'QQ' is not in the reading level table"),
            result.errors[0].message)
        XCTAssertEqual(table.firstDataRowNumber, 2)
    }

    /// The bug an Aeries "Print Query to Excel" export surfaced: workbook.xml,
    /// sharedStrings.xml, and the worksheet itself all use "x:sheet", "x:si",
    /// "x:row", etc., and the worksheet part is named plain "sheet.xml" --
    /// found only by following workbook.xml's own relationship, since it
    /// doesn't match the "sheet1.xml" fallback either. Every one of those has
    /// to work for this file to read at all.
    func testNamespacePrefixedXLSXConverts() throws {
        let table = try XLSXReader.read(contentsOf: namespacePrefixedFixtureURL)
        XCTAssertEqual(
            table.headers,
            ["School", "Grade", "Student Name", "Student ID", "Start Dt", "End Dt"])
        XCTAssertEqual(table.rows.count, 2)
        XCTAssertEqual(table.value(table.rows[0], "School"), "Test Elementary")
        XCTAssertEqual(table.value(table.rows[0], "Grade"), "3")
        XCTAssertEqual(table.value(table.rows[0], "Student Name"), "Smith, Jordan")
        // A numeric cell must not arrive as "900001.0".
        XCTAssertEqual(table.value(table.rows[0], "Student ID"), "900001")
        // Excel omits a blank trailing cell (End Dt here); row 3 is unaffected.
        XCTAssertEqual(table.value(table.rows[0], "End Dt"), "")
        XCTAssertEqual(table.value(table.rows[1], "Student Name"), "Doe, Casey")
        XCTAssertEqual(table.value(table.rows[1], "End Dt"), "6/10/2027")
    }

    func testNamespacePrefixedWorksheetPathIsFollowedByRelationship() throws {
        let archive = try ZipArchive(contentsOf: namespacePrefixedFixtureURL)
        XCTAssertEqual(try XLSXReader.firstWorksheetPath(archive), "xl/worksheets/sheet.xml")
    }

    func testColumnIndexFromCellReference() {
        XCTAssertEqual(XLSXReader.columnIndex(fromReference: "A1"), 0)
        XCTAssertEqual(XLSXReader.columnIndex(fromReference: "E12"), 4)
        XCTAssertEqual(XLSXReader.columnIndex(fromReference: "AA3"), 26)
        XCTAssertEqual(XLSXReader.columnIndex(fromReference: "BD55"), 55)
    }

    func testNumberFormatting() {
        XCTAssertEqual(XLSXReader.formatNumber("100234"), "100234")
        XCTAssertEqual(XLSXReader.formatNumber("2.0"), "2")
        XCTAssertEqual(XLSXReader.formatNumber("2.5"), "2.5")
        XCTAssertEqual(XLSXReader.formatNumber("K"), "K")
    }

    func testZipReaderFindsWorkbookParts() throws {
        let archive = try ZipArchive(contentsOf: fixtureURL)
        XCTAssertTrue(archive.contains("xl/workbook.xml"))
        let sheetPath = try XLSXReader.firstWorksheetPath(archive)
        XCTAssertTrue(sheetPath.hasPrefix("xl/worksheets/"), sheetPath)
        let xml = try archive.data(for: sheetPath)
        XCTAssertTrue(
            String(data: xml, encoding: .utf8)?.contains("<worksheet") ?? false,
            "decompressed sheet XML should be readable")
    }

    // MARK: - Date-styled numeric cells

    /// A date-styled export built the same way a real one reported this bug:
    /// "Date Completed" (built-in numFmtId 14) and a custom "yyyy-mm-dd"
    /// style both resolve to the same real date; a cell with no style at all
    /// is left as a plain number even in that same column, and a custom
    /// *non*-date format (a percentage) is never mistaken for one either.
    var dateStyledFixtureURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/date_styled_export.xlsx")
    }

    func testReadsADateStyledXLSXFixture() throws {
        let table = try XLSXReader.read(contentsOf: dateStyledFixtureURL)
        XCTAssertEqual(table.value(table.rows[0], "Date Completed"), "10/27/26")
        XCTAssertEqual(table.value(table.rows[0], "Custom Date"), "10/27/26")
        XCTAssertEqual(
            table.value(table.rows[0], "Percent (not a date)"), "0.835",
            "a custom non-date format must not be swept up with the date ones")
        XCTAssertEqual(
            table.value(table.rows[1], "Date Completed"), "89",
            "an unstyled numeric cell is a plain number even in a column that's a date elsewhere")
    }

    func testExcelSerialDateStringConvertsKnownSerials() {
        // 2026-10-27, 2026-10-29, 2026-11-20 -- cross-checked against Python's
        // `datetime.date(1899, 12, 30) + timedelta(days=serial)`.
        XCTAssertEqual(XLSXReader.excelSerialDateString(46322), "10/27/26")
        XCTAssertEqual(XLSXReader.excelSerialDateString(46324), "10/29/26")
        XCTAssertEqual(XLSXReader.excelSerialDateString(46346), "11/20/26")
    }

    func testExcelSerialDateStringRejectsNonsenseValues() {
        XCTAssertNil(XLSXReader.excelSerialDateString(0))
        XCTAssertNil(XLSXReader.excelSerialDateString(-5))
        XCTAssertNil(XLSXReader.excelSerialDateString(.nan))
        XCTAssertNil(XLSXReader.excelSerialDateString(.infinity))
    }

    func testDateStyleIndicesRecognizesABuiltInDateFormat() {
        let styles = """
            <?xml version="1.0"?>
            <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <cellXfs count="2">
            <xf numFmtId="0"/>
            <xf numFmtId="14"/>
            </cellXfs>
            </styleSheet>
            """
        let indices = SimpleXML.dateStyleIndices(in: Data(styles.utf8))
        XCTAssertEqual(indices, [1])
    }

    func testDateStyleIndicesRecognizesACustomDateFormatButNotAPercentage() {
        let styles = """
            <?xml version="1.0"?>
            <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <numFmts count="2">
            <numFmt numFmtId="165" formatCode="yyyy-mm-dd"/>
            <numFmt numFmtId="166" formatCode="0.00%"/>
            </numFmts>
            <cellXfs count="3">
            <xf numFmtId="0"/>
            <xf numFmtId="165"/>
            <xf numFmtId="166"/>
            </cellXfs>
            </styleSheet>
            """
        let indices = SimpleXML.dateStyleIndices(in: Data(styles.utf8))
        XCTAssertEqual(indices, [1])
    }

    /// A pure time-of-day format (built-in id 20, "h:mm") has no real date in
    /// its serial -- running it through the date epoch would produce a
    /// nonsense date, so it's deliberately excluded.
    func testDateStyleIndicesExcludesPureTimeFormats() {
        let styles = """
            <?xml version="1.0"?>
            <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <cellXfs count="2">
            <xf numFmtId="0"/>
            <xf numFmtId="20"/>
            </cellXfs>
            </styleSheet>
            """
        XCTAssertEqual(SimpleXML.dateStyleIndices(in: Data(styles.utf8)), [])
    }

    /// The file has to exist to be sniffed -- an extension alone decides nothing
    /// now, so a missing file reports exactly that. What each real format does is
    /// covered in ExcelFormatTests.
    func testMissingFileIsReportedAsUnreadable() {
        let missing = URL(fileURLWithPath: "/tmp/does-not-exist-\(UUID().uuidString).xls")
        XCTAssertThrowsError(try Pipeline.loadSource(at: missing)) { error in
            guard case .unreadable = (error as? SourceFileError) else {
                return XCTFail("expected .unreadable, got \(error)")
            }
        }
    }
}
