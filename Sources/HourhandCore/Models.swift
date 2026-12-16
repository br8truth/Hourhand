import Foundation

// MARK: - Core Entities

public struct Client: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var colorHex: String
    public var defaultHourlyRate: Double
    public var roundingMinutes: Int // 0 = exact, 15 = 15-min rounding
    public var isArchived: Bool
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?

    public init(
        id: String = UUID().uuidString,
        name: String,
        colorHex: String = "#6366f1",
        defaultHourlyRate: Double = 0,
        roundingMinutes: Int = 15,
        isArchived: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.defaultHourlyRate = defaultHourlyRate
        self.roundingMinutes = roundingMinutes
        self.isArchived = isArchived
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }
}

public struct TaskItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var clientId: String
    public var name: String
    public var hourlyRateOverride: Double?
    public var isArchived: Bool
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?

    public init(
        id: String = UUID().uuidString,
        clientId: String,
        name: String,
        hourlyRateOverride: Double? = nil,
        isArchived: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.clientId = clientId
        self.name = name
        self.hourlyRateOverride = hourlyRateOverride
        self.isArchived = isArchived
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }
}

public struct TimeEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var clientId: String
    public var taskId: String
    public var startTime: Date
    public var endTime: Date? // nil while active/running or paused
    public var pausedAt: Date? // non-nil when currently paused
    public var pausedSeconds: Double // total accumulated paused seconds
    public var hourlyRateOverride: Double?
    public var roundingMinutesOverride: Int? // nil = inherit client rounding
    public var isAutoTracked: Bool
    public var source: String? // e.g. "MyBot" or "manual"
    public var notes: String
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?

    public init(
        id: String = UUID().uuidString,
        clientId: String,
        taskId: String,
        startTime: Date = Date(),
        endTime: Date? = nil,
        pausedAt: Date? = nil,
        pausedSeconds: Double = 0,
        hourlyRateOverride: Double? = nil,
        roundingMinutesOverride: Int? = nil,
        isAutoTracked: Bool = false,
        source: String? = nil,
        notes: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.clientId = clientId
        self.taskId = taskId
        self.startTime = startTime
        self.endTime = endTime
        self.pausedAt = pausedAt
        self.pausedSeconds = pausedSeconds
        self.hourlyRateOverride = hourlyRateOverride
        self.roundingMinutesOverride = roundingMinutesOverride
        self.isAutoTracked = isAutoTracked
        self.source = source
        self.notes = notes
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    public var isRunning: Bool {
        endTime == nil && pausedAt == nil && deletedAt == nil
    }

    public var isPaused: Bool {
        endTime == nil && pausedAt != nil && deletedAt == nil
    }

    public var isActive: Bool {
        endTime == nil && deletedAt == nil
    }

    /// Raw elapsed duration in seconds (excluding paused time).
    public func rawDurationSeconds(at referenceDate: Date = Date()) -> Double {
        let effectiveEnd: Date
        if let end = endTime {
            effectiveEnd = end
        } else if let paused = pausedAt {
            effectiveEnd = paused
        } else {
            effectiveEnd = referenceDate
        }
        let safePaused = pausedSeconds.isFinite ? max(0, pausedSeconds) : 0
        let span = effectiveEnd.timeIntervalSince(startTime)
        guard span.isFinite else { return 0 }
        return max(0, span - safePaused)
    }
}

public struct AutomationRule: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var botPattern: String // e.g., "MyBot"
    public var worktreePattern: String // optional substring/glob pattern for worktree path/name/repo
    public var includeSpawnedWorkers: Bool
    public var clientId: String
    public var taskId: String
    public var idleGraceSeconds: Int // default 45s
    public var roundingMinutes: Int // default 15
    public var isEnabled: Bool
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?

    public init(
        id: String = UUID().uuidString,
        name: String,
        botPattern: String,
        worktreePattern: String = "",
        includeSpawnedWorkers: Bool = true,
        clientId: String,
        taskId: String,
        idleGraceSeconds: Int = 45,
        roundingMinutes: Int = 15,
        isEnabled: Bool = true,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.botPattern = botPattern
        self.worktreePattern = worktreePattern
        self.includeSpawnedWorkers = includeSpawnedWorkers
        self.clientId = clientId
        self.taskId = taskId
        self.idleGraceSeconds = idleGraceSeconds
        self.roundingMinutes = roundingMinutes
        self.isEnabled = isEnabled
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }
}

