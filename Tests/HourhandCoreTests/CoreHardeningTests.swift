import Foundation
import SQLite3
import Testing
@testable import HourhandCore

@Suite("Core Hardening Tests")
struct CoreHardeningTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hourhand-hardening-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeStore(in dir: URL) throws -> HourhandStore {
        try HourhandStore(
            databaseURL: dir.appendingPathComponent("hourhand.sqlite3"),
            ledgerURL: dir.appendingPathComponent("events.jsonl"),
            backupDirectory: dir.appendingPathComponent("Backups", isDirectory: true),
            isICloudBackup: false,
            autoScheduleBackup: false
        )
    }

    // MARK: - P0-1: Thread-safe ISO8601DateFormatter

    @Test("Concurrent HourhandFormatting.formatISO and parseISO are thread-safe and preserve milliseconds")
    func testConcurrentISOFormatting() async {
        let baseDate = Date(timeIntervalSince1970: 1_765_839_600.456)
        await withTaskGroup(of: Bool.self) { group in
            for i in 0..<64 {
                group.addTask {
                    for j in 0..<25 {
                        let d = baseDate.addingTimeInterval(Double(i * 10 + j) + 0.123)
                        let s = HourhandFormatting.formatISO(d)
                        guard let parsed = HourhandFormatting.parseISO(s) else { return false }
                        if abs(parsed.timeIntervalSince1970 - d.timeIntervalSince1970) > 0.002 {
                            return false
                        }
                    }
                    return true
                }
            }
            for await ok in group {
                #expect(ok)
            }
        }
    }

    // MARK: - P0-3 & P1-7: Self-contained DELETE-mode backups, sidecar cleanup & serialized backup

    @Test("Backup converts snapshot to DELETE journal mode, cleans stale WAL/SHM sidecars, and serializes concurrent runs")
    func testBackupSelfContainedAndSidecarCleanup() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        let client = try store.ensureClient(name: "Backup Co", colorHex: "#22c55e", defaultHourlyRate: 150, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Work")
        let t0 = Date(timeIntervalSince1970: 1_765_800_000)
        _ = try store.saveTimeEntry(TimeEntry(clientId: client.id, taskId: task.id, startTime: t0, endTime: t0.addingTimeInterval(1800), notes: "Backup check"))

        let backupDir = store.backupManager.backupDirectory
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)

        // Plant stale orphaned -wal and -shm sidecars (simulating live iCloud defect)
        let staleWal = backupDir.appendingPathComponent("hourhand-latest.sqlite3-wal")
        let staleShm = backupDir.appendingPathComponent("hourhand-latest.sqlite3-shm")
        let orphanWal = backupDir.appendingPathComponent("hourhand-2026-01-01-000000.sqlite3-wal")
        let orphanShm = backupDir.appendingPathComponent("hourhand-2026-01-01-000000.sqlite3-shm")
        for url in [staleWal, staleShm, orphanWal, orphanShm] {
            try Data("stale".utf8).write(to: url)
        }

        let result = try store.backupManager.performBackupNow()

        // All stale/orphaned sidecars must be removed
        let remaining = try FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
        let sidecars = remaining.filter { $0.lastPathComponent.hasSuffix("-wal") || $0.lastPathComponent.hasSuffix("-shm") }
        #expect(sidecars.isEmpty)

        // Verify snapshot SQLite journal_mode is DELETE (not WAL)
        var handle: OpaquePointer?
        #expect(sqlite3_open_v2(result.sqliteSnapshotPath, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { if let handle { sqlite3_close(handle) } }
        var stmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(handle, "PRAGMA journal_mode;", -1, &stmt, nil) == SQLITE_OK)
        defer { if let stmt { sqlite3_finalize(stmt) } }
        #expect(sqlite3_step(stmt) == SQLITE_ROW)
        let mode = String(cString: sqlite3_column_text(stmt, 0)).lowercased()
        #expect(mode == "delete")

        // Verify latest DB bytes match snapshot bytes (single-backup + atomic copy)
        let snapData = try Data(contentsOf: URL(fileURLWithPath: result.sqliteSnapshotPath))
        let latestData = try Data(contentsOf: backupDir.appendingPathComponent("hourhand-latest.sqlite3"))
        #expect(snapData == latestData)
    }

    @Test("Concurrent performBackupNow calls are serialized safely")
    func testConcurrentBackupsSerialized() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        _ = try store.ensureClient(name: "Concurrent Co", colorHex: "#3b82f6", defaultHourlyRate: 100, roundingMinutes: 15)

        let backupManager = store.backupManager
        try await withThrowingTaskGroup(of: BackupResult.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    try backupManager.performBackupNow()
                }
            }
            var count = 0
            for try await res in group {
                #expect(FileManager.default.fileExists(atPath: res.sqliteSnapshotPath))
                count += 1
            }
            #expect(count == 4)
        }
    }

    // MARK: - P0-4 & P1-8: EventLedger flock, millisecond preservation, atomic replay & payload verify

    @Test("EventLedger preserves milliseconds, decodes legacy whole-second dates, and validates inner payloads")
    func testLedgerMillisecondsAndVerify() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledgerURL = dir.appendingPathComponent("events.jsonl")
        let ledger = try EventLedger(url: ledgerURL)

        let preciseDate = Date(timeIntervalSince1970: 1_765_839_600.789)
        let client = Client(name: "Precision Co", createdAt: preciseDate, updatedAt: preciseDate)
        try ledger.append(type: .upsertClient, entityType: "client", entityId: client.id, entity: client)

        let check = ledger.verify()
        #expect(check.valid)
        #expect(check.count == 1)

        // Replay into fresh DB and verify millisecond timestamp preserved
        let replayDB = try HourhandDatabase(url: dir.appendingPathComponent("replayed.sqlite3"))
        let replayed = try ledger.replay(into: replayDB)
        #expect(replayed == 1)
        let fetched = try replayDB.fetchClients()
        #expect(fetched.count == 1)
        #expect(abs(fetched[0].createdAt.timeIntervalSince1970 - preciseDate.timeIntervalSince1970) < 0.002)

        // Append a legacy whole-second ISO8601 event line and verify it still decodes
        let legacyPayload = Data("{\"id\":\"legacy-c1\",\"name\":\"Legacy Co\",\"colorHex\":\"#000000\",\"defaultHourlyRate\":100,\"roundingMinutes\":15,\"isArchived\":false,\"createdAt\":\"2026-12-15T12:00:00Z\",\"updatedAt\":\"2026-12-15T12:00:00Z\"}".utf8)
        let legacyEvent = """
        {"entityId":"legacy-c1","entityType":"client","id":"ev-legacy","payload":"\(legacyPayload.base64EncodedString())","timestamp":"2026-12-15T12:00:00Z","type":"client.upsert"}\n
        """
        let handle = try FileHandle(forWritingTo: ledgerURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(legacyEvent.utf8))
        try handle.close()

        let check2 = ledger.verify()
        #expect(check2.valid)
        #expect(check2.count == 2)

        // Append a corrupted inner payload and verify that verify() catches it
        let badPayload = Data("{\"broken\":true}".utf8).base64EncodedString()
        let badEvent = """
        {"entityId":"bad-1","entityType":"client","id":"ev-bad","payload":"\(badPayload)","timestamp":"2026-12-15T12:00:01Z","type":"client.upsert"}\n
        """
        let handle2 = try FileHandle(forWritingTo: ledgerURL)
        try handle2.seekToEnd()
        try handle2.write(contentsOf: Data(badEvent.utf8))
        try handle2.close()

        let check3 = ledger.verify()
        #expect(!check3.valid)
        #expect(check3.error?.contains("Invalid payload") == true)
    }

    @Test("EventLedger handles concurrent large-payload appends without line interleaving")
    func testLedgerConcurrentLargeAppends() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledger = try EventLedger(url: dir.appendingPathComponent("concurrent.jsonl"))
        let bigNote = String(repeating: "A", count: 8192)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<20 {
                group.addTask {
                    let entry = TimeEntry(
                        id: "e-\(i)",
                        clientId: "c-1",
                        taskId: "t-1",
                        notes: "\(i)-\(bigNote)"
                    )
                    try ledger.append(type: .upsertEntry, entityType: "time_entry", entityId: entry.id, entity: entry)
                }
            }
            try await group.waitForAll()
        }

        let check = ledger.verify()
        #expect(check.valid)
        #expect(check.count == 20)
    }

    // MARK: - P1-1 & P1-2: Reentrant savepoint transactions & skip redundant schema migration

    @Test("HourhandDatabase supports nested savepoint transactions and rolls back inner failures cleanly")
    func testNestedSavepointTransactions() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try HourhandDatabase(url: dir.appendingPathComponent("tx.sqlite3"))
        let c1 = Client(id: "c1", name: "Outer Client")
        let c2 = Client(id: "c2", name: "Inner Rolled Back")

        enum TestErr: Error { case boom }

        try db.transaction {
            try db.upsertClient(c1)
            do {
                try db.transaction {
                    try db.upsertClient(c2)
                    throw TestErr.boom
                }
            } catch TestErr.boom {
                // Inner savepoint rolled back; outer should continue
            }
        }

        let clients = try db.fetchClients()
        #expect(clients.map(\.id) == ["c1"])
    }

    @Test("HourhandDatabase skips redundant schema_version write on reopen")
    func testSkipRedundantSchemaMigration() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("readonly-check.sqlite3")
        do {
            let db1 = try HourhandDatabase(url: dbURL)
            #expect(db1.getMeta(key: "schema_version") == "1")
        }

        // Reopen and verify schema_version is still 1 without needing a write
        let db2 = try HourhandDatabase(url: dbURL)
        #expect(db2.getMeta(key: "schema_version") == "1")
        #expect(db2.verifyIntegrity().ok)
    }

    // MARK: - P1-4: BillingCalculator floating-point epsilon

    @Test("BillingCalculator.billableSeconds avoids floating-point boundary jumps and handles non-finite values")
    func testBillingRoundingEpsilon() {
        // 900.1 + 0.2 - 0.3 = 900.0000000000001 in IEEE-754
        let noisy15Min = 900.1 + 0.2 - 0.3
        #expect(BillingCalculator.billableSeconds(rawSeconds: noisy15Min, roundingMinutes: 15) == 900)

        // Pure float dust near 0 should not jump to 15 min
        let dust = 0.1 + 0.2 - 0.3
        #expect(BillingCalculator.billableSeconds(rawSeconds: dust, roundingMinutes: 15) == 0)

        // Genuine 1 second over 15 min still rounds up to 30 min
        #expect(BillingCalculator.billableSeconds(rawSeconds: 901, roundingMinutes: 15) == 1800)

        // Non-finite inputs return 0 safely
        #expect(BillingCalculator.billableSeconds(rawSeconds: .nan, roundingMinutes: 15) == 0)
        #expect(BillingCalculator.billableSeconds(rawSeconds: .infinity, roundingMinutes: 15) == 0)
    }

    // MARK: - P1-6: ISO-4217 currency fraction digits

    @Test("HourhandFormatting.formatCurrency respects zero-decimal (JPY) and three-decimal (KWD) currencies")
    func testCurrencyFractionDigits() {
        let jpy = HourhandFormatting.formatCurrency(1500, currencyCode: "JPY")
        #expect(!jpy.contains(".00"))
        #expect(jpy.contains("1,500") || jpy.contains("1500"))

        let usd = HourhandFormatting.formatCurrency(12.5, currencyCode: "USD")
        #expect(usd.contains("12.50"))

        let kwd = HourhandFormatting.formatCurrency(12.5, currencyCode: "KWD")
        #expect(kwd.contains("12.500"))
    }

    // MARK: - P2-1: DurationParser & Formatting edge cases

    @Test("DurationParser rejects invalid colon minutes/seconds, trailing commas, and unseparated decimals")
    func testDurationParserHardening() {
        #expect(DurationParser.parseSeconds("1:75") == nil)
        #expect(DurationParser.parseSeconds("0:60") == nil)
        #expect(DurationParser.parseSeconds("1:30:60") == nil)
        #expect(DurationParser.parseSeconds("1h 30m,,,") == nil)
        #expect(DurationParser.parseSeconds(", 1h") == nil)
        #expect(DurationParser.parseSeconds("1h.5") == nil)

        // Valid comma-separated and shorthand still work
        #expect(DurationParser.parseSeconds("1h, 30m") == 5400)
        #expect(DurationParser.parseSeconds("1h 30") == 5400)

        // Non-finite safety on formatters
        #expect(DurationParser.formatHHMM(.nan) == "00:00")
        #expect(DurationParser.formatHHMM(.infinity) == "00:00")
        #expect(HourhandFormatting.formatClock(.nan) == "00:00:00")
        #expect(HourhandFormatting.formatCompactClock(.infinity) == "00:00")
        #expect(HourhandFormatting.formatHoursMinutes(.nan) == "0 min")
        #expect(HourhandFormatting.formatDecimalHours(.infinity) == "0.00 h")
    }

    // MARK: - P2-3: Soft-deleting client/task stops active timers & hides orphaned rules

    @Test("Soft-deleting a client or task stops its active timers and hides referencing automation rules")
    func testSoftDeleteStopsTimersAndHidesRules() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        let client = try store.ensureClient(name: "DeleteMe Co", colorHex: "#ef4444", defaultHourlyRate: 100, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Active Work")
        _ = try store.ensureAutomationRule(name: "Rule A", botPattern: "BOT-A", clientId: client.id, taskId: task.id)
        _ = try store.startTimer(clientId: client.id, taskId: task.id)

        #expect(try store.fetchActiveTimers().count == 1)
        #expect(try store.fetchAutomationRules().count == 1)

        try store.softDeleteClient(id: client.id)

        #expect(try store.fetchActiveTimers().isEmpty)
        #expect(try store.fetchAutomationRules().isEmpty)
        #expect(try store.fetchAutomationRules(includeDeleted: true).count == 1)

        // Test task soft-delete stops active timer too
        try store.restoreClient(id: client.id)
        _ = try store.startTimer(clientId: client.id, taskId: task.id)
        #expect(try store.fetchActiveTimers().count == 1)
        try store.softDeleteTask(id: task.id)
        #expect(try store.fetchActiveTimers().isEmpty)
        #expect(try store.fetchAutomationRules().isEmpty)
    }

    // MARK: - P0-5, P1-9, P2-5: orca-watcher.py logic verification

    @Test("orca-watcher.py produces collision-free source keys, rejects child folder-workspaces, and unique event IDs")
    func testOrcaWatcherPythonLogic() throws {
        let scriptPath = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Scripts/orca-watcher.py")

        let pythonSnippet = """
        import importlib.util, sys
        spec = importlib.util.spec_from_file_location("orca_watcher", sys.argv[1])
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)

        # 1. Unique bot -> clean botPattern
        r_single = {"id": "11111111-aaaa", "name": "Single", "botPattern": "MYBOT", "worktreePattern": ""}
        assert mod.rule_source_key(r_single, {"mybot": 1}) == "MYBOT"

        # 2. Multi-rule same bot -> disambiguated non-empty keys
        r_a = {"id": "aaaaaaaa-1111", "name": "Bot Repo A", "botPattern": "MYBOT", "worktreePattern": "repo-a"}
        r_b = {"id": "bbbbbbbb-2222", "name": "Bot Repo B", "botPattern": "MYBOT", "worktreePattern": "repo-b"}
        k_a = mod.rule_source_key(r_a, {"mybot": 2})
        k_b = mod.rule_source_key(r_b, {"mybot": 2})
        assert k_a and k_b and k_a != k_b

        # 3. Worktree-only rule (empty botPattern) -> non-empty key
        r_wt = {"id": "cccccccc-3333", "name": "Worktree Only", "botPattern": "", "worktreePattern": "client-x"}
        k_wt = mod.rule_source_key(r_wt, {})
        assert k_wt and "cccccccc" in k_wt

        # 4. includeSpawnedWorkers=False rejects child folder-workspace with parentWorktreeId
        child_wt = {"bot": "MYBOT", "repo": "other", "workspaceKind": "folder-workspace", "displayName": "worker", "path": "/tmp/w", "branch": "main", "parentWorktreeId": "parent-123"}
        rule_no_workers = {"botPattern": "MYBOT", "worktreePattern": "", "includeSpawnedWorkers": False}
        assert mod.worktree_matches_rule(child_wt, rule_no_workers) is False

        # 5. append_event creates unique IDs even in same millisecond
        st = {}
        mod.append_event(st, "R1", "B1", "started", "d1")
        mod.append_event(st, "R2", "B2", "started", "d2")
        assert st["recentEvents"][0]["id"] != st["recentEvents"][1]["id"]
        print("OK")
        """

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-c", pythonSnippet, scriptPath.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        try proc.run()
        proc.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(proc.terminationStatus == 0, "Python watcher test failed: \(out)")
        #expect(out.contains("OK"))
    }

    // MARK: - P0-4: Atomic DB + Ledger rollback on ledger write failure

    @Test("HourhandStore rolls back SQLite write if EventLedger append fails")
    func testAtomicDBLedgerRollback() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        let c1 = try store.ensureClient(name: "Good Client", colorHex: "#22c55e", defaultHourlyRate: 100, roundingMinutes: 15)
        #expect(try store.fetchClients().count == 1)

        // Replace events.jsonl with a directory so open(..., O_WRONLY) fails with EISDIR
        try FileManager.default.removeItem(at: store.ledger.url)
        try FileManager.default.createDirectory(at: store.ledger.url, withIntermediateDirectories: true)

        var didThrow = false
        do {
            _ = try store.saveClient(Client(name: "Should Roll Back"))
        } catch {
            didThrow = true
        }
        #expect(didThrow)

        // SQLite must NOT contain the rolled-back client
        let clients = try store.fetchClients()
        #expect(clients.map(\.id) == [c1.id])
    }

    // MARK: - P1-3, P1-10, P2-5: hourhand-cli flag validation, export --to inclusive, --backup-now & seed counts

    @Test("hourhand-cli validates numeric flags, handles -- values, inclusive --to dates, unknown --client, --backup-now, and seed counts")
    func testCLIIntegrationHardening() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let candidatePaths = [
            repoRoot.appendingPathComponent(".build/out/Products/Debug/hourhand-cli"),
            repoRoot.appendingPathComponent(".build/debug/hourhand-cli"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/hourhand-cli"),
        ]
        guard let cliURL = candidatePaths.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            return
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbPath = dir.appendingPathComponent("cli.sqlite3").path
        let ledgerPath = dir.appendingPathComponent("events.jsonl").path
        let backupDir = dir.appendingPathComponent("Backups", isDirectory: true)

        func runCLI(_ args: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
            let proc = Process()
            proc.executableURL = cliURL
            proc.arguments = args + ["--db", dbPath, "--ledger", ledgerPath, "--backup-dir", backupDir.path]
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            try proc.run()
            proc.waitUntilExit()
            let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (proc.terminationStatus, out, err)
        }

        // 1. Seed file idempotency: first run creates 1/1/1, second run creates 0/0/0
        let seedFile = dir.appendingPathComponent("seed.json")
        let seedJSON = """
        {
          "clients": [
            { "name": "CLI Client", "defaultHourlyRate": 100, "roundingMinutes": 15, "tasks": [{ "name": "Dev" }] }
          ],
          "rules": [
            { "name": "Rule 1", "botPattern": "BOT1", "clientName": "CLI Client", "taskName": "Dev" }
          ]
        }
        """
        try Data(seedJSON.utf8).write(to: seedFile)

        let seed1 = try runCLI(["seed", "--file", seedFile.path])
        #expect(seed1.status == 0)
        #expect(seed1.stdout.contains("SEEDED clients=1 tasks=1 rules=1"))

        let seed2 = try runCLI(["seed", "--file", seedFile.path])
        #expect(seed2.status == 0)
        #expect(seed2.stdout.contains("SEEDED clients=0 tasks=0 rules=0"))

        // 2. Invalid and negative numeric flags fail with exit code 1
        let badRounding = try runCLI(["start", "--client", "CLI Client", "--task", "Dev", "--rounding", "abc"])
        #expect(badRounding.status == 1)
        let negRate = try runCLI(["add", "--client", "CLI Client", "--task", "Dev", "--start", "2026-12-15T10:00:00Z", "--end", "2026-12-15T11:00:00Z", "--rate", "-5"])
        #expect(negRate.status == 1)
        let negTrim = try runCLI(["stop", "--trim-idle-seconds", "-10"])
        #expect(negTrim.status == 1)

        // 3. --note value starting with "--" is preserved, and --backup-now triggers backup
        let addRes = try runCLI([
            "add", "--client", "CLI Client", "--task", "Dev",
            "--start", "2026-12-15T14:00:00", "--end", "2026-12-15T15:00:00",
            "--note", "--fix double-dash note", "--backup-now",
        ])
        #expect(addRes.status == 0, "add failed: \(addRes.stderr)")
        let backupFiles = (try? FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)) ?? []
        #expect(backupFiles.contains(where: { $0.lastPathComponent == "hourhand-latest.sqlite3" }))

        // 4. export --to YYYY-MM-DD includes entries on that day (14:00 local time)
        let csvOut = dir.appendingPathComponent("out.csv")
        let expRes = try runCLI([
            "export", "--format", "csv", "--out", csvOut.path,
            "--from", "2026-12-15", "--to", "2026-12-15",
        ])
        #expect(expRes.status == 0, "export failed: \(expRes.stderr)")
        #expect(expRes.stdout.contains("EXPORTED 1 entries"))
        let csvText = try String(contentsOf: csvOut, encoding: .utf8)
        #expect(csvText.contains("--fix double-dash note"))

        // 5. export --client <unknown> fails with non-zero exit code
        let badClientExp = try runCLI([
            "export", "--format", "csv", "--out", dir.appendingPathComponent("bad.csv").path,
            "--client", "NonExistentClient",
        ])
        #expect(badClientExp.status == 1)
    }
}
