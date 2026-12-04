import XCTest
@testable import EduClimberKit

final class FormativeConverterTests: XCTestCase {
    // A fresh, nonexistent path per test run -- FormativeIDMatchStore treats
    // a missing file as "no saved matches" rather than an error, and this
    // keeps tests from ever touching the real, shared Application Support
    // location (or each other, via UUID).
    let converter = FormativeConverter(matchStoreURL: FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
        .appendingPathComponent("formative_id_matches.csv"))
    let header = "Timestamp,Org,Teacher ID,Teacher name,Class ID,Class,Student ID,Email/username,"
        + "Last name,First name,Total score (%),Total score (points),Points possible,Q1 - Score\n"

    func writeCSV(_ body: String, name: String = "formative.csv") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let file = url.appendingPathComponent(name)
        try (header + body).write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    /// Mirrors the real roster's exact header -- Student ID, Grade, School,
    /// StuEmail, First Name, Last Name. First/Last Name are blank by default
    /// (falls back to Formative's own name, matching most tests); pass
    /// `names` keyed by email to test the roster's name taking precedence.
    func writeRosterCSV(
        _ rows: [(email: String, id: String, grade: String)],
        emailHeader: String = "StuEmail",
        names: [String: (first: String, last: String)] = [:]
    ) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("roster.csv")
        var text = "Student ID,Grade,School,\(emailHeader),First Name,Last Name\n"
        for row in rows {
            let name = names[row.email] ?? (first: "", last: "")
            text += "\(row.id),\(row.grade),Edwards,\(row.email),\(name.first),\(name.last)\n"
        }
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    // A real-shaped rollup row (blank Student ID/Email) -- a "Totals" line.
    let totalsRow = "Totals,,,,,,,,,,42,794.9,1872,28\n"
    // A real-shaped school subtotal row -- also no Student ID/Email.
    let schoolSubtotalRow = ",Katherine Edwards Middle,,,,,,,,,40,653,\"1,504\",30\n"

    let submittedRow =
        "\"10/2/2026, 9:14:50 AM\",Katherine Edwards Middle,migrated-516773,Andrea St. John,"
        + "6a972feb3923f362ab069487,ELA and Social Studies - St. John,"
        + "6aa35b06dfcecc915a66a9ba,ahernandezzepeda54@whittiercity.net,Hernandez Zepeda,Agustin,"
        + "44,3.5,8,0\n"

    let notSubmittedRow =
        ",Katherine Edwards Middle,migrated-516773,Andrea St. John,6a972feb3923f362ab069487,"
        + "ELA and Social Studies - St. John,6324db286fc1109e2a623ec0,dmancera19@whittiercity.net,"
        + "Mancera,Delylah,,,,\n"

    /// A real student row (Student ID present, submitted, scored) but with no
    /// email -- Formative doesn't always have one on file. This must NOT be
    /// treated like a rollup row.
    let blankEmailRow = "\"10/2/2026, 9:14:50 AM\",Katherine Edwards Middle,migrated-516773,"
        + "Andrea St. John,6a972feb3923f362ab069487,ELA and Social Studies - St. John,"
        + "6aa35b06dfcecc915a66a9ba,,Hernandez Zepeda,Agustin,44,3.5,8,0\n"

    /// Formative doesn't always leave this field truly blank when it has no
    /// real email on file -- a real export showed exactly this shape
    /// instead: a name fragment glued to the Formative id, no "@" anywhere.
    /// Computed, not stored: a stored property's initializer can't reference
    /// another instance property (submittedRow) before self exists.
    var placeholderEmailRow: String {
        submittedRow.replacingOccurrences(
            of: "ahernandezzepeda54@whittiercity.net", with: "agustinh6aa35b06dfcecc915a66a9ba")
    }

    func answers(rosterPath: String) -> [String: String] {
        [
            "assessment_group": "Social Studies Benchmarks",
            "assessment_name": "Benchmark 1: Origins of Civilization",
            "assessment_window": "Test 1",
            "school_year": "2026-2027",
            "roster_file": rosterPath,
        ]
    }

    func convert(
        _ url: URL, answers: [String: String], using testConverter: FormativeConverter? = nil
    ) throws -> ConversionResult {
        try Pipeline.convertFile(converter: testConverter ?? converter, url: url, answers: answers)
    }

