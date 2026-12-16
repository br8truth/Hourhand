import Foundation
import Testing
@testable import HourhandCore

@Suite("Billing Parity, Rounding, Guards & CSV Injection")
struct BillingParityTests {

    // MARK: - 1. Penny-Exact Cent-Rounding Parity

    @Test("Three 20-min entries at $100/hr have exact penny parity across BillingCalculator and all exporters")
    func pennyExactParityAcrossViewsAndExporters() throws {
        let client = Client(id: "c1", name: "Acme", defaultHourlyRate: 100.0, roundingMinutes: 0)
        let task = TaskItem(id: "t1", clientId: "c1", name: "Design")
        let base = Date(timeIntervalSince1970: 1_760_000_000)

        let entries = (0..<3).map { i in
            let start = base.addingTimeInterval(Double(i) * 3600)
            return TimeEntry(
                id: "e\(i)",
                clientId: client.id,
                taskId: task.id,
                startTime: start,
                endTime: start.addingTimeInterval(1200), // 20 min = $33.3333... -> $33.33
                notes: "Session \(i)"
            )
        }

        let clientsById = [client.id: client]
        let tasksById = [task.id: task]
        let options = ExportOptions(
            includeRatesAndTotals: true,
            includeNotes: true,
            applyRounding: true,
            grouping: .byDay,
            title: "Parity Test",
            timeSpanFormat: .colon,
            includeTotalRow: true,
            currencyCode: "USD"
        )

        // Core BillingCalculator (used by Time Log, Analytics, Menu Bar, CLI)
        let perEntryAmounts = entries.map {
            BillingCalculator.amount(entry: $0, task: task, client: client, at: base, currencyCode: "USD")
        }
        #expect(perEntryAmounts == [33.33, 33.33, 33.33])
        let coreSum = BillingCalculator.roundCurrencyAmount(perEntryAmounts.reduce(0, +), currencyCode: "USD")
        #expect(coreSum == 99.99)

        // Export Table (Live Preview & Export Footer)
        let table = ReportExporter.buildTimesheetTable(
            entries: entries,
            clientsById: clientsById,
            tasksById: tasksById,
            options: options,
            format: .csv,
            formatCurrencyForDisplay: true,
            referenceDate: base
        )
        #expect(table.totalAmount == 99.99)

        // Timesheet CSV & Detailed CSV
        let timesheetCSV = ReportExporter.generateTimesheetCSV(
            entries: entries, clientsById: clientsById, tasksById: tasksById, options: options, referenceDate: base
        )
        #expect(timesheetCSV.contains("99.99"))
        #expect(!timesheetCSV.contains("100.00"))

        let detailedCSV = ReportExporter.generateCSV(
            entries: entries, clientsById: clientsById, tasksById: tasksById, options: options, referenceDate: base
        )
        let detailedTotalLine = detailedCSV.split(separator: "\n").last.map(String.init) ?? ""
        #expect(detailedTotalLine.contains("99.99"))
        #expect(!detailedTotalLine.contains("100.00"))

        // JSON
        let jsonData = try ReportExporter.generateJSON(
            entries: entries, clientsById: clientsById, tasksById: tasksById, options: options, referenceDate: base
        )
        let jsonObj = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        #expect((jsonObj?["totalAmount"] as? Double) == 99.99)

        // Summary
        let summary = ReportExporter.generateSummary(
            entries: entries, clientsById: clientsById, tasksById: tasksById, options: options, referenceDate: base
        )
        #expect(summary.contains("$99.99"))
        #expect(!summary.contains("$100.00"))

        // PDF
        let pdfData = ReportExporter.generatePDF(
            entries: entries, clientsById: clientsById, tasksById: tasksById, options: options, referenceDate: base
        )
        #expect(pdfData.starts(with: Data("%PDF-".utf8)))
    }

