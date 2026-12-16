import Foundation
import Darwin

@_silgen_name("flock")
private func bsdBackupFlock(_ fd: Int32, _ operation: Int32) -> Int32

public struct BackupResult: Codable, Equatable, Sendable {
    public var timestamp: Date
    public var directory: String
    public var isICloud: Bool
    public var sqliteSnapshotPath: String
    public var csvPath: String
    public var ledgerCopyPath: String
}

/// Manages debounced (~10s), on-demand, and daily automatic backups of Hourhand's SQLite DB,
/// plain-text CSV export, and append-only `events.jsonl` ledger into iCloud Drive (or local fallback).
public final class BackupManager {
    private let database: HourhandDatabase
    private let ledger: EventLedger
    private let explicitBackupDirectory: URL?
    private let explicitIsICloud: Bool?
    private let localFallbackDirectory: URL
    private let debounceSeconds: TimeInterval
    private let maxSnapshots: Int

    private let stateLock = NSLock()
    private var _backupDirectory: URL
    private var _isICloud: Bool

    public var backupDirectory: URL {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _backupDirectory
    }

    public var isICloud: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isICloud
    }

    private let queue = DispatchQueue(label: "com.hourhand.app.backup", qos: .utility)
    private var pendingWorkItem: DispatchWorkItem?
    private var dailyTimer: DispatchSourceTimer?

    public init(
        database: HourhandDatabase,
        ledger: EventLedger,
        backupDirectory: URL? = nil,
        isICloud: Bool? = nil,
        localFallbackDirectory: URL? = nil,
        debounceSeconds: TimeInterval = 10.0,
        maxSnapshots: Int = 14
    ) {
        self.database = database
        self.ledger = ledger
        self.explicitBackupDirectory = backupDirectory
        self.explicitIsICloud = isICloud
        self.localFallbackDirectory = localFallbackDirectory
            ?? HourhandPaths.appSupportDirectory.appendingPathComponent("Backups", isDirectory: true)

        if let dir = backupDirectory {
            self._backupDirectory = dir
            self._isICloud = isICloud ?? false
        } else {
            let resolved = Self.resolveDefaultBackupTarget(localFallback: self.localFallbackDirectory)
            self._backupDirectory = resolved.url
            self._isICloud = resolved.isICloud
        }
        self.debounceSeconds = debounceSeconds
        self.maxSnapshots = max(1, maxSnapshots)
    }

    deinit {
        pendingWorkItem?.cancel()
        dailyTimer?.cancel()
    }

    private static func resolveDefaultBackupTarget(localFallback: URL) -> (url: URL, isICloud: Bool) {
        if HourhandPaths.customDataDirectory != nil {
            return (localFallback, false)
        }
        var isDir: ObjCBool = false
        let root = HourhandPaths.iCloudDriveRoot
        let hasUbiquityToken = FileManager.default.ubiquityIdentityToken != nil
        if hasUbiquityToken,
           FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir),
           isDir.boolValue,
           FileManager.default.isWritableFile(atPath: root.path) {
            return (root.appendingPathComponent("HourhandBackups", isDirectory: true), true)
        }
        return (localFallback, false)
    }

    private func setActiveTarget(directory: URL, isICloud: Bool) {
        stateLock.lock()
        _backupDirectory = directory
        _isICloud = isICloud
        stateLock.unlock()
    }

    /// Schedules a debounced backup (~10 seconds after the last mutation).
    public func scheduleDebouncedBackup() {
        queue.async { [weak self] in
            guard let self else { return }
            self.pendingWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingWorkItem = nil
                do {
                    _ = try self.performBackupNowLocked()
                } catch {
                    fputs("[Hourhand.BackupManager] Debounced backup failed: \(error.localizedDescription)\n", stderr)
                }
            }
            self.pendingWorkItem = item
            self.queue.asyncAfter(deadline: .now() + self.debounceSeconds, execute: item)
        }
    }

    /// Synchronously flushes any pending debounced backup (e.g., on app termination).
    /// Returns `nil` if no debounced backup was pending.
    @discardableResult
    public func flushPendingBackupIfNeeded() throws -> BackupResult? {
        try queue.sync {
            guard let pending = self.pendingWorkItem else {
                return nil
            }
            pending.cancel()
            self.pendingWorkItem = nil
            return try self.performBackupNowLocked()
        }
    }

    /// Starts a wall-clock timer that ensures at least one backup runs every 24 hours,
    /// unaffected by Mac sleep drift.
    public func startDailySchedule() {
        queue.async { [weak self] in
            guard let self, self.dailyTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(wallDeadline: .now() + 3600, repeating: 86400)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                do {
                    _ = try self.performBackupNowLocked()
                } catch {
                    fputs("[Hourhand.BackupManager] Daily backup failed: \(error.localizedDescription)\n", stderr)
                }
            }
            timer.resume()
            self.dailyTimer = timer
        }
    }

    /// Performs an immediate, serialized, cross-process locked, atomic backup of SQLite (`sqlite3_backup`),
    /// CSV export, and `events.jsonl`.
    @discardableResult
    public func performBackupNow() throws -> BackupResult {
        try queue.sync {
            try performBackupNowLocked()
        }
    }

    private func withCrossProcessBackupLock<T>(_ body: () throws -> T) throws -> T {
        let lockDir = database.url.deletingLastPathComponent()
        try HourhandFileSecurity.ensurePrivateDirectory(at: lockDir)
        let lockURL = lockDir.appendingPathComponent(".backup.lock")
        try HourhandFileSecurity.rejectSymbolicLink(at: lockURL, context: "backup lock")

        let fd = open(lockURL.path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else {
            throw NSError(domain: "Hourhand.BackupManager", code: Int(errno), userInfo: [
                NSLocalizedDescriptionKey: "Failed to open backup lock at \(lockURL.path): \(String(cString: strerror(errno)))"
            ])
        }
        _ = fchmod(fd, 0o600)
        defer { close(fd) }

        while bsdBackupFlock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw NSError(domain: "Hourhand.BackupManager", code: Int(errno), userInfo: [
                NSLocalizedDescriptionKey: "Failed to acquire backup lock: \(String(cString: strerror(errno)))"
            ])
        }
        defer { _ = bsdBackupFlock(fd, LOCK_UN) }

        return try body()
    }

    private func performBackupNowLocked() throws -> BackupResult {
        try withCrossProcessBackupLock {
            let target: (url: URL, isICloud: Bool)
            if let explicit = explicitBackupDirectory {
                target = (explicit, explicitIsICloud ?? false)
            } else {
                target = Self.resolveDefaultBackupTarget(localFallback: localFallbackDirectory)
            }

            if target.isICloud {
                do {
                    setActiveTarget(directory: target.url, isICloud: true)
                    return try executeBackup(to: target.url, isICloud: true)
                } catch {
                    // Runtime fallback to local backup directory when iCloud Drive is unavailable or unwritable.
                    fputs("[Hourhand.BackupManager] iCloud backup failed (\(error.localizedDescription)); falling back to local backups at \(localFallbackDirectory.path)\n", stderr)
                    setActiveTarget(directory: localFallbackDirectory, isICloud: false)
                    return try executeBackup(to: localFallbackDirectory, isICloud: false)
                }
            } else {
                setActiveTarget(directory: target.url, isICloud: false)
                return try executeBackup(to: target.url, isICloud: false)
            }
        }
    }

    private func executeBackup(to targetDir: URL, isICloud: Bool) throws -> BackupResult {
        try HourhandFileSecurity.ensurePrivateDirectory(at: targetDir)

        let now = Date()
        let stampDF = DateFormatter()
        stampDF.locale = Locale(identifier: "en_US_POSIX")
        stampDF.dateFormat = "yyyy-MM-dd-HHmmss"
        let stamp = stampDF.string(from: now)

        // 1. Atomic verified SQLite backup (staged locally off-lock, then atomically placed into targetDir)
        let snapshotURL = targetDir.appendingPathComponent("hourhand-\(stamp).sqlite3")
        let latestDBURL = targetDir.appendingPathComponent("hourhand-latest.sqlite3")
        try database.backup(to: snapshotURL)
        try atomicCopy(from: snapshotURL, to: latestDBURL)
        try? FileManager.default.removeItem(atPath: latestDBURL.path + "-wal")
        try? FileManager.default.removeItem(atPath: latestDBURL.path + "-shm")
        try? FileManager.default.removeItem(atPath: latestDBURL.path + "-journal")

        // 2. Point-in-time consistent CSV export via a single read transaction
        // Include soft-deleted clients/tasks in lookup maps so historical entries retain names, rates, and rounding.
        let (clients, tasks, entries): ([Client], [TaskItem], [TimeEntry]) = try database.readTransaction {
            let c = try database.fetchClients(includeDeleted: true)
            let t = try database.fetchTasks(includeDeleted: true)
            let e = try database.fetchTimeEntries(includeDeleted: false)
            return (c, t, e)
        }
        let clientsById = Dictionary(uniqueKeysWithValues: clients.map { ($0.id, $0) })
        let tasksById = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })

        let csv = ReportExporter.generateCSV(
            entries: entries,
            clientsById: clientsById,
            tasksById: tasksById,
            options: ExportOptions(includeRatesAndTotals: true, includeNotes: true, applyRounding: true, grouping: .byDay),
            referenceDate: now
        )
        let latestCSVURL = targetDir.appendingPathComponent("hourhand-entries-latest.csv")
        let datedCSVURL = targetDir.appendingPathComponent("hourhand-entries-\(stamp).csv")
        try atomicWrite(data: Data(csv.utf8), to: latestCSVURL)
        try atomicWrite(data: Data(csv.utf8), to: datedCSVURL)

        // 3. Synchronized copy of append-only events.jsonl under EventLedger's shared flock (propagate errors)
        let ledgerCopyURL = targetDir.appendingPathComponent("events-latest.jsonl")
        let ledgerData = try ledger.readRawData()
        try atomicWrite(data: ledgerData, to: ledgerCopyURL)

        // 4. Smart snapshot retention (preserves multi-day daily history + recent intraday snapshots)
        pruneOldFiles(prefix: "hourhand-2", dayPrefix: "hourhand-", ext: "sqlite3", in: targetDir)
        pruneOldFiles(prefix: "hourhand-entries-2", dayPrefix: "hourhand-entries-", ext: "csv", in: targetDir)
        cleanupOrphanedFiles(in: targetDir)

        // 5. Record backup metadata in SQLite meta table
        try database.setMeta(key: "last_backup_at", value: HourhandFormatting.formatISO(now))
        try database.setMeta(key: "last_backup_file", value: snapshotURL.lastPathComponent)

        return BackupResult(
            timestamp: now,
            directory: targetDir.path,
            isICloud: isICloud,
            sqliteSnapshotPath: snapshotURL.path,
            csvPath: latestCSVURL.path,
            ledgerCopyPath: ledgerCopyURL.path
        )
    }

    public func snapshotCount() -> Int {
        guard let contents = try? FileManager.default.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: nil) else {
            return 0
        }
        return contents.filter { $0.lastPathComponent.hasPrefix("hourhand-2") && $0.pathExtension == "sqlite3" }.count
    }

    /// Returns the newest verified SQLite backup snapshot in `directory` (checking `hourhand-latest.sqlite3`
    /// first, then timestamped snapshots newest-first).
    public static func latestVerifiedSnapshot(in directory: URL) -> URL? {
        guard let contents = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return nil
        }
        var candidates: [URL] = []
        let latest = directory.appendingPathComponent("hourhand-latest.sqlite3")
        if FileManager.default.fileExists(atPath: latest.path) {
            candidates.append(latest)
        }
        let dated = contents
            .filter { $0.lastPathComponent.hasPrefix("hourhand-2") && $0.pathExtension == "sqlite3" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        candidates.append(contentsOf: dated)

        for candidate in candidates {
            guard !HourhandFileSecurity.isSymbolicLink(at: candidate) else { continue }
            let check = HourhandDatabase.verifySnapshot(at: candidate)
            if check.ok && check.schemaVersion == "1" {
                return candidate
            }
        }
        return nil
    }

    /// Restores a verified SQLite backup snapshot into `databaseURL` via local staging,
    /// validating integrity and schema version before atomically replacing the live database
    /// and removing stale WAL/SHM/journal sidecars.
    public static func restore(snapshotURL: URL, to databaseURL: URL) throws {
        try HourhandFileSecurity.rejectSymbolicLink(at: snapshotURL, context: "backup restore source")
        try HourhandFileSecurity.rejectSymbolicLink(at: databaseURL, context: "backup restore destination")

        guard FileManager.default.fileExists(atPath: snapshotURL.path) else {
            throw DatabaseError.backupFailed("Backup snapshot not found: \(snapshotURL.path)")
        }

        let stagingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(".tmp-hourhand-restore-\(UUID().uuidString).sqlite3")
        defer { try? FileManager.default.removeItem(at: stagingURL) }

        try FileManager.default.copyItem(at: snapshotURL, to: stagingURL)
        HourhandFileSecurity.enforcePrivateFilePermissions(at: stagingURL)

        let verification = HourhandDatabase.verifySnapshot(at: stagingURL)
        guard verification.ok else {
            throw DatabaseError.backupFailed("Snapshot failed integrity check: \(verification.message)")
        }
        guard verification.schemaVersion == "1" else {
            throw DatabaseError.backupFailed("Snapshot has unsupported schema_version: \(verification.schemaVersion ?? "missing")")
        }

        let destDir = databaseURL.deletingLastPathComponent()
        try HourhandFileSecurity.ensurePrivateDirectory(at: destDir)

        let localStageURL = destDir.appendingPathComponent(".tmp-hourhand-restore-\(UUID().uuidString).sqlite3")
        defer { try? FileManager.default.removeItem(at: localStageURL) }
        try FileManager.default.copyItem(at: stagingURL, to: localStageURL)
        HourhandFileSecurity.enforcePrivateFilePermissions(at: localStageURL)

        try? FileManager.default.removeItem(atPath: databaseURL.path + "-wal")
        try? FileManager.default.removeItem(atPath: databaseURL.path + "-shm")
        try? FileManager.default.removeItem(atPath: databaseURL.path + "-journal")

        if FileManager.default.fileExists(atPath: databaseURL.path) {
            _ = try FileManager.default.replaceItemAt(databaseURL, withItemAt: localStageURL)
        } else {
            try FileManager.default.moveItem(at: localStageURL, to: databaseURL)
        }
        HourhandFileSecurity.enforcePrivateSQLitePermissions(at: databaseURL)
    }

    private func atomicWrite(data: Data, to destination: URL) throws {
        try HourhandFileSecurity.rejectSymbolicLink(at: destination, context: "backup write")
        let tempURL = destination.deletingLastPathComponent().appendingPathComponent(".tmp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try data.write(to: tempURL, options: [.atomic])
        HourhandFileSecurity.enforcePrivateFilePermissions(at: tempURL)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: tempURL)
        } else {
            try FileManager.default.moveItem(at: tempURL, to: destination)
        }
        HourhandFileSecurity.enforcePrivateFilePermissions(at: destination)
    }

    private func atomicCopy(from source: URL, to destination: URL) throws {
        try HourhandFileSecurity.rejectSymbolicLink(at: source, context: "backup copy source")
        try HourhandFileSecurity.rejectSymbolicLink(at: destination, context: "backup copy destination")
        let tempURL = destination.deletingLastPathComponent().appendingPathComponent(".tmp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try FileManager.default.copyItem(at: source, to: tempURL)
        HourhandFileSecurity.enforcePrivateFilePermissions(at: tempURL)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: tempURL)
        } else {
            try FileManager.default.moveItem(at: tempURL, to: destination)
        }
        HourhandFileSecurity.enforcePrivateFilePermissions(at: destination)
    }

    /// Smart snapshot retention: preserves at least one snapshot per distinct calendar day
    /// across multi-day history, while also keeping recent intraday snapshots within `maxSnapshots`.
    private func pruneOldFiles(prefix: String, dayPrefix: String, ext: String, in directory: URL) {
        guard let contents = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        let matching = contents
            .filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == ext }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }

        guard matching.count > maxSnapshots else { return }

        // Reserve slots for multi-day daily snapshots plus a small pool of recent intraday snapshots.
        let recentExtraQuota = maxSnapshots >= 6 ? min(3, maxSnapshots / 4) : 0
        let dailyBudget = max(1, maxSnapshots - recentExtraQuota)

        var keep = Set<URL>()
        var seenDays = Set<String>()

        // Pass 1: Keep the newest snapshot from each distinct calendar day up to `dailyBudget`.
        for url in matching {
            guard seenDays.count < dailyBudget else { break }
            let dayKey = extractCalendarDay(from: url.lastPathComponent, strippingPrefix: dayPrefix)
            if !seenDays.contains(dayKey) {
                seenDays.insert(dayKey)
                keep.insert(url)
            }
        }

        // Pass 2: Fill remaining slots up to `maxSnapshots` with the newest remaining snapshots.
        for url in matching {
            guard keep.count < maxSnapshots else { break }
            keep.insert(url)
        }

        for old in matching where !keep.contains(old) {
            try? FileManager.default.removeItem(at: old)
            if ext == "sqlite3" {
                try? FileManager.default.removeItem(atPath: old.path + "-wal")
                try? FileManager.default.removeItem(atPath: old.path + "-shm")
                try? FileManager.default.removeItem(atPath: old.path + "-journal")
            }
        }
    }

    private func extractCalendarDay(from filename: String, strippingPrefix prefix: String) -> String {
        let rest = filename.hasPrefix(prefix) ? String(filename.dropFirst(prefix.count)) : filename
        if rest.count >= 10 {
            return String(rest.prefix(10)) // YYYY-MM-DD
        }
        return filename
    }

    private func cleanupOrphanedFiles(in directory: URL) {
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else {
            return
        }
        let staleCutoff = Date().addingTimeInterval(-600) // 10 minutes
        for url in contents {
            let name = url.lastPathComponent
            if name.hasSuffix(".sqlite3-wal") || name.hasSuffix(".sqlite3-shm") || name.hasSuffix(".sqlite3-journal") {
                try? FileManager.default.removeItem(at: url)
            } else if name.hasPrefix(".tmp-") {
                if let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
                   let mtime = vals.contentModificationDate,
                   mtime < staleCutoff {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
    }
}
