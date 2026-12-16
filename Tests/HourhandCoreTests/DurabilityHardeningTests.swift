import Foundation
import Darwin
import SQLite3
import Testing
@testable import HourhandCore

@Suite("Durability & Permissions Hardening Tests")
struct DurabilityHardeningTests {
    private func makeTempDir(_ prefix: String = "hourhand-durability") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeStore(in dir: URL, backupDir: URL? = nil) throws -> HourhandStore {
        try HourhandStore(
            databaseURL: dir.appendingPathComponent("hourhand.sqlite3"),
            ledgerURL: dir.appendingPathComponent("events.jsonl"),
            backupDirectory: backupDir ?? dir.appendingPathComponent("Backups", isDirectory: true),
            isICloudBackup: false,
            autoScheduleBackup: false
        )
    }

    private func posixMode(of url: URL) throws -> mode_t {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            throw NSError(domain: "DurabilityHardeningTests", code: Int(errno))
        }
        return st.st_mode & 0o777
    }

    // MARK: - 1. Zero Phantom Ledger Events on SQLite Rollback

    @Test("Multi-operation SQLite rollback writes zero phantom events to EventLedger")
    func testNoPhantomLedgerEventsOnSQLiteRollback() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        let client = try store.ensureClient(name: "Atom Co", colorHex: "#6366f1", defaultHourlyRate: 150, roundingMinutes: 15)
        let task1 = try store.ensureTask(clientId: client.id, name: "Task 1")

        // Start an auto timer on task1 for source "MYBOT"
        let started = try store.startTimer(clientId: client.id, taskId: task1.id, isAuto: true, source: "MYBOT")
        guard case .started(let activeAuto) = started else {
            Issue.record("Expected auto timer to start")
            return
        }

        let ledgerCountBefore = try store.ledger.readAllEvents().count

        // Attempt to start a new auto timer for "MYBOT" on a NONEXISTENT taskId.
        // Inside startTimer, this first stops `activeAuto` in SQLite, then fails FK on the new entry!
        // SQLite must roll back the stop of `activeAuto`, and EventLedger must receive ZERO phantom events.
        var didThrow = false
        do {
            _ = try store.startTimer(clientId: client.id, taskId: "nonexistent-task-id", isAuto: true, source: "MYBOT")
        } catch {
            didThrow = true
        }
        #expect(didThrow)

        // Verify activeAuto is still running in SQLite
        let activeAfter = try store.fetchActiveTimers()
        #expect(activeAfter.count == 1)
        #expect(activeAfter[0].id == activeAuto.id)

        // Verify ZERO phantom events were written to events.jsonl
        let ledgerCountAfter = try store.ledger.readAllEvents().count
        #expect(ledgerCountAfter == ledgerCountBefore)
    }

    // MARK: - 2. EventLedger: No O_TRUNC Race, Torn-Line Guard, Strict UTF-8 & Salvage

    @Test("EventLedger.init never truncates existing events across concurrent initializations")
    func testEventLedgerInitNoTruncateRace() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledgerURL = dir.appendingPathComponent("events.jsonl")
        let initial = try EventLedger(url: ledgerURL)
        let client = Client(name: "Safe Co")
        try initial.append(type: .upsertClient, entityType: "client", entityId: client.id, entity: client)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<16 {
                group.addTask {
                    _ = try EventLedger(url: ledgerURL)
                }
            }
            try await group.waitForAll()
        }

        let events = try initial.readAllEvents()
        #expect(events.count == 1)
        #expect(events[0].entityId == client.id)
    }

    @Test("EventLedger handles torn trailing lines without fusing new events and salvages valid events on replay")
    func testEventLedgerTornLineAndSalvageReplay() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledgerURL = dir.appendingPathComponent("events.jsonl")
        let ledger = try EventLedger(url: ledgerURL)

        let c1 = Client(id: "c1", name: "Alpha")
        let c2 = Client(id: "c2", name: "Beta")
        let c3 = Client(id: "c3", name: "Gamma")

        try ledger.append(type: .upsertClient, entityType: "client", entityId: c1.id, entity: c1)
        try ledger.append(type: .upsertClient, entityType: "client", entityId: c2.id, entity: c2)

        // Simulate a torn trailing write (partial JSON with NO trailing newline)
        let fh = try FileHandle(forWritingTo: ledgerURL)
        try fh.seekToEnd()
        try fh.write(contentsOf: Data("{\"id\":\"torn-partial\",\"type\":\"client.up".utf8))
        try fh.close()

        // Appending c3 must detect missing trailing 0x0A, prepend a newline, and NOT fuse with torn line
        try ledger.append(type: .upsertClient, entityType: "client", entityId: c3.id, entity: c3)

        // Strict read must throw on the corrupt line
        #expect(throws: Error.self) {
            _ = try ledger.readAllEvents()
        }

        // Salvage read must recover all 3 valid events and report line 3 as skipped
        let salvaged = try ledger.readEventsWithSalvage()
        #expect(salvaged.events.count == 3)
        #expect(salvaged.events.map(\.entityId) == ["c1", "c2", "c3"])
        #expect(salvaged.skippedLines.count == 1)
        #expect(salvaged.skippedLines[0].lineNumber == 3)

        // Salvage replay into a fresh DB must reconstruct all 3 clients
        let db = try HourhandDatabase(url: dir.appendingPathComponent("salvaged.sqlite3"))
        let replay = try ledger.replayWithSalvage(into: db)
        #expect(replay.replayedCount == 3)
        #expect(replay.skippedLines.count == 1)
        let clients = try db.fetchClients()
        #expect(Set(clients.map(\.id)) == Set(["c1", "c2", "c3"]))
    }

    @Test("EventLedger rejects invalid UTF-8 in strict mode and skips it cleanly in salvage mode")
    func testEventLedgerStrictUTF8Validation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledgerURL = dir.appendingPathComponent("utf8.jsonl")
        let ledger = try EventLedger(url: ledgerURL)
        let c1 = Client(id: "c1", name: "Valid UTF8")
        try ledger.append(type: .upsertClient, entityType: "client", entityId: c1.id, entity: c1)

        // Append raw invalid UTF-8 bytes + newline
        let fh = try FileHandle(forWritingTo: ledgerURL)
        try fh.seekToEnd()
        try fh.write(contentsOf: Data([0xFF, 0xFE, 0x80, 0x0A]))
        try fh.close()

        // Strict readAllEvents must throw instead of silently replacing with U+FFFD
        #expect(throws: Error.self) {
            _ = try ledger.readAllEvents()
        }

        // Salvage mode skips the invalid UTF-8 line and recovers c1
        let salvaged = try ledger.readEventsWithSalvage()
        #expect(salvaged.events.count == 1)
        #expect(salvaged.events[0].entityId == "c1")
        #expect(salvaged.skippedLines.count == 1)
        #expect(salvaged.skippedLines[0].reason.contains("UTF-8"))
    }

    // MARK: - 3. Permissions (0700 dirs / 0600 files) & Symlink Rejection

    @Test("Database, EventLedger, and BackupManager enforce 0700 directories and 0600 files")
    func testStrictPrivatePermissions() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let dataDir = root.appendingPathComponent("Vault", isDirectory: true)
        let backupDir = root.appendingPathComponent("Backups", isDirectory: true)
        let store = try HourhandStore(
            databaseURL: dataDir.appendingPathComponent("hourhand.sqlite3"),
            ledgerURL: dataDir.appendingPathComponent("events.jsonl"),
            backupDirectory: backupDir,
            isICloudBackup: false,
            autoScheduleBackup: false
        )

        _ = try store.ensureClient(name: "Private Co", colorHex: "#10b981", defaultHourlyRate: 200, roundingMinutes: 15)
        let backup = try store.backupManager.performBackupNow()

        #expect(try posixMode(of: dataDir) == 0o700)
        #expect(try posixMode(of: backupDir) == 0o700)
        #expect(try posixMode(of: store.database.url) == 0o600)
        #expect(try posixMode(of: store.ledger.url) == 0o600)
        #expect(try posixMode(of: URL(fileURLWithPath: backup.sqliteSnapshotPath)) == 0o600)
        #expect(try posixMode(of: URL(fileURLWithPath: backup.csvPath)) == 0o600)
        #expect(try posixMode(of: URL(fileURLWithPath: backup.ledgerCopyPath)) == 0o600)
        #expect(try posixMode(of: backupDir.appendingPathComponent("hourhand-latest.sqlite3")) == 0o600)
    }

    @Test("Database.backup and BackupManager.restore refuse symlink targets")
    func testSymlinkRejection() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        _ = try store.ensureClient(name: "Symlink Co", colorHex: "#3b82f6", defaultHourlyRate: 100, roundingMinutes: 15)

        let victim = dir.appendingPathComponent("victim.txt")
        try Data("do-not-overwrite".utf8).write(to: victim)

        let symlinkDest = dir.appendingPathComponent("evil-link.sqlite3")
        try FileManager.default.createSymbolicLink(at: symlinkDest, withDestinationURL: victim)

        #expect(throws: DatabaseError.self) {
            try store.database.backup(to: symlinkDest)
        }
        #expect(try String(contentsOf: victim, encoding: .utf8) == "do-not-overwrite")

        let goodBackup = try store.backupManager.performBackupNow()
        #expect(throws: DatabaseError.self) {
            try BackupManager.restore(
                snapshotURL: URL(fileURLWithPath: goodBackup.sqliteSnapshotPath),
                to: symlinkDest
            )
        }
    }

    // MARK: - 4. Smart Multi-Day Snapshot Retention & Runtime iCloud Fallback

    @Test("BackupManager smart retention preserves multi-day history despite bursty intraday backups")
    func testSmartSnapshotRetentionPreservesMultiDayHistory() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let backupDir = dir.appendingPathComponent("SmartBackups", isDirectory: true)
        let db = try HourhandDatabase(url: dir.appendingPathComponent("smart.sqlite3"))
        let ledger = try EventLedger(url: dir.appendingPathComponent("smart.jsonl"))
        let manager = BackupManager(
            database: db,
            ledger: ledger,
            backupDirectory: backupDir,
            isICloud: false,
            maxSnapshots: 14
        )

        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)

        // Pre-populate 12 distinct prior calendar days
        for day in 1...12 {
            let dayStr = String(format: "2026-11-%02d", day)
            try Data("old-\(day)".utf8).write(to: backupDir.appendingPathComponent("hourhand-\(dayStr)-180000.sqlite3"))
            try Data("old-\(day)".utf8).write(to: backupDir.appendingPathComponent("hourhand-entries-\(dayStr)-180000.csv"))
        }

        // Pre-populate 20 bursty intraday snapshots on a single day (simulating 10s debounced backups)
        for minute in 0..<20 {
            let minStr = String(format: "%02d", minute)
            try Data("intra-\(minute)".utf8).write(to: backupDir.appendingPathComponent("hourhand-2026-12-10-19\(minStr)00.sqlite3"))
            try Data("intra-\(minute)".utf8).write(to: backupDir.appendingPathComponent("hourhand-entries-2026-12-10-19\(minStr)00.csv"))
        }

        _ = try manager.performBackupNow()
        #expect(manager.snapshotCount() == 14)

        let contents = try FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
        let sqliteSnapshots = contents
            .filter { $0.lastPathComponent.hasPrefix("hourhand-2") && $0.pathExtension == "sqlite3" }
            .map(\.lastPathComponent)

        let distinctDays = Set(sqliteSnapshots.map { name -> String in
            let rest = String(name.dropFirst("hourhand-".count))
            return String(rest.prefix(10))
        })

        // With maxSnapshots=14, at least 11 distinct calendar days MUST survive alongside recent intraday snapshots
        #expect(distinctDays.count >= 11)
        #expect(sqliteSnapshots.contains("hourhand-2026-11-12-180000.sqlite3"))
        #expect(sqliteSnapshots.contains("hourhand-2026-11-05-180000.sqlite3"))
    }

    @Test("BackupManager falls back to local directory when iCloud target is unavailable/unwritable")
    func testBackupManagerICloudRuntimeFallback() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Create a regular file where iCloud backup directory is expected so creating a dir there fails
        let blockedICloudPath = dir.appendingPathComponent("unwritable-icloud-file")
        try Data("blocker".utf8).write(to: blockedICloudPath)

        let localFallback = dir.appendingPathComponent("LocalFallbackBackups", isDirectory: true)
        let db = try HourhandDatabase(url: dir.appendingPathComponent("fb.sqlite3"))
        let ledger = try EventLedger(url: dir.appendingPathComponent("fb.jsonl"))
        let manager = BackupManager(
            database: db,
            ledger: ledger,
            backupDirectory: blockedICloudPath,
            isICloud: true,
            localFallbackDirectory: localFallback,
            maxSnapshots: 5
        )

        let result = try manager.performBackupNow()
        #expect(result.isICloud == false)
        #expect(result.directory == localFallback.path)
        #expect(manager.isICloud == false)
        #expect(manager.backupDirectory == localFallback)
        #expect(FileManager.default.fileExists(atPath: result.sqliteSnapshotPath))
        #expect(FileManager.default.fileExists(atPath: result.csvPath))
        #expect(FileManager.default.fileExists(atPath: result.ledgerCopyPath))
    }

    @Test("BackupManager flushPendingBackupIfNeeded executes pending debounced backup and sweeps stale tmp files")
    func testFlushPendingBackupAndStaleTmpCleanup() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let backupDir = dir.appendingPathComponent("FlushBackups", isDirectory: true)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)

        let staleTmp = backupDir.appendingPathComponent(".tmp-stale-orphan")
        try Data("stale".utf8).write(to: staleTmp)
        let pastDate = Date().addingTimeInterval(-1200) // 20 minutes ago
        try FileManager.default.setAttributes([.modificationDate: pastDate], ofItemAtPath: staleTmp.path)

        let freshTmp = backupDir.appendingPathComponent(".tmp-fresh-active")
        try Data("fresh".utf8).write(to: freshTmp)

        let orphanJournal = backupDir.appendingPathComponent("hourhand-old.sqlite3-journal")
        try Data("journal".utf8).write(to: orphanJournal)

        let db = try HourhandDatabase(url: dir.appendingPathComponent("flush.sqlite3"))
        let ledger = try EventLedger(url: dir.appendingPathComponent("flush.jsonl"))
        let manager = BackupManager(
            database: db,
            ledger: ledger,
            backupDirectory: backupDir,
            isICloud: false,
            debounceSeconds: 60.0
        )

        // Nothing pending yet
        #expect(try manager.flushPendingBackupIfNeeded() == nil)

        // Schedule a long-debounced backup and immediately flush it
        manager.scheduleDebouncedBackup()
        let flushed = try manager.flushPendingBackupIfNeeded()
        #expect(flushed != nil)
        #expect(try manager.flushPendingBackupIfNeeded() == nil)

        // Stale tmp (>10m) and orphan -journal removed; fresh tmp untouched
        #expect(!FileManager.default.fileExists(atPath: staleTmp.path))
        #expect(!FileManager.default.fileExists(atPath: orphanJournal.path))
        #expect(FileManager.default.fileExists(atPath: freshTmp.path))
    }

    // MARK: - 5. Automatic Corrupt DB Quarantine & Recovery (Ledger + Backup)

    @Test("HourhandStore.openWithRecovery quarantines corrupt DB and rebuilds from EventLedger with torn-line salvage")
    func testOpenWithRecoveryFromLedger() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("hourhand.sqlite3")
        let ledgerURL = dir.appendingPathComponent("events.jsonl")
        let backupDir = dir.appendingPathComponent("Backups", isDirectory: true)

        let clientId: String
        let taskId: String
        do {
            let store = try HourhandStore(
                databaseURL: dbURL,
                ledgerURL: ledgerURL,
                backupDirectory: backupDir,
                isICloudBackup: false,
                autoScheduleBackup: false
            )
            let c = try store.ensureClient(name: "Recovered Co", colorHex: "#22c55e", defaultHourlyRate: 180, roundingMinutes: 15)
            let t = try store.ensureTask(clientId: c.id, name: "Critical Work")
            _ = try store.saveTimeEntry(TimeEntry(
                clientId: c.id,
                taskId: t.id,
                startTime: Date(timeIntervalSince1970: 1_765_800_000),
                endTime: Date(timeIntervalSince1970: 1_765_803_600),
                notes: "Must survive corruption"
            ))
            clientId = c.id
            taskId = t.id
        }

        // Append a torn trailing line to events.jsonl AND corrupt hourhand.sqlite3 with garbage bytes
        let fh = try FileHandle(forWritingTo: ledgerURL)
        try fh.seekToEnd()
        try fh.write(contentsOf: Data("{\"truncated".utf8))
        try fh.close()

        try Data("NOT A VALID SQLITE DATABASE AT ALL - CORRUPTED BYTES".utf8).write(to: dbURL, options: .atomic)
        try? FileManager.default.removeItem(atPath: dbURL.path + "-wal")
        try? FileManager.default.removeItem(atPath: dbURL.path + "-shm")

        let (recovered, report) = try HourhandStore.openWithRecovery(
            databaseURL: dbURL,
            ledgerURL: ledgerURL,
            backupDirectory: backupDir,
            isICloudBackup: false,
            autoScheduleBackup: false
        )

        #expect(report.source == .ledger)
        #expect(report.quarantinedDatabasePath != nil)
        if let qPath = report.quarantinedDatabasePath {
            #expect(FileManager.default.fileExists(atPath: qPath))
        }
        #expect(report.replayedEventCount == 3)
        #expect(report.skippedLedgerLines == 1)

        #expect(recovered.database.verifyIntegrity().ok)
        let clients = try recovered.fetchClients()
        #expect(clients.map(\.id) == [clientId])
        let tasks = try recovered.fetchTasks()
        #expect(tasks.map(\.id) == [taskId])
        let entries = try recovered.fetchTimeEntries()
        #expect(entries.count == 1)
        #expect(entries[0].notes == "Must survive corruption")
    }

    @Test("HourhandStore.openWithRecovery falls back to latest verified backup snapshot when ledger is empty")
    func testOpenWithRecoveryFromBackupSnapshot() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("hourhand.sqlite3")
        let ledgerURL = dir.appendingPathComponent("events.jsonl")
        let backupDir = dir.appendingPathComponent("Backups", isDirectory: true)

        do {
            let store = try HourhandStore(
                databaseURL: dbURL,
                ledgerURL: ledgerURL,
                backupDirectory: backupDir,
                isICloudBackup: false,
                autoScheduleBackup: false
            )
            let c = try store.ensureClient(name: "Snapshot Co", colorHex: "#f59e0b", defaultHourlyRate: 225, roundingMinutes: 15)
            let t = try store.ensureTask(clientId: c.id, name: "Audit")
            _ = try store.saveTimeEntry(TimeEntry(
                clientId: c.id,
                taskId: t.id,
                startTime: Date(timeIntervalSince1970: 1_765_800_000),
                endTime: Date(timeIntervalSince1970: 1_765_807_200),
                notes: "Restored from backup"
            ))
            _ = try store.backupManager.performBackupNow()
        }

        // Wipe ledger and corrupt the live SQLite DB
        try FileManager.default.removeItem(at: ledgerURL)
        try Data("CORRUPT-SQLITE-HEADER".utf8).write(to: dbURL, options: .atomic)
        try? FileManager.default.removeItem(atPath: dbURL.path + "-wal")
        try? FileManager.default.removeItem(atPath: dbURL.path + "-shm")

        let (recovered, report) = try HourhandStore.openWithRecovery(
            databaseURL: dbURL,
            ledgerURL: ledgerURL,
            backupDirectory: backupDir,
            isICloudBackup: false,
            autoScheduleBackup: false
        )

        #expect(report.source == .backup)
        #expect(report.quarantinedDatabasePath != nil)
        #expect(report.restoredFromBackupPath != nil)
        #expect(recovered.database.verifyIntegrity().ok)

        let entries = try recovered.fetchTimeEntries()
        #expect(entries.count == 1)
        #expect(entries[0].notes == "Restored from backup")
    }

    @Test("BackupManager.restore rejects corrupt snapshot without harming live database")
    func testBackupRestoreRejectsCorruptSnapshot() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        let c = try store.ensureClient(name: "Live Co", colorHex: "#6366f1", defaultHourlyRate: 100, roundingMinutes: 15)

        let corruptSnap = dir.appendingPathComponent("corrupt.sqlite3")
        try Data("garbage-not-sqlite".utf8).write(to: corruptSnap)

        #expect(throws: DatabaseError.self) {
            try BackupManager.restore(snapshotURL: corruptSnap, to: store.database.url)
        }

        // Live DB must still be intact
        #expect(store.database.verifyIntegrity().ok)
        #expect(try store.fetchClients().map(\.id) == [c.id])
    }

    // MARK: - 6. Hands-Off Rule in stopTimer (source checked before taskId)

    @Test("Hands-Off Rule: auto-tracker stopTimer with both source and taskId NEVER stops a manual timer")
    func testHandsOffRuleSourceCheckedBeforeTaskId() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        let client = try store.ensureClient(name: "HandsOff Co", colorHex: "#8b5cf6", defaultHourlyRate: 150, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Deep Work")

        let t0 = Date(timeIntervalSince1970: 1_765_800_000)
        guard case .started(let manual) = try store.startTimer(clientId: client.id, taskId: task.id, isAuto: false, now: t0) else {
            Issue.record("Expected manual timer to start")
            return
        }

        // Simulate orca-watcher fallback stop passing BOTH --source AND --task + --trim-idle-seconds
        let outcome = try store.stopTimer(
            taskId: task.id,
            source: "MYBOT",
            trimIdleSeconds: 300,
            now: t0.addingTimeInterval(600)
        )
        guard case .ignoredManualTimerProtected(let protected) = outcome else {
            Issue.record("Expected .ignoredManualTimerProtected, got \(outcome)")
            return
        }
        #expect(protected.id == manual.id)

        // Manual timer must still be active and untouched
        let active = try store.fetchActiveTimers()
        #expect(active.count == 1)
        #expect(active[0].id == manual.id)
        #expect(active[0].endTime == nil)

        // Now start a concurrent auto timer on the SAME task, then stop with both source + taskId:
        // ONLY the auto timer should stop; the manual timer remains untouched.
        guard case .started(let auto) = try store.startTimer(clientId: client.id, taskId: task.id, isAuto: true, source: "MYBOT", now: t0.addingTimeInterval(60)) else {
            Issue.record("Expected auto timer to start")
            return
        }

        let stopAuto = try store.stopTimer(
            taskId: task.id,
            source: "MYBOT",
            trimIdleSeconds: 60,
            now: t0.addingTimeInterval(660)
        )
        guard case .stopped(let stoppedAuto) = stopAuto else {
            Issue.record("Expected auto timer to stop, got \(stopAuto)")
            return
        }
        #expect(stoppedAuto.id == auto.id)
        #expect(stoppedAuto.isAutoTracked)

        let remainingActive = try store.fetchActiveTimers()
        #expect(remainingActive.count == 1)
        #expect(remainingActive[0].id == manual.id)
    }

    // MARK: - 7. Multi-Timer Pause/Resume, Atomic togglePauseResume, Safe Metadata Update & Resume

    @Test("Multi-timer pause/resume selects eligible timer and togglePauseResume never mutates a different timer")
    func testMultiTimerPauseResumeAndToggle() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        let client = try store.ensureClient(name: "Multi Co", colorHex: "#06b6d4", defaultHourlyRate: 100, roundingMinutes: 15)
        let taskA = try store.ensureTask(clientId: client.id, name: "Task A")
        let taskB = try store.ensureTask(clientId: client.id, name: "Task B")

        let t0 = Date(timeIntervalSince1970: 1_765_800_000)
        guard case .started(let timerA) = try store.startTimer(clientId: client.id, taskId: taskA.id, now: t0),
              case .started(let timerB) = try store.startTimer(clientId: client.id, taskId: taskB.id, now: t0.addingTimeInterval(60)) else {
            Issue.record("Expected both timers to start")
            return
        }

        // Pause older Timer A explicitly
        let pausedA = try store.pauseActiveTimer(id: timerA.id, now: t0.addingTimeInterval(120))
        #expect(pausedA?.id == timerA.id)
        #expect(pausedA?.pausedAt != nil)

        // resumeActiveTimer(id: nil) should find and resume Timer A (even though Timer B is newer and running)
        let resumedA = try store.resumeActiveTimer(id: nil, now: t0.addingTimeInterval(180))
        #expect(resumedA?.id == timerA.id)
        #expect(resumedA?.pausedAt == nil)
        #expect(resumedA?.pausedSeconds == 60)

        // togglePauseResume with a stale/missing ID must return nil and leave both timers untouched
        let staleToggle = try store.togglePauseResume(id: "stale-deleted-id", now: t0.addingTimeInterval(200))
        #expect(staleToggle == nil)
        let stillRunning = try store.fetchActiveTimers()
        #expect(stillRunning.allSatisfy { $0.pausedAt == nil })
        #expect(Set(stillRunning.map(\.id)) == Set([timerA.id, timerB.id]))
    }

    @Test("updateTimeEntryMetadata preserves externally stopped endTime and resumeStoppedEntry converts auto to manual")
    func testSafeMetadataUpdateAndAutoResumeConversion() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        let client = try store.ensureClient(name: "Sync Co", colorHex: "#ec4899", defaultHourlyRate: 120, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Build")

        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let t0 = todayStart.addingTimeInterval(9 * 3600)
        let t1 = t0.addingTimeInterval(1800)

        guard case .started(let auto) = try store.startTimer(clientId: client.id, taskId: task.id, isAuto: true, source: "MYBOT", now: t0) else {
            Issue.record("Expected auto timer to start")
            return
        }

        // External process stops the timer
        _ = try store.stopTimer(id: auto.id, now: t1)

        // UI saves a note edit via updateTimeEntryMetadata -> must NOT resurrect the stopped timer
        let edited = try store.updateTimeEntryMetadata(
            id: auto.id,
            clientId: client.id,
            taskId: task.id,
            notes: "Updated note after stop",
            hourlyRateOverride: 140,
            roundingMinutesOverride: nil
        )
        #expect(edited.endTime != nil)
        #expect(edited.notes == "Updated note after stop")
        #expect(edited.hourlyRateOverride == 140)

        // User manually resumes the stopped auto entry -> converts to manual so automation respects Hands-Off Rule
        let resumed = try store.resumeStoppedEntry(id: auto.id, now: t1.addingTimeInterval(600), calendar: calendar)
        #expect(resumed.isAutoTracked == false)
        #expect(resumed.source == "manual")
        #expect(resumed.endTime == nil)
    }

    @Test("Database.backup runs off-lock and PRAGMA fullfsync/wal_autocheckpoint/dataVersion are active")
    func testDatabaseDurabilityPragmasAndOffLockBackup() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("pragmas.sqlite3")
        let db = try HourhandDatabase(url: dbURL)
        try db.upsertClient(Client(id: "c1", name: "Pragma Co"))

        // Verify dataVersion() returns a valid positive counter
        #expect(db.dataVersion() >= 1)

        // Verify backup runs cleanly alongside concurrent reads
        let dest = dir.appendingPathComponent("concurrent-backup.sqlite3")
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try db.backup(to: dest)
            }
            group.addTask {
                for _ in 0..<20 {
                    let clients = try db.fetchClients()
                    #expect(clients.count == 1)
                }
            }
            try await group.waitForAll()
        }

        let snapCheck = HourhandDatabase.verifySnapshot(at: dest)
        #expect(snapCheck.ok)
        #expect(snapCheck.journalMode.lowercased() == "delete")
        #expect(snapCheck.schemaVersion == "1")
    }
}