    @Test("ISO-4217 currency minor-unit rounding and formatting for USD, JPY, and KWD")
    func nonUSDCurrencyMinorUnits() throws {
        // Commercial half-up rounding: 1.005 -> 1.01 in USD
        #expect(BillingCalculator.roundCurrencyAmount(1.005, currencyCode: "USD") == 1.01)
        // JPY has 0 minor units
        #expect(HourhandFormatting.currencyFractionDigits(for: "JPY") == 0)
        #expect(BillingCalculator.roundCurrencyAmount(1500.6, currencyCode: "JPY") == 1501.0)
        #expect(BillingCalculator.roundCurrencyAmount(1500.4, currencyCode: "JPY") == 1500.0)
        // KWD has 3 minor units
        #expect(HourhandFormatting.currencyFractionDigits(for: "KWD") == 3)
        #expect(BillingCalculator.roundCurrencyAmount(12.3456, currencyCode: "KWD") == 12.346)

        let client = Client(id: "c1", name: "Tokyo Co", defaultHourlyRate: 10000, roundingMinutes: 0)
        let task = TaskItem(id: "t1", clientId: "c1", name: "Consulting")
        let start = Date(timeIntervalSince1970: 1_760_000_000)
        let entry = TimeEntry(id: "e1", clientId: "c1", taskId: "t1", startTime: start, endTime: start.addingTimeInterval(1200)) // 3333.33 -> 3333 JPY

        let jpyOptions = ExportOptions(includeRatesAndTotals: true, includeTotalRow: true, currencyCode: "JPY")
        let csv = ReportExporter.generateTimesheetCSV(
            entries: [entry], clientsById: ["c1": client], tasksById: ["t1": task], options: jpyOptions, referenceDate: start
        )
        #expect(csv.contains(",3333\n"))
        #expect(!csv.contains("3333.33"))
    }

    // MARK: - 2. Export Subtotal vs Grand Total Duration Drift

    @Test("180 entries of 20s each show identical 1:00 / 1.00 for Day Subtotal and Grand Total")
    func noSubtotalVsGrandTotalDurationDrift() {
        let client = Client(id: "c1", name: "Acme", defaultHourlyRate: 60.0, roundingMinutes: 0)
        let task = TaskItem(id: "t1", clientId: "c1", name: "Micro")
        // Anchor at 08:00 local time so all 180 × 20s (= 1 hour) stay on one day
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 6
        comps.day = 15
        comps.hour = 8
        comps.minute = 0
        comps.second = 0
        let dayStart = Calendar.current.date(from: comps)!

        let entries = (0..<180).map { i in
            let s = dayStart.addingTimeInterval(Double(i) * 20.0)
            return TimeEntry(id: "m\(i)", clientId: "c1", taskId: "t1", startTime: s, endTime: s.addingTimeInterval(20.0))
        }

        let options = ExportOptions(
            includeRatesAndTotals: true,
            applyRounding: false,
            grouping: .byDay,
            timeSpanFormat: .colon,
            includeTotalRow: true,
            currencyCode: "USD"
        )

        let table = ReportExporter.buildTimesheetTable(
            entries: entries,
            clientsById: ["c1": client],
            tasksById: ["t1": task],
            options: options,
            format: .csv,
            formatCurrencyForDisplay: true,
            referenceDate: dayStart
        )

        let subtotalRow = table.rows.first { $0.isSubtotal }
        let totalRow = table.rows.first { $0.isTotal }
        #expect(subtotalRow != nil)
        #expect(totalRow != nil)
        #expect(subtotalRow?.cells.contains("1:00") == true)
        #expect(totalRow?.cells.contains("1:00") == true)
        #expect(table.totalBillableSeconds == 3600.0)

        let summary = ReportExporter.generateSummary(
            entries: entries,
            clientsById: ["c1": client],
            tasksById: ["t1": task],
            options: options,
            referenceDate: dayStart
        )
        #expect(summary.contains("Total: 1:00"))
        #expect(summary.contains("## 2026-06-15 — 1:00"))
    }

    // MARK: - 3. JSON Preview Truncation & Sort Order Parity