// MARK: - Calculations & Formatting

public enum BillingCalculator {
    /// Rounds raw duration up to the nearest `roundingMinutes` billing increment when > 0.
    /// If `roundingMinutes <= 0`, returns exact raw seconds.
    public static func billableSeconds(rawSeconds: Double, roundingMinutes: Int) -> Double {
        guard rawSeconds.isFinite else { return 0 }
        let clamped = max(0, rawSeconds)
        guard roundingMinutes > 0, clamped > 0 else {
            return clamped
        }
        let increment = Double(roundingMinutes) * 60.0
        let eps = 1e-9
        return ceil(max(0, clamped / increment - eps)) * increment
    }

    public static func effectiveHourlyRate(entry: TimeEntry, task: TaskItem?, client: Client?) -> Double {
        let rate: Double
        if let override = entry.hourlyRateOverride {
            rate = override
        } else if let taskOverride = task?.hourlyRateOverride {
            rate = taskOverride
        } else {
            rate = client?.defaultHourlyRate ?? 0
        }
        return rate.isFinite ? max(0, rate) : 0
    }

    public static func effectiveRoundingMinutes(entry: TimeEntry, client: Client?) -> Int {
        let raw: Int
        if let override = entry.roundingMinutesOverride {
            raw = override
        } else {
            raw = client?.roundingMinutes ?? 0
        }
        return max(0, raw)
    }

    /// Rounds a currency amount to the currency's ISO-4217 minor-unit fraction digits
    /// using half-away-from-zero (`Decimal` `.plain`) rounding so line items and totals
    /// match to the exact cent across Time Log, Analytics, Export Footer, Preview, CSV, PDF, and JSON.
    public static func roundCurrencyAmount(_ amount: Double, currencyCode: String? = nil) -> Double {
        guard amount.isFinite else { return 0 }
        let safe = max(0, amount)
        guard safe > 0 else { return 0 }
        let digits = HourhandFormatting.currencyFractionDigits(for: currencyCode)
        // Use Decimal from formatted high-precision string to eliminate binary IEEE-754 dust
        // (e.g. 1.005 * 100 = 100.49999999999999) before half-up commercial rounding.
        if let decimal = Decimal(string: String(format: "%.10f", locale: Locale(identifier: "en_US_POSIX"), safe)) {
            var input = decimal
            var rounded = Decimal()
            NSDecimalRound(&rounded, &input, digits, .plain)
            return NSDecimalNumber(decimal: rounded).doubleValue
        }
        let scale = pow(10.0, Double(digits))
        return (safe * scale).rounded() / scale
    }

    /// Computes unrounded currency amount for an entry.
    public static func unroundedAmount(
        entry: TimeEntry,
        task: TaskItem?,
        client: Client?,
        at referenceDate: Date = Date(),
        applyRounding: Bool = true,
        applyRoundingToActive: Bool = false
    ) -> Double {
        let raw = entry.rawDurationSeconds(at: referenceDate)
        let rate = effectiveHourlyRate(entry: entry, task: task, client: client)
        let shouldRound = applyRounding && (!entry.isActive || applyRoundingToActive)
        let seconds = shouldRound
            ? billableSeconds(rawSeconds: raw, roundingMinutes: effectiveRoundingMinutes(entry: entry, client: client))
            : raw
        let result = (seconds / 3600.0) * rate
        return result.isFinite ? max(0, result) : 0
    }

    /// Computes penny-exact currency-rounded amount for an entry. For currently active (live) entries,
    /// uses raw ticking seconds unless `applyRoundingToActive` is true, so the live dollar ticker ticks smoothly.
    public static func amount(
        entry: TimeEntry,
        task: TaskItem?,
        client: Client?,
        at referenceDate: Date = Date(),
        applyRounding: Bool = true,
        applyRoundingToActive: Bool = false,
        currencyCode: String? = nil
    ) -> Double {
        let rawAmount = unroundedAmount(
            entry: entry,
            task: task,
            client: client,
            at: referenceDate,
            applyRounding: applyRounding,
            applyRoundingToActive: applyRoundingToActive
        )
        return roundCurrencyAmount(rawAmount, currencyCode: currencyCode)
    }
}

