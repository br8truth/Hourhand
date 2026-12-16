import Foundation

public enum TimerStartOutcome: Equatable, Sendable {
    case started(TimeEntry)
    case alreadyRunning(TimeEntry)
    case ignoredManualTimerActive(TimeEntry)
}

public enum TimerStopOutcome: Equatable, Sendable {
    case stopped(TimeEntry)
    case stoppedMultiple([TimeEntry])
    case noActiveTimer
    case ignoredManualTimerProtected(TimeEntry)
    case ignoredDifferentSource(TimeEntry)
}

public enum StoreError: Error, LocalizedError {
    case clientNotFound(String)
    case taskNotFound(String)
    case entryNotFound(String)
    case ruleNotFound(String)
    case invalidTimeRange
    case entryNotStopped(String)
    case entryNotFromToday(String)
    case duplicateActiveTimer(String)
    case invalidMerge(String)
    case recoveryFailed(String)

    public var errorDescription: String? {
        switch self {
        case .clientNotFound(let name): return "Client not found: \(name)"
        case .taskNotFound(let name): return "Task not found: \(name)"
        case .entryNotFound(let id): return "Time entry not found: \(id)"
        case .ruleNotFound(let id): return "Automation rule not found: \(id)"
        case .invalidTimeRange: return "End time must be after start time"
        case .entryNotStopped(let id): return "Time entry is already active: \(id)"
        case .entryNotFromToday(let id): return "Only today's ended entries can be resumed: \(id)"
        case .duplicateActiveTimer(let detail): return "An active timer is already running for \(detail)"
        case .invalidMerge(let reason): return "Cannot merge time entries: \(reason)"
        case .recoveryFailed(let reason): return "Database recovery failed: \(reason)"
        }
    }
}

public enum RecoverySource: String, Codable, Equatable, Sendable {
    case none
    case ledger
    case backup
}

public struct RecoveryReport: Equatable, Sendable {
    public let source: RecoverySource
    public let quarantinedDatabasePath: String?
    public let replayedEventCount: Int
    public let skippedLedgerLines: Int
    public let restoredFromBackupPath: String?

    public init(
        source: RecoverySource,
        quarantinedDatabasePath: String? = nil,
        replayedEventCount: Int = 0,
        skippedLedgerLines: Int = 0,
        restoredFromBackupPath: String? = nil
    ) {
        self.source = source
        self.quarantinedDatabasePath = quarantinedDatabasePath
        self.replayedEventCount = replayedEventCount
        self.skippedLedgerLines = skippedLedgerLines
        self.restoredFromBackupPath = restoredFromBackupPath
    }
}

/// Unified domain service enforcing zero-data-loss durability (SQLite WAL + F_FULLFSYNC JSONL ledger + iCloud backups)
/// and the automation Hands-off Rule.
public final class HourhandStore {
    public let database: HourhandDatabase
    public let ledger: EventLedger
    public let backupManager: BackupManager
    private let autoScheduleBackup: Bool

    public init(
        databaseURL: URL = HourhandPaths.defaultDatabaseURL,
        ledgerURL: URL = HourhandPaths.defaultLedgerURL,
        backupDirectory: URL? = nil,
        isICloudBackup: Bool? = nil,
        autoScheduleBackup: Bool = true
    ) throws {
        self.database = try HourhandDatabase(url: databaseURL)
        self.ledger = try EventLedger(url: ledgerURL)
        self.backupManager = BackupManager(
            database: database,
            ledger: ledger,
            backupDirectory: backupDirectory,
            isICloud: isICloudBackup
        )
        self.autoScheduleBackup = autoScheduleBackup
    }

    /// Opens `HourhandStore` normally if the database is healthy; if the database fails to open or
    /// fails `PRAGMA integrity_check`, automatically quarantines the corrupt database file and rebuilds
    /// it from `events.jsonl` (with corrupt-line salvage) or falls back to the latest verified backup snapshot.
    public static func openWithRecovery(
        databaseURL: URL = HourhandPaths.defaultDatabaseURL,
        ledgerURL: URL = HourhandPaths.defaultLedgerURL,
        backupDirectory: URL? = nil,
        isICloudBackup: Bool? = nil,
        autoScheduleBackup: Bool = true
    ) throws -> (store: HourhandStore, recovery: RecoveryReport) {
        do {
            let store = try HourhandStore(
                databaseURL: databaseURL,
                ledgerURL: ledgerURL,
                backupDirectory: backupDirectory,
                isICloudBackup: isICloudBackup,
                autoScheduleBackup: autoScheduleBackup
            )
            let integrity = store.database.verifyIntegrity()
            if integrity.ok {
                return (store, RecoveryReport(source: .none))
            }
        } catch {
            // Fall through to quarantine & recovery below.
        }

        let report = try recoverDatabase(
            databaseURL: databaseURL,
            ledgerURL: ledgerURL,
            backupDirectory: backupDirectory
        )
        let recoveredStore = try HourhandStore(
            databaseURL: databaseURL,
            ledgerURL: ledgerURL,
            backupDirectory: backupDirectory,
            isICloudBackup: isICloudBackup,
            autoScheduleBackup: autoScheduleBackup
        )
        let postCheck = recoveredStore.database.verifyIntegrity()
        guard postCheck.ok else {
            throw StoreError.recoveryFailed("Recovered database failed integrity check: \(postCheck.message)")
        }
        return (recoveredStore, report)
    }

