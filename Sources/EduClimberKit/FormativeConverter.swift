import Foundation

/// Formative export -> eduCLIMBER Generic Assessment.
///
/// Formative is used across several subjects (Social Studies, Science, ELA
/// IABs, and more), not just one, so Assessment Group is typed in per batch
/// rather than fixed -- it has to match whatever eduCLIMBER assessment group
/// this particular benchmark belongs to.
///
/// Formative has shipped two different export shapes, both handled here:
///
/// - The older shape (header starting "Timestamp, Org, Teacher ID, ..."):
///   mixes real student rows in with rollup rows -- a Key row, a Tags row, a
///   Totals row, and a subtotal row per school/teacher/class -- none of
///   which carry a Formative ID. Those are skipped without comment, the same
///   way a Topic Quiz row is skipped in the Eureka Math export. Formative's
///   own "Student ID" column here is Formative's internal id, not the
///   district's, so it's useless as eduCLIMBER's Student ID; the real
///   Student ID (and Grade) instead comes from a roster file the user builds
///   for this purpose, joined by email address. When Formative didn't supply
///   an email for this row at all, two fallbacks apply, in order: the
///   persisted FormativeIDMatchStore (managed in its own window, keyed by
///   Formative's own id), then the shared Student Roster by the student's
///   name (the same "Fix & Remember" flow every other converter uses) --
///   which can supply either an email to resume the usual lookup, or a
///   Student ID directly.
/// - The newer shape (header starting "org, teacherFirstName, ...") has a
///   `studentIdentifier` column that already *is* the district's real
///   Student ID, so no email and no roster join by email are needed -- Grade
///   still comes from the roster file (now matched by Student ID) or the
///   shared Student Roster, falling back to Formative's own name when
///   neither has one. It also has no per-student Formative id at all (its
///   `formativeId` column instead identifies the assessment, the same value
///   on every row), and marks a row that was never started as
///   `gradeGrouping` "Not Started" (blank score) versus "Not Submitted" (has
///   a score already, just not formally turned in).
///
/// A student the export shows as assigned but genuinely never started (no
/// timestamp, no score at all) is flagged as a blocking problem -- there's
/// nothing to upload for them -- and also collected into a separate
/// follow-up report, since "go check on these students" is a different kind
/// of task than "fix a typo in the source file." A row with a real score but
/// no submission timestamp (the newer shape's "Not Submitted") converts fine
/// but is held for the user's own approve/deny decision instead, since the
/// score may still be provisional.
public struct FormativeConverter: AssessmentConverter {
    /// Where the Formative ID Matches window's saved matches live. Injectable
    /// so tests can point at a temporary file instead of the real, shared
    /// Application Support location.
    private let matchStoreURL: URL
    /// Where the shared Student Roster lives. Injectable so tests can point
    /// at a temporary file instead of the real, shared Application Support
    /// location.
    private let rosterStoreURL: URL

    public init(
        matchStoreURL: URL = FormativeIDMatchStore.defaultStoreURL(),
        rosterStoreURL: URL = StudentRosterStore.defaultStoreURL()
    ) {
        self.matchStoreURL = matchStoreURL
        self.rosterStoreURL = rosterStoreURL
    }

    public let key = "formative_social_studies_benchmark"
    public let displayName = "Formative"
    public let summary =
        "Formative export, either shape. The older export (Student ID, Timestamp, "
        + "Email/username, Last name, First name, Total score (%)) skips rollup rows (Key, "
        + "Tags, Totals, and school/teacher/class subtotals) and joins Student ID/Grade from a "
        + "roster file by email, since Formative's own Student ID isn't the district's; a row "
        + "with no email falls back to the Formative ID Matches window's saved matches. The "
        + "newer export (org, teacherFirstName, ..., studentIdentifier, ...) already has the "
        + "real Student ID per row, so Grade alone comes from the roster (now by Student ID) or "
        + "the shared Student Roster. A student who never started is flagged and listed in a "
        + "separate follow-up report; one who has a score but hasn't formally submitted yet is "
        + "held for an approve/deny decision instead."