    @Test("JSON preview with maxEntries preserves full totals, rowCount, and grouping sort order")
    func jsonPreviewTruncationAndOrderParity() throws {
        let clientA = Client(id: "cA", name: "Alpha", defaultHourlyRate: 100, roundingMinutes: 0)
        let clientZ = Client(id: "cZ", name: "Zeta", defaultHourlyRate: 100, roundingMinutes: 0)
        let taskA = TaskItem(id: "tA", clientId: "cA", name: "Build")
        let taskZ = TaskItem(id: "tZ", clientId: "cZ", name: "Review")
        let base = Date(timeIntervalSince1970: 1_760_000_000)

        // Create 120 entries: first 60 are Zeta (older), next 60 are Alpha (newer)
        var entries: [TimeEntry] = []
        for i in 0..<60 {
            let s = base.addingTimeInterval(Double(i) * 3600)
            entries.append(TimeEntry(id: "z\(i)", clientId: "cZ", taskId: "tZ", startTime: s, endTime: s.addingTimeInterval(1800)))
        }
        for i in 0..<60 {
            let s = base.addingTimeInterval(Double(60 + i) * 3600)
            entries.append(TimeEntry(id: "a\(i)", clientId: "cA", taskId: "tA", startTime: s, endTime: s.addingTimeInterval(1800)))
        }

        let options = ExportOptions(grouping: .byClient, currencyCode: "USD")
        let clientsById = ["cA": clientA, "cZ": clientZ]
        let tasksById = ["tA": taskA, "tZ": taskZ]

        let fullData = try ReportExporter.generateJSON(
            entries: entries, clientsById: clientsById, tasksById: tasksById, options: options, referenceDate: base
        )
        let previewData = try ReportExporter.generateJSON(
            entries: entries, clientsById: clientsById, tasksById: tasksById, options: options, referenceDate: base, maxEntries: 100
        )

        let fullObj = try #require(JSONSerialization.jsonObject(with: fullData) as? [String: Any])
        let previewObj = try #require(JSONSerialization.jsonObject(with: previewData) as? [String: Any])

        #expect((previewObj["rowCount"] as? Int) == 120)
        #expect((previewObj["totalHours"] as? Double) == (fullObj["totalHours"] as? Double))
        #expect((previewObj["totalAmount"] as? Double) == (fullObj["totalAmount"] as? Double))

        let previewEntries = try #require(previewObj["entries"] as? [[String: Any]])
        #expect(previewEntries.count == 100)
        // Grouping is .byClient, so Alpha must come first in the preview slice!
        #expect((previewEntries.first?["clientName"] as? String) == "Alpha")
    }

    // MARK: - 4. CSV Formula Injection Neutralization

    @Test("CSV exports neutralize formula trigger prefixes while preserving numeric cells")
    func csvFormulaInjectionNeutralized() {
        let client = Client(id: "c1", name: "=HYPERLINK(\"http://evil\")", defaultHourlyRate: 150, roundingMinutes: 0)
        let task = TaskItem(id: "t1", clientId: "c1", name: "+cmd|' /C calc'!A0")
        let start = Date(timeIntervalSince1970: 1_760_000_000)

        let payloads = [
            "-2+3+cmd|' /C calc'!A0",
            "@SUM(1+1)",
            "\t=1+1",
            "  =IMPORTXML(\"http://evil\",\"//a\")"
        ]

        let entries = payloads.enumerated().map { idx, note in
            TimeEntry(
                id: "inj-\(idx)",
                clientId: "c1",
                taskId: "t1",
                startTime: start.addingTimeInterval(Double(idx) * 3600),
                endTime: start.addingTimeInterval(Double(idx) * 3600 + 3600),
                source: "@evil-source",
                notes: note
            )
        }

        let options = ExportOptions(
            includeRatesAndTotals: true,
            includeNotes: true,
            grouping: .chronological,
            includeTotalRow: true,
            currencyCode: "USD",
            columnTitles: [.description: "=BADHEADER"]
        )

        let timesheetCSV = ReportExporter.generateTimesheetCSV(
            entries: entries, clientsById: ["c1": client], tasksById: ["t1": task], options: options, referenceDate: start
        )
        let detailedCSV = ReportExporter.generateCSV(
            entries: entries, clientsById: ["c1": client], tasksById: ["t1": task], options: options, referenceDate: start
        )

        for csv in [timesheetCSV, detailedCSV] {
            #expect(csv.contains("'=BADHEADER"))
            #expect(csv.contains("\"'=HYPERLINK(\"\"http://evil\"\")\""))
            #expect(csv.contains("'+cmd|' /C calc'!A0"))
            #expect(csv.contains("'-2+3+cmd|' /C calc'!A0"))
            #expect(csv.contains("'@SUM(1+1)"))
            #expect(csv.contains("'\t=1+1"))
            #expect(csv.contains("'  =IMPORTXML"))
            // Positive numeric columns must remain clean numbers (not apostrophe-prefixed)
            #expect(csv.contains(",150.00"))
            #expect(!csv.contains(",'150.00"))
        }
        #expect(detailedCSV.contains("'@evil-source"))
    }