    /// Quarantines any corrupt database at `databaseURL` and rebuilds it from `ledgerURL` (preferring
    /// ledger replay with corrupt-line salvage when non-empty) or falls back to the latest verified
    /// backup snapshot in `backupDirectory` (or default backup directory).
    @discardableResult
    public static func recoverDatabase(
        databaseURL: URL,
        ledgerURL: URL,
        backupDirectory: URL? = nil
    ) throws -> RecoveryReport {
        try HourhandFileSecurity.rejectSymbolicLink(at: databaseURL, context: "database recovery")

        var quarantinedPath: String?
        if FileManager.default.fileExists(atPath: databaseURL.path) {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyyMMdd-HHmmss"
            let stamp = df.string(from: Date())
            let quarantineURL = databaseURL.deletingLastPathComponent()
                .appendingPathComponent("\(databaseURL.lastPathComponent).corrupt-\(stamp)-\(UUID().uuidString.prefix(6))")
            try FileManager.default.moveItem(at: databaseURL, to: quarantineURL)
            HourhandFileSecurity.enforcePrivateFilePermissions(at: quarantineURL)
            quarantinedPath = quarantineURL.path
        }
        try? FileManager.default.removeItem(atPath: databaseURL.path + "-wal")
        try? FileManager.default.removeItem(atPath: databaseURL.path + "-shm")
        try? FileManager.default.removeItem(atPath: databaseURL.path + "-journal")

        // 1. Prefer rebuilding from EventLedger if it exists and contains valid events.
        if FileManager.default.fileExists(atPath: ledgerURL.path),
           !HourhandFileSecurity.isSymbolicLink(at: ledgerURL) {
            if let ledger = try? EventLedger(url: ledgerURL),
               let readResult = try? ledger.readEventsWithSalvage(),
               !readResult.events.isEmpty {
                let rebuilt = try ledger.rebuildDatabase(at: databaseURL, salvageCorruptLines: true)
                return RecoveryReport(
                    source: .ledger,
                    quarantinedDatabasePath: quarantinedPath,
                    replayedEventCount: rebuilt.replayedCount,
                    skippedLedgerLines: rebuilt.skippedLines.count,
                    restoredFromBackupPath: nil
                )
            }
        }

        // 2. Fallback to latest verified SQLite backup snapshot.
        let searchDirs: [URL] = {
            if let explicit = backupDirectory {
                return [explicit]
            }
            return [
                HourhandPaths.preferredBackupDirectory.url,
                HourhandPaths.appSupportDirectory.appendingPathComponent("Backups", isDirectory: true),
            ]
        }()

        for dir in searchDirs {
            if let snapshot = BackupManager.latestVerifiedSnapshot(in: dir) {
                try BackupManager.restore(snapshotURL: snapshot, to: databaseURL)
                return RecoveryReport(
                    source: .backup,
                    quarantinedDatabasePath: quarantinedPath,
                    replayedEventCount: 0,
                    skippedLedgerLines: 0,
                    restoredFromBackupPath: snapshot.path
                )
            }
        }

        throw StoreError.recoveryFailed("No valid ledger events or verified backup snapshots found to recover \(databaseURL.path)")
    }

    /// Executes a SQLite transaction while buffering all ledger events in memory.
    /// Pre-flights and exclusively locks the ledger immediately before `COMMIT;` so that
    /// (a) ledger open/lock failures roll back SQLite cleanly, (b) SQLite errors or `COMMIT;`
    /// failures never write phantom events to `events.jsonl`, and (c) committed multi-operation
    /// transactions flush all events in one atomic `write()` + `F_FULLFSYNC` batch.
    private func commitWithLedger<T>(_ body: (inout [LedgerEvent]) throws -> T) throws -> T {
        var pendingEvents: [LedgerEvent] = []
        var preparedBatch: PreparedLedgerBatch?
        do {
            let result = try database.transaction {
                let value = try body(&pendingEvents)
                if !pendingEvents.isEmpty {
                    preparedBatch = try ledger.prepareBatchHandle()
                }
                return value
            }
            if let batch = preparedBatch {
                try batch.commit(events: pendingEvents)
            }
            return result
        } catch {
            preparedBatch?.abort()
            throw error
        }
    }

    private func notifyMutation() {
        if autoScheduleBackup {
            backupManager.scheduleDebouncedBackup()
        }
    }

    // MARK: - Queries

    public func fetchConsistentSnapshot() throws -> (clients: [Client], tasks: [TaskItem], entries: [TimeEntry], rules: [AutomationRule]) {
        try database.readTransaction {
            let clients = try database.fetchClients(includeDeleted: false)
            let tasks = try database.fetchTasks(includeDeleted: false)
            let entries = try database.fetchTimeEntries(includeDeleted: false)
            let activeClientIds = Set(clients.map(\.id))
            let activeTaskIds = Set(tasks.map(\.id))
            let rules = try database.fetchAutomationRules(includeDeleted: false)
                .filter { activeClientIds.contains($0.clientId) && activeTaskIds.contains($0.taskId) }
            return (clients, tasks, entries, rules)
        }
    }

    public func fetchClients(includeArchived: Bool = true, includeDeleted: Bool = false) throws -> [Client] {
        let all = try database.fetchClients(includeDeleted: includeDeleted)
        return includeArchived ? all : all.filter { !$0.isArchived }
    }

    public func fetchTasks(clientId: String? = nil, includeArchived: Bool = true, includeDeleted: Bool = false) throws -> [TaskItem] {
        var all = try database.fetchTasks(includeDeleted: includeDeleted)
        if let clientId {
            all = all.filter { $0.clientId == clientId }
        }
        return includeArchived ? all : all.filter { !$0.isArchived }
    }

    public func fetchTimeEntries(includeDeleted: Bool = false) throws -> [TimeEntry] {
        try database.fetchTimeEntries(includeDeleted: includeDeleted)
    }

    public func fetchActiveTimers() throws -> [TimeEntry] {
        try database.fetchActiveTimeEntries()
    }

    public func fetchActiveTimer() throws -> TimeEntry? {
        try database.fetchActiveTimeEntry()
    }

    public func fetchAutomationRules(onlyEnabled: Bool = false, includeDeleted: Bool = false) throws -> [AutomationRule] {
        try database.readTransaction {
            var all = try database.fetchAutomationRules(includeDeleted: includeDeleted)
            if !includeDeleted {
                let activeClientIds = Set(try database.fetchClients(includeDeleted: false).map(\.id))
                let activeTaskIds = Set(try database.fetchTasks(includeDeleted: false).map(\.id))
                all = all.filter { activeClientIds.contains($0.clientId) && activeTaskIds.contains($0.taskId) }
            }
            return onlyEnabled ? all.filter { $0.isEnabled } : all
        }
    }

