import Foundation
import PDFKit
import Testing
@testable import HourhandCore

@Suite("Exporter Hardening Tests")
struct ExporterHardeningTests {

    @Test("Active running timer entries are not rounded in Export")
    func testActiveTimerEntriesAreNotRounded() throws {
        let client = Client(name: "Live Co", defaultHourlyRate: 120, roundingMinutes: 15)
        let task = TaskItem(clientId: client.id, name: "Debugging")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        // Running timer: 1 minute elapsed (endTime == nil)
        let activeEntry = TimeEntry(clientId: client.id, taskId: task.id, startTime: t0, endTime: nil)
        // Completed timer: 1 minute elapsed (should round up to 15 min when applyRounding == true)
        let completedEntry = TimeEntry(clientId: client.id, taskId: task.id, startTime: t0.addingTimeInterval(3600), endTime: t0.addingTimeInterval(3660))

        let refDate = t0.addingTimeInterval(60)
        let cMap = [client.id: client]
        let tMap = [task.id: task]
        let opts = ExportOptions(applyRounding: true, grouping: .chronological, includeTotalRow: true, currencyCode: "USD")

        let rows = ReportExporter.buildRows(entries: [activeEntry, completedEntry], clientsById: cMap, tasksById: tMap, options: opts, referenceDate: refDate)
        #expect(rows.count == 2)

        let activeRow = rows.first { $0.id == activeEntry.id }
        let completedRow = rows.first { $0.id == completedEntry.id }

        #expect(activeRow?.rawMinutes == 1.0)
        #expect(activeRow?.billableMinutes == 1.0)
        #expect(activeRow?.amount == 2.0) // 1 min @ $120/hr = $2.00

        #expect(completedRow?.rawMinutes == 1.0)
        #expect(completedRow?.billableMinutes == 15.0)
        #expect(completedRow?.amount == 30.0) // 15 min @ $120/hr = $30.00

        // JSON totalHours should reflect 16 min (1 active + 15 completed), not 30 min
        let jsonData = try ReportExporter.generateJSON(entries: [activeEntry, completedEntry], clientsById: cMap, tasksById: tMap, options: opts, referenceDate: refDate)
        let jsonObj = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        let expectedHours = (16.0 / 60.0 * 10000).rounded() / 10000
        #expect((jsonObj?["totalHours"] as? Double) == expectedHours)
        #expect((jsonObj?["totalAmount"] as? Double) == 32.0)
    }

    @Test("Duplicate custom column titles and reserved keys are deduplicated in JSON")
    func testJSONDeduplicatesCollidingCustomTitles() throws {
        let client = Client(name: "Acme", defaultHourlyRate: 100, roundingMinutes: 0)
        let task = TaskItem(clientId: client.id, name: "Build")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let entry = TimeEntry(clientId: client.id, taskId: task.id, startTime: t0, endTime: t0.addingTimeInterval(3600), notes: "Shipped")

        let opts = ExportOptions(
            includeRatesAndTotals: true,
            includeNotes: true,
            applyRounding: false,
            grouping: .chronological,
            columnTitles: [
                .date: "id",            // collides with reserved "id"
                .client: "SameTitle",   // duplicate custom title #1
                .task: "SameTitle",     // duplicate custom title #2
                .description: "source", // collides with trailing "source"
                .workingTime: "rawMinutes" // collides with "rawMinutes"
            ]
        )

        let data = try ReportExporter.generateJSON(entries: [entry], clientsById: [client.id: client], tasksById: [task.id: task], options: opts, referenceDate: t0)
        let text = String(decoding: data, as: UTF8.self)

        // Verify valid JSON parses cleanly
        let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let entriesArr = parsed?["entries"] as? [[String: Any]]
        let first = entriesArr?.first

        // Original "id" preserved, colliding .date renamed to "id_2"
        #expect((first?["id"] as? String) == entry.id)
        #expect((first?["id_2"] as? String) != nil)
        // Duplicate "SameTitle" disambiguated
        #expect((first?["SameTitle"] as? String) == "Acme")
        #expect((first?["SameTitle_2"] as? String) == "Build")
        // Colliding "rawMinutes" disambiguated
        #expect((first?["rawMinutes"] as? Double) == 60.0)
        #expect((first?["rawMinutes_2"] as? String) == "1.00")
        // Colliding "source" disambiguated
        #expect((first?["source"] as? String) == "Shipped")
        #expect((first?["source_2"] as? String) == "Manual")

        // Ensure raw JSON entry block has no duplicate key strings
        if let entriesRange = text.range(of: "\"entries\"") {
            let slice = String(text[entriesRange.upperBound...])
            let sameTitleMatches = slice.components(separatedBy: "\"SameTitle\" :").count - 1
            #expect(sameTitleMatches == 1)
        }
    }