    // MARK: - 5. Negative, NaN & Infinite Guards

    @Test("Negative, NaN, and infinite pausedSeconds, rates, and durations are safely guarded")
    func negativeNaNAndInfiniteGuards() {
        let start = Date(timeIntervalSince1970: 1_760_000_000)
        let end = start.addingTimeInterval(1800) // 30 min

        // Negative pausedSeconds must NOT inflate duration
        let negPaused = TimeEntry(clientId: "c1", taskId: "t1", startTime: start, endTime: end, pausedSeconds: -3600)
        #expect(negPaused.rawDurationSeconds(at: end) == 1800)

        // NaN / +/-Infinity pausedSeconds
        let nanPaused = TimeEntry(clientId: "c1", taskId: "t1", startTime: start, endTime: end, pausedSeconds: .nan)
        let negInfPaused = TimeEntry(clientId: "c1", taskId: "t1", startTime: start, endTime: end, pausedSeconds: -.infinity)
        let posInfPaused = TimeEntry(clientId: "c1", taskId: "t1", startTime: start, endTime: end, pausedSeconds: .infinity)
        #expect(nanPaused.rawDurationSeconds(at: end) == 1800)
        #expect(negInfPaused.rawDurationSeconds(at: end) == 1800)
        #expect(posInfPaused.rawDurationSeconds(at: end) == 1800)

        // Negative / NaN / Infinite hourly rates
        let badClient = Client(id: "c1", name: "Bad", defaultHourlyRate: -100, roundingMinutes: -15)
        let badTask = TaskItem(id: "t1", clientId: "c1", name: "Task", hourlyRateOverride: .nan)
        let infEntry = TimeEntry(clientId: "c1", taskId: "t1", startTime: start, endTime: end, hourlyRateOverride: .infinity, roundingMinutesOverride: -5)
        #expect(BillingCalculator.effectiveHourlyRate(entry: negPaused, task: nil, client: badClient) == 0)
        #expect(BillingCalculator.effectiveHourlyRate(entry: negPaused, task: badTask, client: badClient) == 0)
        #expect(BillingCalculator.effectiveHourlyRate(entry: infEntry, task: badTask, client: badClient) == 0)
        #expect(BillingCalculator.effectiveRoundingMinutes(entry: infEntry, client: badClient) == 0)
        #expect(BillingCalculator.effectiveRoundingMinutes(entry: negPaused, client: badClient) == 0)
        #expect(BillingCalculator.amount(entry: infEntry, task: badTask, client: badClient, at: end) == 0)
        #expect(BillingCalculator.roundCurrencyAmount(.nan) == 0)
        #expect(BillingCalculator.roundCurrencyAmount(.infinity) == 0)
        #expect(BillingCalculator.roundCurrencyAmount(-50) == 0)

        // Formatting & DurationParser guards against NaN / Inf / huge finite values (must not trap)
        for bad in [Double.nan, .infinity, -.infinity, -100, Double.greatestFiniteMagnitude] {
            _ = HourhandFormatting.formatClock(bad)
            _ = HourhandFormatting.formatCompactClock(bad)
            _ = HourhandFormatting.formatHoursMinutes(bad)
            _ = HourhandFormatting.formatDecimalHours(bad)
            _ = HourhandFormatting.formatCurrency(bad, currencyCode: "EUR")
            _ = HourhandFormatting.formatWholeCurrency(bad, currencyCode: "JPY")
            _ = HourhandFormatting.formatRate(bad, currencyCode: "GBP")
            _ = HourhandFormatting.formatShortRate(bad, currencyCode: "CHF")
            _ = DurationParser.formatHHMM(bad)
            _ = DurationParser.steppedSeconds(from: bad, direction: 1)
            _ = ReportExporter.formatTimeSpan(seconds: bad, format: .colon)
            _ = ReportExporter.formatTimeSpan(seconds: bad, format: .verbose)
            _ = ReportExporter.formatTimeSpan(seconds: bad, format: .decimal)
        }
    }

    // MARK: - 6. European Decimal Comma Rate Parsing