    public func findClient(named name: String) throws -> Client? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return try fetchClients(includeArchived: true).first {
            $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    public func findTask(named name: String, clientId: String) throws -> TaskItem? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return try fetchTasks(clientId: clientId, includeArchived: true).first {
            $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    // MARK: - Clients CRUD (Soft Deletes Only)

    @discardableResult
    public func saveClient(_ client: Client) throws -> Client {
        let updated: Client = try commitWithLedger { pending in
            let now = Date()
            let previousClient = try database.fetchClients(includeDeleted: true).first(where: { $0.id == client.id })
            var c = client
            c.updatedAt = now
            try database.upsertClient(c)
            pending.append(try ledger.makeEvent(type: .upsertClient, entityType: "client", entityId: c.id, entity: c))

            if let oldRounding = previousClient?.roundingMinutes, oldRounding != c.roundingMinutes {
                // Clear snapshotted per-entry rounding overrides that matched the old client default
                // so those entries cleanly inherit the new client rounding.
                let entries = try database.fetchTimeEntries(includeDeleted: false)
                for var entry in entries where entry.clientId == c.id && entry.roundingMinutesOverride == oldRounding {
                    entry.roundingMinutesOverride = nil
                    entry.updatedAt = now
                    try database.upsertTimeEntry(entry)
                    pending.append(try ledger.makeEvent(type: .upsertEntry, entityType: "time_entry", entityId: entry.id, entity: entry))
                }

                // Keep linked automation rules whose rounding matched the old client default in sync.
                let rules = try database.fetchAutomationRules(includeDeleted: false)
                for var rule in rules where rule.clientId == c.id && rule.roundingMinutes == oldRounding {
                    rule.roundingMinutes = c.roundingMinutes
                    rule.updatedAt = now
                    try database.upsertAutomationRule(rule)
                    pending.append(try ledger.makeEvent(type: .upsertRule, entityType: "automation_rule", entityId: rule.id, entity: rule))
                }
            }

            return c
        }
        notifyMutation()
        return updated
    }

    @discardableResult
    public func softDeleteClient(id: String) throws -> Client {
        let deleted: Client = try commitWithLedger { pending in
            guard var client = try database.fetchClients(includeDeleted: true).first(where: { $0.id == id }) else {
                throw StoreError.clientNotFound(id)
            }
            let now = Date()
            // Stop any active timers belonging to this client so none are left orphaned
            let activeTimers = try database.fetchActiveTimeEntries()
            for active in activeTimers where active.clientId == id {
                _ = try stopActiveEntryUnlocked(active, endTime: now, now: now, pendingEvents: &pending)
            }
            client.deletedAt = now
            client.updatedAt = now
            try database.upsertClient(client)
            pending.append(try ledger.makeEvent(type: .softDeleteClient, entityType: "client", entityId: client.id, entity: client))
            return client
        }
        notifyMutation()
        return deleted
    }

    @discardableResult
    public func restoreClient(id: String) throws -> Client {
        let restored: Client = try commitWithLedger { pending in
            guard var client = try database.fetchClients(includeDeleted: true).first(where: { $0.id == id }) else {
                throw StoreError.clientNotFound(id)
            }
            client.deletedAt = nil
            client.updatedAt = Date()
            try database.upsertClient(client)
            pending.append(try ledger.makeEvent(type: .restoreClient, entityType: "client", entityId: client.id, entity: client))
            return client
        }
        notifyMutation()
        return restored
    }

    // MARK: - Tasks CRUD (Soft Deletes Only)

    @discardableResult
    public func saveTask(_ task: TaskItem) throws -> TaskItem {
        let updated: TaskItem = try commitWithLedger { pending in
            var t = task
            t.updatedAt = Date()
            try database.upsertTask(t)
            pending.append(try ledger.makeEvent(type: .upsertTask, entityType: "task", entityId: t.id, entity: t))
            return t
        }
        notifyMutation()
        return updated
    }

    @discardableResult
    public func softDeleteTask(id: String) throws -> TaskItem {
        let deleted: TaskItem = try commitWithLedger { pending in
            guard var task = try database.fetchTasks(includeDeleted: true).first(where: { $0.id == id }) else {
                throw StoreError.taskNotFound(id)
            }
            let now = Date()
            // Stop any active timers belonging to this task so none are left orphaned
            let activeTimers = try database.fetchActiveTimeEntries()
            for active in activeTimers where active.taskId == id {
                _ = try stopActiveEntryUnlocked(active, endTime: now, now: now, pendingEvents: &pending)
            }
            task.deletedAt = now
            task.updatedAt = now
            try database.upsertTask(task)
            pending.append(try ledger.makeEvent(type: .softDeleteTask, entityType: "task", entityId: task.id, entity: task))
            return task
        }
        notifyMutation()
        return deleted
    }

    @discardableResult
    public func restoreTask(id: String) throws -> TaskItem {
        let restored: TaskItem = try commitWithLedger { pending in
            guard var task = try database.fetchTasks(includeDeleted: true).first(where: { $0.id == id }) else {
                throw StoreError.taskNotFound(id)
            }
            task.deletedAt = nil
            task.updatedAt = Date()
            try database.upsertTask(task)
            pending.append(try ledger.makeEvent(type: .restoreTask, entityType: "task", entityId: task.id, entity: task))
            return task
        }
        notifyMutation()
        return restored
    }

    // MARK: - Timer Lifecycle (Concurrent Multi-Timer + Hands-Off Rule)

    /// Starts a timer without stopping other concurrently running timers.
    /// Idempotent if an active timer with the same client, task, and source is already running.
    /// When `isAuto` and `mergeToday` are both `true`, resumes the most recent stopped auto-tracked
    /// entry for the same `source` and `clientId` from the same local calendar day in-place.
    /// If the gap since `oldEndTime` is `< continuousGapThresholdSeconds` (default 300s / 5 min),
    /// the short back-and-forth gap is included as active time (`pausedSeconds` unchanged);
    /// if the gap is `>= continuousGapThresholdSeconds`, the idle gap is added to `pausedSeconds`
    /// so zero idle time is billed.
    @discardableResult
    public func startTimer(
        clientId: String,
        taskId: String,
        isAuto: Bool = false,
        source: String? = nil,
        notes: String = "",
        roundingMinutesOverride: Int? = nil,
        mergeToday: Bool = false,
        continuousGapThresholdSeconds: TimeInterval = 300,
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> TimerStartOutcome {
        var didMutate = false
        let outcome: TimerStartOutcome = try commitWithLedger { pending in
            let activeTimers = try database.fetchActiveTimeEntries()
            let normalizedSource = isAuto ? (source ?? "Auto") : "manual"

            if isAuto {
                // If this exact auto source + client + task is already running -> idempotent no-op
                if let existing = activeTimers.first(where: {
                    $0.isAutoTracked &&
                    ($0.source ?? "").caseInsensitiveCompare(normalizedSource) == .orderedSame &&
                    $0.clientId == clientId &&
                    $0.taskId == taskId
                }) {
                    return .alreadyRunning(existing)
                }
                // If this same auto source was tracking a DIFFERENT task, stop only that source's previous auto timer
                for prev in activeTimers where prev.isAutoTracked && (prev.source ?? "").caseInsensitiveCompare(normalizedSource) == .orderedSame {
                    _ = try stopActiveEntryUnlocked(prev, endTime: now, now: now, pendingEvents: &pending)
                    didMutate = true
                }

                // Same-day session merge for auto-tracked timers (Hands-Off Rule: NEVER match or touch manual entries)
                if mergeToday && normalizedSource.caseInsensitiveCompare("manual") != .orderedSame {
                    let allEntries = try database.fetchTimeEntries(includeDeleted: false)
                    let candidates = allEntries.filter { entry in
                        entry.isAutoTracked &&
                        entry.deletedAt == nil &&
                        entry.endTime != nil &&
                        entry.clientId == clientId &&
                        (entry.source ?? "").caseInsensitiveCompare(normalizedSource) == .orderedSame &&
                        (entry.source ?? "").caseInsensitiveCompare("manual") != .orderedSame &&
                        calendar.isDate(entry.startTime, inSameDayAs: now)
                    }
                    if let latestSameDay = candidates.max(by: { lhs, rhs in
                        let lhsEnd = lhs.endTime ?? lhs.startTime
                        let rhsEnd = rhs.endTime ?? rhs.startTime
                        if lhsEnd != rhsEnd { return lhsEnd < rhsEnd }
                        return lhs.updatedAt < rhs.updatedAt
                    }) {
                        let resumed = try resumeStoppedEntryUnlocked(
                            latestSameDay,
                            now: now,
                            preserveAutoTracked: true,
                            continuousGapThresholdSeconds: continuousGapThresholdSeconds,
                            fallbackNotes: notes,
                            pendingEvents: &pending
                        )
                        didMutate = true
                        return .started(resumed)
                    }
                }
            } else {
                // Manual timer: if an active manual timer for the exact same task is already running -> idempotent no-op
                if let existing = activeTimers.first(where: {
                    !$0.isAutoTracked && $0.clientId == clientId && $0.taskId == taskId
                }) {
                    return .alreadyRunning(existing)
                }
            }

            let entry = TimeEntry(
                clientId: clientId,
                taskId: taskId,
                startTime: now,
                endTime: nil,
                pausedAt: nil,
                pausedSeconds: 0,
                hourlyRateOverride: nil,
                roundingMinutesOverride: roundingMinutesOverride,
                isAutoTracked: isAuto,
                source: normalizedSource,
                notes: notes,
                createdAt: now,
                updatedAt: now
            )
            try database.upsertTimeEntry(entry)
            pending.append(try ledger.makeEvent(type: .upsertEntry, entityType: "time_entry", entityId: entry.id, entity: entry))
            didMutate = true
            return .started(entry)
        }
        if didMutate {
            notifyMutation()
        }
        return outcome
    }

    @discardableResult
    public func stopTimer(
        id: String? = nil,
        taskId: String? = nil,
        source: String? = nil,
        stopAll: Bool = false,
        trimIdleSeconds: Int = 0,
        notes: String? = nil,
        now: Date = Date()
    ) throws -> TimerStopOutcome {
        var didMutate = false
        let outcome: TimerStopOutcome = try commitWithLedger { pending in
            let activeTimers = try database.fetchActiveTimeEntries()
            guard !activeTimers.isEmpty else {
                return .noActiveTimer
            }

            if stopAll {
                var stoppedList: [TimeEntry] = []
                for active in activeTimers {
                    let rawEnd = computeEndTime(for: active, trimIdleSeconds: trimIdleSeconds, now: now)
                    stoppedList.append(try stopActiveEntryUnlocked(active, endTime: rawEnd, notes: notes, now: now, pendingEvents: &pending))
                }
                didMutate = !stoppedList.isEmpty
                return stoppedList.count == 1 ? .stopped(stoppedList[0]) : .stoppedMultiple(stoppedList)
            }

            // HANDS-OFF RULE: Check `source` BEFORE `id` and `taskId` so an auto-tracker stop
            // can NEVER stop or trim a manual timer, even when `taskId` or `id` is also supplied.
            if let requestedSource = source {
                let matchingAuto = activeTimers.first(where: { entry in
                    guard entry.isAutoTracked,
                          (entry.source ?? "").caseInsensitiveCompare(requestedSource) == .orderedSame else {
                        return false
                    }
                    if let targetId = id, entry.id != targetId {
                        return false
                    }
                    if let targetTaskId = taskId, entry.taskId != targetTaskId {
                        return false
                    }
                    return true
                })
                if let matchingAuto {
                    let rawEnd = computeEndTime(for: matchingAuto, trimIdleSeconds: trimIdleSeconds, now: now)
                    didMutate = true
                    return .stopped(try stopActiveEntryUnlocked(matchingAuto, endTime: rawEnd, notes: notes, now: now, pendingEvents: &pending))
                }
                if let manualOnTask = taskId.flatMap({ tid in activeTimers.first(where: { !$0.isAutoTracked && $0.taskId == tid }) }) {
                    return .ignoredManualTimerProtected(manualOnTask)
                }
                if let manual = activeTimers.first(where: { !$0.isAutoTracked }) {
                    return .ignoredManualTimerProtected(manual)
                }
                if let otherAuto = activeTimers.first {
                    return .ignoredDifferentSource(otherAuto)
                }
                return .noActiveTimer
            }

            if let targetId = id {
                guard let target = activeTimers.first(where: { $0.id == targetId }) else {
                    return .noActiveTimer
                }
                let rawEnd = computeEndTime(for: target, trimIdleSeconds: trimIdleSeconds, now: now)
                didMutate = true
                return .stopped(try stopActiveEntryUnlocked(target, endTime: rawEnd, notes: notes, now: now, pendingEvents: &pending))
            }

            if let targetTaskId = taskId {
                guard let target = activeTimers.first(where: { $0.taskId == targetTaskId }) else {
                    return .noActiveTimer
                }
                let rawEnd = computeEndTime(for: target, trimIdleSeconds: trimIdleSeconds, now: now)
                didMutate = true
                return .stopped(try stopActiveEntryUnlocked(target, endTime: rawEnd, notes: notes, now: now, pendingEvents: &pending))
            }

            // Default: stop the most recently started active timer
            let target = activeTimers[0]
            let rawEnd = computeEndTime(for: target, trimIdleSeconds: trimIdleSeconds, now: now)
            didMutate = true
            return .stopped(try stopActiveEntryUnlocked(target, endTime: rawEnd, notes: notes, now: now, pendingEvents: &pending))
        }
        if didMutate {
            notifyMutation()
        }
        return outcome
    }

    private func computeEndTime(for active: TimeEntry, trimIdleSeconds: Int, now: Date) -> Date {
        if let pausedAt = active.pausedAt {
            return pausedAt
        } else if trimIdleSeconds > 0 {
            let trimmed = now.addingTimeInterval(-Double(trimIdleSeconds))
            return max(active.startTime, trimmed)
        } else {
            return now
        }
    }

    private func stopActiveEntryUnlocked(
        _ active: TimeEntry,
        endTime: Date,
        notes: String? = nil,
        now: Date,
        pendingEvents: inout [LedgerEvent]
    ) throws -> TimeEntry {
        var updated = active
        if let pausedAt = updated.pausedAt {
            updated.endTime = max(updated.startTime, min(endTime, pausedAt))
            updated.pausedAt = nil
        } else {
            updated.endTime = max(updated.startTime, endTime)
        }
        // Only apply stop-time summary notes to auto-tracked entries (Hands-Off Rule: never mutate manual entry notes)
        if updated.isAutoTracked, let rawNotes = notes {
            let trimmed = rawNotes.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                updated.notes = trimmed
            }
        }
        updated.updatedAt = now
        try database.upsertTimeEntry(updated)
        pendingEvents.append(try ledger.makeEvent(type: .upsertEntry, entityType: "time_entry", entityId: updated.id, entity: updated))
        return updated
    }

    @discardableResult
    public func pauseActiveTimer(id: String? = nil, now: Date = Date()) throws -> TimeEntry? {
        var didMutate = false
        let result: TimeEntry? = try commitWithLedger { pending in
            let activeTimers = try database.fetchActiveTimeEntries()
            let candidate: TimeEntry?
            if let id {
                candidate = activeTimers.first(where: { $0.id == id })
            } else {
                candidate = activeTimers.first(where: { $0.pausedAt == nil }) ?? activeTimers.first
            }
            guard var target = candidate else {
                return nil
            }
            guard target.pausedAt == nil else { return target }
            target.pausedAt = now
            target.updatedAt = now
            try database.upsertTimeEntry(target)
            pending.append(try ledger.makeEvent(type: .upsertEntry, entityType: "time_entry", entityId: target.id, entity: target))
            didMutate = true
            return target
        }
        if didMutate {
            notifyMutation()
        }
        return result
    }

    @discardableResult
    public func resumeActiveTimer(id: String? = nil, now: Date = Date()) throws -> TimeEntry? {
        var didMutate = false
        let result: TimeEntry? = try commitWithLedger { pending in
            let activeTimers = try database.fetchActiveTimeEntries()
            let candidate: TimeEntry?
            if let id {
                candidate = activeTimers.first(where: { $0.id == id })
            } else {
                candidate = activeTimers.first(where: { $0.pausedAt != nil })
            }
            guard var target = candidate,
                  let pausedAt = target.pausedAt else {
                return nil
            }
            let additionalPaused = max(0, now.timeIntervalSince(pausedAt))
            target.pausedSeconds += additionalPaused
            target.pausedAt = nil
            target.updatedAt = now
            try database.upsertTimeEntry(target)
            pending.append(try ledger.makeEvent(type: .upsertEntry, entityType: "time_entry", entityId: target.id, entity: target))
            didMutate = true
            return target
        }
        if didMutate {
            notifyMutation()
        }
        return result
    }

    /// Atomically toggles pause/resume on a specific active timer (or the primary active timer if `id == nil`).
    /// If a non-nil `id` is no longer active, returns `nil` without touching any other running timer.
    @discardableResult
    public func togglePauseResume(id: String? = nil, now: Date = Date()) throws -> TimeEntry? {
        var didMutate = false
        let result: TimeEntry? = try commitWithLedger { pending in
            let activeTimers = try database.fetchActiveTimeEntries()
            let candidate: TimeEntry? = id != nil
                ? activeTimers.first(where: { $0.id == id })
                : activeTimers.first
            guard var target = candidate else {
                return nil
            }
            if let pausedAt = target.pausedAt {
                target.pausedSeconds += max(0, now.timeIntervalSince(pausedAt))
                target.pausedAt = nil
            } else {
                target.pausedAt = now
            }
            target.updatedAt = now
            try database.upsertTimeEntry(target)
            pending.append(try ledger.makeEvent(type: .upsertEntry, entityType: "time_entry", entityId: target.id, entity: target))
            didMutate = true
            return target
        }
        if didMutate {
            notifyMutation()
        }
        return result
    }

    private func resumeStoppedEntryUnlocked(
        _ stoppedEntry: TimeEntry,
        now: Date,
        preserveAutoTracked: Bool,
        continuousGapThresholdSeconds: TimeInterval = 0,
        fallbackNotes: String? = nil,
        pendingEvents: inout [LedgerEvent]
    ) throws -> TimeEntry {
        guard let oldEndTime = stoppedEntry.endTime else {
            throw StoreError.entryNotStopped(stoppedEntry.id)
        }
        var entry = stoppedEntry
        if preserveAutoTracked {
            let gap = max(0, now.timeIntervalSince(oldEndTime))
            if gap >= max(0, continuousGapThresholdSeconds) {
                entry.pausedSeconds += gap
            }
        } else {
            let idleGap = Double(max(0, Int(now.timeIntervalSince(oldEndTime))))
            entry.pausedSeconds += idleGap
        }
        entry.endTime = nil
        entry.pausedAt = nil
        if !preserveAutoTracked && entry.isAutoTracked {
            entry.isAutoTracked = false
            entry.source = "manual"
        }
        if let fallbackNotes {
            let existingTrimmed = entry.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackTrimmed = fallbackNotes.trimmingCharacters(in: .whitespacesAndNewlines)
            if existingTrimmed.isEmpty && !fallbackTrimmed.isEmpty {
                entry.notes = fallbackTrimmed
            }
        }
        entry.updatedAt = now
        try database.upsertTimeEntry(entry)
        pendingEvents.append(try ledger.makeEvent(type: .upsertEntry, entityType: "time_entry", entityId: entry.id, entity: entry))
        return entry
    }

    /// Resumes a stopped time entry in-place ONLY if it was started on the same calendar day as `now`.
    /// Clears `endTime`, adds the idle gap (`now - oldEndTime`) to `pausedSeconds` so previously tracked
    /// working time is preserved without billing the idle gap, converts auto-tracked entries to manual
    /// (so automation respects the Hands-Off Rule), and rejects duplicate active manual timers on the same task.
    @discardableResult
    public func resumeStoppedEntry(id: String, now: Date = Date(), calendar: Calendar = .current) throws -> TimeEntry {
        let resumed: TimeEntry = try commitWithLedger { pending in
            guard let entry = try database.fetchTimeEntry(id: id, includeDeleted: false) else {
                throw StoreError.entryNotFound(id)
            }
            guard entry.endTime != nil else {
                throw StoreError.entryNotStopped(id)
            }
            guard calendar.isDate(entry.startTime, inSameDayAs: now) else {
                throw StoreError.entryNotFromToday(id)
            }
            let activeTimers = try database.fetchActiveTimeEntries()
            if activeTimers.contains(where: { !$0.isAutoTracked && $0.clientId == entry.clientId && $0.taskId == entry.taskId }) {
                throw StoreError.duplicateActiveTimer("client=\(entry.clientId), task=\(entry.taskId)")
            }
            return try resumeStoppedEntryUnlocked(
                entry,
                now: now,
                preserveAutoTracked: false,
                pendingEvents: &pending
            )
        }
        notifyMutation()
        return resumed
    }

    @discardableResult
    public func resumeStoppedEntry(id: UUID, now: Date = Date(), calendar: Calendar = .current) throws -> TimeEntry {
        try resumeStoppedEntry(id: id.uuidString, now: now, calendar: calendar)
    }

    // MARK: - Time Entries CRUD (Manual Add, Edit, Soft Delete, Undo)

    /// Safely updates metadata fields on an existing time entry by re-fetching the latest row inside
    /// the SQLite transaction, preserving any concurrent external changes to `endTime`, `pausedAt`,
    /// `pausedSeconds`, or `deletedAt`.
    @discardableResult
    public func updateTimeEntryMetadata(
        id: String,
        clientId: String,
        taskId: String,
        notes: String,
        hourlyRateOverride: Double?,
        roundingMinutesOverride: Int?
    ) throws -> TimeEntry {
        let updated: TimeEntry = try commitWithLedger { pending in
            guard var current = try database.fetchTimeEntry(id: id, includeDeleted: false) else {
                throw StoreError.entryNotFound(id)
            }
            current.clientId = clientId
            current.taskId = taskId
            current.notes = notes
            current.hourlyRateOverride = hourlyRateOverride
            current.roundingMinutesOverride = roundingMinutesOverride
            current.updatedAt = Date()
            try database.upsertTimeEntry(current)
            pending.append(try ledger.makeEvent(type: .upsertEntry, entityType: "time_entry", entityId: current.id, entity: current))
            return current
        }
        notifyMutation()
        return updated
    }

    @discardableResult
    public func saveTimeEntry(_ entry: TimeEntry) throws -> TimeEntry {
        if let end = entry.endTime, end < entry.startTime {
            throw StoreError.invalidTimeRange
        }
        let updated: TimeEntry = try commitWithLedger { pending in
            var e = entry
            e.updatedAt = Date()
            try database.upsertTimeEntry(e)
            pending.append(try ledger.makeEvent(type: .upsertEntry, entityType: "time_entry", entityId: e.id, entity: e))
            return e
        }
        notifyMutation()
        return updated
    }

    @discardableResult
    public func softDeleteTimeEntry(id: String) throws -> TimeEntry {
        let deleted: TimeEntry = try commitWithLedger { pending in
            guard var entry = try database.fetchTimeEntry(id: id, includeDeleted: true) else {
                throw StoreError.entryNotFound(id)
            }
            let now = Date()
            entry.deletedAt = now
            entry.updatedAt = now
            try database.upsertTimeEntry(entry)
            pending.append(try ledger.makeEvent(type: .softDeleteEntry, entityType: "time_entry", entityId: entry.id, entity: entry))
            return entry
        }
        notifyMutation()
        return deleted
    }

    @discardableResult
    public func restoreTimeEntry(id: String) throws -> TimeEntry {
        let restored: TimeEntry = try commitWithLedger { pending in
            guard var entry = try database.fetchTimeEntry(id: id, includeDeleted: true) else {
                throw StoreError.entryNotFound(id)
            }
            entry.deletedAt = nil
            entry.updatedAt = Date()
            try database.upsertTimeEntry(entry)
            pending.append(try ledger.makeEvent(type: .restoreEntry, entityType: "time_entry", entityId: entry.id, entity: entry))
            return entry
        }
        notifyMutation()
        return restored
    }

    // MARK: - Drag-Merge Time Entries (Atomic Transaction + Undo)

    /// Atomically merges `sourceId` into `targetId` inside a single SQLite transaction,
    /// combining exact active working seconds across all 9 (stopped/running/paused) state combinations,
    /// soft-deleting `source`, and flushing both `upsertEntry` and `softDeleteEntry` events to `EventLedger`.
    @discardableResult
    public func mergeTimeEntries(
        sourceId: String,
        targetId: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> (mergedTarget: TimeEntry, previousTarget: TimeEntry, deletedSource: TimeEntry) {
        let result: (mergedTarget: TimeEntry, previousTarget: TimeEntry, deletedSource: TimeEntry) = try commitWithLedger { pending in
            guard sourceId != targetId else {
                throw StoreError.invalidMerge("Cannot merge a time entry into itself")
            }
            guard let source = try database.fetchTimeEntry(id: sourceId, includeDeleted: false) else {
                throw StoreError.entryNotFound(sourceId)
            }
            guard let target = try database.fetchTimeEntry(id: targetId, includeDeleted: false) else {
                throw StoreError.entryNotFound(targetId)
            }
            guard source.id != target.id else {
                throw StoreError.invalidMerge("Cannot merge a time entry into itself")
            }
            guard source.clientId == target.clientId else {
                throw StoreError.invalidMerge("Entries must belong to the same client")
            }
            guard calendar.isDate(source.startTime, inSameDayAs: target.startTime) else {
                throw StoreError.invalidMerge("Entries must be on the same calendar day")
            }

            let sourceWork = source.rawDurationSeconds(at: now)
            let targetWork = target.rawDurationSeconds(at: now)
            let combinedWork = targetWork + sourceWork
            let minStart = min(target.startTime, source.startTime)

            let previousTarget = target
            var merged = target

            let targetIsStopped = target.endTime != nil
            let sourceIsStopped = source.endTime != nil
            let targetIsRunning = target.endTime == nil && !target.isPaused
            let sourceIsRunning = source.endTime == nil && !source.isPaused
            let targetIsPaused = target.endTime == nil && target.isPaused

            if targetIsStopped && sourceIsStopped {
                let maxEnd = max(target.endTime!, source.endTime!)
                let span = maxEnd.timeIntervalSince(minStart)
                if span >= combinedWork {
                    merged.startTime = minStart
                    merged.endTime = maxEnd
                    merged.pausedSeconds = span - combinedWork
                } else {
                    merged.startTime = minStart
                    merged.endTime = minStart.addingTimeInterval(combinedWork)
                    merged.pausedSeconds = 0
                }
                merged.pausedAt = nil
            } else if targetIsRunning || (targetIsStopped && sourceIsRunning) {
                merged.endTime = nil
                merged.pausedAt = nil
                let span = now.timeIntervalSince(minStart)
                if span >= combinedWork {
                    merged.startTime = minStart
                    merged.pausedSeconds = span - combinedWork
                } else {
                    merged.startTime = now.addingTimeInterval(-combinedWork)
                    merged.pausedSeconds = 0
                }
            } else if targetIsPaused {
                let anchor = target.pausedAt ?? now
                merged.endTime = nil
                merged.pausedAt = anchor
                let span = anchor.timeIntervalSince(minStart)
                if span >= combinedWork {
                    merged.startTime = minStart
                    merged.pausedSeconds = span - combinedWork
                } else {
                    merged.startTime = anchor.addingTimeInterval(-combinedWork)
                    merged.pausedSeconds = 0
                }
            } else {
                // Target is STOPPED and source is PAUSED
                let maxEnd = max(target.endTime!, source.pausedAt ?? now)
                let span = maxEnd.timeIntervalSince(minStart)
                if span >= combinedWork {
                    merged.startTime = minStart
                    merged.endTime = maxEnd
                    merged.pausedSeconds = span - combinedWork
                } else {
                    merged.startTime = minStart
                    merged.endTime = minStart.addingTimeInterval(combinedWork)
                    merged.pausedSeconds = 0
                }
                merged.pausedAt = nil
            }

            merged.updatedAt = now

            var deletedSource = source
            deletedSource.deletedAt = now
            deletedSource.updatedAt = now

            try database.upsertTimeEntry(merged)
            try database.upsertTimeEntry(deletedSource)
            pending.append(try ledger.makeEvent(type: .upsertEntry, entityType: "time_entry", entityId: merged.id, entity: merged))
            pending.append(try ledger.makeEvent(type: .softDeleteEntry, entityType: "time_entry", entityId: deletedSource.id, entity: deletedSource))

            return (mergedTarget: merged, previousTarget: previousTarget, deletedSource: deletedSource)
        }
        notifyMutation()
        return result
    }

    @discardableResult
    public func mergeTimeEntries(
        sourceId: UUID,
        targetId: UUID,
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> (mergedTarget: TimeEntry, previousTarget: TimeEntry, deletedSource: TimeEntry) {
        try mergeTimeEntries(
            sourceId: sourceId.uuidString,
            targetId: targetId.uuidString,
            now: now,
            calendar: calendar
        )
    }

    /// Atomically undoes a previous `mergeTimeEntries` call by restoring `previousTarget`
    /// and un-deleting `deletedSourceId` in one SQLite transaction + EventLedger batch.
    public func undoMergeTimeEntries(previousTarget: TimeEntry, deletedSourceId: String, now: Date = Date()) throws {
        try commitWithLedger { pending in
            guard var source = try database.fetchTimeEntry(id: deletedSourceId, includeDeleted: true) else {
                throw StoreError.entryNotFound(deletedSourceId)
            }
            var restoredTarget = previousTarget
            restoredTarget.deletedAt = nil
            restoredTarget.updatedAt = now

            source.deletedAt = nil
            source.updatedAt = now

            try database.upsertTimeEntry(restoredTarget)
            try database.upsertTimeEntry(source)
            pending.append(try ledger.makeEvent(type: .upsertEntry, entityType: "time_entry", entityId: restoredTarget.id, entity: restoredTarget))
            pending.append(try ledger.makeEvent(type: .restoreEntry, entityType: "time_entry", entityId: source.id, entity: source))
        }
        notifyMutation()
    }

    public func undoMergeTimeEntries(previousTarget: TimeEntry, deletedSourceId: UUID, now: Date = Date()) throws {
        try undoMergeTimeEntries(previousTarget: previousTarget, deletedSourceId: deletedSourceId.uuidString, now: now)
    }

    // MARK: - Automation Rules CRUD

    @discardableResult
    public func saveAutomationRule(_ rule: AutomationRule) throws -> AutomationRule {
        let updated: AutomationRule = try commitWithLedger { pending in
            var r = rule
            r.updatedAt = Date()
            try database.upsertAutomationRule(r)
            pending.append(try ledger.makeEvent(type: .upsertRule, entityType: "automation_rule", entityId: r.id, entity: r))
            return r
        }
        notifyMutation()
        return updated
    }

    @discardableResult
    public func softDeleteAutomationRule(id: String) throws -> AutomationRule {
        let deleted: AutomationRule = try commitWithLedger { pending in
            guard var rule = try database.fetchAutomationRules(includeDeleted: true).first(where: { $0.id == id }) else {
                throw StoreError.ruleNotFound(id)
            }
            let now = Date()
            rule.deletedAt = now
            rule.updatedAt = now
            try database.upsertAutomationRule(rule)
            pending.append(try ledger.makeEvent(type: .softDeleteRule, entityType: "automation_rule", entityId: rule.id, entity: rule))
            return rule
        }
        notifyMutation()
        return deleted
    }

    @discardableResult
    public func restoreAutomationRule(id: String) throws -> AutomationRule {
        let restored: AutomationRule = try commitWithLedger { pending in
            guard var rule = try database.fetchAutomationRules(includeDeleted: true).first(where: { $0.id == id }) else {
                throw StoreError.ruleNotFound(id)
            }
            rule.deletedAt = nil
            rule.updatedAt = Date()
            try database.upsertAutomationRule(rule)
            pending.append(try ledger.makeEvent(type: .restoreRule, entityType: "automation_rule", entityId: rule.id, entity: rule))
            return rule
        }
        notifyMutation()
        return restored
    }

    // MARK: - Idempotent Seeding

    @discardableResult
    public func ensureClient(name: String, colorHex: String, defaultHourlyRate: Double, roundingMinutes: Int) throws -> Client {
        var didCreate = false
        let client: Client = try commitWithLedger { pending in
            if let existing = try findClient(named: name) {
                return existing
            }
            let created = Client(
                name: name,
                colorHex: colorHex,
                defaultHourlyRate: defaultHourlyRate,
                roundingMinutes: roundingMinutes
            )
            try database.upsertClient(created)
            pending.append(try ledger.makeEvent(type: .upsertClient, entityType: "client", entityId: created.id, entity: created))
            didCreate = true
            return created
        }
        if didCreate {
            notifyMutation()
        }
        return client
    }

    @discardableResult
    public func ensureTask(clientId: String, name: String, hourlyRateOverride: Double? = nil) throws -> TaskItem {
        var didCreate = false
        let task: TaskItem = try commitWithLedger { pending in
            if let existing = try findTask(named: name, clientId: clientId) {
                return existing
            }
            let created = TaskItem(
                clientId: clientId,
                name: name,
                hourlyRateOverride: hourlyRateOverride
            )
            try database.upsertTask(created)
            pending.append(try ledger.makeEvent(type: .upsertTask, entityType: "task", entityId: created.id, entity: created))
            didCreate = true
            return created
        }
        if didCreate {
            notifyMutation()
        }
        return task
    }

    @discardableResult
    public func ensureAutomationRule(
        name: String,
        botPattern: String,
        worktreePattern: String = "",
        includeSpawnedWorkers: Bool = true,
        clientId: String,
        taskId: String,
        idleGraceSeconds: Int = 45,
        roundingMinutes: Int = 15,
        isEnabled: Bool = true
    ) throws -> AutomationRule {
        var didCreate = false
        let rule: AutomationRule = try commitWithLedger { pending in
            let existing = try fetchAutomationRules().first {
                $0.botPattern.caseInsensitiveCompare(botPattern) == .orderedSame &&
                $0.worktreePattern.caseInsensitiveCompare(worktreePattern) == .orderedSame &&
                $0.clientId == clientId &&
                $0.taskId == taskId
            }
            if let existing {
                return existing
            }
            let created = AutomationRule(
                name: name,
                botPattern: botPattern,
                worktreePattern: worktreePattern,
                includeSpawnedWorkers: includeSpawnedWorkers,
                clientId: clientId,
                taskId: taskId,
                idleGraceSeconds: idleGraceSeconds,
                roundingMinutes: roundingMinutes,
                isEnabled: isEnabled
            )
            try database.upsertAutomationRule(created)
            pending.append(try ledger.makeEvent(type: .upsertRule, entityType: "automation_rule", entityId: created.id, entity: created))
            didCreate = true
            return created
        }
        if didCreate {
            notifyMutation()
        }
        return rule
    }

    // MARK: - Vault & Verification

    public func vaultStatus() -> VaultStatus {
        let integrity = database.verifyIntegrity()
        let ledgerCheck = ledger.verify()
        let lastBackupStr = database.getMeta(key: "last_backup_at")
        let lastBackupAt = lastBackupStr.flatMap(HourhandFormatting.parseISO)
        let lastBackupFile = database.getMeta(key: "last_backup_file")

        return VaultStatus(
            databasePath: database.url.path,
            ledgerPath: ledger.url.path,
            backupDirectory: backupManager.backupDirectory.path,
            isICloudBackup: backupManager.isICloud,
            sqliteIntegrityOK: integrity.ok,
            sqliteIntegrityMessage: integrity.message,
            journalMode: integrity.journalMode,
            ledgerEventCount: ledgerCheck.count,
            ledgerValid: ledgerCheck.valid,
            lastBackupAt: lastBackupAt,
            lastBackupFile: lastBackupFile,
            snapshotCount: backupManager.snapshotCount()
        )
    }

    public func readWatcherStatus() -> WatcherStatus? {
        guard let data = try? Data(contentsOf: HourhandPaths.watcherStatusURL) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(WatcherStatus.self, from: data)
    }
}