    @Test("suggestedFilename strips cross-platform hazards, tracks orphaned clients, and caps length")
    func testSuggestedFilenameHardening() {
        let longNameA = String(repeating: "AlphaCorp", count: 15)
        let longNameB = String(repeating: "BetaIndustries", count: 15)
        let cHazard = Client(name: "A*B?\"C\"<D>|E\0F", defaultHourlyRate: 100, roundingMinutes: 0)
        let cLongA = Client(name: longNameA, defaultHourlyRate: 100, roundingMinutes: 0)
        let cLongB = Client(name: longNameB, defaultHourlyRate: 100, roundingMinutes: 0)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let eHazard = TimeEntry(clientId: cHazard.id, taskId: "t1", startTime: t0, endTime: t0.addingTimeInterval(3600))
        let eOrphan = TimeEntry(clientId: "missing-client-id", taskId: "t2", startTime: t0, endTime: t0.addingTimeInterval(3600))
        let eLongA = TimeEntry(clientId: cLongA.id, taskId: "t3", startTime: t0, endTime: t0.addingTimeInterval(3600))
        let eLongB = TimeEntry(clientId: cLongB.id, taskId: "t4", startTime: t0, endTime: t0.addingTimeInterval(3600))
        let cMap = [cHazard.id: cHazard, cLongA.id: cLongA, cLongB.id: cLongB]

        // 1. Cross-platform unsafe chars stripped
        let fHazard = ReportExporter.suggestedFilename(entries: [eHazard], clientsById: cMap, periodLabel: "Q1*2026?<test>|\"", format: .csv)
        for forbidden in ["*", "?", "\"", "<", ">", "|", "\0", "/", ":", "\\"] {
            #expect(!fHazard.contains(forbidden))
        }
        #expect(fHazard.hasSuffix(".csv"))

        // 2. Orphaned entry included as "Unknown Client" rather than dropped
        let fOrphanMix = ReportExporter.suggestedFilename(entries: [eHazard, eOrphan], clientsById: cMap, periodLabel: "Dec 2026", format: .pdf)
        #expect(fOrphanMix.contains("Unknown Client"))
        #expect(fOrphanMix.contains("&"))

        // 3. Long filename truncated safely under 200 UTF-8 bytes with extension preserved
        let fLong = ReportExporter.suggestedFilename(entries: [eLongA, eLongB], clientsById: cMap, periodLabel: "Jan 1, 2026 - Dec 31, 2026", format: .json)
        #expect(fLong.utf8.count <= 190)
        #expect(fLong.hasSuffix(".json"))
    }

