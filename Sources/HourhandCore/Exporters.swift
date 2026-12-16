import Foundation
import CoreGraphics
import CoreText
import AppKit

public enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case csv = "CSV"
    case pdf = "PDF"
    case json = "JSON"
    case summary = "Summary"

    public var id: String { rawValue }

    public var fileExtension: String {
        switch self {
        case .csv: return "csv"
        case .pdf: return "pdf"
        case .json: return "json"
        case .summary: return "txt"
        }
    }
}

public enum TimeSpanFormat: String, CaseIterable, Identifiable, Sendable {
    case decimal = "10.55"
    case colon = "10:33"
    case verbose = "10 h 33 min"

    public var id: String { rawValue }
}

public enum ExportGrouping: String, CaseIterable, Identifiable, Sendable {
    case chronological = "Chronological"
    case byDay = "Group by Day"
    case byClient = "Group by Client"
    case byTask = "Group by Task"

    public var id: String { rawValue }
}

public enum ExportColumn: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case date
    case start
    case end
    case client
    case task
    case description
    case workingTime
    case hours
    case minutes
    case earnings

    public var id: String { rawValue }

    public var defaultTitle: String {
        switch self {
        case .date: return "Date"
        case .start: return "Start"
        case .end: return "End"
        case .client: return "Client"
        case .task: return "Task"
        case .description: return "Description"
        case .workingTime: return "Working Time"
        case .hours: return "Hours"
        case .minutes: return "Minutes"
        case .earnings: return "Earnings"
        }
    }
}

public struct ExportOptions: Equatable, Sendable {
    public var includeRatesAndTotals: Bool
    public var includeNotes: Bool
    public var applyRounding: Bool
    public var grouping: ExportGrouping
    public var title: String
    public var timeSpanFormat: TimeSpanFormat
    public var includeTotalRow: Bool
    public var currencyCode: String?
    public var includeStartTime: Bool
    public var includeEndTime: Bool
    public var includeClient: Bool
    public var includeTask: Bool
    public var includeWorkingTime: Bool
    public var separateHoursMinutes: Bool
    public var columnTitles: [ExportColumn: String]
    public var columnOrder: [ExportColumn]

    public init(
        includeRatesAndTotals: Bool = true,
        includeNotes: Bool = true,
        applyRounding: Bool = true,
        grouping: ExportGrouping = .byDay,
        title: String = "Hourhand Timesheet",
        timeSpanFormat: TimeSpanFormat = .decimal,
        includeTotalRow: Bool = false,
        currencyCode: String? = nil,
        includeStartTime: Bool = true,
        includeEndTime: Bool = true,
        includeClient: Bool = true,
        includeTask: Bool = true,
        includeWorkingTime: Bool = true,
        separateHoursMinutes: Bool = false,
        columnTitles: [ExportColumn: String] = [:],
        columnOrder: [ExportColumn] = ExportColumn.allCases
    ) {
        self.includeRatesAndTotals = includeRatesAndTotals
        self.includeNotes = includeNotes
        self.applyRounding = applyRounding
        self.grouping = grouping
        self.title = title
        self.timeSpanFormat = timeSpanFormat
        self.includeTotalRow = includeTotalRow
        self.currencyCode = currencyCode
        self.includeStartTime = includeStartTime
        self.includeEndTime = includeEndTime
        self.includeClient = includeClient
        self.includeTask = includeTask
        self.includeWorkingTime = includeWorkingTime
        self.separateHoursMinutes = separateHoursMinutes
        self.columnTitles = columnTitles
        self.columnOrder = Self.normalizeColumnOrder(columnOrder)
    }

    public static func normalizeColumnOrder(_ order: [ExportColumn]) -> [ExportColumn] {
        var seen = Set<ExportColumn>()
        var result: [ExportColumn] = []
        for col in order {
            if seen.insert(col).inserted {
                result.append(col)
            }
        }
        for col in ExportColumn.allCases {
            guard seen.insert(col).inserted else { continue }
            if col == .hours, let wtIdx = result.firstIndex(of: .workingTime) {
                result.insert(.hours, at: wtIdx + 1)
            } else if col == .minutes, let hIdx = result.firstIndex(of: .hours) {
                result.insert(.minutes, at: hIdx + 1)
            } else if col == .minutes, let wtIdx = result.firstIndex(of: .workingTime) {
                result.insert(.minutes, at: wtIdx + 1)
            } else {
                result.append(col)
            }
        }
        return result
    }

    public var normalizedColumnOrder: [ExportColumn] {
        Self.normalizeColumnOrder(columnOrder)
    }

    public func activeColumns(separateHoursMinutes: Bool? = nil) -> [ExportColumn] {
        let splitHM = separateHoursMinutes ?? self.separateHoursMinutes
        return normalizedColumnOrder.filter { col in
            switch col {
            case .date: return true
            case .start: return includeStartTime
            case .end: return includeEndTime
            case .client: return includeClient
            case .task: return includeTask
            case .description: return includeNotes
            case .workingTime: return includeWorkingTime && !splitHM
            case .hours, .minutes: return includeWorkingTime && splitHM
            case .earnings: return includeRatesAndTotals
            }
        }
    }

    public func columnTitle(for column: ExportColumn, defaultOverride: String? = nil) -> String {
        if let custom = columnTitles[column]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return defaultOverride ?? column.defaultTitle
    }

    public var normalizedCustomColumnTitles: [String: String] {
        var result: [String: String] = [:]
        for (col, raw) in columnTitles {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                result[col.rawValue] = trimmed
            }
        }
        return result
    }
}

public struct ExportRow: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var date: String
    public var startTime: String
    public var endTime: String
    public var clientName: String
    public var taskName: String
    public var rawMinutes: Double
    public var billableMinutes: Double
    public var billableHours: Double
    public var exactBillableSeconds: Double
    public var hourlyRate: Double
    public var amount: Double
    public var isAutoTracked: Bool
    public var source: String
    public var notes: String
}

public struct ExportTimesheetColumn: Identifiable, Equatable, Sendable {
    public var id: String { column.rawValue }
    public var column: ExportColumn
    public var title: String

    public init(column: ExportColumn, title: String) {
        self.column = column
        self.title = title
    }
}

public struct ExportTimesheetRow: Identifiable, Equatable, Sendable {
    public var id: String
    public var cells: [String]
    public var noteLine: String?
    public var summaryLabel: String?
    public var isGroupHeader: Bool
    public var isSubtotal: Bool
    public var isTotal: Bool
    public var dataRowIndex: Int?

    public init(
        id: String,
        cells: [String],
        noteLine: String? = nil,
        summaryLabel: String? = nil,
        isGroupHeader: Bool = false,
        isSubtotal: Bool = false,
        isTotal: Bool = false,
        dataRowIndex: Int? = nil
    ) {
        self.id = id
        self.cells = cells
        self.noteLine = noteLine
        self.summaryLabel = summaryLabel
        self.isGroupHeader = isGroupHeader
        self.isSubtotal = isSubtotal
        self.isTotal = isTotal
        self.dataRowIndex = dataRowIndex
    }
}

public struct ExportTimesheetTable: Equatable, Sendable {
    public var columns: [ExportTimesheetColumn]
    public var rows: [ExportTimesheetRow]
    public var totalBillableSeconds: Double
    public var totalAmount: Double
}

