import Foundation
import PDFKit
import Testing
@testable import HourhandCore

@Suite("HourhandCore Tests")
struct HourhandCoreTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HourhandTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeStore(in dir: URL, name: String = "test") throws -> HourhandStore {
        let dbURL = dir.appendingPathComponent("\(name).sqlite3")
        let ledgerURL = dir.appendingPathComponent("\(name)-events.jsonl")
        let backupDir = dir.appendingPathComponent("\(name)-backups", isDirectory: true)
        return try HourhandStore(
            databaseURL: dbURL,
            ledgerURL: ledgerURL,
            backupDirectory: backupDir,
            isICloudBackup: false,
            autoScheduleBackup: false
        )
    }

    // MARK: - 1. SQLite WAL Persistence & Integrity

    @Test("SQLite WAL mode and persistence across reopen")
    func testSQLiteWALModeAndPersistence() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Acme Corp", colorHex: "#6366f1", defaultHourlyRate: 150, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Backend API")

        let status = store.vaultStatus()
        #expect(status.sqliteIntegrityOK)
        #expect(status.journalMode.lowercased() == "wal")
        #expect(status.ledgerValid)
        #expect(status.ledgerEventCount == 2)

        // Reopen from disk to confirm persistence
        let reopened = try HourhandStore(
            databaseURL: store.database.url,
            ledgerURL: store.ledger.url,
            autoScheduleBackup: false
        )
        let clients = try reopened.fetchClients()
        let tasks = try reopened.fetchTasks()
        #expect(clients.count == 1)
        #expect(clients.first?.name == "Acme Corp")
        #expect(tasks.count == 1)
        #expect(tasks.first?.id == task.id)
    }

    // MARK: - 2. Events.jsonl Append & Replay Recovery

    @Test("events.jsonl append and full replay recovery into fresh SQLite DB")
    func testEventLedgerReplayRecovery() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir, name: "primary")
        let c1 = try store.ensureClient(name: "Client A", colorHex: "#6366f1", defaultHourlyRate: 150, roundingMinutes: 15)
        let t1 = try store.ensureTask(clientId: c1.id, name: "Build UI")
        let rule = try store.ensureAutomationRule(
            name: "Bot Rule",
            botPattern: "BOT_X",
            clientId: c1.id,
            taskId: t1.id
        )

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = start.addingTimeInterval(3600)
        let entry = try store.saveTimeEntry(TimeEntry(
            clientId: c1.id,
            taskId: t1.id,
            startTime: start,
            endTime: end,
            notes: "Delivered v1"
        ))

        // Replay events.jsonl into a completely fresh SQLite DB
        let freshDBURL = tempDir.appendingPathComponent("recovered.sqlite3")
        let freshDB = try HourhandDatabase(url: freshDBURL)
        let replayedCount = try store.ledger.replay(into: freshDB)
        #expect(replayedCount >= 4)

        let recoveredClients = try freshDB.fetchClients()
        let recoveredTasks = try freshDB.fetchTasks()
        let recoveredEntries = try freshDB.fetchTimeEntries()
        let recoveredRules = try freshDB.fetchAutomationRules()

        #expect(recoveredClients.map(\.id) == [c1.id])
        #expect(recoveredTasks.map(\.id) == [t1.id])
        #expect(recoveredEntries.map(\.id) == [entry.id])
        #expect(recoveredEntries.first?.notes == "Delivered v1")
        #expect(recoveredRules.map(\.id) == [rule.id])
    }

    // MARK: - 3. Rounding Math

    @Test("Billing rounding math (exact vs 15-min ceiling)")
    func testBillingRoundingMath() {
        #expect(BillingCalculator.billableSeconds(rawSeconds: 613, roundingMinutes: 0) == 613)
        #expect(BillingCalculator.billableSeconds(rawSeconds: 0, roundingMinutes: 15) == 0)
        #expect(BillingCalculator.billableSeconds(rawSeconds: 1, roundingMinutes: 15) == 900)
        #expect(BillingCalculator.billableSeconds(rawSeconds: 900, roundingMinutes: 15) == 900)
        #expect(BillingCalculator.billableSeconds(rawSeconds: 901, roundingMinutes: 15) == 1800)
        #expect(BillingCalculator.billableSeconds(rawSeconds: 47 * 60, roundingMinutes: 15) == 3600)
    }

    // MARK: - 4. Hourly Rate Precedence & Calculations

    @Test("Hourly rate precedence (entry > task > client) and amount calculation")
    func testHourlyRatePrecedenceAndAmount() {
        let client = Client(name: "Client", defaultHourlyRate: 150, roundingMinutes: 15)
        let taskDefault = TaskItem(clientId: client.id, name: "Standard")
        let taskOverride = TaskItem(clientId: client.id, name: "Consulting", hourlyRateOverride: 200)

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let e1 = TimeEntry(clientId: client.id, taskId: taskDefault.id, startTime: t0, endTime: t0.addingTimeInterval(20 * 60))
        #expect(BillingCalculator.effectiveHourlyRate(entry: e1, task: taskDefault, client: client) == 150)
        #expect(abs(BillingCalculator.amount(entry: e1, task: taskDefault, client: client) - 75.0) < 0.001)

        let e2 = TimeEntry(clientId: client.id, taskId: taskOverride.id, startTime: t0, endTime: t0.addingTimeInterval(20 * 60))
        #expect(BillingCalculator.effectiveHourlyRate(entry: e2, task: taskOverride, client: client) == 200)
        #expect(abs(BillingCalculator.amount(entry: e2, task: taskOverride, client: client) - 100.0) < 0.001)

        let e3 = TimeEntry(
            clientId: client.id,
            taskId: taskOverride.id,
            startTime: t0,
            endTime: t0.addingTimeInterval(20 * 60),
            hourlyRateOverride: 120,
            roundingMinutesOverride: 0
        )
        #expect(BillingCalculator.effectiveHourlyRate(entry: e3, task: taskOverride, client: client) == 120)
        #expect(abs(BillingCalculator.amount(entry: e3, task: taskOverride, client: client) - 40.0) < 0.001)
    }

    // MARK: - 5. Soft Deletes & Undo Restore

    @Test("Soft deletes set deleted_at and allow undo restore")
    func testSoftDeleteAndRestoreNeverHardDeletes() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let c = try store.ensureClient(name: "SoftCo", colorHex: "#34d399", defaultHourlyRate: 110, roundingMinutes: 15)
        let t = try store.ensureTask(clientId: c.id, name: "Stand-Up")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let entry = try store.saveTimeEntry(TimeEntry(clientId: c.id, taskId: t.id, startTime: t0, endTime: t0.addingTimeInterval(1800)))

        _ = try store.softDeleteTimeEntry(id: entry.id)
        #expect(try store.fetchTimeEntries(includeDeleted: false).count == 0)

        let allIncludingDeleted = try store.fetchTimeEntries(includeDeleted: true)
        #expect(allIncludingDeleted.count == 1)
        #expect(allIncludingDeleted.first?.deletedAt != nil)

        _ = try store.restoreTimeEntry(id: entry.id)
        #expect(try store.fetchTimeEntries(includeDeleted: false).count == 1)
    }

    // MARK: - 6. Simultaneous Multi-Timer & Hands-Off Rule

    @Test("Manual and auto timers run simultaneously and auto stop never touches manual timer")
    func testConcurrentManualAndAutoTimers() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let cGlobex = try store.ensureClient(name: "Globex", colorHex: "#34d399", defaultHourlyRate: 110, roundingMinutes: 15)
        let cAcme = try store.ensureClient(name: "Acme Corp", colorHex: "#6366f1", defaultHourlyRate: 150, roundingMinutes: 15)
        let tManual = try store.ensureTask(clientId: cGlobex.id, name: "Weekly Team Meeting")
        let tAuto = try store.ensureTask(clientId: cAcme.id, name: "Develop Portal Create-Quote Page")

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let manualStart = try store.startTimer(clientId: cGlobex.id, taskId: tManual.id, isAuto: false, now: t0)
        guard case .started(let manualEntry) = manualStart else {
            Issue.record("Expected manual timer to start")
            return
        }

        // Auto timer starts alongside manual timer without stopping it
        let autoStart = try store.startTimer(
            clientId: cAcme.id,
            taskId: tAuto.id,
            isAuto: true,
            source: "ACME PORTAL",
            now: t0.addingTimeInterval(60)
        )
        guard case .started(let autoEntry) = autoStart else {
            Issue.record("Expected auto timer to start alongside manual timer")
            return
        }

        let activeBoth = try store.fetchActiveTimers()
        #expect(activeBoth.count == 2)

        // Stopping ACME PORTAL stops ONLY the auto timer; manual timer stays running untouched
        let autoStop = try store.stopTimer(source: "ACME PORTAL", trimIdleSeconds: 300, now: t0.addingTimeInterval(960))
        guard case .stopped(let stoppedAuto) = autoStop else {
            Issue.record("Expected ACME PORTAL auto timer to stop")
            return
        }
        #expect(stoppedAuto.id == autoEntry.id)

        // A second auto stop attempt MUST NOT touch the running manual timer
        let secondAutoStop = try store.stopTimer(source: "ACME PORTAL", trimIdleSeconds: 300, now: t0.addingTimeInterval(1200))
        #expect(secondAutoStop == .ignoredManualTimerProtected(manualEntry))

        let remaining = try store.fetchActiveTimers()
        #expect(remaining.count == 1)
        #expect(remaining.first?.id == manualEntry.id)
        #expect(remaining.first?.isAutoTracked == false)
    }

    @Test("Multiple manual timers run concurrently and stop independently or all at once")
    func testMultipleManualTimersConcurrent() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let c1 = try store.ensureClient(name: "Globex", colorHex: "#34d399", defaultHourlyRate: 110, roundingMinutes: 15)
        let c2 = try store.ensureClient(name: "Acme Corp", colorHex: "#6366f1", defaultHourlyRate: 150, roundingMinutes: 15)
        let t1 = try store.ensureTask(clientId: c1.id, name: "Stand-Up")
        let t2 = try store.ensureTask(clientId: c2.id, name: "Quote Page")

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        guard case .started(let e1) = try store.startTimer(clientId: c1.id, taskId: t1.id, isAuto: false, now: t0),
              case .started(let e2) = try store.startTimer(clientId: c2.id, taskId: t2.id, isAuto: false, now: t0.addingTimeInterval(30)) else {
            Issue.record("Expected both manual timers to start")
            return
        }
        #expect(try store.fetchActiveTimers().count == 2)

        // Pause e1 without pausing e2
        _ = try store.pauseActiveTimer(id: e1.id, now: t0.addingTimeInterval(120))
        let activeAfterPause = try store.fetchActiveTimers()
        #expect(activeAfterPause.first(where: { $0.id == e1.id })?.isPaused == true)
        #expect(activeAfterPause.first(where: { $0.id == e2.id })?.isPaused == false)

        // Stop e2 by id; e1 stays active
        guard case .stopped(let stoppedE2) = try store.stopTimer(id: e2.id, now: t0.addingTimeInterval(330)) else {
            Issue.record("Expected e2 to stop")
            return
        }
        #expect(stoppedE2.id == e2.id)
        #expect(try store.fetchActiveTimers().map(\.id) == [e1.id])

        // Start e2 again and stop all
        _ = try store.startTimer(clientId: c2.id, taskId: t2.id, isAuto: false, now: t0.addingTimeInterval(400))
        #expect(try store.fetchActiveTimers().count == 2)
        guard case .stoppedMultiple(let stoppedAll) = try store.stopTimer(stopAll: true, now: t0.addingTimeInterval(600)) else {
            Issue.record("Expected stopAll to stop both timers")
            return
        }
        #expect(stoppedAll.count == 2)
        #expect(try store.fetchActiveTimers().isEmpty)
    }

    @Test("Auto timer idle trim and source isolation")
    func testAutoTimerIdleTrimAndSourceIsolation() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let c = try store.ensureClient(name: "Acme Corp", colorHex: "#6366f1", defaultHourlyRate: 150, roundingMinutes: 15)
        let t = try store.ensureTask(clientId: c.id, name: "Develop Portal Create-Quote Page")

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let res1 = try store.startTimer(clientId: c.id, taskId: t.id, isAuto: true, source: "ACME PORTAL", now: t0)
        guard case .started(let autoEntry) = res1 else {
            Issue.record("Expected auto timer to start")
            return
        }

        let res2 = try store.startTimer(clientId: c.id, taskId: t.id, isAuto: true, source: "ACME PORTAL", now: t0.addingTimeInterval(120))
        #expect(res2 == .alreadyRunning(autoEntry))

        let wrongStop = try store.stopTimer(source: "OTHER_BOT", trimIdleSeconds: 300, now: t0.addingTimeInterval(900))
        #expect(wrongStop == .ignoredDifferentSource(autoEntry))

        let stopRes = try store.stopTimer(source: "ACME PORTAL", trimIdleSeconds: 300, now: t0.addingTimeInterval(1200))
        guard case .stopped(let stopped) = stopRes else {
            Issue.record("Expected auto timer to stop")
            return
        }
        #expect(abs(stopped.rawDurationSeconds() - 900) < 0.01)
    }

    // MARK: - 7. Pause & Resume Accuracy

    @Test("Pause and resume accurately excludes paused duration")
    func testPauseAndResumeExcludesPausedTime() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let c = try store.ensureClient(name: "Globex", colorHex: "#34d399", defaultHourlyRate: 110, roundingMinutes: 15)
        let t = try store.ensureTask(clientId: c.id, name: "Daily Stand-Up")

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        _ = try store.startTimer(clientId: c.id, taskId: t.id, isAuto: false, now: t0)
        _ = try store.pauseActiveTimer(now: t0.addingTimeInterval(600))
        _ = try store.resumeActiveTimer(now: t0.addingTimeInterval(900))
        let stopRes = try store.stopTimer(now: t0.addingTimeInterval(1500))
        guard case .stopped(let entry) = stopRes else {
            Issue.record("Expected stopped entry")
            return
        }
        #expect(abs(entry.rawDurationSeconds() - 1200) < 0.01)
    }

    // MARK: - 8. Atomic Backup & Exporters

    @Test("Atomic SQLite backup and CSV/JSON/PDF exporters")
    func testAtomicBackupAndExporters() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let c = try store.ensureClient(name: "Acme Corp", colorHex: "#6366f1", defaultHourlyRate: 150, roundingMinutes: 15)
        let t = try store.ensureTask(clientId: c.id, name: "Develop Portal Create-Quote Page")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        _ = try store.saveTimeEntry(TimeEntry(clientId: c.id, taskId: t.id, startTime: t0, endTime: t0.addingTimeInterval(3600), notes: "Quote form, tests"))

        let backup = try store.backupManager.performBackupNow()
        #expect(FileManager.default.fileExists(atPath: backup.sqliteSnapshotPath))
        #expect(FileManager.default.fileExists(atPath: backup.csvPath))
        #expect(FileManager.default.fileExists(atPath: backup.ledgerCopyPath))

        let csvContent = try String(contentsOfFile: backup.csvPath, encoding: .utf8)
        #expect(csvContent.contains("Acme Corp"))
        #expect(csvContent.contains("\"Quote form, tests\""))
        #expect(csvContent.contains("150.00"))

        let entries = try store.fetchTimeEntries()
        let cMap = [c.id: c]
        let tMap = [t.id: t]
        let json = try ReportExporter.generateJSON(entries: entries, clientsById: cMap, tasksById: tMap)
        #expect(json.count > 50)
        let pdf = ReportExporter.generatePDF(entries: entries, clientsById: cMap, tasksById: tMap)
        #expect(String(decoding: pdf.prefix(4), as: UTF8.self) == "%PDF")
    }

    // MARK: - 9. Currency Formatting, JSON Redaction, Rule Restore, SQL Active Query & Soft-Delete Backup Lookup

    @Test("Currency formatting respects currency code and formats rates accurately")
    func testCurrencyFormatting() {
        #expect(HourhandFormatting.formatCurrency(1234.5, currencyCode: "USD").contains("1,234.50"))
        #expect(HourhandFormatting.formatRate(150, currencyCode: "USD") == "$150/hr")
        #expect(HourhandFormatting.formatRate(150.5, currencyCode: "USD") == "$150.50/hr")
        #expect(HourhandFormatting.formatCurrency(99.25, currencyCode: "EUR").contains("€"))
        #expect(HourhandFormatting.formatRate(120, currencyCode: "GBP").contains("£"))
        #expect(HourhandFormatting.formatRate(120, currencyCode: "GBP").hasSuffix("/hr"))
    }

    @Test("JSON export omits rates, amounts, and notes when disabled in ExportOptions")
    func testJSONExportRedaction() throws {
        let client = Client(name: "Secret Client", defaultHourlyRate: 250, roundingMinutes: 15)
        let task = TaskItem(clientId: client.id, name: "Audit")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let entry = TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: t0,
            endTime: t0.addingTimeInterval(3600),
            notes: "CONFIDENTIAL_NOTE"
        )

        let data = try ReportExporter.generateJSON(
            entries: [entry],
            clientsById: [client.id: client],
            tasksById: [task.id: task],
            options: ExportOptions(includeRatesAndTotals: false, includeNotes: false)
        )
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("hourlyRate"))
        #expect(!text.contains("\"amount\""))
        #expect(!text.contains("totalAmount"))
        #expect(!text.contains("CONFIDENTIAL_NOTE"))
        #expect(!text.contains("\"notes\""))
    }

    @Test("Automation rule soft-delete and restore round-trips through SQLite and ledger replay")
    func testRestoreAutomationRuleAndReplay() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let c = try store.ensureClient(name: "Acme Corp", colorHex: "#6366f1", defaultHourlyRate: 150, roundingMinutes: 15)
        let t = try store.ensureTask(clientId: c.id, name: "Feature Development")
        let rule = try store.ensureAutomationRule(name: "Auto · MyBot", botPattern: "ACME PORTAL", clientId: c.id, taskId: t.id)

        _ = try store.softDeleteAutomationRule(id: rule.id)
        #expect(try store.fetchAutomationRules().isEmpty)

        _ = try store.restoreAutomationRule(id: rule.id)
        #expect(try store.fetchAutomationRules().map(\.id) == [rule.id])

        let freshDB = try HourhandDatabase(url: tempDir.appendingPathComponent("replayed.sqlite3"))
        _ = try store.ledger.replay(into: freshDB)
        #expect(try freshDB.fetchAutomationRules().map(\.id) == [rule.id])
    }

    @Test("SQL-filtered fetchActiveTimeEntries excludes completed and soft-deleted entries")
    func testSQLFilteredFetchActiveTimeEntries() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let c = try store.ensureClient(name: "Globex", colorHex: "#34d399", defaultHourlyRate: 110, roundingMinutes: 15)
        let t1 = try store.ensureTask(clientId: c.id, name: "Task 1")
        let t2 = try store.ensureTask(clientId: c.id, name: "Task 2")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Completed entry
        _ = try store.saveTimeEntry(TimeEntry(clientId: c.id, taskId: t1.id, startTime: t0, endTime: t0.addingTimeInterval(600)))
        // Two active entries
        guard case .started(let active1) = try store.startTimer(clientId: c.id, taskId: t1.id, now: t0.addingTimeInterval(700)),
              case .started(let active2) = try store.startTimer(clientId: c.id, taskId: t2.id, now: t0.addingTimeInterval(800)) else {
            Issue.record("Expected both active timers to start")
            return
        }
        // Soft-delete active1
        _ = try store.softDeleteTimeEntry(id: active1.id)

        let active = try store.fetchActiveTimers()
        #expect(active.map(\.id) == [active2.id])
    }

    @Test("Backup CSV retains client/task names and rates for entries whose client was soft-deleted")
    func testBackupPreservesSoftDeletedClientMetadata() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let c = try store.ensureClient(name: "Legacy Co", colorHex: "#6366f1", defaultHourlyRate: 180, roundingMinutes: 15)
        let t = try store.ensureTask(clientId: c.id, name: "Migration")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        _ = try store.saveTimeEntry(TimeEntry(clientId: c.id, taskId: t.id, startTime: t0, endTime: t0.addingTimeInterval(3600)))

        _ = try store.softDeleteClient(id: c.id)

        let backup = try store.backupManager.performBackupNow()
        let csv = try String(contentsOfFile: backup.csvPath, encoding: .utf8)
        #expect(csv.contains("Legacy Co"))
        #expect(csv.contains("Migration"))
        #expect(csv.contains("180.00"))
    }

    // MARK: - 10. Exporter Time-Span Formats, Grouping, Total Math & Edge Cases

    @Test("Time-span formatting covers decimal (10.55), colon (10:33), and verbose (10 h 33 min)")
    func testTimeSpanFormats() {
        let tenHours33Min = (10 * 3600 + 33 * 60) as Int // 37980s = 10.55h
        #expect(ReportExporter.formatTimeSpan(seconds: Double(tenHours33Min), format: .decimal) == "10.55")
        #expect(ReportExporter.formatTimeSpan(seconds: Double(tenHours33Min), format: .colon) == "10:33")
        #expect(ReportExporter.formatTimeSpan(seconds: Double(tenHours33Min), format: .verbose) == "10 h 33 min")

        // Edge cases: 0, whole hours, minutes only, negative clamp
        #expect(ReportExporter.formatTimeSpan(seconds: 0, format: .decimal) == "0.00")
        #expect(ReportExporter.formatTimeSpan(seconds: 0, format: .colon) == "0:00")
        #expect(ReportExporter.formatTimeSpan(seconds: 0, format: .verbose) == "0 min")
        #expect(ReportExporter.formatTimeSpan(seconds: 7200, format: .verbose) == "2 h")
        #expect(ReportExporter.formatTimeSpan(seconds: 2700, format: .verbose) == "45 min")
        #expect(ReportExporter.formatTimeSpan(seconds: -120, format: .colon) == "0:00")
    }

    @Test("All grouping modes (chronological, byDay, byClient, byTask) sort and group accurately")
    func testAllExporterGroupingModes() {
        let cBeta = Client(name: "Beta Co", defaultHourlyRate: 100, roundingMinutes: 0)
        let cAlpha = Client(name: "Alpha Co", defaultHourlyRate: 200, roundingMinutes: 0)
        let tZebra = TaskItem(clientId: cBeta.id, name: "Zebra Spec")
        let tAudit = TaskItem(clientId: cAlpha.id, name: "Audit")

        let d1 = Date(timeIntervalSince1970: 1_700_000_000)
        let d2 = d1.addingTimeInterval(86_400)
        let e1 = TimeEntry(clientId: cBeta.id, taskId: tZebra.id, startTime: d1, endTime: d1.addingTimeInterval(3600))
        let e2 = TimeEntry(clientId: cAlpha.id, taskId: tAudit.id, startTime: d2, endTime: d2.addingTimeInterval(1800))

        let cMap = [cBeta.id: cBeta, cAlpha.id: cAlpha]
        let tMap = [tZebra.id: tZebra, tAudit.id: tAudit]

        let chronoRows = ReportExporter.buildRows(entries: [e2, e1], clientsById: cMap, tasksById: tMap, options: ExportOptions(grouping: .chronological))
        #expect(chronoRows.map(\.id) == [e1.id, e2.id])

        let clientRows = ReportExporter.buildRows(entries: [e1, e2], clientsById: cMap, tasksById: tMap, options: ExportOptions(grouping: .byClient))
        #expect(clientRows.map(\.clientName) == ["Alpha Co", "Beta Co"])

        let taskRows = ReportExporter.buildRows(entries: [e1, e2], clientsById: cMap, tasksById: tMap, options: ExportOptions(grouping: .byTask))
        #expect(taskRows.map(\.taskName) == ["Audit", "Zebra Spec"])

        // Summary respects chronological (no ## headers) vs grouped modes (with ## headers)
        let chronoSummary = ReportExporter.generateSummary(entries: [e2, e1], clientsById: cMap, tasksById: tMap, options: ExportOptions(grouping: .chronological, timeSpanFormat: .colon))
        #expect(!chronoSummary.contains("## "))
        #expect(chronoSummary.contains("1:30"))

        let taskSummary = ReportExporter.generateSummary(entries: [e1, e2], clientsById: cMap, tasksById: tMap, options: ExportOptions(grouping: .byTask, timeSpanFormat: .verbose))
        #expect(taskSummary.contains("## Audit"))
        #expect(taskSummary.contains("## Zebra Spec"))
        #expect(taskSummary.contains("1 h 30 min"))

        let daySummary = ReportExporter.generateSummary(entries: [e1, e2], clientsById: cMap, tasksById: tMap, options: ExportOptions(grouping: .byDay))
        #expect(daySummary.contains("## \(chronoRows[0].date)"))
    }

    @Test("Total row math avoids 4-decimal drift on repeating fractions and matches line amounts")
    func testTotalRowMathAndRounding() throws {
        let client = Client(name: "Exact Co", defaultHourlyRate: 100, roundingMinutes: 0)
        let task = TaskItem(clientId: client.id, name: "Consulting")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Three 20-minute entries: each is 0.3333h (rounded to 4dp) and $33.33, exact total time is 1.0000h
        let entries = (0..<3).map { i in
            let s = t0.addingTimeInterval(Double(i) * 3600)
            return TimeEntry(clientId: client.id, taskId: task.id, startTime: s, endTime: s.addingTimeInterval(1200))
        }
        let cMap = [client.id: client]
        let tMap = [task.id: task]

        let opts = ExportOptions(applyRounding: false, timeSpanFormat: .decimal, includeTotalRow: true, currencyCode: "USD")
        let jsonData = try ReportExporter.generateJSON(entries: entries, clientsById: cMap, tasksById: tMap, options: opts)
        let jsonObj = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        #expect((jsonObj?["totalHours"] as? Double) == 1.0)
        #expect((jsonObj?["totalAmount"] as? Double) == 99.99)
        #expect((jsonObj?["currencyCode"] as? String) == "USD")

        let csv = ReportExporter.generateCSV(entries: entries, clientsById: cMap, tasksById: tMap, options: opts)
        let totalLine = csv.split(separator: "\n").last.map(String.init) ?? ""
        #expect(totalLine.hasPrefix("Total,"))
        #expect(totalLine.contains(",60.00,60.00,1.0000,,99.99,"))

        let csvColon = ReportExporter.generateCSV(
            entries: entries,
            clientsById: cMap,
            tasksById: tMap,
            options: ExportOptions(applyRounding: false, timeSpanFormat: .colon, includeTotalRow: true, currencyCode: "EUR")
        )
        #expect(csvColon.contains("Amount (EUR)"))
        #expect(csvColon.contains(",0:20,"))
        #expect(csvColon.contains(",1:00,"))
    }

    @Test("CSV, JSON, Summary, and PDF handle commas, quotes, newlines, 0-entry, and multi-currency")
    func testExportEdgeCasesAndMultiCurrency() throws {
        let client = Client(name: "Smith, \"Jones\" & Co", defaultHourlyRate: 125, roundingMinutes: 15)
        let task = TaskItem(clientId: client.id, name: "API \"v2\", Phase 1\nSubtask")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let entry = TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: t0,
            endTime: t0.addingTimeInterval(2700), // 45 min
            notes: "Line 1, with \"quotes\"\nLine 2"
        )
        let cMap = [client.id: client]
        let tMap = [task.id: task]

        // 1. Special characters + EUR currency
        let eurOpts = ExportOptions(grouping: .byClient, timeSpanFormat: .verbose, includeTotalRow: true, currencyCode: "EUR")
        let csv = ReportExporter.generateCSV(entries: [entry], clientsById: cMap, tasksById: tMap, options: eurOpts)
        #expect(csv.contains("\"Smith, \"\"Jones\"\" & Co\""))
        #expect(csv.contains("\"API \"\"v2\"\", Phase 1\nSubtask\""))
        #expect(csv.contains("Amount (EUR)"))
        #expect(csv.contains("45 min"))

        let summary = ReportExporter.generateSummary(entries: [entry], clientsById: cMap, tasksById: tMap, options: eurOpts)
        #expect(summary.contains("€"))
        #expect(summary.contains("45 min"))

        let pdf = ReportExporter.generatePDF(entries: [entry], clientsById: cMap, tasksById: tMap, options: eurOpts)
        #expect(String(decoding: pdf.prefix(4), as: UTF8.self) == "%PDF")
        #expect(pdf.count > 400)

        // 2. 0-entry exports across all 4 formats
        let emptyOpts = ExportOptions(includeTotalRow: true, currencyCode: "GBP")
        let emptyCSV = ReportExporter.generateCSV(entries: [], clientsById: [:], tasksById: [:], options: emptyOpts)
        #expect(emptyCSV.contains("Amount (GBP)"))
        #expect(emptyCSV.contains("Total,"))

        let emptyJSON = try ReportExporter.generateJSON(entries: [], clientsById: [:], tasksById: [:], options: emptyOpts)
        let emptyObj = try JSONSerialization.jsonObject(with: emptyJSON) as? [String: Any]
        #expect((emptyObj?["rowCount"] as? Int) == 0)
        #expect((emptyObj?["totalHours"] as? Double) == 0)

        let emptySummary = ReportExporter.generateSummary(entries: [], clientsById: [:], tasksById: [:], options: emptyOpts)
        #expect(emptySummary.contains("No time entries."))
        #expect(emptySummary.contains("£"))

        let emptyPDF = ReportExporter.generatePDF(entries: [], clientsById: [:], tasksById: [:], options: emptyOpts)
        #expect(String(decoding: emptyPDF.prefix(4), as: UTF8.self) == "%PDF")

        // 3. Multi-page PDF pagination (55 entries with notes + total row)
        let manyEntries = (0..<55).map { idx in
            let s = t0.addingTimeInterval(Double(idx) * 3600)
            return TimeEntry(clientId: client.id, taskId: task.id, startTime: s, endTime: s.addingTimeInterval(1800), notes: "Note #\(idx)")
        }
        let multiPagePDF = ReportExporter.generatePDF(entries: manyEntries, clientsById: cMap, tasksById: tMap, options: eurOpts)
        #expect(String(decoding: multiPagePDF.prefix(4), as: UTF8.self) == "%PDF")
        #expect(multiPagePDF.count > pdf.count)
    }

    // MARK: - 11. Backup Snapshot Rotation Pruning

    @Test("BackupManager prunes old SQLite and CSV snapshots beyond maxSnapshots")
    func testBackupManagerPruningCapsDiskUsage() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("prune.sqlite3")
        let ledgerURL = tempDir.appendingPathComponent("prune-events.jsonl")
        let backupDir = tempDir.appendingPathComponent("prune-backups", isDirectory: true)

        let db = try HourhandDatabase(url: dbURL)
        let ledger = try EventLedger(url: ledgerURL)
        let manager = BackupManager(database: db, ledger: ledger, backupDirectory: backupDir, isICloud: false, maxSnapshots: 3)

        // Pre-populate 5 older synthetic dated snapshots
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        for i in 1...5 {
            let dbFile = backupDir.appendingPathComponent("hourhand-2025-01-0\(i)-120000.sqlite3")
            let csvFile = backupDir.appendingPathComponent("hourhand-entries-2025-01-0\(i)-120000.csv")
            try Data("old".utf8).write(to: dbFile)
            try Data("old".utf8).write(to: csvFile)
        }

        _ = try manager.performBackupNow()
        #expect(manager.snapshotCount() == 3)

        let contents = try FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
        let datedCSVs = contents.filter { $0.lastPathComponent.hasPrefix("hourhand-entries-2") && $0.pathExtension == "csv" }
        #expect(datedCSVs.count == 3)
        // Latest files always preserved
        #expect(FileManager.default.fileExists(atPath: backupDir.appendingPathComponent("hourhand-latest.sqlite3").path))
        #expect(FileManager.default.fileExists(atPath: backupDir.appendingPathComponent("hourhand-entries-latest.csv").path))
    }

    // MARK: - 12. Custom Export Column Titles

    @Test("Custom column titles flow through CSV, JSON, and PDF exports")
    func testCustomColumnTitlesAcrossExports() throws {
        let client = Client(name: "Acme Corp", defaultHourlyRate: 150, roundingMinutes: 15)
        let task = TaskItem(clientId: client.id, name: "API Integration")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let entry = TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: t0,
            endTime: t0.addingTimeInterval(3600),
            notes: "Implemented webhook handler"
        )
        let cMap = [client.id: client]
        let tMap = [task.id: task]

        let opts = ExportOptions(
            includeRatesAndTotals: true,
            includeNotes: true,
            applyRounding: true,
            grouping: .chronological,
            title: "Custom Columns Timesheet",
            timeSpanFormat: .decimal,
            includeTotalRow: true,
            currencyCode: "USD",
            includeStartTime: true,
            includeEndTime: true,
            includeClient: true,
            includeTask: true,
            includeWorkingTime: true,
            columnTitles: [
                .date: "Work Date",
                .client: "Account",
                .task: "Project",
                .description: "Deliverable",
                .workingTime: "Hours",
                .earnings: "Amount",
                .start: "   " // whitespace falls back to default "Start"
            ]
        )

        #expect(opts.columnTitle(for: .start) == "Start")
        #expect(opts.columnTitle(for: .description) == "Deliverable")

        // 1. CSV
        let csv = ReportExporter.generateCSV(entries: [entry], clientsById: cMap, tasksById: tMap, options: opts, referenceDate: t0)
        let headerLine = csv.components(separatedBy: "\n").first ?? ""
        #expect(headerLine.contains("Work Date"))
        #expect(headerLine.contains("Start"))
        #expect(headerLine.contains("Account"))
        #expect(headerLine.contains("Project"))
        #expect(headerLine.contains("Hours"))
        #expect(headerLine.contains("Amount"))
        #expect(headerLine.contains("Deliverable"))
        #expect(!headerLine.contains("Billable Hours"))
        #expect(!headerLine.contains("Notes"))

        // 2. JSON
        let jsonData = try ReportExporter.generateJSON(entries: [entry], clientsById: cMap, tasksById: tMap, options: opts, referenceDate: t0)
        let jsonObj = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        let titleMap = jsonObj?["columnTitles"] as? [String: String]
        #expect(titleMap?["description"] == "Deliverable")
        #expect(titleMap?["workingTime"] == "Hours")
        #expect(titleMap?["earnings"] == "Amount")
        #expect(titleMap?["start"] == nil) // whitespace-only omitted
        let jsonEntries = jsonObj?["entries"] as? [[String: Any]]
        let firstRow = jsonEntries?.first
        #expect((firstRow?["Work Date"] as? String) != nil)
        #expect((firstRow?["Account"] as? String) == "Acme Corp")
        #expect((firstRow?["Project"] as? String) == "API Integration")
        #expect((firstRow?["Deliverable"] as? String) == "Implemented webhook handler")
        #expect((firstRow?["Hours"] as? String) == "1.00")
        #expect((firstRow?["Amount"] as? Double) == 150.0)

        // 3. PDF
        let pdfData = ReportExporter.generatePDF(entries: [entry], clientsById: cMap, tasksById: tMap, options: opts, referenceDate: t0)
        #expect(String(decoding: pdfData.prefix(4), as: UTF8.self) == "%PDF")
        let pdfDoc = PDFDocument(data: pdfData)
        let pdfText = pdfDoc?.string ?? ""
        #expect(pdfText.contains("Work Date"))
        #expect(pdfText.contains("Account"))
        #expect(pdfText.contains("Project"))
        #expect(pdfText.contains("Hours"))
        #expect(pdfText.contains("Amount"))
        #expect(pdfText.contains("Deliverable: Implemented webhook handler"))
    }

    // MARK: - 13. Custom Export Column Order & Generic Export Filenames

    @Test("Custom columnOrder normalizes safely and flows through CSV, JSON, and PDF including Hours & Minutes split")
    func testCustomColumnOrderAcrossExports() throws {
        let client = Client(name: "Acme Corp", defaultHourlyRate: 150, roundingMinutes: 0)
        let task = TaskItem(clientId: client.id, name: "API Integration")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        // 1h 30m -> $225.00
        let entry = TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: t0,
            endTime: t0.addingTimeInterval(5400),
            notes: "Ordered export test"
        )
        let cMap = [client.id: client]
        let tMap = [task.id: task]

        // Duplicate & partial order should normalize safely with missing columns appended and .hours/.minutes after .workingTime
        let rawOrder: [ExportColumn] = [.earnings, .task, .workingTime, .task, .client, .date]
        let opts = ExportOptions(
            includeRatesAndTotals: true,
            includeNotes: true,
            applyRounding: false,
            grouping: .chronological,
            title: "Reordered Timesheet",
            timeSpanFormat: .decimal,
            includeTotalRow: true,
            currencyCode: "USD",
            includeStartTime: false,
            includeEndTime: false,
            includeClient: true,
            includeTask: true,
            includeWorkingTime: true,
            separateHoursMinutes: false,
            columnTitles: [
                .earnings: "Fee",
                .task: "Project",
                .workingTime: "Dur",
                .client: "Account",
                .date: "Day"
            ],
            columnOrder: rawOrder
        )

        // Normalization guarantees every ExportColumn appears once with custom prefix preserved
        #expect(opts.columnOrder.count == ExportColumn.allCases.count)
        #expect(Set(opts.columnOrder) == Set(ExportColumn.allCases))
        #expect(opts.activeColumns() == [.earnings, .task, .workingTime, .client, .date, .description])

        // 1. CSV header & row order
        let csv = ReportExporter.generateCSV(entries: [entry], clientsById: cMap, tasksById: tMap, options: opts, referenceDate: t0)
        let csvLines = csv.components(separatedBy: "\n").filter { !$0.isEmpty }
        let headerFields = csvLines[0].components(separatedBy: ",")
        let feeIdx = headerFields.firstIndex(of: "Fee")
        let projIdx = headerFields.firstIndex(of: "Project")
        let durIdx = headerFields.firstIndex(of: "Dur")
        let acctIdx = headerFields.firstIndex(of: "Account")
        let dayIdx = headerFields.firstIndex(of: "Day")
        #expect(feeIdx != nil && projIdx != nil && durIdx != nil && acctIdx != nil && dayIdx != nil)
        if let f = feeIdx, let p = projIdx, let d = durIdx, let a = acctIdx, let dy = dayIdx {
            #expect(f < p && p < d && d < a && a < dy)
        }
        let totalFields = csvLines.last?.components(separatedBy: ",") ?? []
        #expect(totalFields[feeIdx ?? 0] == "225.00")
        #expect(totalFields[projIdx ?? 0] == "Total")

        // 2. JSON columnOrder metadata & ordered row keys
        let jsonData = try ReportExporter.generateJSON(entries: [entry], clientsById: cMap, tasksById: tMap, options: opts, referenceDate: t0)
        let jsonText = String(decoding: jsonData, as: UTF8.self)
        let jsonObj = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        #expect((jsonObj?["columnOrder"] as? [String]) == ["earnings", "task", "workingTime", "client", "date", "description"])
        if let entriesStart = jsonText.range(of: "\"entries\"")?.upperBound {
            let entriesSlice = String(jsonText[entriesStart...])
            let rFee = entriesSlice.range(of: "\"Fee\"")
            let rProj = entriesSlice.range(of: "\"Project\"")
            let rDur = entriesSlice.range(of: "\"Dur\"")
            let rAcct = entriesSlice.range(of: "\"Account\"")
            let rDay = entriesSlice.range(of: "\"Day\"")
            #expect(rFee != nil && rProj != nil && rDur != nil && rAcct != nil && rDay != nil)
            if let f = rFee, let p = rProj, let d = rDur, let a = rAcct, let dy = rDay {
                #expect(f.lowerBound < p.lowerBound && p.lowerBound < d.lowerBound && d.lowerBound < a.lowerBound && a.lowerBound < dy.lowerBound)
            }
        } else {
            Issue.record("Expected entries array in JSON output")
        }

        // 3. PDF header column order & totals
        let pdfData = ReportExporter.generatePDF(entries: [entry], clientsById: cMap, tasksById: tMap, options: opts, referenceDate: t0)
        #expect(String(decoding: pdfData.prefix(4), as: UTF8.self) == "%PDF")
        let pdfText = PDFDocument(data: pdfData)?.string ?? ""
        let pFee = pdfText.range(of: "Fee")
        let pProj = pdfText.range(of: "Project")
        let pDur = pdfText.range(of: "Dur")
        let pAcct = pdfText.range(of: "Account")
        let pDay = pdfText.range(of: "Day")
        #expect(pFee != nil && pProj != nil && pDur != nil && pAcct != nil && pDay != nil)
        if let f = pFee, let p = pProj, let d = pDur, let a = pAcct, let dy = pDay {
            #expect(f.lowerBound < p.lowerBound && p.lowerBound < d.lowerBound && d.lowerBound < a.lowerBound && a.lowerBound < dy.lowerBound)
        }
        #expect(pdfText.contains("$225.00"))
        #expect(pdfText.contains("Total"))

        // 4. Hours & Minutes split respects workingTime position in columnOrder across CSV, JSON, and PDF
        var splitOpts = opts
        splitOpts.separateHoursMinutes = true
        #expect(splitOpts.activeColumns() == [.earnings, .task, .hours, .minutes, .client, .date, .description])

        let splitCSV = ReportExporter.generateCSV(entries: [entry], clientsById: cMap, tasksById: tMap, options: splitOpts, referenceDate: t0)
        let splitCSVLines = splitCSV.components(separatedBy: "\n").filter { !$0.isEmpty }
        let splitHeaders = splitCSVLines[0].components(separatedBy: ",")
        let hIdx = splitHeaders.firstIndex(of: "Hours")
        let mIdx = splitHeaders.firstIndex(of: "Minutes")
        let sProjIdx = splitHeaders.firstIndex(of: "Project")
        let sAcctIdx = splitHeaders.firstIndex(of: "Account")
        #expect(hIdx != nil && mIdx != nil && sProjIdx != nil && sAcctIdx != nil)
        if let p = sProjIdx, let h = hIdx, let m = mIdx, let a = sAcctIdx {
            #expect(p < h && h < m && m < a)
        }
        let splitRowFields = splitCSVLines[1].components(separatedBy: ",")
        #expect(splitRowFields[hIdx ?? 0] == "1")
        #expect(splitRowFields[mIdx ?? 0] == "30")

        let splitJSONData = try ReportExporter.generateJSON(entries: [entry], clientsById: cMap, tasksById: tMap, options: splitOpts, referenceDate: t0)
        let splitJSONObj = try JSONSerialization.jsonObject(with: splitJSONData) as? [String: Any]
        #expect((splitJSONObj?["columnOrder"] as? [String]) == ["earnings", "task", "hours", "minutes", "client", "date", "description"])
        let splitEntries = splitJSONObj?["entries"] as? [[String: Any]]
        #expect((splitEntries?.first?["hours"] as? Int) == 1)
        #expect((splitEntries?.first?["minutes"] as? Int) == 30)

        let splitPDF = ReportExporter.generatePDF(entries: [entry], clientsById: cMap, tasksById: tMap, options: splitOpts, referenceDate: t0)
        let splitPDFText = PDFDocument(data: splitPDF)?.string ?? ""
        #expect(splitPDFText.contains("Hours"))
        #expect(splitPDFText.contains("Minutes"))
    }

    @Test("Suggested export filenames are generic, client-aware, sanitized, and never include app name")
    func testSuggestedExportFilenames() {
        let cAcme = Client(name: "Acme Corp", defaultHourlyRate: 150, roundingMinutes: 15)
        let cGlobex = Client(name: "Globex", defaultHourlyRate: 110, roundingMinutes: 15)
        let cThird = Client(name: "Acme/Corp:Q1\\2026\nLabs", defaultHourlyRate: 120, roundingMinutes: 15)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let eAcme = TimeEntry(clientId: cAcme.id, taskId: "t1", startTime: t0, endTime: t0.addingTimeInterval(3600))
        let eGlobex = TimeEntry(clientId: cGlobex.id, taskId: "t2", startTime: t0, endTime: t0.addingTimeInterval(3600))
        let eThird = TimeEntry(clientId: cThird.id, taskId: "t3", startTime: t0, endTime: t0.addingTimeInterval(3600))
        let cMap = [cAcme.id: cAcme, cGlobex.id: cGlobex, cThird.id: cThird]

        // 0 entries
        let fEmpty = ReportExporter.suggestedFilename(entries: [], clientsById: cMap, periodLabel: "Dec 2026", format: .csv)
        #expect(fEmpty == "Time Log - Dec 2026.csv")
        #expect(!fEmpty.localizedCaseInsensitiveContains("hourhand"))

        // 1 client
        let fOne = ReportExporter.suggestedFilename(entries: [eAcme], clientsById: cMap, periodLabel: "Dec 2026", format: .csv)
        #expect(fOne == "Time Log - Acme Corp - Dec 2026.csv")

        // 2 clients
        let fTwo = ReportExporter.suggestedFilename(entries: [eAcme, eGlobex], clientsById: cMap, periodLabel: "Dec 2026", format: .pdf)
        #expect(fTwo == "Time Log - Acme Corp & Globex - Dec 2026.pdf")

        // 3+ clients
        let fMany = ReportExporter.suggestedFilename(entries: [eAcme, eGlobex, eThird], clientsById: cMap, periodLabel: "Dec 2026", format: .csv)
        #expect(fMany == "Time Log - All Clients - Dec 2026.csv")

        // Sanitization of invalid filename characters
        let fSanitized = ReportExporter.suggestedFilename(entries: [eThird], clientsById: cMap, periodLabel: "12/01:2026\\End\n", format: .json)
        #expect(!fSanitized.contains("/"))
        #expect(!fSanitized.contains(":"))
        #expect(!fSanitized.contains("\\"))
        #expect(!fSanitized.contains("\n"))
        #expect(fSanitized.hasSuffix(".json"))
        #expect(!fSanitized.localizedCaseInsensitiveContains("hourhand"))
    }
}