    public var prompts: [PromptField] {
        [
            PromptField(
                key: "assessment_group", label: "Assessment Group", kind: .text(pattern: ".*"),
                help: "Must match an existing eduCLIMBER assessment group exactly.",
                placeholder: "Social Studies Benchmarks"),
            PromptField(
                key: "assessment_name", label: "Assessment Name", kind: .text(pattern: ".*"),
                help: "e.g. Benchmark 1: Origins of Civilization.",
                placeholder: "Benchmark 1: Origins of Civilization"),
            PromptField(
                key: "assessment_window", label: "Assessment Window", kind: .text(pattern: ".*"),
                help: "e.g. Test 1, Admin 1, Fall, or Yearly if the assessment has no window.",
                placeholder: "Test 1"),
            PromptField(
                key: "school_year", label: "School Year",
                kind: .text(pattern: RunningRecordsConverter.schoolYearPattern),
                help: "School Year must look like YYYY-YYYY with no spaces (e.g. 2026-2027).",
                placeholder: "2026-2027", defaultValue: EurekaMathConverter.currentSchoolYear()),
            PromptField(
                key: "roster_file", label: "Student Roster File", kind: .file,
                help: "A file with Email, Student ID, and Grade for each student."),
        ]
    }

    /// `formative_id` is only present (and only meaningful) in the older
    /// export shape -- in the newer shape it isn't a required column, but its
    /// label "Student ID" still happens to fuzzy-match the newer shape's own
    /// "studentIdentifier" header (both normalize to a string starting
    /// "studentid..."), so it auto-binds to that column there too. That's
    /// harmless: this field's value is never used for a row the newer
    /// shape's own `student_identifier` lookup (an exact-match-only check
    /// done directly against `table.headers`, bypassing this fuzzy system
    /// entirely to avoid the same collision in the other direction) already
    /// identifies as a new-shape row.
    public let sourceColumns: [SourceColumn] = [
        SourceColumn(key: "formative_id", label: "Student ID", isRequired: false,
                     example: "6aa35b06dfcecc915a66a9ba"),
        SourceColumn(key: "email", label: "Email/username", isRequired: false,
                     example: "student54@whittiercity.net"),
        SourceColumn(key: "last_name", label: "Last name", aliases: ["studentLastName"],
                     example: "Hernandez Zepeda"),
        SourceColumn(key: "first_name", label: "First name", aliases: ["studentFirstName"],
                     example: "Agustin"),
        SourceColumn(
            key: "timestamp", label: "Timestamp", aliases: ["submittedAt"], isRequired: false,
            example: "10/2/2026, 9:14:50 AM"),
        SourceColumn(key: "score_percent", label: "Total score (%)", aliases: ["percentScore"],
                     example: "44"),
    ]

    /// The newer export shape's real Student ID column. Resolved separately
    /// from `sourceColumns`/`resolveColumns` -- not through the fuzzy
    /// containment matching every other column uses -- because "Student ID"
    /// (the older shape's `formative_id` label) and "studentIdentifier" both
    /// normalize to strings where one is a prefix of the other
    /// ("studentid"/"studentidentifier"), so the generic containment rule
    /// would match them to each other in whichever direction ran first. An
    /// exact-only check here sidesteps that entirely: it only ever finds a
    /// header that spells this out in full, never "Student ID" itself.
    static func studentIdentifierHeader(in table: Table) -> String? {
        let wanted = normalizeHeader("studentIdentifier")
        return table.headers.first { normalizeHeader($0) == wanted }
    }