    @Test("Unified Timesheet table & CSV merge case-insensitive groups and match PDF layout")
    func testUnifiedTimesheetTableAndCSV() {
        let c1 = Client(name: "Acme", defaultHourlyRate: 100, roundingMinutes: 0)
        let c2 = Client(name: "acme", defaultHourlyRate: 100, roundingMinutes: 0)
        let t1 = TaskItem(clientId: c1.id, name: "Design")
        let t2 = TaskItem(clientId: c2.id, name: "design")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let e1 = TimeEntry(clientId: c1.id, taskId: t1.id, startTime: t0, endTime: t0.addingTimeInterval(3600), notes: "Wireframes")
        let e2 = TimeEntry(clientId: c2.id, taskId: t2.id, startTime: t0.addingTimeInterval(7200), endTime: t0.addingTimeInterval(10800), notes: "Specs")
        let cMap = [c1.id: c1, c2.id: c2]
        let tMap = [t1.id: t1, t2.id: t2]

        let opts = ExportOptions(
            includeRatesAndTotals: true,
            includeNotes: true,
            applyRounding: false,
            grouping: .byTask,
            timeSpanFormat: .decimal,
            includeTotalRow: true,
            currencyCode: "USD",
            includeStartTime: true,
            includeEndTime: true
        )

        // CSV table: "Design" and "design" merge into ONE subtotal row
        let csvTable = ReportExporter.buildTimesheetTable(entries: [e1, e2], clientsById: cMap, tasksById: tMap, options: opts, format: .csv, referenceDate: t0)
        let subtotalRows = csvTable.rows.filter(\.isSubtotal)
        #expect(subtotalRows.count == 1)
        #expect(csvTable.rows.filter(\.isTotal).count == 1)

        // Unified CSV string matches table row count (header + 2 data + 1 subtotal + 1 total = 5 lines)
        let csv = ReportExporter.generateTimesheetCSV(entries: [e1, e2], clientsById: cMap, tasksById: tMap, options: opts, referenceDate: t0)
        let csvLines = csv.components(separatedBy: "\n").filter { !$0.isEmpty }
        #expect(csvLines.count == 5)
        #expect(csvLines[3].contains("Subtotal ("))
        #expect(csvLines[4].contains("Total"))

        // PDF preview table strips Description column, emits noteLine, uses Time/Amount headers and " h" suffix
        let pdfTable = ReportExporter.buildTimesheetTable(entries: [e1, e2], clientsById: cMap, tasksById: tMap, options: opts, format: .pdf, referenceDate: t0)
        #expect(!pdfTable.columns.contains(where: { $0.column == .description }))
        #expect(pdfTable.columns.first(where: { $0.column == .workingTime })?.title == "Time")
        #expect(pdfTable.columns.first(where: { $0.column == .earnings })?.title == "Amount")
        #expect(pdfTable.rows.contains(where: { $0.isGroupHeader }))
        #expect(pdfTable.rows.contains(where: { $0.isSubtotal }))
        #expect(pdfTable.rows.contains(where: { $0.noteLine == "Note: Wireframes" }))
    }

    @Test("PDF emits group subtotals and truncates long titles, group headers, and notes cleanly")
    func testPDFGroupSubtotalsAndTruncation() {
        let longClientName = "Very Long Enterprise Consulting Group International LLC " + String(repeating: "Worldwide ", count: 8)
        let c1 = Client(name: longClientName, defaultHourlyRate: 150, roundingMinutes: 0)
        let c2 = Client(name: "Beta Studio", defaultHourlyRate: 100, roundingMinutes: 0)
        let t1 = TaskItem(clientId: c1.id, name: "Architecture")
        let t2 = TaskItem(clientId: c2.id, name: "QA")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let e1 = TimeEntry(
            clientId: c1.id,
            taskId: t1.id,
            startTime: t0,
            endTime: t0.addingTimeInterval(3600),
            notes: "Detailed note with wide characters WWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWW"
        )
        let e2 = TimeEntry(
            clientId: c2.id,
            taskId: t2.id,
            startTime: t0.addingTimeInterval(7200),
            endTime: t0.addingTimeInterval(10800),
            notes: "Verified edge cases"
        )

        let opts = ExportOptions(
            includeRatesAndTotals: true,
            includeNotes: true,
            applyRounding: false,
            grouping: .byClient,
            title: "Extremely Long Timesheet Report Title That Must Truncate Cleanly Within Page Margins Without Overflowing Right Edge",
            timeSpanFormat: .decimal,
            includeTotalRow: true,
            currencyCode: "USD"
        )

        let pdfData = ReportExporter.generatePDF(
            entries: [e1, e2],
            clientsById: [c1.id: c1, c2.id: c2],
            tasksById: [t1.id: t1, t2.id: t2],
            options: opts,
            referenceDate: t0
        )
        #expect(String(decoding: pdfData.prefix(4), as: UTF8.self) == "%PDF")

        let pdfText = PDFDocument(data: pdfData)?.string ?? ""
        #expect(pdfText.contains("Subtotal (Beta Studio)"))
        #expect(pdfText.contains("Subtotal ("))
        #expect(pdfText.contains("Total"))
        #expect(pdfText.contains("…"))
    }