public enum HourhandFormatting {
    private static let isoLock = NSLock()

    public static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    public static let fallbackISOFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let fallbackDateFormatters: [DateFormatter] = {
        ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"].map { fmt in
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = .autoupdatingCurrent
            df.dateFormat = fmt
            return df
        }
    }()

    public static func formatISO(_ date: Date) -> String {
        isoLock.lock()
        defer { isoLock.unlock() }
        return isoFormatter.string(from: date)
    }

    public static func parseISO(_ string: String) -> Date? {
        isoLock.lock()
        defer { isoLock.unlock() }
        if let d = isoFormatter.date(from: string) { return d }
        if let d = fallbackISOFormatter.date(from: string) { return d }
        for df in fallbackDateFormatters {
            if let d = df.date(from: string) { return d }
        }
        return nil
    }

    private static func safeClampedSeconds(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return 0 }
        return min(Double(Int.max / 2), max(0, seconds))
    }

    public static func formatClock(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "00:00:00" }
        let total = Int(safeClampedSeconds(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }

    public static func formatCompactClock(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "00:00" }
        let total = Int(safeClampedSeconds(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        } else {
            return String(format: "%02d:%02d", m, s)
        }
    }

    public static func formatHoursMinutes(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0 min" }
        let totalMinutes = Int(round(safeClampedSeconds(seconds) / 60.0))
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        if h > 0 && m > 0 {
            return "\(h) h \(m) min"
        } else if h > 0 {
            return "\(h) h"
        } else {
            return "\(m) min"
        }
    }

    public static func formatDecimalHours(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0.00 h" }
        return String(format: "%.2f h", max(0, seconds) / 3600.0)
    }

    private static let formatterLock = NSLock()
    private static var currencyFormatters: [String: NumberFormatter] = [:]
    private static var wholeCurrencyFormatters: [String: NumberFormatter] = [:]

    public static var activeCurrencyCode: String {
        let stored = UserDefaults.standard.string(forKey: "hourhand.currencyCode")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (stored?.isEmpty == false) ? stored! : "USD"
    }

    private static func cachedCurrencyFormatter(code: String, wholeNumbersOnly: Bool) -> NumberFormatter {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        if wholeNumbersOnly {
            if let existing = wholeCurrencyFormatters[code] { return existing }
            let formatter = NumberFormatter()
            formatter.numberStyle = .currency
            formatter.currencyCode = code
            formatter.maximumFractionDigits = 0
            formatter.minimumFractionDigits = 0
            wholeCurrencyFormatters[code] = formatter
            return formatter
        } else {
            if let existing = currencyFormatters[code] { return existing }
            let formatter = NumberFormatter()
            formatter.numberStyle = .currency
            formatter.currencyCode = code
            currencyFormatters[code] = formatter
            return formatter
        }
    }

    public static func currencyFractionDigits(for currencyCode: String? = nil) -> Int {
        let code = (currencyCode?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? activeCurrencyCode
        let formatter = cachedCurrencyFormatter(code: code.uppercased(), wholeNumbersOnly: false)
        formatterLock.lock()
        let digits = formatter.maximumFractionDigits
        formatterLock.unlock()
        return min(max(0, digits), 4)
    }

    public static func currencySymbol(for currencyCode: String? = nil) -> String {
        let code = ((currencyCode?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? activeCurrencyCode).uppercased()
        switch code {
        case "USD": return "$"
        case "EUR": return "€"
        case "GBP": return "£"
        case "CAD": return "CA$"
        case "JPY": return "¥"
        default:
            let formatter = cachedCurrencyFormatter(code: code, wholeNumbersOnly: false)
            formatterLock.lock()
            let sym = formatter.currencySymbol
            formatterLock.unlock()
            if let sym, !sym.isEmpty {
                return sym
            }
            return "\(code) "
        }
    }

    public static func formatCurrency(_ amount: Double, currencyCode: String? = nil) -> String {
        let safeAmount = amount.isFinite ? amount : 0
        let code = ((currencyCode?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? activeCurrencyCode).uppercased()
        let formatter = cachedCurrencyFormatter(code: code, wholeNumbersOnly: false)
        formatterLock.lock()
        let formatted = formatter.string(from: NSNumber(value: safeAmount))
        let digits = min(max(0, formatter.maximumFractionDigits), 4)
        formatterLock.unlock()
        return formatted ?? "\(currencySymbol(for: code))\(String(format: "%.\(digits)f", safeAmount))"
    }

    public static func formatWholeCurrency(_ amount: Double, currencyCode: String? = nil) -> String {
        let safeAmount = amount.isFinite ? amount : 0
        let code = ((currencyCode?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? activeCurrencyCode).uppercased()
        let formatter = cachedCurrencyFormatter(code: code, wholeNumbersOnly: true)
        formatterLock.lock()
        let formatted = formatter.string(from: NSNumber(value: safeAmount.rounded()))
        formatterLock.unlock()
        if let formatted {
            return formatted
        }
        let clamped = min(Double(Int.max / 2), max(Double(Int.min / 2), safeAmount.rounded()))
        return "\(currencySymbol(for: code))\(Int(clamped))"
    }

    public static func formatRate(_ rate: Double, currencyCode: String? = nil) -> String {
        let safeRate = rate.isFinite ? max(0, rate) : 0
        let code = ((currencyCode?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? activeCurrencyCode).uppercased()
        let isWhole = safeRate.truncatingRemainder(dividingBy: 1) == 0
        let formatter = cachedCurrencyFormatter(code: code, wholeNumbersOnly: isWhole)
        formatterLock.lock()
        let formatted = formatter.string(from: NSNumber(value: safeRate))
        let digits = min(max(0, formatter.maximumFractionDigits), 4)
        formatterLock.unlock()
        if let formatted {
            return "\(formatted)/hr"
        }
        let sym = currencySymbol(for: code)
        if isWhole {
            let clamped = min(Double(Int.max / 2), safeRate)
            return "\(sym)\(Int(clamped))/hr"
        }
        return "\(sym)\(String(format: "%.\(digits)f", safeRate))/hr"
    }

    public static func formatShortRate(_ rate: Double, currencyCode: String? = nil) -> String {
        let safeRate = rate.isFinite ? max(0, rate) : 0
        let code = ((currencyCode?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? activeCurrencyCode).uppercased()
        let isWhole = safeRate.truncatingRemainder(dividingBy: 1) == 0
        let formatter = cachedCurrencyFormatter(code: code, wholeNumbersOnly: isWhole)
        formatterLock.lock()
        let formatted = formatter.string(from: NSNumber(value: safeRate))
        let digits = min(max(0, formatter.maximumFractionDigits), 4)
        formatterLock.unlock()
        if let formatted {
            return formatted
        }
        let sym = currencySymbol(for: code)
        if isWhole {
            let clamped = min(Double(Int.max / 2), safeRate)
            return "\(sym)\(Int(clamped))"
        }
        return "\(sym)\(String(format: "%.\(digits)f", safeRate))"
    }

    /// Parses a user-entered hourly rate string, supporting both US (`1,250.50`, `$150.50`)
    /// and European (`1.250,50`, `€150,50`, `150,5`) decimal/thousands conventions.
    /// Returns `nil` for empty, negative, non-finite, or malformed inputs.
    public static func parseRate(_ input: String) -> Double? {
        var cleaned = input
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        // Reject explicit negative signs immediately
        if cleaned.contains("-") { return nil }

        // Strip common multi-char and single-char currency prefixes/suffixes
        let tokensToStrip = [
            "CA$", "US$", "AU$", "NZ$", "HK$", "S$", "A$",
            "USD", "EUR", "GBP", "CAD", "AUD", "JPY", "CHF", "SEK", "NOK", "DKK", "KWD", "INR",
            "$", "€", "£", "¥", "₹", "/hr", "/h"
        ]
        for token in tokensToStrip {
            cleaned = cleaned.replacingOccurrences(of: token, with: "", options: [.caseInsensitive])
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip internal grouping spaces (e.g. French "1 250,50")
        cleaned = cleaned.replacingOccurrences(of: " ", with: "")
        guard !cleaned.isEmpty else { return nil }

        // Only digits, ',', and '.' are valid from here
        guard cleaned.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "," || $0 == "." }) else {
            return nil
        }

        let commaCount = cleaned.filter { $0 == "," }.count
        let dotCount = cleaned.filter { $0 == "." }.count

        let normalized: String
        if commaCount > 0 && dotCount > 0 {
            guard let lastComma = cleaned.lastIndex(of: ","),
                  let lastDot = cleaned.lastIndex(of: ".") else { return nil }
            if lastComma > lastDot {
                // European: dots are thousands separators, single trailing comma is decimal
                guard commaCount == 1 else { return nil }
                let parts = cleaned.split(separator: ",", omittingEmptySubsequences: false)
                guard parts.count == 2, !parts[1].isEmpty else { return nil }
                normalized = parts[0].replacingOccurrences(of: ".", with: "") + "." + parts[1]
            } else {
                // US: commas are thousands separators, single trailing dot is decimal
                guard dotCount == 1 else { return nil }
                let parts = cleaned.split(separator: ".", omittingEmptySubsequences: false)
                guard parts.count == 2, !parts[1].isEmpty else { return nil }
                normalized = parts[0].replacingOccurrences(of: ",", with: "") + "." + parts[1]
            }
        } else if commaCount > 0 {
            if commaCount == 1 {
                let parts = cleaned.split(separator: ",", omittingEmptySubsequences: false)
                guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
                let intPart = parts[0]
                let fracPart = parts[1]
                // 3 digits after comma with 1..3 non-zero-leading digits before comma (e.g. "1,500", "12,000")
                // is thousands grouping; 1, 2, or 4+ digits after comma (e.g. "150,50", "99,5", "0,50") is decimal.
                if fracPart.count == 3 && intPart.count <= 3 && intPart != "0" {
                    normalized = String(intPart) + String(fracPart)
                } else {
                    normalized = String(intPart) + "." + String(fracPart)
                }
            } else {
                // Multiple commas -> thousands separators (each trailing group must be 3 digits)
                let parts = cleaned.split(separator: ",", omittingEmptySubsequences: false)
                guard let first = parts.first, !first.isEmpty, first.count <= 3,
                      parts.dropFirst().allSatisfy({ $0.count == 3 }) else {
                    return nil
                }
                normalized = cleaned.replacingOccurrences(of: ",", with: "")
            }
        } else if dotCount > 1 {
            // Multiple dots -> European thousands separators (e.g. "1.000.000")
            let parts = cleaned.split(separator: ".", omittingEmptySubsequences: false)
            guard let first = parts.first, !first.isEmpty, first.count <= 3,
                  parts.dropFirst().allSatisfy({ $0.count == 3 }) else {
                return nil
            }
            normalized = cleaned.replacingOccurrences(of: ".", with: "")
        } else {
            normalized = cleaned
        }

        guard let value = Double(normalized), value.isFinite, value >= 0 else {
            return nil
        }
        return value
    }
}

// MARK: - Vault & Watcher Status

public struct VaultStatus: Codable, Equatable, Sendable {
    public var databasePath: String
    public var ledgerPath: String
    public var backupDirectory: String
    public var isICloudBackup: Bool
    public var sqliteIntegrityOK: Bool
    public var sqliteIntegrityMessage: String
    public var journalMode: String
    public var ledgerEventCount: Int
    public var ledgerValid: Bool
    public var lastBackupAt: Date?
    public var lastBackupFile: String?
    public var snapshotCount: Int

    public init(
        databasePath: String,
        ledgerPath: String,
        backupDirectory: String,
        isICloudBackup: Bool,
        sqliteIntegrityOK: Bool,
        sqliteIntegrityMessage: String,
        journalMode: String,
        ledgerEventCount: Int,
        ledgerValid: Bool,
        lastBackupAt: Date?,
        lastBackupFile: String?,
        snapshotCount: Int
    ) {
        self.databasePath = databasePath
        self.ledgerPath = ledgerPath
        self.backupDirectory = backupDirectory
        self.isICloudBackup = isICloudBackup
        self.sqliteIntegrityOK = sqliteIntegrityOK
        self.sqliteIntegrityMessage = sqliteIntegrityMessage
        self.journalMode = journalMode
        self.ledgerEventCount = ledgerEventCount
        self.ledgerValid = ledgerValid
        self.lastBackupAt = lastBackupAt
        self.lastBackupFile = lastBackupFile
        self.snapshotCount = snapshotCount
    }
}

public struct WatcherEvent: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var timestamp: Date
    public var ruleName: String
    public var botName: String
    public var action: String // "started", "stopped", "skipped_manual", "idle_waiting"
    public var detail: String

    public init(id: String = UUID().uuidString, timestamp: Date = Date(), ruleName: String, botName: String, action: String, detail: String) {
        self.id = id
        self.timestamp = timestamp
        self.ruleName = ruleName
        self.botName = botName
        self.action = action
        self.detail = detail
    }
}

public struct WatcherStatus: Codable, Equatable, Sendable {
    public var lastPollAt: Date
    public var pollIntervalSeconds: Int
    public var activeWorktrees: [String]
    public var recentEvents: [WatcherEvent]
    public var pid: Int?
    public var error: String?

    public init(lastPollAt: Date, pollIntervalSeconds: Int = 15, activeWorktrees: [String] = [], recentEvents: [WatcherEvent] = [], pid: Int? = nil, error: String? = nil) {
        self.lastPollAt = lastPollAt
        self.pollIntervalSeconds = pollIntervalSeconds
        self.activeWorktrees = activeWorktrees
        self.recentEvents = recentEvents
        self.pid = pid
        self.error = error
    }

    public var isHealthy: Bool {
        Date().timeIntervalSince(lastPollAt) < Double(max(pollIntervalSeconds * 4, 90))
    }
}

// MARK: - App Paths

public enum HourhandPaths {
    public static var customDataDirectory: URL? {
        guard let raw = ProcessInfo.processInfo.environment["HOURHAND_DATA_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true)
    }

    public static var appSupportDirectory: URL {
        if let custom = customDataDirectory {
            return custom
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Hourhand", isDirectory: true)
    }

    public static var defaultDatabaseURL: URL {
        appSupportDirectory.appendingPathComponent("hourhand.sqlite3")
    }

    public static var defaultLedgerURL: URL {
        appSupportDirectory.appendingPathComponent("events.jsonl")
    }

    public static var watcherStatusURL: URL {
        appSupportDirectory.appendingPathComponent("watcher-status.json")
    }

    public static var iCloudDriveRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    public static var preferredBackupDirectory: (url: URL, isICloud: Bool) {
        if customDataDirectory != nil {
            return (appSupportDirectory.appendingPathComponent("Backups", isDirectory: true), false)
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: iCloudDriveRoot.path, isDirectory: &isDir), isDir.boolValue {
            return (iCloudDriveRoot.appendingPathComponent("HourhandBackups", isDirectory: true), true)
        }
        return (appSupportDirectory.appendingPathComponent("Backups", isDirectory: true), false)
    }
}

// MARK: - Date Range Presets

public enum DateRangePreset: String, CaseIterable, Identifiable, Sendable {
    case today = "Today"
    case thisWeek = "This Week"
    case lastWeek = "Last Week"
    case thisMonth = "This Month"
    case last30Days = "Last 30 Days"
    case custom = "Custom"

    public var id: String { rawValue }

    public func dateInterval(reference: Date = Date(), calendar: Calendar = .current) -> (start: Date, end: Date) {
        let startOfToday = calendar.startOfDay(for: reference)
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? reference

        switch self {
        case .today:
            return (startOfToday, endOfToday)
        case .thisWeek:
            let interval = calendar.dateInterval(of: .weekOfYear, for: reference)
            let startOfWeek = interval?.start ?? startOfToday
            let endOfWeek = interval?.end ?? calendar.date(byAdding: .day, value: 7, to: startOfWeek) ?? endOfToday
            return (startOfWeek, endOfWeek)
        case .lastWeek:
            let startOfThisWeek = calendar.dateInterval(of: .weekOfYear, for: reference)?.start ?? startOfToday
            let startOfLastWeek = calendar.date(byAdding: .day, value: -7, to: startOfThisWeek) ?? startOfToday
            return (startOfLastWeek, startOfThisWeek)
        case .thisMonth:
            let comps = calendar.dateComponents([.year, .month], from: reference)
            let startOfMonth = calendar.date(from: comps) ?? startOfToday
            let endOfMonth = calendar.date(byAdding: .month, value: 1, to: startOfMonth) ?? endOfToday
            return (startOfMonth, endOfMonth)
        case .last30Days:
            let start = calendar.date(byAdding: .day, value: -29, to: startOfToday) ?? startOfToday
            return (start, endOfToday)
        case .custom:
            let start = calendar.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday
            return (start, endOfToday)
        }
    }
}