    /// The roster's own columns -- built by the user for this purpose, so
    /// Grade is expected already in eduCLIMBER's own form ("6", "K", "TK"),
    /// not an Aeries numeric code. "StuEmail" is the real header the actual
    /// roster uses; "Email" is kept too in case a future roster spells it
    /// plainly. First/Last Name are optional: the roster's version wins when
    /// present (Formative's own name sometimes arrives truncated, e.g. "G"
    /// instead of "Garcia"), falling back to Formative's name only when the
    /// roster doesn't have one. Email and Student ID are each optional here
    /// too -- the older export shape joins by email, the newer one by
    /// Student ID, and a roster built for just one shape shouldn't be
    /// rejected for lacking the column the other shape would have used.
    static let rosterColumns: [SourceColumn] = [
        SourceColumn(key: "email", label: "StuEmail", aliases: ["Email", "Student Email"],
                     isRequired: false, example: "student54@whittiercity.net"),
        SourceColumn(key: "student_id", label: "Student ID", isRequired: false, example: "20221371"),
        SourceColumn(key: "grade", label: "Grade", example: "6"),
        SourceColumn(key: "first_name", label: "First Name", isRequired: false, example: "Agustin"),
        SourceColumn(key: "last_name", label: "Last Name", isRequired: false, example: "Hernandez Zepeda"),
    ]

    public let outputColumns = [
        "Assessment Group", "Assessment Name", "Assessment Window", "School Year",
        "Student ID", "Student First Name", "Student Middle Initial", "Student Last Name",
        "Date of Birth", "Student Grade Level", "Score",
    ]