    func writeMatchStore(_ matches: [(id: String, email: String)]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("formative_id_matches.csv")
        try FormativeIDMatchStore.save(
            matches.map { FormativeIDMatch(formativeID: $0.id, email: $0.email) }, to: file)
        return file
    }

    // MARK: - Skipping rollup rows

    func testRollupRowsAreSkippedSilently() throws {
        let roster = try writeRosterCSV([(email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6")])
        let url = try writeCSV(totalsRow + schoolSubtotalRow + submittedRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertTrue(result.isClean, "\(result.errors.map(\.description))")
        XCTAssertEqual(result.rows.count, 1)
    }

    /// A real student with a blank email must never be silently dropped the
    /// way a genuine rollup row is -- it has to at least surface as a
    /// flagged problem, which these next two sections exercise.
    func testBlankEmailRowIsNotTreatedAsARollupRow() throws {
        let roster = try writeRosterCSV([(email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6")])
        let url = try writeCSV(blankEmailRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertFalse(result.isClean, "a blank-email student should be flagged, not silently dropped")
        XCTAssertTrue(result.errors.contains { $0.message.contains("Tools > Formative ID Matches") })
    }

    // MARK: - Falling back to the Formative ID Matches store

    func testBlankEmailFallsBackToASavedMatch() throws {
        let matchStore = try writeMatchStore(
            [(id: "6aa35b06dfcecc915a66a9ba", email: "ahernandezzepeda54@whittiercity.net")])
        let roster = try writeRosterCSV([(email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6")])
        let url = try writeCSV(blankEmailRow)
        let result = try convert(
            url, answers: answers(rosterPath: roster.path),
            using: FormativeConverter(matchStoreURL: matchStore))
        XCTAssertTrue(result.isClean, "\(result.errors.map(\.description))")
        XCTAssertEqual(result.rows.first?["Student ID"], "20221371")
    }

    func testUsingASavedMatchIsReportedAsANotice() throws {
        let matchStore = try writeMatchStore(
            [(id: "6aa35b06dfcecc915a66a9ba", email: "ahernandezzepeda54@whittiercity.net")])
        let roster = try writeRosterCSV([(email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6")])
        let url = try writeCSV(blankEmailRow)
        let result = try convert(
            url, answers: answers(rosterPath: roster.path),
            using: FormativeConverter(matchStoreURL: matchStore))
        XCTAssertTrue(
            result.notices.contains { $0.message.contains("filled in from a saved match") },
            "\(result.notices.map(\.message))")
    }

    func testAnUnrelatedSavedMatchDoesNotMaskAStillUnmatchedID() throws {
        let matchStore = try writeMatchStore([(id: "some-other-id", email: "someone@whittiercity.net")])
        let roster = try writeRosterCSV([(email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6")])
        let url = try writeCSV(blankEmailRow)
        let result = try convert(
            url, answers: answers(rosterPath: roster.path),
            using: FormativeConverter(matchStoreURL: matchStore))
        XCTAssertTrue(result.errors.contains { $0.message.contains("Tools > Formative ID Matches") })
    }

    // MARK: - A placeholder "email" (no @) is treated the same as a blank one

    func testPlaceholderEmailFallsBackToASavedMatch() throws {
        let matchStore = try writeMatchStore(
            [(id: "6aa35b06dfcecc915a66a9ba", email: "ahernandezzepeda54@whittiercity.net")])
        let roster = try writeRosterCSV([(email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6")])
        let url = try writeCSV(placeholderEmailRow)
        let result = try convert(
            url, answers: answers(rosterPath: roster.path),
            using: FormativeConverter(matchStoreURL: matchStore))
        XCTAssertTrue(result.isClean, "\(result.errors.map(\.description))")
        XCTAssertEqual(result.rows.first?["Student ID"], "20221371")
    }

    func testPlaceholderEmailWithNoSavedMatchIsFlaggedClearlyNotAsABadRosterLookup() throws {
        let roster = try writeRosterCSV([(email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6")])
        let url = try writeCSV(placeholderEmailRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertTrue(result.errors.contains { $0.message.contains("Tools > Formative ID Matches") })
        XCTAssertFalse(
            result.errors.contains { $0.message.contains("was not found in the roster") },
            "a placeholder with no @ is 'no email', not a bad roster lookup: \(result.errors.map(\.message))")
    }

    // MARK: - Full row mapping

    func testFullRowMapping() throws {
        let roster = try writeRosterCSV([(email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6")])
        let url = try writeCSV(submittedRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertTrue(result.isClean, "\(result.errors.map(\.description))")
        XCTAssertEqual(result.rows.first, [
            "Assessment Group": "Social Studies Benchmarks",
            "Assessment Name": "Benchmark 1: Origins of Civilization",
            "Assessment Window": "Test 1",
            "School Year": "2026-2027",
            "Student ID": "20221371",
            "Student First Name": "Agustin",
            "Student Middle Initial": "",
            "Student Last Name": "Hernandez Zepeda",
            "Date of Birth": "",
            "Student Grade Level": "6",
            "Score": "44",
        ])
    }

    func testRosterEmailMatchIsCaseInsensitive() throws {
        let roster = try writeRosterCSV([(email: "AHernandezZepeda54@WhittierCity.net", id: "20221371", grade: "6")])
        let url = try writeCSV(submittedRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertTrue(result.isClean, "\(result.errors.map(\.description))")
        XCTAssertEqual(result.rows.first?["Student ID"], "20221371")
    }

    /// "Email" is kept as a fallback alongside the real "StuEmail" header.
    func testRosterAcceptsPlainEmailHeaderToo() throws {
        let roster = try writeRosterCSV(
            [(email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6")],
            emailHeader: "Email")
        let url = try writeCSV(submittedRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertTrue(result.isClean, "\(result.errors.map(\.description))")
        XCTAssertEqual(result.rows.first?["Student ID"], "20221371")
    }

    // MARK: - Not yet submitted

    func testNotSubmittedIsFlaggedButDoesNotBlockOtherRows() throws {
        let roster = try writeRosterCSV([
            (email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6"),
            (email: "dmancera19@whittiercity.net", id: "20221372", grade: "6"),
        ])
        let url = try writeCSV(submittedRow + notSubmittedRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertEqual(result.rows.count, 1, "only the submitted row should convert")
        XCTAssertTrue(
            result.errors.contains { $0.message.contains("has not yet submitted") },
            "\(result.errors.map(\.message))")
    }

    func testNotSubmittedStudentsAreCollectedIntoAFollowUpReport() throws {
        let roster = try writeRosterCSV([
            (email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6"),
            (email: "dmancera19@whittiercity.net", id: "20221372", grade: "6"),
        ])
        let url = try writeCSV(submittedRow + notSubmittedRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        let followUp = try XCTUnwrap(result.followUpReport)
        XCTAssertEqual(followUp.title, "Not Yet Submitted")
        XCTAssertEqual(followUp.rows.count, 1)
        XCTAssertEqual(followUp.rows.first?["Email"], "dmancera19@whittiercity.net")
    }

    func testNoFollowUpReportWhenEveryoneSubmitted() throws {
        let roster = try writeRosterCSV([(email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6")])
        let url = try writeCSV(submittedRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertNil(result.followUpReport)
    }

    // MARK: - Roster name overrides Formative's (sometimes truncated) name

    func testRosterNameOverridesFormativesOwnName() throws {
        // Formative's own export sometimes truncates a last name to a
        // single letter (seen for real as "G, Matthew" instead of
        // "Garcia, Matthew"); the roster is the district's own student
        // list, so it wins whenever it has a name at all.
        let roster = try writeRosterCSV(
            [(email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6")],
            names: ["ahernandezzepeda54@whittiercity.net": (first: "Agustin", last: "Hernandez-Zepeda")])
        let truncatedRow = submittedRow.replacingOccurrences(
            of: "Hernandez Zepeda,Agustin", with: "H,Agustin")
        let url = try writeCSV(truncatedRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertTrue(result.isClean, "\(result.errors.map(\.description))")
        XCTAssertEqual(result.rows.first?["Student Last Name"], "Hernandez-Zepeda")
        XCTAssertEqual(result.rows.first?["Student First Name"], "Agustin")
    }

    func testFormativesNameIsUsedWhenTheRosterHasNone() throws {
        let roster = try writeRosterCSV([(email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6")])
        let url = try writeCSV(submittedRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertTrue(result.isClean, "\(result.errors.map(\.description))")
        XCTAssertEqual(result.rows.first?["Student Last Name"], "Hernandez Zepeda")
        XCTAssertEqual(result.rows.first?["Student First Name"], "Agustin")
    }

    // MARK: - The roster join

    func testEmailNotInRosterIsFlagged() throws {
        let roster = try writeRosterCSV([(email: "someone-else@whittiercity.net", id: "99999999", grade: "6")])
        let url = try writeCSV(submittedRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertTrue(
            result.errors.contains { $0.message.contains("was not found in the roster") },
            "\(result.errors.map(\.message))")
    }

    func testThrowsWhenRosterFileCannotBeRead() {
        let url = try! writeCSV(submittedRow)
        XCTAssertThrowsError(
            try convert(url, answers: answers(rosterPath: "/nonexistent/roster.csv"))
        ) { error in
            XCTAssertTrue(
                (error as? ConverterError)?.message.contains("Could not read the roster") == true)
        }
    }

    // MARK: - Student Roster fallback

    /// An email missing from the per-batch roster file isn't automatically a
    /// dead end -- the shared Student Roster (fed by "Fix & Remember…" in a
    /// review window, or the Student Roster window directly) is checked next.
    func testEmailNotInPerBatchRosterFallsBackToTheSharedStudentRoster() throws {
        let rosterStoreURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("student_roster.csv")
        try StudentRosterStore.save(
            [StudentRosterEntry(
                studentID: "20221371", email: "ahernandezzepeda54@whittiercity.net", grade: "6")],
            to: rosterStoreURL)
        let converterWithRoster = FormativeConverter(
            matchStoreURL: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
                .appendingPathComponent("formative_id_matches.csv"),
            rosterStoreURL: rosterStoreURL)

        let emptyRoster = try writeRosterCSV([])
        let url = try writeCSV(submittedRow)
        let result = try convert(
            url, answers: answers(rosterPath: emptyRoster.path), using: converterWithRoster)
        XCTAssertTrue(result.isClean, "\(result.errors.map(\.description))")
        XCTAssertEqual(result.rows.first?["Student ID"], "20221371")
        XCTAssertEqual(result.rows.first?["Student Grade Level"], "6")
    }

    /// Exactly the gap a real district hit: a row with no export email and no
    /// saved Formative ID Match used to be a dead end even after "Fix &
    /// Remember" saved an entry for this student, because the shared lookup
    /// only matched by email -- which this row still doesn't have. Now the
    /// student's name (always present on the row, even without an email)
    /// finds the shared entry, picks up its email, and the rest of the
    /// lookup runs exactly as if the export had supplied it.
    func testBlankEmailFallsBackToTheSharedStudentRosterByName() throws {
        let rosterStoreURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("student_roster.csv")
        try StudentRosterStore.save(
            [StudentRosterEntry(
                email: "ahernandezzepeda54@whittiercity.net", firstName: "Agustin",
                lastName: "Hernandez Zepeda")],
            to: rosterStoreURL)
        let converterWithRoster = FormativeConverter(
            matchStoreURL: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
                .appendingPathComponent("formative_id_matches.csv"),
            rosterStoreURL: rosterStoreURL)

        let roster = try writeRosterCSV([(email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6")])
        let url = try writeCSV(blankEmailRow)
        let result = try convert(
            url, answers: answers(rosterPath: roster.path), using: converterWithRoster)
        XCTAssertTrue(result.isClean, "\(result.errors.map(\.description))")
        XCTAssertEqual(result.rows.first?["Student ID"], "20221371")
    }

    /// When the shared entry found by name already carries a Student ID and
    /// Grade directly -- e.g. typed into "Fix & Remember" without an email
    /// at all -- that's enough on its own; there was never a need to also
    /// resolve an email just to look the same information up again.
    func testBlankEmailResolvesDirectlyFromASharedEntryWithNoEmailAtAll() throws {
        let rosterStoreURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("student_roster.csv")
        try StudentRosterStore.save(
            [StudentRosterEntry(
                studentID: "20221371", firstName: "Agustin", lastName: "Hernandez Zepeda", grade: "6")],
            to: rosterStoreURL)
        let converterWithRoster = FormativeConverter(
            matchStoreURL: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
                .appendingPathComponent("formative_id_matches.csv"),
            rosterStoreURL: rosterStoreURL)

        let emptyRoster = try writeRosterCSV([])
        let url = try writeCSV(blankEmailRow)
        let result = try convert(
            url, answers: answers(rosterPath: emptyRoster.path), using: converterWithRoster)
        XCTAssertTrue(result.isClean, "\(result.errors.map(\.description))")
        XCTAssertEqual(result.rows.first?["Student ID"], "20221371")
        XCTAssertEqual(result.rows.first?["Student Grade Level"], "6")
    }

    /// A Student ID alone (no Grade yet) gets this row past the "no email"
    /// dead end, but Formative's output still needs a Grade -- so it's
    /// correctly flagged as its own, more specific problem rather than
    /// silently succeeding or repeating the original "no email" message.
    func testBlankEmailWithAStudentIDButNoGradeIsFlaggedForGradeNotEmail() throws {
        let rosterStoreURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("student_roster.csv")
        try StudentRosterStore.save(
            [StudentRosterEntry(
                studentID: "20221371", firstName: "Agustin", lastName: "Hernandez Zepeda")],
            to: rosterStoreURL)
        let converterWithRoster = FormativeConverter(
            matchStoreURL: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
                .appendingPathComponent("formative_id_matches.csv"),
            rosterStoreURL: rosterStoreURL)

        let emptyRoster = try writeRosterCSV([])
        let url = try writeCSV(blankEmailRow)
        let result = try convert(
            url, answers: answers(rosterPath: emptyRoster.path), using: converterWithRoster)
        XCTAssertTrue(result.rows.isEmpty)
        XCTAssertTrue(
            result.errors.contains { $0.message.contains("No Grade on file in the Student Roster") },
            "\(result.errors.map(\.message))")
        XCTAssertFalse(
            result.errors.contains { $0.message.contains("has no email in the export") },
            "the Student ID match should already have cleared the email blocker: "
            + "\(result.errors.map(\.message))")
    }

    /// Without any shared match at all, the original guidance still applies
    /// -- and now also mentions Fix & Remember as an option.
    func testNoEmailWithNoSharedMatchStillMentionsBothFixOptions() throws {
        let roster = try writeRosterCSV([(email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6")])
        let url = try writeCSV(blankEmailRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertTrue(
            result.errors.contains { $0.message.contains("Fix & Remember") },
            "\(result.errors.map(\.message))")
    }

    // MARK: - Score parsing

    func testScoreIsTheBarePercentNumber() throws {
        let roster = try writeRosterCSV([(email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6")])
        let percentRow = submittedRow.replacingOccurrences(of: ",44,3.5,8,0", with: ",88,7,8,1")
        let url = try writeCSV(percentRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertTrue(result.isClean, "\(result.errors.map(\.description))")
        XCTAssertEqual(result.rows.first?["Score"], "88")
    }

    func testUnparseableScoreIsFlagged() throws {
        let roster = try writeRosterCSV([(email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6")])
        let badRow = submittedRow.replacingOccurrences(of: ",44,3.5,8,0", with: ",N/A,3.5,8,0")
        let url = try writeCSV(badRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertTrue(result.errors.contains { $0.message.contains("Total score (%) 'N/A'") })
    }

    // MARK: - Output shape

    func testOutputColumnOrder() {
        XCTAssertEqual(converter.outputColumns, [
            "Assessment Group", "Assessment Name", "Assessment Window", "School Year",
            "Student ID", "Student First Name", "Student Middle Initial", "Student Last Name",
            "Date of Birth", "Student Grade Level", "Score",
        ])
    }

    /// Not every district's Formative benchmark uses "Test 1/2/3" -- this is
    /// free text, like Assessment Group, rather than a fixed set of choices.
    func testAssessmentWindowIsFreeText() {
        let prompt = converter.prompts.first { $0.key == "assessment_window" }
        XCTAssertEqual(prompt?.choices, [])
        XCTAssertNil(prompt?.validate("Fall Benchmark"))
    }

    func testDisplayNameIsFormative() {
        XCTAssertEqual(converter.displayName, "Formative")
    }

    /// Formative covers more than one subject (Social Studies, Science, ELA
    /// IABs, ...), so Assessment Group is typed in rather than fixed.
    func testAssessmentGroupPromptIsFreeText() {
        let prompt = converter.prompts.first { $0.key == "assessment_group" }!
        XCTAssertTrue(prompt.isRequired)
        XCTAssertNotNil(prompt.validate(""))
        XCTAssertNil(prompt.validate("Science Benchmarks"))
    }

    func testAssessmentGroupComesFromTheAnswerNotAFixedValue() throws {
        let roster = try writeRosterCSV([(email: "ahernandezzepeda54@whittiercity.net", id: "20221371", grade: "6")])
        let url = try writeCSV(submittedRow)
        var customAnswers = answers(rosterPath: roster.path)
        customAnswers["assessment_group"] = "Science Benchmarks"
        let result = try convert(url, answers: customAnswers)
        XCTAssertTrue(result.isClean, "\(result.errors.map(\.description))")
        XCTAssertEqual(result.rows.first?["Assessment Group"], "Science Benchmarks")
    }

    // MARK: - Duplicate submissions

    /// Same Student ID and Timestamp as `submittedRow`, but pushed through a
    /// second class roster -- exactly the real case found in the district's
    /// export (same submission, two Class values).
    let duplicateOfSubmittedRow =
        "\"10/2/2026, 9:14:50 AM\",Katherine Edwards Middle,migrated-516773,Andrea St. John,"
        + "deadbeefdeadbeefdeadbeef,P. 2 - Social Studies,"
        + "6aa35b06dfcecc915a66a9ba,ahernandezzepeda54@whittiercity.net,Hernandez Zepeda,Agustin,"
        + "44,3.5,8,0\n"

    func testDuplicateGroupsFindsRowsSharingAStudentID() throws {
        let url = try writeCSV(submittedRow + duplicateOfSubmittedRow)
        let table = try converter.loadSource(at: url)
        XCTAssertEqual(converter.duplicateGroups(in: table), [[0, 1]])
    }

    func testDuplicateGroupsIgnoresRowsWithUniqueIDs() throws {
        let url = try writeCSV(submittedRow)
        let table = try converter.loadSource(at: url)
        XCTAssertEqual(converter.duplicateGroups(in: table), [])
    }

    func testDuplicateGroupsIgnoresRollupRows() throws {
        // Rollup rows have no Student ID at all, so they must never be
        // grouped together as if they were the same "duplicate" student.
        let url = try writeCSV(totalsRow + schoolSubtotalRow)
        let table = try converter.loadSource(at: url)
        XCTAssertEqual(converter.duplicateGroups(in: table), [])
    }

    func testDuplicateGroupLabelUsesTheStudentsName() throws {
        let url = try writeCSV(submittedRow + duplicateOfSubmittedRow)
        let table = try converter.loadSource(at: url)
        XCTAssertEqual(
            converter.duplicateGroupLabel(for: table, firstRowIndex: 0), "Hernandez Zepeda, Agustin")
    }

    func testDuplicatePickerColumnsDistinguishTheCopies() {
        XCTAssertEqual(
            converter.duplicatePickerColumns, ["Class", "Teacher name", "Timestamp", "Total score (%)"])
    }

    // MARK: - The newer export shape (studentIdentifier is the real Student ID)

    let newFormatHeader = "org,teacherFirstName,teacherLastName,sectionTitle,studentFirstName,"
        + "studentLastName,studentIdentifier,formativeId,formativeTitle,minAnsweredAt,maxAnsweredAt,"
        + "submittedAt,gradeGrouping,points,possiblePoints,percentScore,scoreThreshold\n"

    func writeNewFormatCSV(_ body: String, name: String = "formative_new.csv") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let file = url.appendingPathComponent(name)
        try (newFormatHeader + body).write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    // A real "Fully Graded" row from the newer export -- has a submission
    // timestamp and a real score.
    let fullyGradedRow = "Katherine Edwards Middle,Andrea,St. John,ELA and Social Studies - St. John,"
        + "Agustin,Hernandez Zepeda,20221371,5fad979cc1c3e83b01555322,Cells UNIT Test,"
        + "2026-11-16T21:30:00.000Z,2026-11-16T21:41:08.330Z,2026-11-16T21:41:08.330Z,Fully Graded,"
        + "11,30,36.67,Basic\n"

    // Never started -- no timestamp at all, and no score either.
    let notStartedRow = "Katherine Edwards Middle,Andrea,St. John,ELA and Social Studies - St. John,"
        + "Delylah,Mancera,20221372,5fad979cc1c3e83b01555322,Cells UNIT Test,,,,Not Started,,30,,\n"

    // "Not Submitted" -- a real score already, but still no submittedAt.
    let notSubmittedButScoredRow = "Katherine Edwards Middle,Andrea,St. John,"
        + "ELA and Social Studies - St. John,Jordan,Smith,20221373,5fad979cc1c3e83b01555322,"
        + "Cells UNIT Test,2026-11-16T21:30:00.000Z,2026-11-16T21:41:08.330Z,,Not Submitted,"
        + "15,30,50,Proficient\n"

    func writeIDRosterCSV(_ rows: [(id: String, grade: String)]) throws -> URL {
        try writeRosterCSV(rows.map { (email: "unused-\($0.id)@whittiercity.net", id: $0.id, grade: $0.grade) })
    }

    func testNewFormatUsesStudentIdentifierDirectlyAsStudentID() throws {
        let roster = try writeIDRosterCSV([(id: "20221371", grade: "6")])
        let url = try writeNewFormatCSV(fullyGradedRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertTrue(result.isClean, "\(result.errors.map(\.description))")
        XCTAssertEqual(result.rows.first, [
            "Assessment Group": "Social Studies Benchmarks",
            "Assessment Name": "Benchmark 1: Origins of Civilization",
            "Assessment Window": "Test 1",
            "School Year": "2026-2027",
            "Student ID": "20221371",
            "Student First Name": "Agustin",
            "Student Middle Initial": "",
            "Student Last Name": "Hernandez Zepeda",
            "Date of Birth": "",
            "Student Grade Level": "6",
            "Score": "37",
        ])
    }

    func testNewFormatFallsBackToTheSharedStudentRosterByID() throws {
        let rosterStoreURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("student_roster.csv")
        try StudentRosterStore.save(
            [StudentRosterEntry(studentID: "20221371", grade: "6")], to: rosterStoreURL)
        let converterWithRoster = FormativeConverter(
            matchStoreURL: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
                .appendingPathComponent("formative_id_matches.csv"),
            rosterStoreURL: rosterStoreURL)

        let emptyRoster = try writeIDRosterCSV([])
        let url = try writeNewFormatCSV(fullyGradedRow)
        let result = try convert(
            url, answers: answers(rosterPath: emptyRoster.path), using: converterWithRoster)
        XCTAssertTrue(result.isClean, "\(result.errors.map(\.description))")
        XCTAssertEqual(result.rows.first?["Student Grade Level"], "6")
    }

    func testNewFormatMissingGradeIsFlagged() throws {
        let emptyRoster = try writeIDRosterCSV([])
        let url = try writeNewFormatCSV(fullyGradedRow)
        let result = try convert(url, answers: answers(rosterPath: emptyRoster.path))
        XCTAssertTrue(
            result.errors.contains {
                $0.message.contains("No Grade on file in the roster file or Student Roster")
            },
            "\(result.errors.map(\.message))")
    }

    func testNewFormatNotStartedIsFlaggedAndCollectedIntoTheFollowUpReport() throws {
        let roster = try writeIDRosterCSV([(id: "20221372", grade: "6")])
        let url = try writeNewFormatCSV(notStartedRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertTrue(result.rows.isEmpty)
        XCTAssertTrue(
            result.errors.contains { $0.message.contains("has not yet submitted") },
            "\(result.errors.map(\.message))")
        let followUp = try XCTUnwrap(result.followUpReport)
        XCTAssertEqual(followUp.title, "Not Yet Submitted")
        XCTAssertEqual(followUp.rows.first?["Student Name"], "Mancera, Delylah")
    }

    func testNewFormatNotSubmittedButScoredBecomesAReviewRowRatherThanAnError() throws {
        let roster = try writeIDRosterCSV([(id: "20221373", grade: "7")])
        let url = try writeNewFormatCSV(notSubmittedButScoredRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertTrue(result.isClean, "a provisional score is not a blocking error")
        XCTAssertTrue(result.rows.isEmpty, "not exported until approved")
        XCTAssertEqual(result.reviewRows.count, 1)
        XCTAssertEqual(result.reviewRows.first?.label, "Smith, Jordan")
        XCTAssertEqual(result.reviewRows.first?.output["Student ID"], "20221373")
        XCTAssertEqual(result.reviewRows.first?.output["Score"], "50")
    }

    func testApprovingANewFormatReviewRowAddsItToTheExportedRows() throws {
        let roster = try writeIDRosterCSV([(id: "20221373", grade: "7")])
        let url = try writeNewFormatCSV(notSubmittedButScoredRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        let rowNumber = try XCTUnwrap(result.reviewRows.first?.rowNumber)

        let resolved = result.resolvingReviewRows(approved: [rowNumber])
        XCTAssertTrue(resolved.reviewRows.isEmpty)
        XCTAssertEqual(resolved.rows.count, 1)
        XCTAssertEqual(resolved.rows.first?["Student ID"], "20221373")
        XCTAssertNil(resolved.secondaryFollowUpReport)
    }

    func testDenyingANewFormatReviewRowGoesToTheSecondaryFollowUpReportNotTheMainOne() throws {
        let roster = try writeIDRosterCSV([(id: "20221373", grade: "7")])
        let url = try writeNewFormatCSV(notSubmittedButScoredRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))

        let resolved = result.resolvingReviewRows(approved: [])
        XCTAssertTrue(resolved.rows.isEmpty)
        // A "Not Yet Submitted" follow-up report (for genuinely-never-started
        // students) must not be clobbered by the denied-review-row report --
        // this file has no never-started students, so it should stay nil.
        XCTAssertNil(resolved.followUpReport)
        let secondary = try XCTUnwrap(resolved.secondaryFollowUpReport)
        XCTAssertEqual(secondary.title, "Rows Needing Review")
        XCTAssertEqual(secondary.rows.first?["Student ID"], "20221373")
    }

    func testBothTheNotYetSubmittedAndReviewRowFollowUpReportsCanCoexist() throws {
        let roster = try writeIDRosterCSV([(id: "20221372", grade: "6"), (id: "20221373", grade: "7")])
        let url = try writeNewFormatCSV(notStartedRow + notSubmittedButScoredRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        let resolved = result.resolvingReviewRows(approved: [])
        let notYetSubmitted = try XCTUnwrap(resolved.followUpReport)
        XCTAssertEqual(notYetSubmitted.title, "Not Yet Submitted")
        let needsReview = try XCTUnwrap(resolved.secondaryFollowUpReport)
        XCTAssertEqual(needsReview.title, "Rows Needing Review")
    }

    func testNewFormatNameFallsBackToFormativesOwnWhenNoRosterHasOne() throws {
        let roster = try writeIDRosterCSV([(id: "20221371", grade: "6")])
        let url = try writeNewFormatCSV(fullyGradedRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertEqual(result.rows.first?["Student First Name"], "Agustin")
        XCTAssertEqual(result.rows.first?["Student Last Name"], "Hernandez Zepeda")
    }

    /// A roster built only for the older export shape (no real Student ID
    /// matching this file at all) still leaves a clear "not found" problem,
    /// not a crash or a silently wrong row.
    func testNewFormatStudentIDNotInRosterOrSharedRosterIsFlagged() throws {
        let roster = try writeIDRosterCSV([(id: "99999999", grade: "6")])
        let url = try writeNewFormatCSV(fullyGradedRow)
        let result = try convert(url, answers: answers(rosterPath: roster.path))
        XCTAssertTrue(
            result.errors.contains { $0.message.contains("No Grade on file") },
            "\(result.errors.map(\.message))")
    }
}