public enum ReportExporter {
    public static func formatTimeSpan(seconds: Double, format: TimeSpanFormat) -> String {
        guard seconds.isFinite else {
            switch format {
            case .decimal: return "0.00"
            case .colon: return "0:00"
            case .verbose: return "0 min"
            }
        }
        let clamped = min(Double(Int.max / 2), max(0, seconds))
        switch format {
        case .decimal:
            return String(format: "%.2f", clamped / 3600.0)
        case .colon:
            let totalMinutes = Int((clamped / 60.0).rounded())
            let h = totalMinutes / 60
            let m = totalMinutes % 60
            return String(format: "%d:%02d", h, m)
        case .verbose:
            let totalMinutes = Int((clamped / 60.0).rounded())
            let h = totalMinutes / 60
            let m = totalMinutes % 60
            if h > 0 && m > 0 { return "\(h) h \(m) min" }
            if h > 0 { return "\(h) h" }
            return "\(m) min"
        }
    }

    public static func formatTimeSpan(hours: Double, format: TimeSpanFormat) -> String {
        guard hours.isFinite else { return formatTimeSpan(seconds: 0, format: format) }
        return formatTimeSpan(seconds: max(0, hours) * 3600.0, format: format)
    }

    public static func suggestedFilename(
        entries: [TimeEntry],
        clientsById: [String: Client],
        periodLabel: String,
        format: ExportFormat
    ) -> String {
        func sanitizeComponent(_ raw: String) -> String {
            let replaced = raw
                .replacingOccurrences(of: "\0", with: "")
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
                .replacingOccurrences(of: "\\", with: "-")
                .replacingOccurrences(of: "*", with: "-")
                .replacingOccurrences(of: "?", with: "")
                .replacingOccurrences(of: "\"", with: "")
                .replacingOccurrences(of: "<", with: "-")
                .replacingOccurrences(of: ">", with: "-")
                .replacingOccurrences(of: "|", with: "-")
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            let collapsed = replaced
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            return collapsed.trimmingCharacters(in: CharacterSet(charactersIn: ".- "))
        }

        func truncateUTF8(_ text: String, maxBytes: Int) -> String {
            guard text.utf8.count > maxBytes else { return text }
            var result = ""
            var usedBytes = 0
            for ch in text {
                let chBytes = String(ch).utf8.count
                if usedBytes + chBytes > maxBytes { break }
                result.append(ch)
                usedBytes += chBytes
            }
            return result.trimmingCharacters(in: CharacterSet(charactersIn: ".- "))
        }

        let uniqueClients: [String] = Array(
            Set(entries.compactMap { entry -> String? in
                let rawName = clientsById[entry.clientId]?.name ?? "Unknown Client"
                let clean = sanitizeComponent(rawName)
                return clean.isEmpty ? "Unknown Client" : clean
            })
        ).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }

        let clientSegment: String?
        switch uniqueClients.count {
        case 0:
            clientSegment = nil
        case 1:
            clientSegment = uniqueClients[0]
        case 2:
            clientSegment = "\(uniqueClients[0]) & \(uniqueClients[1])"
        default:
            clientSegment = "All Clients"
        }