    public func convert(
        table: Table, answers: [String: String], columns: [String: String?]
    ) throws -> ConversionResult {
        func header(_ key: String) -> String? {
            guard let value = columns[key] else { return nil }
            return value
        }

        let missing = sourceColumns
            .filter { $0.isRequired && (header($0.key) ?? "").isEmpty }
            .map(\.label)
        if !missing.isEmpty {
            let found = table.headers.isEmpty ? "(none)" : table.headers.joined(separator: ", ")
            throw ConverterError(
                "No column chosen for: \(missing.joined(separator: ", "))."
                + "\nColumns found in this file: \(found)")
        }
        guard !table.rows.isEmpty else {
            throw ConverterError("The source file has a header row but no student rows.")
        }

        func firstNonBlank(_ values: String?...) -> String {
            for value in values {
                if let value, !value.isEmpty { return value }
            }
            return ""
        }

        let assessmentGroup = trimmed(answers["assessment_group"])
        let assessmentName = trimmed(answers["assessment_name"])
        let assessmentWindow = trimmed(answers["assessment_window"])
        let schoolYear = trimmed(answers["school_year"])
        let roster = try Self.loadRoster(path: trimmed(answers["roster_file"]))
        let idMatches = Dictionary(
            try FormativeIDMatchStore.load(from: matchStoreURL).map { ($0.formativeID, $0.email) },
            uniquingKeysWith: { first, _ in first })
        // Best-effort fallback only -- a missing or unreadable roster file
        // just means no fixes are available yet, not a reason to stop.
        let sharedRoster = StudentRosterLookup((try? StudentRosterStore.load(from: rosterStoreURL)) ?? [])
        let studentIdentifierHeader = Self.studentIdentifierHeader(in: table)

        var result = ConversionResult(columns: outputColumns)
        var notSubmitted: [[String: String]] = []

        for (index, row) in table.rows.enumerated() {
            let rowNumber = table.rowNumber(index)
            let formativeID = table.value(row, header("formative_id"))
            let studentIdentifier = studentIdentifierHeader.map { table.value(row, $0) } ?? ""

            // Key, Tags, Totals, and the school/teacher/class subtotal rows
            // have no Formative ID and no Student Identifier -- they were
            // never student data to begin with. A real student row can
            // still have a blank email (or, in the newer export shape, no
            // email at all), so neither of those is what distinguishes a
            // rollup row.
            guard !formativeID.isEmpty || !studentIdentifier.isEmpty else { continue }

            let formativeLastName = table.value(row, header("last_name"))
            let formativeFirstName = table.value(row, header("first_name"))
            let timestamp = table.value(row, header("timestamp"))
            let percentText = table.value(row, header("score_percent"))

            var studentID = ""
            var grade = ""
            var lastName = formativeLastName
            var firstName = formativeFirstName
            var email = ""
            var rowProblems: [String] = []
            var usedSavedMatch = false

            if !studentIdentifier.isEmpty {
                // Newer export shape: studentIdentifier already *is* the
                // district's real Student ID, so there's no email to join by
                // and no FormativeIDMatchStore to consult -- only Grade (and
                // a name override, same as the older shape) comes from the
                // per-batch roster or the shared Student Roster, this time
                // keyed by Student ID rather than email.
                studentID = studentIdentifier
                let batchMatch = roster.byID[studentID]
                let sharedMatch = sharedRoster.entry(forID: studentID)
                lastName = firstNonBlank(batchMatch?.lastName, sharedMatch?.lastName, formativeLastName)
                firstName = firstNonBlank(batchMatch?.firstName, sharedMatch?.firstName, formativeFirstName)
                grade = firstNonBlank(batchMatch?.grade, sharedMatch?.grade)

                if lastName.isEmpty { rowProblems.append("Last name is blank.") }
                if firstName.isEmpty { rowProblems.append("First name is blank.") }
                if grade.isEmpty {
                    rowProblems.append(
                        "No Grade on file in the roster file or Student Roster for Student ID \(studentID).")
                }
            } else {
                // Older export shape: joined by email, with the Formative ID
                // Matches store and the shared Student Roster (by name) as
                // fallbacks when the export itself has no usable email.
                email = table.value(row, header("email"))
                // Formative doesn't always leave this truly blank when it has
                // no real email on file -- a real export showed rows like
                // "gabrielh5f724d3983a325b91a14f98d" instead: a name fragment
                // glued to the Formative id, with no "@" anywhere in it.
                // Either shape means "no usable email," so both fall back the
                // same way.
                if !email.contains("@") { email = "" }
                if email.isEmpty, let known = idMatches[formativeID] {
                    email = known
                    usedSavedMatch = true
                }

                // When there's still no email -- no export email, no saved
                // Formative ID Match -- the shared Student Roster (the same
                // "Fix & Remember" flow every other converter uses) can
                // still resolve this row by name. Looked up once, by
                // whichever of email or name is available right now, and
                // reused below: if it has an email, that's filled in so the
                // per-batch roster lookup just below still runs normally; if
                // it only has a Student ID, that's used directly further
                // down -- the email lookup was only ever a means to the
                // same end.
                let sharedMatch = sharedRoster.entry(
                    studentID: "", email: email, firstName: formativeFirstName, lastName: formativeLastName)
                if email.isEmpty, let sharedMatch, !sharedMatch.email.isEmpty {
                    email = sharedMatch.email
                    usedSavedMatch = true
                }

                // The roster is the more trustworthy name source --
                // Formative's own Last/First name sometimes arrives
                // truncated (e.g. "G" instead of "Garcia"), while the roster
                // is the district's own student list -- so it wins whenever
                // it has a name at all.
                let rosterMatch = email.isEmpty ? nil : roster.byEmail[email.lowercased()]
                let rosterLastName = rosterMatch?.lastName ?? ""
                let rosterFirstName = rosterMatch?.firstName ?? ""
                lastName = rosterLastName.isEmpty ? formativeLastName : rosterLastName
                firstName = rosterFirstName.isEmpty ? formativeFirstName : rosterFirstName

                let name = [lastName, firstName].filter { !$0.isEmpty }.joined(separator: ", ")
                let label = !name.isEmpty ? name : (!email.isEmpty ? email : "Formative ID \(formativeID)")

                let hasDirectIDMatch = email.isEmpty && !(sharedMatch?.studentID ?? "").isEmpty
                guard !email.isEmpty || hasDirectIDMatch else {
                    result.errors.append(RowError(
                        rowNumber: rowNumber,
                        message: "\(label) — has no email in the export and no saved match -- "
                            + "add one in Tools > Formative ID Matches, or use \"Fix & Remember\" "
                            + "with this student's Student ID or email."))
                    continue
                }
                if usedSavedMatch {
                    result.notices.append(RowError(
                        rowNumber: rowNumber, message: "\(label) — email filled in from a saved match."))
                }

                if lastName.isEmpty { rowProblems.append("Last name is blank.") }
                if firstName.isEmpty { rowProblems.append("First name is blank.") }

                // If the per-batch roster is missing this email entirely, or
                // has it but with a blank Student ID or Grade, the shared
                // Student Roster (`sharedMatch`, found above by email or by
                // name) is checked next -- it's where a fix made from the
                // review window (or the Student Roster window directly)
                // ends up.
                if let match = rosterMatch {
                    studentID = match.studentID.isEmpty ? (sharedMatch?.studentID ?? "") : match.studentID
                    grade = match.grade.isEmpty ? (sharedMatch?.grade ?? "") : match.grade
                    if studentID.isEmpty { rowProblems.append("Roster entry for \(email) has a blank Student ID.") }
                    if grade.isEmpty { rowProblems.append("Roster entry for \(email) has a blank Grade.") }
                } else if let sharedMatch, !sharedMatch.isBlank {
                    studentID = sharedMatch.studentID
                    grade = sharedMatch.grade
                    let suffix = email.isEmpty ? "for this student." : "for \(email) either."
                    if studentID.isEmpty {
                        rowProblems.append("No Student ID on file in the Student Roster \(suffix)")
                    }
                    if grade.isEmpty {
                        rowProblems.append("No Grade on file in the Student Roster \(suffix)")
                    }
                } else {
                    rowProblems.append("Email \(email) was not found in the roster file.")
                }
            }

            let name = [lastName, firstName].filter { !$0.isEmpty }.joined(separator: ", ")
            let label = !name.isEmpty ? name
                : (!email.isEmpty ? email
                    : (studentID.isEmpty ? "Formative ID \(formativeID)" : "Student ID \(studentID)"))
            let labelPrefix = "\(label) — "

            var score = 0
            var hasScore = false
            if let percentValue = Double(percentText) {
                score = Int(percentValue.rounded())
                hasScore = true
            } else if !percentText.isEmpty {
                rowProblems.append("Total score (%) '\(percentText)' is not a number.")
            }

            guard rowProblems.isEmpty else {
                for problem in rowProblems {
                    result.errors.append(RowError(rowNumber: rowNumber, message: labelPrefix + problem))
                }
                continue
            }

            // No score at all (and nothing else wrong with the row) means
            // this student hasn't started the assessment -- there's nothing
            // to upload for them, so it's a blocking problem, and they're
            // worth a human following up on separately.
            guard hasScore else {
                result.errors.append(
                    RowError(rowNumber: rowNumber, message: labelPrefix + "has not yet submitted this assessment."))
                notSubmitted.append([
                    "Student Name": name.isEmpty ? email : name,
                    "Email": email,
                ])
                continue
            }

            let output = [
                "Assessment Group": assessmentGroup,
                "Assessment Name": assessmentName,
                "Assessment Window": assessmentWindow,
                "School Year": schoolYear,
                "Student ID": studentID,
                "Student First Name": firstName,
                "Student Middle Initial": "",
                "Student Last Name": lastName,
                "Date of Birth": "",
                "Student Grade Level": grade,
                "Score": String(score),
            ]

            // A real score but no submission timestamp -- the newer export
            // shape's "Not Submitted" rows -- still has something usable,
            // unlike a student who never started at all, so it's held for
            // the user's own approve/deny decision instead of being
            // silently blocked.
            if timestamp.isEmpty {
                result.reviewRows.append(ReviewRow(
                    rowNumber: rowNumber, label: label,
                    status: "Scored (\(score)%) but not marked submitted yet", output: output))
            } else {
                result.rows.append(output)
            }
        }

        if !notSubmitted.isEmpty {
            result.followUpReport = FollowUpReport(
                title: "Not Yet Submitted", columns: ["Student Name", "Email"], rows: notSubmitted)
        }
        return result
    }