    @Test("Single-client filtered export produces valid CSV, PDF, JSON, and suggestedFilename")
    func testSingleClientFilteredExportsAndSuggestedFilename() throws {
        let clientA = Client(name: "Acme Corp.", defaultHourlyRate: 150, roundingMinutes: 15)
        let clientB = Client(name: "Beta Studio", defaultHourlyRate: 100, roundingMinutes: 0)
        let taskA1 = TaskItem(clientId: clientA.id, name: "Backend API")
        let taskA2 = TaskItem(clientId: clientA.id, name: "Code Review")
        let taskB1 = TaskItem(clientId: clientB.id, name: "Design")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let allEntries = [
            TimeEntry(clientId: clientA.id, taskId: taskA1.id, startTime: t0, endTime: t0.addingTimeInterval(2700), notes: "Built export endpoint"),
            TimeEntry(clientId: clientA.id, taskId: taskA2.id, startTime: t0.addingTimeInterval(3600), endTime: t0.addingTimeInterval(5400), notes: "Reviewed PR #42"),
            TimeEntry(clientId: clientB.id, taskId: taskB1.id, startTime: t0.addingTimeInterval(7200), endTime: t0.addingTimeInterval(10800), notes: "Other client work")
        ]
        let filteredEntries = allEntries.filter { $0.clientId == clientA.id }
        let cMap = [clientA.id: clientA, clientB.id: clientB]
        let tMap = [taskA1.id: taskA1, taskA2.id: taskA2, taskB1.id: taskB1]

        // suggestedFilename for single client
        #expect(
            ReportExporter.suggestedFilename(entries: filteredEntries, clientsById: cMap, periodLabel: "Dec 2026", format: .csv)
            == "Time Log - Acme Corp - Dec 2026.csv"
        )
        #expect(
            ReportExporter.suggestedFilename(entries: filteredEntries, clientsById: cMap, periodLabel: "Dec 2026", format: .pdf)
            == "Time Log - Acme Corp - Dec 2026.pdf"
        )
        #expect(
            ReportExporter.suggestedFilename(entries: filteredEntries, clientsById: cMap, periodLabel: "Dec 2026", format: .json)
            == "Time Log - Acme Corp - Dec 2026.json"
        )

        // Custom column order & titles with client/task/earnings hidden (matching user export settings)
        for grouping in [ExportGrouping.chronological, .byDay, .byClient, .byTask] {
            let opts = ExportOptions(
                includeRatesAndTotals: false,
                includeNotes: true,
                applyRounding: true,
                grouping: grouping,
                title: "Hourhand Timesheet — Dec 2026",
                timeSpanFormat: .decimal,
                includeTotalRow: true,
                currencyCode: "USD",
                includeStartTime: false,
                includeEndTime: false,
                includeClient: false,
                includeTask: false,
                includeWorkingTime: true,
                separateHoursMinutes: false,
                columnTitles: [.description: "Notes", .workingTime: "Time"],
                columnOrder: [.client, .date, .start, .end, .task, .description, .workingTime, .earnings]
            )

            // CSV
            let csv = ReportExporter.generateTimesheetCSV(
                entries: filteredEntries,
                clientsById: cMap,
                tasksById: tMap,
                options: opts,
                referenceDate: t0
            )
            let csvLines = csv.components(separatedBy: "\n").filter { !$0.isEmpty }
            #expect(csvLines.first == "Date,Notes,Time")
            #expect(csv.contains("Built export endpoint"))
            #expect(csv.contains("Reviewed PR #42"))
            #expect(!csv.contains("Other client work"))
            #expect(csvLines.last?.hasPrefix("Total,") == true)

            // JSON
            let jsonData = try ReportExporter.generateJSON(
                entries: filteredEntries,
                clientsById: cMap,
                tasksById: tMap,
                options: opts,
                referenceDate: t0
            )
            let parsed = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
            #expect((parsed?["rowCount"] as? Int) == 2)
            let jsonEntries = parsed?["entries"] as? [[String: Any]] ?? []
            #expect(jsonEntries.count == 2)
            #expect(jsonEntries.allSatisfy { ($0["Notes"] as? String) != "Other client work" })

            // PDF
            let pdfData = ReportExporter.generatePDF(
                entries: filteredEntries,
                clientsById: cMap,
                tasksById: tMap,
                options: opts,
                referenceDate: t0
            )
            #expect(String(decoding: pdfData.prefix(4), as: UTF8.self) == "%PDF")
            let pdfText = PDFDocument(data: pdfData)?.string ?? ""
            #expect(pdfText.contains("Built export endpoint"))
            #expect(!pdfText.contains("Other client work"))
            #expect(pdfText.contains("Total"))
        }
    }
}