    @Test("HourhandFormatting.parseRate handles European decimal commas and US thousands cleanly")
    func europeanAndUSRateParsing() {
        // European decimal commas (must NOT multiply by 100!)
        #expect(HourhandFormatting.parseRate("150,50") == 150.5)
        #expect(HourhandFormatting.parseRate("€150,50") == 150.5)
        #expect(HourhandFormatting.parseRate("99,5") == 99.5)
        #expect(HourhandFormatting.parseRate("0,75") == 0.75)
        #expect(HourhandFormatting.parseRate("1.250,50") == 1250.5)
        #expect(HourhandFormatting.parseRate("1 250,50 €") == 1250.5)
        #expect(HourhandFormatting.parseRate("12,3456") == 12.3456)

        // US conventions
        #expect(HourhandFormatting.parseRate("$150.50") == 150.5)
        #expect(HourhandFormatting.parseRate("1,250.50") == 1250.5)
        #expect(HourhandFormatting.parseRate("1,500") == 1500.0)
        #expect(HourhandFormatting.parseRate("1,000,000") == 1_000_000.0)
        #expect(HourhandFormatting.parseRate("CA$200/hr") == 200.0)
        #expect(HourhandFormatting.parseRate("0") == 0.0)

        // Invalid / negative
        #expect(HourhandFormatting.parseRate("") == nil)
        #expect(HourhandFormatting.parseRate("   ") == nil)
        #expect(HourhandFormatting.parseRate("-150") == nil)
        #expect(HourhandFormatting.parseRate("abc") == nil)
        #expect(HourhandFormatting.parseRate("NaN") == nil)
        #expect(HourhandFormatting.parseRate("inf") == nil)
        #expect(HourhandFormatting.parseRate("150,") == nil)
        #expect(HourhandFormatting.parseRate("1,2,3") == nil)
    }

    // MARK: - 7. Multi-Resume Sub-Second Precision & Summary/PDF Parity

    @Test("Exact fractional pausedSeconds prevents spurious 15-min rounding jumps")
    func multiResumeSubSecondPrecision() {
        let start = Date(timeIntervalSince1970: 1_760_000_000)
        // Worked 900.0s, paused for 900.9s (exact Double), stopped at start + 1800.9s
        let end = start.addingTimeInterval(1800.9)
        let entry = TimeEntry(
            clientId: "c1",
            taskId: "t1",
            startTime: start,
            endTime: end,
            pausedSeconds: 900.9
        )
        let raw = entry.rawDurationSeconds(at: end)
        #expect(abs(raw - 900.0) < 1e-6)
        let billable = BillingCalculator.billableSeconds(rawSeconds: raw, roundingMinutes: 15)
        #expect(billable == 900.0) // Must NOT jump to 1800.0!
    }

    @Test("Summary groups case-insensitively and strips newline injection")
    func summaryCaseInsensitiveGroupingAndSanitization() {
        let c1 = Client(id: "c1", name: "Acme", defaultHourlyRate: 100, roundingMinutes: 0)
        let c2 = Client(id: "c2", name: "acme", defaultHourlyRate: 100, roundingMinutes: 0)
        let t1 = TaskItem(id: "t1", clientId: "c1", name: "Dev")
        let t2 = TaskItem(id: "t2", clientId: "c2", name: "Dev")
        let base = Date(timeIntervalSince1970: 1_760_000_000)

        let e1 = TimeEntry(id: "e1", clientId: "c1", taskId: "t1", startTime: base, endTime: base.addingTimeInterval(3600), notes: "Line1\n## Fake Heading")
        let e2 = TimeEntry(id: "e2", clientId: "c2", taskId: "t2", startTime: base.addingTimeInterval(3600), endTime: base.addingTimeInterval(7200), notes: "OK")

        let options = ExportOptions(grouping: .byClient, title: "Report\nInjected", currencyCode: "USD")
        let summary = ReportExporter.generateSummary(
            entries: [e1, e2],
            clientsById: ["c1": c1, "c2": c2],
            tasksById: ["t1": t1, "t2": t2],
            options: options,
            referenceDate: base
        )

        // Should merge Acme & acme into a single "## Acme" section
        let headingLines = summary.split(separator: "\n").filter { $0.hasPrefix("## ") }
        #expect(headingLines.count == 1)
        #expect(headingLines.first?.contains("Acme") == true)
        #expect(!summary.contains("\n## Fake Heading"))
        #expect(!summary.contains("Report\nInjected"))
    }
}