    // MARK: - Duplicate submissions

    /// Formative's own Student ID stays identical across copies of the same
    /// real submission (the same assignment pushed through two class
    /// rosters), so it's the right key for finding them -- unlike Email,
    /// which this converter otherwise treats as the student's identity, this
    /// id has nothing to do with the roster join and is only used here.
    public func duplicateGroups(in table: Table) -> [[Int]] {
        let idColumn = table.findColumn(["Student ID"])
        var order: [String] = []
        var byID: [String: [Int]] = [:]
        for (index, row) in table.rows.enumerated() {
            let id = table.value(row, idColumn)
            guard !id.isEmpty else { continue }
            if byID[id] == nil { order.append(id) }
            byID[id, default: []].append(index)
        }
        return order.compactMap { byID[$0] }.filter { $0.count > 1 }
    }

    public var duplicatePickerColumns: [String] {
        ["Class", "Teacher name", "Timestamp", "Total score (%)"]
    }

    public func duplicateGroupLabel(for table: Table, firstRowIndex: Int) -> String {
        let row = table.rows[firstRowIndex]
        let last = table.value(row, table.findColumn(["Last name"]))
        let first = table.value(row, table.findColumn(["First name"]))
        return [last, first].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    // MARK: - The roster join

    struct RosterMatch {
        let studentID: String
        let grade: String
        let firstName: String
        let lastName: String
    }

    /// The roster indexed both ways -- by email for the older export shape's
    /// join, by Student ID for the newer shape's. A roster file built for
    /// just one shape simply leaves the other index empty.
    struct RosterIndex {
        let byEmail: [String: RosterMatch]
        let byID: [String: RosterMatch]
    }

    static func loadRoster(path: String) throws -> RosterIndex {
        let url = URL(fileURLWithPath: path)
        let rosterTable: Table
        do {
            rosterTable = try Pipeline.loadSource(at: url)
        } catch {
            throw ConverterError("Could not read the roster file: \(error.localizedDescription)")
        }
        let mapping = resolveColumns(table: rosterTable, columns: rosterColumns)
        guard !mapping.needsConfirmation, mapping.problems().isEmpty else {
            throw ConverterError(
                "The roster file's columns could not be matched automatically.\n"
                + mapping.unmatchedMessage())
        }
        let emailHeader = mapping.match(for: "email")?.header
        let idHeader = mapping.match(for: "student_id")?.header
        let gradeHeader = mapping.match(for: "grade")?.header
        let firstNameHeader = mapping.match(for: "first_name")?.header
        let lastNameHeader = mapping.match(for: "last_name")?.header

        var byEmail: [String: RosterMatch] = [:]
        var byID: [String: RosterMatch] = [:]
        for row in rosterTable.rows {
            let match = RosterMatch(
                studentID: rosterTable.value(row, idHeader),
                grade: rosterTable.value(row, gradeHeader),
                firstName: rosterTable.value(row, firstNameHeader),
                lastName: rosterTable.value(row, lastNameHeader))
            let email = rosterTable.value(row, emailHeader).lowercased()
            if !email.isEmpty { byEmail[email] = match }
            if !match.studentID.isEmpty { byID[match.studentID] = match }
        }
        return RosterIndex(byEmail: byEmail, byID: byID)
    }

    public var defaultFileNameTemplate: String {
        "eduCLIMBER_Upload_{assessment}_{date}_{time}"
    }

    public func defaultOutputName(answers: [String: String]) -> String {
        let tokens = FileNameTemplate.tokens(converter: self, answers: answers)
        return FileNameTemplate(defaultFileNameTemplate).render(tokens: tokens)
    }

    private func trimmed(_ value: String?) -> String {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