        let cleanPeriod = sanitizeComponent(periodLabel)
        var parts = ["Time Log"]
        if let clientSegment {
            parts.append(clientSegment)
        }
        if !cleanPeriod.isEmpty {
            parts.append(cleanPeriod)
        }
        let baseName = truncateUTF8(parts.joined(separator: " - "), maxBytes: 180)
        let safeBase = baseName.isEmpty ? "Time Log" : baseName
        return "\(safeBase).\(format.fileExtension)"
    }

    private static func effectiveCurrency(for options: ExportOptions) -> String {
        if let code = options.currencyCode?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty {
            return code
        }
        return HourhandFormatting.activeCurrencyCode
    }

    private static func exactBillableSeconds(
        entries: [TimeEntry],
        clientsById: [String: Client],
        options: ExportOptions,
        referenceDate: Date
    ) -> Double {
        entries.reduce(0.0) { acc, entry in
            let client = clientsById[entry.clientId]
            let rawSec = entry.rawDurationSeconds(at: referenceDate)
            let roundingMins = BillingCalculator.effectiveRoundingMinutes(entry: entry, client: client)
            let shouldRound = options.applyRounding && !entry.isActive
            let billSec = shouldRound
                ? BillingCalculator.billableSeconds(rawSeconds: rawSec, roundingMinutes: roundingMins)
                : rawSec
            return acc + billSec
        }
    }

    private static func exactRawSeconds(entries: [TimeEntry], referenceDate: Date) -> Double {
        entries.reduce(0.0) { $0 + $1.rawDurationSeconds(at: referenceDate) }
    }

    private static func formatSummaryDuration(seconds: Double, format: TimeSpanFormat) -> String {
        switch format {
        case .decimal:
            return "\(formatTimeSpan(seconds: seconds, format: .decimal)) hrs"
        case .colon, .verbose:
            return formatTimeSpan(seconds: seconds, format: format)
        }
    }

    private static func formatCompactDuration(seconds: Double, format: TimeSpanFormat) -> String {
        switch format {
        case .decimal:
            return "\(formatTimeSpan(seconds: seconds, format: .decimal))h"
        case .colon, .verbose:
            return formatTimeSpan(seconds: seconds, format: format)
        }
    }

    private static func formatPDFDuration(seconds: Double, format: TimeSpanFormat) -> String {
        switch format {
        case .decimal:
            return "\(formatTimeSpan(seconds: seconds, format: .decimal)) h"
        case .colon, .verbose:
            return formatTimeSpan(seconds: seconds, format: format)
        }
    }

    private static func sanitizeSingleLine(_ text: String) -> String {
        let replaced = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(replaced.unicodeScalars.count)
        for scalar in replaced.unicodeScalars {
            let v = scalar.value
            if v == 0x09 {
                scalars.append(" ")
            } else if v < 0x20 || v == 0x7F {
                continue
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    public static func buildRows(
        entries: [TimeEntry],
        clientsById: [String: Client],
        tasksById: [String: TaskItem],
        options: ExportOptions = ExportOptions(),
        referenceDate: Date = Date()
    ) -> [ExportRow] {
        let dayDF = DateFormatter()
        dayDF.locale = Locale(identifier: "en_US_POSIX")
        dayDF.timeZone = .autoupdatingCurrent
        dayDF.dateFormat = "yyyy-MM-dd"
        let timeDF = DateFormatter()
        timeDF.locale = Locale(identifier: "en_US_POSIX")
        timeDF.timeZone = .autoupdatingCurrent
        timeDF.dateFormat = "HH:mm:ss"
        let currency = effectiveCurrency(for: options)

        let sorted: [TimeEntry]
        switch options.grouping {
        case .chronological, .byDay:
            sorted = entries.sorted { $0.startTime < $1.startTime }
        case .byClient:
            sorted = entries.sorted { a, b in
                let ca = clientsById[a.clientId]?.name ?? ""
                let cb = clientsById[b.clientId]?.name ?? ""
                let cmp = ca.localizedCaseInsensitiveCompare(cb)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return a.startTime < b.startTime
            }
        case .byTask:
            sorted = entries.sorted { a, b in
                let ta = tasksById[a.taskId]?.name ?? ""
                let tb = tasksById[b.taskId]?.name ?? ""
                let cmp = ta.localizedCaseInsensitiveCompare(tb)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                let ca = clientsById[a.clientId]?.name ?? ""
                let cb = clientsById[b.clientId]?.name ?? ""
                let cCmp = ca.localizedCaseInsensitiveCompare(cb)
                if cCmp != .orderedSame { return cCmp == .orderedAscending }
                return a.startTime < b.startTime
            }
        }

        return sorted.map { entry in
            let client = clientsById[entry.clientId]
            let task = tasksById[entry.taskId]
            let rawSec = entry.rawDurationSeconds(at: referenceDate)
            let roundingMins = BillingCalculator.effectiveRoundingMinutes(entry: entry, client: client)
            let shouldRound = options.applyRounding && !entry.isActive
            let billSec = shouldRound
                ? BillingCalculator.billableSeconds(rawSeconds: rawSec, roundingMinutes: roundingMins)
                : rawSec
            let rate = BillingCalculator.effectiveHourlyRate(entry: entry, task: task, client: client)
            let roundedAmount = BillingCalculator.roundCurrencyAmount((billSec / 3600.0) * rate, currencyCode: currency)

            return ExportRow(
                id: entry.id,
                date: dayDF.string(from: entry.startTime),
                startTime: timeDF.string(from: entry.startTime),
                endTime: entry.endTime.map { timeDF.string(from: $0) } ?? "Running",
                clientName: client?.name ?? "Unknown Client",
                taskName: task?.name ?? "Unknown Task",
                rawMinutes: (rawSec / 60.0 * 100).rounded() / 100,
                billableMinutes: (billSec / 60.0 * 100).rounded() / 100,
                billableHours: (billSec / 3600.0 * 10000).rounded() / 10000,
                exactBillableSeconds: billSec,
                hourlyRate: rate,
                amount: roundedAmount,
                isAutoTracked: entry.isAutoTracked,
                source: entry.source ?? (entry.isAutoTracked ? "Auto" : "Manual"),
                notes: entry.notes
            )
        }
    }

    private static func groupKeyAndLabel(for row: ExportRow, grouping: ExportGrouping) -> (key: String, label: String)? {
        switch grouping {
        case .chronological: return nil
        case .byDay: return (row.date, row.date)
        case .byClient: return (row.clientName.lowercased(), row.clientName)
        case .byTask: return (row.taskName.lowercased(), row.taskName)
        }
    }

    private static func isSummaryValueColumn(_ column: ExportColumn) -> Bool {
        switch column {
        case .workingTime, .hours, .minutes, .earnings:
            return true
        case .date, .start, .end, .client, .task, .description:
            return false
        }
    }

    /// Unified table builder shared by Live Export Preview (CSV & PDF) and Timesheet CSV export.
    public static func buildTimesheetTable(
        entries: [TimeEntry],
        clientsById: [String: Client],
        tasksById: [String: TaskItem],
        options: ExportOptions = ExportOptions(),
        format: ExportFormat = .csv,
        formatCurrencyForDisplay: Bool = true,
        referenceDate: Date = Date()
    ) -> ExportTimesheetTable {
        let rows = buildRows(
            entries: entries,
            clientsById: clientsById,
            tasksById: tasksById,
            options: options,
            referenceDate: referenceDate
        )
        let currency = effectiveCurrency(for: options)
        let fractionDigits = HourhandFormatting.currencyFractionDigits(for: currency)
        let isPDF = (format == .pdf)
        let activeCols: [ExportColumn] = isPDF
            ? options.activeColumns().filter { $0 != .description }
            : options.activeColumns()

        let columns: [ExportTimesheetColumn] = activeCols.map { col in
            let title: String
            if isPDF {
                switch col {
                case .workingTime:
                    title = options.columnTitle(for: .workingTime, defaultOverride: "Time")
                case .earnings:
                    title = options.columnTitle(for: .earnings, defaultOverride: "Amount")
                default:
                    title = options.columnTitle(for: col)
                }
            } else {
                if col == .earnings {
                    title = options.columnTitle(for: .earnings, defaultOverride: "Earnings (\(currency))")
                } else {
                    title = options.columnTitle(for: col)
                }
            }
            return ExportTimesheetColumn(column: col, title: title)
        }

        let labelColIndex = activeCols.firstIndex(where: { !isSummaryValueColumn($0) }) ?? 0

        func formatDurationCell(seconds: Double) -> String {
            isPDF
                ? formatPDFDuration(seconds: seconds, format: options.timeSpanFormat)
                : formatTimeSpan(seconds: seconds, format: options.timeSpanFormat)
        }

        func formatMoneyCell(_ amount: Double) -> String {
            let rounded = BillingCalculator.roundCurrencyAmount(amount, currencyCode: currency)
            return formatCurrencyForDisplay
                ? HourhandFormatting.formatCurrency(rounded, currencyCode: currency)
                : String(format: "%.\(fractionDigits)f", rounded)
        }

        func makeSummaryRow(id: String, label: String, billableSec: Double, amount: Double, isTotal: Bool) -> ExportTimesheetRow {
            let mins = Int(round(max(0, billableSec) / 60.0))
            let cells: [String] = activeCols.enumerated().map { idx, col in
                switch col {
                case .workingTime:
                    return formatDurationCell(seconds: billableSec)
                case .hours:
                    return "\(mins / 60)"
                case .minutes:
                    return "\(mins % 60)"
                case .earnings:
                    return formatMoneyCell(amount)
                default:
                    return idx == labelColIndex ? label : ""
                }
            }
            return ExportTimesheetRow(
                id: id,
                cells: cells,
                noteLine: nil,
                summaryLabel: label,
                isGroupHeader: false,
                isSubtotal: !isTotal,
                isTotal: isTotal,
                dataRowIndex: nil
            )
        }

        var output: [ExportTimesheetRow] = []
        var currentGroupKey: String? = nil
        var currentGroupLabel: String? = nil
        var groupSec: Double = 0
        var groupAmount: Double = 0
        var dataRowCounter = 0

        for (index, r) in rows.enumerated() {
            if let grp = groupKeyAndLabel(for: r, grouping: options.grouping), grp.key != currentGroupKey {
                if let prevLabel = currentGroupLabel {
                    output.append(makeSummaryRow(
                        id: "sub-\(index)-\(prevLabel)",
                        label: "Subtotal (\(prevLabel))",
                        billableSec: groupSec,
                        amount: BillingCalculator.roundCurrencyAmount(groupAmount, currencyCode: currency),
                        isTotal: false
                    ))
                }
                currentGroupKey = grp.key
                currentGroupLabel = grp.label
                groupSec = 0
                groupAmount = 0

                if isPDF {
                    output.append(ExportTimesheetRow(
                        id: "grp-\(index)-\(grp.label)",
                        cells: Array(repeating: "", count: activeCols.count),
                        noteLine: nil,
                        summaryLabel: grp.label,
                        isGroupHeader: true,
                        isSubtotal: false,
                        isTotal: false,
                        dataRowIndex: nil
                    ))
                }
            }

            let rowBillSec = r.exactBillableSeconds
            groupSec += rowBillSec
            groupAmount += r.amount

            let mins = Int(round(max(0, rowBillSec) / 60.0))
            let cells: [String] = activeCols.map { col in
                switch col {
                case .date: return r.date
                case .start: return isPDF ? String(r.startTime.prefix(5)) : r.startTime
                case .end: return isPDF ? (r.endTime == "Running" ? "Now" : String(r.endTime.prefix(5))) : r.endTime
                case .client: return r.clientName
                case .task: return r.taskName
                case .description: return r.notes
                case .workingTime: return formatDurationCell(seconds: rowBillSec)
                case .hours: return "\(mins / 60)"
                case .minutes: return "\(mins % 60)"
                case .earnings: return formatMoneyCell(r.amount)
                }
            }

            let noteLine: String?
            if isPDF && options.includeNotes && !r.notes.isEmpty {
                let noteLabel = options.columnTitle(for: .description, defaultOverride: "Note")
                noteLine = "\(noteLabel): \(sanitizeSingleLine(r.notes))"
            } else {
                noteLine = nil
            }

            output.append(ExportTimesheetRow(
                id: "row-\(index)-\(r.id)",
                cells: cells,
                noteLine: noteLine,
                summaryLabel: nil,
                isGroupHeader: false,
                isSubtotal: false,
                isTotal: false,
                dataRowIndex: dataRowCounter
            ))
            dataRowCounter += 1
        }

        if let lastLabel = currentGroupLabel {
            output.append(makeSummaryRow(
                id: "sub-last-\(lastLabel)",
                label: "Subtotal (\(lastLabel))",
                billableSec: groupSec,
                amount: BillingCalculator.roundCurrencyAmount(groupAmount, currencyCode: currency),
                isTotal: false
            ))
        }

        let totalBillSec = exactBillableSeconds(entries: entries, clientsById: clientsById, options: options, referenceDate: referenceDate)
        let totalAmount = BillingCalculator.roundCurrencyAmount(rows.reduce(0.0) { $0 + $1.amount }, currencyCode: currency)

        if options.includeTotalRow && !rows.isEmpty {
            output.append(makeSummaryRow(
                id: "total",
                label: "Total",
                billableSec: totalBillSec,
                amount: totalAmount,
                isTotal: true
            ))
        }

        return ExportTimesheetTable(
            columns: columns,
            rows: output,
            totalBillableSeconds: totalBillSec,
            totalAmount: totalAmount
        )
    }

    /// Timesheet CSV matching the Export Live Preview 1:1.
    public static func generateTimesheetCSV(
        entries: [TimeEntry],
        clientsById: [String: Client],
        tasksById: [String: TaskItem],
        options: ExportOptions = ExportOptions(),
        referenceDate: Date = Date()
    ) -> String {
        let table = buildTimesheetTable(
            entries: entries,
            clientsById: clientsById,
            tasksById: tasksById,
            options: options,
            format: .csv,
            formatCurrencyForDisplay: false,
            referenceDate: referenceDate
        )
        var lines: [String] = [table.columns.map { csvEscape($0.title) }.joined(separator: ",")]
        for row in table.rows where !row.isGroupHeader {
            lines.append(row.cells.map(csvEscape).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - CSV

    public static func generateCSV(
        entries: [TimeEntry],
        clientsById: [String: Client],
        tasksById: [String: TaskItem],
        options: ExportOptions = ExportOptions(),
        referenceDate: Date = Date()
    ) -> String {
        let rows = buildRows(
            entries: entries,
            clientsById: clientsById,
            tasksById: tasksById,
            options: options,
            referenceDate: referenceDate
        )
        let currency = effectiveCurrency(for: options)
        let fractionDigits = HourhandFormatting.currencyFractionDigits(for: currency)
        let activeCols = options.activeColumns()

        var headers: [String] = []
        for col in activeCols {
            switch col {
            case .date:
                headers.append(options.columnTitle(for: .date))
            case .start:
                headers.append(options.columnTitle(for: .start))
            case .end:
                headers.append(options.columnTitle(for: .end))
            case .client:
                headers.append(options.columnTitle(for: .client))
            case .task:
                headers.append(options.columnTitle(for: .task))
            case .description:
                headers.append(options.columnTitle(for: .description, defaultOverride: "Notes"))
            case .workingTime:
                headers.append(contentsOf: [
                    "Raw Minutes",
                    "Billable Minutes",
                    options.columnTitle(for: .workingTime, defaultOverride: "Billable Hours")
                ])
            case .hours:
                headers.append(options.columnTitle(for: .hours))
            case .minutes:
                headers.append(options.columnTitle(for: .minutes))
            case .earnings:
                headers.append(contentsOf: [
                    "Hourly Rate",
                    options.columnTitle(for: .earnings, defaultOverride: "Amount (\(currency))")
                ])
            }
        }
        headers.append(contentsOf: ["Auto-Tracked", "Source"])

        var lines: [String] = [headers.map(csvEscape).joined(separator: ",")]
        for row in rows {
            let formattedHours: String
            switch options.timeSpanFormat {
            case .decimal:
                formattedHours = String(format: "%.4f", row.billableHours)
            case .colon, .verbose:
                formattedHours = formatTimeSpan(seconds: row.exactBillableSeconds, format: options.timeSpanFormat)
            }
            let rowTotalMins = Int(round(max(0, row.exactBillableSeconds) / 60.0))

            var cols: [String] = []
            for col in activeCols {
                switch col {
                case .date:
                    cols.append(row.date)
                case .start:
                    cols.append(row.startTime)
                case .end:
                    cols.append(row.endTime)
                case .client:
                    cols.append(row.clientName)
                case .task:
                    cols.append(row.taskName)
                case .description:
                    cols.append(row.notes)
                case .workingTime:
                    cols.append(contentsOf: [
                        String(format: "%.2f", row.rawMinutes),
                        String(format: "%.2f", row.billableMinutes),
                        formattedHours
                    ])
                case .hours:
                    cols.append("\(rowTotalMins / 60)")
                case .minutes:
                    cols.append("\(rowTotalMins % 60)")
                case .earnings:
                    cols.append(contentsOf: [
                        String(format: "%.2f", row.hourlyRate),
                        String(format: "%.\(fractionDigits)f", row.amount)
                    ])
                }
            }
            cols.append(row.isAutoTracked ? "Yes" : "No")
            cols.append(row.source)
            lines.append(cols.map(csvEscape).joined(separator: ","))
        }

        if options.includeTotalRow {
            let totalRawSec = exactRawSeconds(entries: entries, referenceDate: referenceDate)
            let totalBillSec = exactBillableSeconds(entries: entries, clientsById: clientsById, options: options, referenceDate: referenceDate)
            let totalAmount = BillingCalculator.roundCurrencyAmount(rows.reduce(0.0) { $0 + $1.amount }, currencyCode: currency)
            let formattedTotalHours: String
            switch options.timeSpanFormat {
            case .decimal:
                formattedTotalHours = String(format: "%.4f", (totalBillSec / 3600.0 * 10000).rounded() / 10000)
            case .colon, .verbose:
                formattedTotalHours = formatTimeSpan(seconds: totalBillSec, format: options.timeSpanFormat)
            }
            let totalBillMins = Int(round(max(0, totalBillSec) / 60.0))

            let labelCol = activeCols.first { col in
                switch col {
                case .workingTime, .hours, .minutes, .earnings: return false
                case .date, .start, .end, .client, .task, .description: return true
                }
            }

            var totalCols: [String] = []
            for col in activeCols {
                let isLabel = (col == labelCol)
                switch col {
                case .date, .start, .end, .client, .task, .description:
                    totalCols.append(isLabel ? "Total" : "")
                case .workingTime:
                    totalCols.append(contentsOf: [
                        String(format: "%.2f", (totalRawSec / 60.0 * 100).rounded() / 100),
                        String(format: "%.2f", (totalBillSec / 60.0 * 100).rounded() / 100),
                        formattedTotalHours
                    ])
                case .hours:
                    totalCols.append("\(totalBillMins / 60)")
                case .minutes:
                    totalCols.append("\(totalBillMins % 60)")
                case .earnings:
                    totalCols.append(contentsOf: [
                        "",
                        String(format: "%.\(fractionDigits)f", totalAmount)
                    ])
                }
            }
            totalCols.append("")
            totalCols.append("")
            lines.append(totalCols.map(csvEscape).joined(separator: ","))
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private static func csvEscape(_ field: String) -> String {
        var sanitized = field
        let trimmedLead = sanitized.drop(while: { $0 == " " })
        if let first = sanitized.first, ["=", "+", "-", "@", "\t", "\r"].contains(first) {
            sanitized = "'" + sanitized
        } else if let lead = trimmedLead.first, ["=", "+", "-", "@"].contains(lead) {
            sanitized = "'" + sanitized
        }
        if sanitized.contains(",") || sanitized.contains("\"") || sanitized.contains("\n") || sanitized.contains("\r") {
            return "\"" + sanitized.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return sanitized
    }

    // MARK: - JSON

    public static func generateJSON(
        entries: [TimeEntry],
        clientsById: [String: Client],
        tasksById: [String: TaskItem],
        options: ExportOptions = ExportOptions(),
        referenceDate: Date = Date(),
        maxEntries: Int? = nil
    ) throws -> Data {
        enum JSONValue {
            case string(String)
            case int(Int)
            case double(Double)
            case bool(Bool)
            case stringArray([String])
            case stringDict([String: String])
            case object([(String, JSONValue)])
            case objectArray([[(String, JSONValue)]])
        }

        let fragmentEncoder = JSONEncoder()
        func encodeString(_ s: String) throws -> String {
            let data = try fragmentEncoder.encode(s)
            return String(decoding: data, as: UTF8.self)
        }

        func formatValue(_ value: JSONValue, indent: Int) throws -> String {
            let pad = String(repeating: " ", count: indent)
            let innerPad = String(repeating: " ", count: indent + 2)
            switch value {
            case .string(let s):
                return try encodeString(s)
            case .int(let n):
                return "\(n)"
            case .double(let d):
                let data = try fragmentEncoder.encode(d)
                return String(decoding: data, as: UTF8.self)
            case .bool(let b):
                return b ? "true" : "false"
            case .stringArray(let arr):
                if arr.isEmpty { return "[]" }
                let items = try arr.map { "\(innerPad)\(try encodeString($0))" }
                return "[\n" + items.joined(separator: ",\n") + "\n\(pad)]"
            case .stringDict(let dict):
                if dict.isEmpty { return "{}" }
                let keys = dict.keys.sorted()
                let items = try keys.map { k in
                    "\(innerPad)\(try encodeString(k)) : \(try encodeString(dict[k] ?? ""))"
                }
                return "{\n" + items.joined(separator: ",\n") + "\n\(pad)}"
            case .object(let pairs):
                if pairs.isEmpty { return "{}" }
                let items = try pairs.map { k, v in
                    "\(innerPad)\(try encodeString(k)) : \(try formatValue(v, indent: indent + 2))"
                }
                return "{\n" + items.joined(separator: ",\n") + "\n\(pad)}"
            case .objectArray(let objects):
                if objects.isEmpty { return "[]" }
                let items = try objects.map { pairs in
                    "\(innerPad)\(try formatValue(.object(pairs), indent: indent + 2))"
                }
                return "[\n" + items.joined(separator: ",\n") + "\n\(pad)]"
            }
        }

        let rows = buildRows(
            entries: entries,
            clientsById: clientsById,
            tasksById: tasksById,
            options: options,
            referenceDate: referenceDate
        )
        let currency = effectiveCurrency(for: options)
        let totalBillSec = exactBillableSeconds(entries: entries, clientsById: clientsById, options: options, referenceDate: referenceDate)
        let totalHours = (totalBillSec / 3600.0 * 10000).rounded() / 10000
        let totalAmount = BillingCalculator.roundCurrencyAmount(rows.reduce(0.0) { $0 + $1.amount }, currencyCode: currency)
        let customTitles = options.normalizedCustomColumnTitles
        let activeCols = options.activeColumns()
        let rowsToSerialize: [ExportRow]
        if let limit = maxEntries {
            rowsToSerialize = Array(rows.prefix(max(0, limit)))
        } else {
            rowsToSerialize = rows
        }

        func deduplicateKeys(_ raw: [(String, JSONValue)]) -> [(String, JSONValue)] {
            var seen = Set<String>()
            var result: [(String, JSONValue)] = []
            result.reserveCapacity(raw.count)
            for (key, value) in raw {
                if seen.insert(key).inserted {
                    result.append((key, value))
                } else {
                    var suffix = 2
                    var candidate = "\(key)_\(suffix)"
                    while !seen.insert(candidate).inserted {
                        suffix += 1
                        candidate = "\(key)_\(suffix)"
                    }
                    result.append((candidate, value))
                }
            }
            return result
        }

        let jsonEntryObjects: [[(String, JSONValue)]] = rowsToSerialize.map { row in
            let rowTotalMins = Int(round(max(0, row.exactBillableSeconds) / 60.0))
            var pairs: [(String, JSONValue)] = [("id", .string(row.id))]
            for col in activeCols {
                switch col {
                case .date:
                    pairs.append((options.columnTitle(for: .date, defaultOverride: "date"), .string(row.date)))
                case .start:
                    pairs.append((options.columnTitle(for: .start, defaultOverride: "startTime"), .string(row.startTime)))
                case .end:
                    pairs.append((options.columnTitle(for: .end, defaultOverride: "endTime"), .string(row.endTime)))
                case .client:
                    pairs.append((options.columnTitle(for: .client, defaultOverride: "clientName"), .string(row.clientName)))
                case .task:
                    pairs.append((options.columnTitle(for: .task, defaultOverride: "taskName"), .string(row.taskName)))
                case .description:
                    pairs.append((options.columnTitle(for: .description, defaultOverride: "notes"), .string(row.notes)))
                case .workingTime:
                    pairs.append(("rawMinutes", .double(row.rawMinutes)))
                    pairs.append(("billableMinutes", .double(row.billableMinutes)))
                    pairs.append(("billableHours", .double(row.billableHours)))
                    let formattedDuration = formatTimeSpan(seconds: row.exactBillableSeconds, format: options.timeSpanFormat)
                    pairs.append((options.columnTitle(for: .workingTime, defaultOverride: "formattedDuration"), .string(formattedDuration)))
                case .hours:
                    pairs.append((options.columnTitle(for: .hours, defaultOverride: "hours"), .int(rowTotalMins / 60)))
                case .minutes:
                    pairs.append((options.columnTitle(for: .minutes, defaultOverride: "minutes"), .int(rowTotalMins % 60)))
                case .earnings:
                    pairs.append(("hourlyRate", .double(row.hourlyRate)))
                    pairs.append((options.columnTitle(for: .earnings, defaultOverride: "amount"), .double(row.amount)))
                }
            }
            pairs.append(("isAutoTracked", .bool(row.isAutoTracked)))
            pairs.append(("source", .string(row.source)))
            return deduplicateKeys(pairs)
        }

        var rootPairs: [(String, JSONValue)] = [
            ("exportedAt", .string(HourhandFormatting.formatISO(referenceDate))),
            ("title", .string(options.title)),
            ("grouping", .string(options.grouping.rawValue)),
            ("timeSpanFormat", .string(options.timeSpanFormat.rawValue))
        ]
        if options.includeRatesAndTotals {
            rootPairs.append(("currencyCode", .string(currency)))
        }
        if options.includeWorkingTime {
            rootPairs.append(("totalHours", .double(totalHours)))
            rootPairs.append(("formattedTotalDuration", .string(formatTimeSpan(seconds: totalBillSec, format: options.timeSpanFormat))))
        }
        if options.includeRatesAndTotals {
            rootPairs.append(("totalAmount", .double(totalAmount)))
        }
        rootPairs.append(("columnOrder", .stringArray(activeCols.map(\.rawValue))))
        if !customTitles.isEmpty {
            rootPairs.append(("columnTitles", .stringDict(customTitles)))
        }
        rootPairs.append(("rowCount", .int(rows.count)))
        rootPairs.append(("entries", .objectArray(jsonEntryObjects)))

        let jsonString = try formatValue(.object(rootPairs), indent: 0) + "\n"
        return Data(jsonString.utf8)
    }

    // MARK: - Plain Text Summary

    public static func generateSummary(
        entries: [TimeEntry],
        clientsById: [String: Client],
        tasksById: [String: TaskItem],
        options: ExportOptions = ExportOptions(),
        referenceDate: Date = Date()
    ) -> String {
        let rows = buildRows(
            entries: entries,
            clientsById: clientsById,
            tasksById: tasksById,
            options: options,
            referenceDate: referenceDate
        )
        let currency = effectiveCurrency(for: options)
        let totalBillSec = exactBillableSeconds(entries: entries, clientsById: clientsById, options: options, referenceDate: referenceDate)
        let totalAmount = BillingCalculator.roundCurrencyAmount(rows.reduce(0.0) { $0 + $1.amount }, currencyCode: currency)

        let cleanTitle = sanitizeSingleLine(options.title)
        var out: [String] = []
        out.append(cleanTitle)
        out.append(String(repeating: "=", count: cleanTitle.count))
        out.append("Generated: \(DateFormatter.localizedString(from: referenceDate, dateStyle: .medium, timeStyle: .short))")
        let totalDurStr = formatSummaryDuration(seconds: totalBillSec, format: options.timeSpanFormat)
        if options.includeRatesAndTotals {
            out.append("Total: \(totalDurStr)  |  \(HourhandFormatting.formatCurrency(totalAmount, currencyCode: currency))  (\(rows.count) entries)")
        } else {
            out.append("Total: \(totalDurStr)  (\(rows.count) entries)")
        }
        out.append("")

        if rows.isEmpty {
            out.append("No time entries.")
            return out.joined(separator: "\n")
        }

        func appendSummaryGroups(grouping: ExportGrouping, rowLine: (ExportRow) -> String) {
            var groups: [(key: String, label: String, rows: [ExportRow])] = []
            var keyToIndex: [String: Int] = [:]
            for r in rows {
                guard let grp = groupKeyAndLabel(for: r, grouping: grouping) else { continue }
                if let idx = keyToIndex[grp.key] {
                    groups[idx].rows.append(r)
                } else {
                    keyToIndex[grp.key] = groups.count
                    groups.append((key: grp.key, label: grp.label, rows: [r]))
                }
            }
            if grouping == .byDay {
                groups.sort { $0.key < $1.key }
            } else {
                groups.sort { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
            }
            for group in groups {
                let sec = group.rows.reduce(0.0) { $0 + $1.exactBillableSeconds }
                let amt = BillingCalculator.roundCurrencyAmount(group.rows.reduce(0.0) { $0 + $1.amount }, currencyCode: currency)
                let grpDurStr = formatSummaryDuration(seconds: sec, format: options.timeSpanFormat)
                let cleanLabel = sanitizeSingleLine(group.label)
                if options.includeRatesAndTotals {
                    out.append("## \(cleanLabel) — \(grpDurStr) (\(HourhandFormatting.formatCurrency(amt, currencyCode: currency)))")
                } else {
                    out.append("## \(cleanLabel) — \(grpDurStr)")
                }
                for r in group.rows {
                    out.append(rowLine(r))
                }
                out.append("")
            }
        }

        switch options.grouping {
        case .chronological:
            for r in rows {
                let durStr = formatCompactDuration(seconds: r.exactBillableSeconds, format: options.timeSpanFormat)
                var line = "  • \(r.date) \(r.startTime)–\(r.endTime)  [\(sanitizeSingleLine(r.clientName))] \(sanitizeSingleLine(r.taskName))  (\(durStr)"
                if options.includeRatesAndTotals {
                    line += ", \(HourhandFormatting.formatCurrency(r.amount, currencyCode: currency))"
                }
                line += ")"
                if options.includeNotes, !r.notes.isEmpty {
                    line += " — \(sanitizeSingleLine(r.notes))"
                }
                out.append(line)
            }
            out.append("")

        case .byClient:
            appendSummaryGroups(grouping: .byClient) { r in
                let durStr = formatCompactDuration(seconds: r.exactBillableSeconds, format: options.timeSpanFormat)
                var line = "  • \(r.date) \(r.startTime)–\(r.endTime)  \(sanitizeSingleLine(r.taskName))  (\(durStr)"
                if options.includeRatesAndTotals {
                    line += ", \(HourhandFormatting.formatCurrency(r.amount, currencyCode: currency))"
                }
                line += ")"
                if options.includeNotes, !r.notes.isEmpty {
                    line += " — \(sanitizeSingleLine(r.notes))"
                }
                return line
            }

        case .byTask:
            appendSummaryGroups(grouping: .byTask) { r in
                let durStr = formatCompactDuration(seconds: r.exactBillableSeconds, format: options.timeSpanFormat)
                var line = "  • \(r.date) \(r.startTime)–\(r.endTime)  [\(sanitizeSingleLine(r.clientName))]  (\(durStr)"
                if options.includeRatesAndTotals {
                    line += ", \(HourhandFormatting.formatCurrency(r.amount, currencyCode: currency))"
                }
                line += ")"
                if options.includeNotes, !r.notes.isEmpty {
                    line += " — \(sanitizeSingleLine(r.notes))"
                }
                return line
            }

        case .byDay:
            appendSummaryGroups(grouping: .byDay) { r in
                let durStr = formatCompactDuration(seconds: r.exactBillableSeconds, format: options.timeSpanFormat)
                var line = "  • \(r.startTime)–\(r.endTime)  [\(sanitizeSingleLine(r.clientName))] \(sanitizeSingleLine(r.taskName))  (\(durStr)"
                if options.includeRatesAndTotals {
                    line += ", \(HourhandFormatting.formatCurrency(r.amount, currencyCode: currency))"
                }
                line += ")"
                if options.includeNotes, !r.notes.isEmpty {
                    line += " — \(sanitizeSingleLine(r.notes))"
                }
                return line
            }
        }

        return out.joined(separator: "\n")
    }

    // MARK: - PDF Timesheet (Native CoreGraphics / AppKit)

    public static func generatePDF(
        entries: [TimeEntry],
        clientsById: [String: Client],
        tasksById: [String: TaskItem],
        options: ExportOptions = ExportOptions(),
        referenceDate: Date = Date()
    ) -> Data {
        let rows = buildRows(
            entries: entries,
            clientsById: clientsById,
            tasksById: tasksById,
            options: options,
            referenceDate: referenceDate
        )
        let currency = effectiveCurrency(for: options)

        let pageWidth: CGFloat = 612
        let pageHeight: CGFloat = 792
        let margin: CGFloat = 44
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)

        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return Data()
        }

        let totalBillSec = exactBillableSeconds(entries: entries, clientsById: clientsById, options: options, referenceDate: referenceDate)
        let totalAmount = BillingCalculator.roundCurrencyAmount(rows.reduce(0.0) { $0 + $1.amount }, currencyCode: currency)
        let totalBillMins = Int(round(max(0, totalBillSec) / 60.0))

        struct PDFColumnLayout {
            let column: ExportColumn
            let x: CGFloat
            let width: CGFloat
            let isRightAligned: Bool
        }

        let pdfActiveColumns: [ExportColumn] = options.activeColumns().filter { $0 != .description }
        let usableWidth: CGFloat = pageWidth - margin * 2
        let colGap: CGFloat = 6

        func columnWeight(for col: ExportColumn) -> CGFloat {
            switch col {
            case .date: return 64
            case .start, .end: return 42
            case .client: return 92
            case .task: return 146
            case .workingTime: return 64
            case .hours: return 38
            case .minutes: return 46
            case .earnings: return 72
            case .description: return 0
            }
        }

        func isRightAligned(_ col: ExportColumn) -> Bool {
            switch col {
            case .workingTime, .hours, .minutes, .earnings: return true
            case .date, .start, .end, .client, .task, .description: return false
            }
        }

        let totalWeight = max(1, pdfActiveColumns.reduce(CGFloat(0)) { $0 + columnWeight(for: $1) })
        let totalGaps = CGFloat(max(0, pdfActiveColumns.count - 1)) * colGap
        let allocatableWidth = max(100, usableWidth - totalGaps)

        var columnLayouts: [PDFColumnLayout] = []
        var cursorX: CGFloat = margin
        for col in pdfActiveColumns {
            let w = (columnWeight(for: col) / totalWeight) * allocatableWidth
            columnLayouts.append(PDFColumnLayout(column: col, x: cursorX, width: w, isRightAligned: isRightAligned(col)))
            cursorX += w + colGap
        }

        func truncate(_ text: String, maxWidth: CGFloat, font: NSFont) -> String {
            let clean = sanitizeSingleLine(text)
            let attrs: [NSAttributedString.Key: Any] = [.font: font]
            let fullWidth = CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(string: clean, attributes: attrs)), nil, nil, nil))
            if fullWidth <= maxWidth || clean.count <= 2 { return clean }
            var lo = 1
            var hi = clean.count - 1
            var best = "…"
            while lo <= hi {
                let mid = (lo + hi) / 2
                let candidate = String(clean.prefix(mid)) + "…"
                let w = CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(string: candidate, attributes: attrs)), nil, nil, nil))
                if w <= maxWidth {
                    best = candidate
                    lo = mid + 1
                } else {
                    hi = mid - 1
                }
            }
            return best
        }

        func drawText(_ text: String, x: CGFloat, y: CGFloat, font: NSFont, color: NSColor = .black) {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color
            ]
            let attrStr = NSAttributedString(string: sanitizeSingleLine(text), attributes: attrs)
            let line = CTLineCreateWithAttributedString(attrStr)
            ctx.saveGState()
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }

        func drawRightAlignedText(_ text: String, rightX: CGFloat, y: CGFloat, font: NSFont, color: NSColor = .black) {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color
            ]
            let attrStr = NSAttributedString(string: sanitizeSingleLine(text), attributes: attrs)
            let line = CTLineCreateWithAttributedString(attrStr)
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            ctx.saveGState()
            ctx.textPosition = CGPoint(x: rightX - width, y: y)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }

        func drawInColumn(_ text: String, layout: PDFColumnLayout, y: CGFloat, font: NSFont, color: NSColor = .black) {
            let fitted = truncate(text, maxWidth: layout.width, font: font)
            if layout.isRightAligned {
                drawRightAlignedText(fitted, rightX: layout.x + layout.width, y: y, font: font, color: color)
            } else {
                drawText(fitted, x: layout.x, y: y, font: font, color: color)
            }
        }

        func beginPage(pageNumber: Int) -> CGFloat {
            ctx.beginPDFPage(nil)
            let topY = pageHeight - margin

            let titleFont = NSFont.systemFont(ofSize: 20, weight: .bold)
            let fittedTitle = truncate(options.title, maxWidth: usableWidth, font: titleFont)
            drawText(fittedTitle, x: margin, y: topY - 18, font: titleFont, color: NSColor(calibratedWhite: 0.1, alpha: 1))
            let subtitle = "Generated \(DateFormatter.localizedString(from: referenceDate, dateStyle: .medium, timeStyle: .short))  •  Page \(pageNumber)"
            drawText(subtitle, x: margin, y: topY - 36, font: .systemFont(ofSize: 9.5, weight: .regular), color: NSColor(calibratedWhite: 0.42, alpha: 1))

            if pageNumber == 1 {
                var summaryParts: [String] = []
                if options.includeWorkingTime {
                    let totalDurStr = formatPDFDuration(seconds: totalBillSec, format: options.timeSpanFormat)
                    summaryParts.append("Total Time: \(totalDurStr)")
                }
                if options.includeRatesAndTotals {
                    summaryParts.append("Total Earned: \(HourhandFormatting.formatCurrency(totalAmount, currencyCode: currency))")
                }
                summaryParts.append("Entries: \(rows.count)")
                let summaryFont = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
                let summaryText = truncate(summaryParts.joined(separator: "    |    "), maxWidth: usableWidth - 20, font: summaryFont)
                ctx.setFillColor(CGColor(gray: 0.96, alpha: 1))
                ctx.fill(CGRect(x: margin, y: topY - 72, width: pageWidth - margin * 2, height: 26))
                drawText(summaryText, x: margin + 10, y: topY - 63, font: summaryFont, color: NSColor(calibratedWhite: 0.15, alpha: 1))
            }

            let headerY = pageNumber == 1 ? topY - 96 : topY - 62
            let headerFont = NSFont.systemFont(ofSize: 9, weight: .bold)
            for layout in columnLayouts {
                let headerTitle: String
                switch layout.column {
                case .workingTime:
                    headerTitle = options.columnTitle(for: .workingTime, defaultOverride: "Time")
                case .earnings:
                    headerTitle = options.columnTitle(for: .earnings, defaultOverride: "Amount")
                default:
                    headerTitle = options.columnTitle(for: layout.column)
                }
                drawInColumn(headerTitle, layout: layout, y: headerY, font: headerFont, color: .darkGray)
            }

            ctx.setStrokeColor(CGColor(gray: 0.82, alpha: 1))
            ctx.setLineWidth(0.75)
            ctx.move(to: CGPoint(x: margin, y: headerY - 5))
            ctx.addLine(to: CGPoint(x: pageWidth - margin, y: headerY - 5))
            ctx.strokePath()

            return headerY - 22
        }

        // Find the widest contiguous run of non-summary columns for subtotal/total labels
        func widestLabelSpan() -> (x: CGFloat, width: CGFloat)? {
            var bestRange: Range<Int>? = nil
            var bestWidth: CGFloat = 0
            var idx = 0
            while idx < columnLayouts.count {
                if !isSummaryValueColumn(columnLayouts[idx].column) {
                    let start = idx
                    while idx < columnLayouts.count && !isSummaryValueColumn(columnLayouts[idx].column) {
                        idx += 1
                    }
                    let spanStartX = columnLayouts[start].x
                    let spanEndX = columnLayouts[idx - 1].x + columnLayouts[idx - 1].width
                    let w = spanEndX - spanStartX
                    if w > bestWidth {
                        bestWidth = w
                        bestRange = start..<idx
                    }
                } else {
                    idx += 1
                }
            }
            guard let range = bestRange else { return nil }
            let startX = columnLayouts[range.lowerBound].x
            let endX = columnLayouts[range.upperBound - 1].x + columnLayouts[range.upperBound - 1].width
            return (startX, max(24, endX - startX))
        }

        let labelSpan = widestLabelSpan()

        var pageNumber = 1
        var y = beginPage(pageNumber: pageNumber)
        var currentGroupKey: String? = nil
        var currentGroupLabel: String? = nil
        var groupBillSec: Double = 0
        var groupAmount: Double = 0

        func drawGroupSubtotal(label: String, billSec: Double, amount: Double) {
            if y < margin + 22 {
                ctx.endPDFPage()
                pageNumber += 1
                y = beginPage(pageNumber: pageNumber)
            }
            ctx.setFillColor(CGColor(gray: 0.965, alpha: 1))
            ctx.fill(CGRect(x: margin, y: y - 4, width: usableWidth, height: 16))
            let subFont = NSFont.systemFont(ofSize: 8.5, weight: .semibold)
            let subMonoFont = NSFont.monospacedSystemFont(ofSize: 8.5, weight: .semibold)
            let subColor = NSColor(calibratedWhite: 0.22, alpha: 1)

            if let span = labelSpan {
                let fittedLabel = truncate("Subtotal (\(label))", maxWidth: span.width, font: subFont)
                drawText(fittedLabel, x: span.x, y: y, font: subFont, color: subColor)
            }

            let roundedAmt = BillingCalculator.roundCurrencyAmount(amount, currencyCode: currency)
            let grpMins = Int(round(max(0, billSec) / 60.0))
            for layout in columnLayouts {
                switch layout.column {
                case .workingTime:
                    drawInColumn(formatPDFDuration(seconds: billSec, format: options.timeSpanFormat), layout: layout, y: y, font: subMonoFont, color: subColor)
                case .hours:
                    drawInColumn("\(grpMins / 60)", layout: layout, y: y, font: subMonoFont, color: subColor)
                case .minutes:
                    drawInColumn("\(grpMins % 60)", layout: layout, y: y, font: subMonoFont, color: subColor)
                case .earnings:
                    drawInColumn(HourhandFormatting.formatCurrency(roundedAmt, currencyCode: currency), layout: layout, y: y, font: subMonoFont, color: subColor)
                default:
                    break
                }
            }
            y -= 18
        }

        if rows.isEmpty {
            drawText("No time entries in this period.", x: margin, y: y, font: .systemFont(ofSize: 10, weight: .regular), color: .gray)
            y -= 20
        }

        for row in rows {
            let hasNote = options.includeNotes && !row.notes.isEmpty
            let neededHeight: CGFloat = hasNote ? 38 : 24
            let rowGroup = groupKeyAndLabel(for: row, grouping: options.grouping)
            let needsGroupHeader = (rowGroup != nil && rowGroup?.key != currentGroupKey)

            if needsGroupHeader, let prevLabel = currentGroupLabel {
                drawGroupSubtotal(label: prevLabel, billSec: groupBillSec, amount: groupAmount)
                groupBillSec = 0
                groupAmount = 0
            }

            if y < margin + neededHeight + (needsGroupHeader ? 18 : 0) {
                ctx.endPDFPage()
                pageNumber += 1
                y = beginPage(pageNumber: pageNumber)
            }

            if needsGroupHeader, let grp = rowGroup {
                currentGroupKey = grp.key
                currentGroupLabel = grp.label
                groupBillSec = 0
                groupAmount = 0
                ctx.setFillColor(CGColor(gray: 0.97, alpha: 1))
                ctx.fill(CGRect(x: margin, y: y - 3, width: usableWidth, height: 15))
                let grpFont = NSFont.systemFont(ofSize: 8.5, weight: .semibold)
                let fittedGrp = truncate(grp.label, maxWidth: usableWidth - 8, font: grpFont)
                drawText(fittedGrp, x: margin + 4, y: y + 1, font: grpFont, color: NSColor(calibratedWhite: 0.28, alpha: 1))
                y -= 18
            }

            let rowBillSec = row.exactBillableSeconds
            groupBillSec += rowBillSec
            groupAmount += row.amount

            let durStr = formatPDFDuration(seconds: rowBillSec, format: options.timeSpanFormat)
            let rowTotalMins = Int(round(max(0, rowBillSec) / 60.0))

            for layout in columnLayouts {
                switch layout.column {
                case .date:
                    drawInColumn(row.date, layout: layout, y: y, font: .monospacedSystemFont(ofSize: 8.0, weight: .regular), color: .black)
                case .start:
                    let sShort = String(row.startTime.prefix(5))
                    drawInColumn(sShort, layout: layout, y: y, font: .monospacedSystemFont(ofSize: 8.0, weight: .regular), color: .black)
                case .end:
                    let eShort = row.endTime == "Running" ? "Now" : String(row.endTime.prefix(5))
                    drawInColumn(eShort, layout: layout, y: y, font: .monospacedSystemFont(ofSize: 8.0, weight: .regular), color: .black)
                case .client:
                    drawInColumn(row.clientName, layout: layout, y: y, font: .systemFont(ofSize: 9, weight: .medium), color: .black)
                case .task:
                    drawInColumn(row.taskName, layout: layout, y: y, font: .systemFont(ofSize: 9, weight: .regular), color: NSColor(calibratedWhite: 0.2, alpha: 1))
                case .workingTime:
                    drawInColumn(durStr, layout: layout, y: y, font: .monospacedSystemFont(ofSize: 8.5, weight: .regular), color: .black)
                case .hours:
                    drawInColumn("\(rowTotalMins / 60)", layout: layout, y: y, font: .monospacedSystemFont(ofSize: 8.5, weight: .regular), color: .black)
                case .minutes:
                    drawInColumn("\(rowTotalMins % 60)", layout: layout, y: y, font: .monospacedSystemFont(ofSize: 8.5, weight: .regular), color: .black)
                case .earnings:
                    drawInColumn(HourhandFormatting.formatCurrency(row.amount, currencyCode: currency), layout: layout, y: y, font: .monospacedSystemFont(ofSize: 8.5, weight: .semibold), color: .black)
                case .description:
                    break
                }
            }

            y -= 16
            if hasNote {
                let cleanNote = sanitizeSingleLine(row.notes)
                let noteLabel = options.columnTitle(for: .description, defaultOverride: "Note")
                let noteFont = NSFont.systemFont(ofSize: 8, weight: .regular)
                let fittedNote = truncate("\(noteLabel): \(cleanNote)", maxWidth: usableWidth - 12, font: noteFont)
                drawText(fittedNote, x: margin + 12, y: y + 3, font: noteFont, color: .gray)
                y -= 13
            }

            ctx.setStrokeColor(CGColor(gray: 0.93, alpha: 1))
            ctx.setLineWidth(0.5)
            ctx.move(to: CGPoint(x: margin, y: y + 10))
            ctx.addLine(to: CGPoint(x: pageWidth - margin, y: y + 10))
            ctx.strokePath()
        }

        if let lastLabel = currentGroupLabel {
            drawGroupSubtotal(label: lastLabel, billSec: groupBillSec, amount: groupAmount)
        }

        if options.includeTotalRow && !rows.isEmpty {
            if y < margin + 28 {
                ctx.endPDFPage()
                pageNumber += 1
                y = beginPage(pageNumber: pageNumber)
            }
            ctx.setStrokeColor(CGColor(gray: 0.65, alpha: 1))
            ctx.setLineWidth(1.0)
            ctx.move(to: CGPoint(x: margin, y: y + 12))
            ctx.addLine(to: CGPoint(x: pageWidth - margin, y: y + 12))
            ctx.strokePath()

            let totalLabelCol = columnLayouts.first { layout in
                switch layout.column {
                case .workingTime, .hours, .minutes, .earnings: return false
                case .date, .start, .end, .client, .task, .description: return true
                }
            }?.column

            for layout in columnLayouts {
                switch layout.column {
                case .workingTime:
                    drawInColumn(formatPDFDuration(seconds: totalBillSec, format: options.timeSpanFormat), layout: layout, y: y - 4, font: .monospacedSystemFont(ofSize: 8.5, weight: .bold), color: .black)
                case .hours:
                    drawInColumn("\(totalBillMins / 60)", layout: layout, y: y - 4, font: .monospacedSystemFont(ofSize: 8.5, weight: .bold), color: .black)
                case .minutes:
                    drawInColumn("\(totalBillMins % 60)", layout: layout, y: y - 4, font: .monospacedSystemFont(ofSize: 8.5, weight: .bold), color: .black)
                case .earnings:
                    drawInColumn(HourhandFormatting.formatCurrency(totalAmount, currencyCode: currency), layout: layout, y: y - 4, font: .monospacedSystemFont(ofSize: 8.5, weight: .bold), color: .black)
                default:
                    if layout.column == totalLabelCol {
                        drawInColumn("Total", layout: layout, y: y - 4, font: .systemFont(ofSize: 9.5, weight: .bold), color: .black)
                    }
                }
            }
        }

        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }
}
