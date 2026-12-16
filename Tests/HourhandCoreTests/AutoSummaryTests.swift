import Foundation
import Testing
@testable import HourhandCore

@Suite("Auto-Tracker Work Summarization & CLI Stop Note Tests")
struct AutoSummaryTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // HourhandCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hourhand-auto-summary-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func locateCLIBinary() throws -> URL {
        let root = Self.repoRoot
        let candidates = [
            root.appendingPathComponent(".build/out/Products/Debug/hourhand-cli"),
            root.appendingPathComponent(".build/debug/hourhand-cli"),
            root.appendingPathComponent(".build/arm64-apple-macosx/debug/hourhand-cli"),
            root.appendingPathComponent(".build/x86_64-apple-macosx/debug/hourhand-cli"),
        ]
        for candidate in candidates {
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        let sibling = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
            .appendingPathComponent("hourhand-cli")
        if FileManager.default.isExecutableFile(atPath: sibling.path) {
            return sibling
        }
        throw NSError(
            domain: "AutoSummaryTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Could not locate built hourhand-cli binary under .build/"]
        )
    }

    private func runProcess(
        executable: String,
        arguments: [String],
        cwd: URL? = nil
    ) throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        if let cwd {
            proc.currentDirectoryURL = cwd
        }
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (proc.terminationStatus, stdout, stderr)
    }

    @Test("hourhand-cli stop --note updates auto-tracked entry notes atomically in SQLite and events.jsonl")
    func testCLIStopNoteUpdatesAutoEntryAtomically() throws {
        let cli = try locateCLIBinary()
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("summary.sqlite3")
        let ledgerURL = dir.appendingPathComponent("events.jsonl")
        let store = try HourhandStore(
            databaseURL: dbURL,
            ledgerURL: ledgerURL,
            backupDirectory: dir.appendingPathComponent("Backups", isDirectory: true),
            isICloudBackup: false,
            autoScheduleBackup: false
        )
        let client = try store.ensureClient(name: "Acme Corp", colorHex: "#6366f1", defaultHourlyRate: 150, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Develop Portal Create-Quote Page")

        let startOutcome = try store.startTimer(
            clientId: client.id,
            taskId: task.id,
            isAuto: true,
            source: "ACME PORTAL",
            notes: "Develop Portal Create-Quote Page"
        )
        guard case .started(let startedEntry) = startOutcome else {
            Issue.record("Expected auto timer to start")
            return
        }

        let summary = "Portal: Fix quote line-item tax calculation"
        let res = try runProcess(
            executable: cli.path,
            arguments: [
                "stop",
                "--db", dbURL.path,
                "--id", startedEntry.id,
                "--source", "ACME PORTAL",
                "--note", summary,
            ]
        )
        #expect(res.exitCode == 0, "stderr: \(res.stderr)")
        #expect(res.stdout.hasPrefix("STOPPED \(startedEntry.id)"))

        // Verify SQLite updated
        let entries = try store.fetchTimeEntries()
        let stopped = try #require(entries.first(where: { $0.id == startedEntry.id }))
        #expect(stopped.endTime != nil)
        #expect(stopped.notes == summary)

        // Verify events.jsonl ledger recorded the updated note atomically
        let ledger = try EventLedger(url: ledgerURL)
        let events = try ledger.readAllEvents()
        let lastEvent = try #require(events.last)
        #expect(lastEvent.type == .upsertEntry)
        #expect(lastEvent.entityId == startedEntry.id)
        let payloadJSON = try #require(String(data: lastEvent.payload, encoding: .utf8))
        #expect(payloadJSON.contains(summary), "Expected latest events.jsonl payload to contain summary note")
    }

    @Test("hourhand-cli stop --notes alias works and empty --note preserves existing note")
    func testCLIStopNotesAliasAndEmptyNotePreservation() throws {
        let cli = try locateCLIBinary()
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("alias.sqlite3")
        let store = try HourhandStore(
            databaseURL: dbURL,
            ledgerURL: dir.appendingPathComponent("events.jsonl"),
            backupDirectory: dir.appendingPathComponent("Backups", isDirectory: true),
            isICloudBackup: false,
            autoScheduleBackup: false
        )
        let client = try store.ensureClient(name: "Acme Corp", colorHex: "#6366f1", defaultHourlyRate: 150, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Develop Portal Create-Quote Page")

        // 1. --notes alias updates note
        let first = try store.startTimer(clientId: client.id, taskId: task.id, isAuto: true, source: "ACME PORTAL", notes: "Initial")
        guard case .started(let e1) = first else {
            Issue.record("Expected e1 to start")
            return
        }
        let r1 = try runProcess(
            executable: cli.path,
            arguments: ["stop", "--db", dbURL.path, "--source", "ACME PORTAL", "--notes", "Portal: Add PDF export preview"]
        )
        #expect(r1.exitCode == 0)
        #expect(try store.fetchTimeEntries().first(where: { $0.id == e1.id })?.notes == "Portal: Add PDF export preview")

        // 2. Whitespace-only --note preserves existing note
        let second = try store.startTimer(clientId: client.id, taskId: task.id, isAuto: true, source: "ACME PORTAL", notes: "Develop Portal Create-Quote Page")
        guard case .started(let e2) = second else {
            Issue.record("Expected e2 to start")
            return
        }
        let r2 = try runProcess(
            executable: cli.path,
            arguments: ["stop", "--db", dbURL.path, "--id", e2.id, "--source", "ACME PORTAL", "--note", "   "]
        )
        #expect(r2.exitCode == 0)
        #expect(try store.fetchTimeEntries().first(where: { $0.id == e2.id })?.notes == "Develop Portal Create-Quote Page")
    }

    @Test("Hands-Off Rule: stop --note never modifies manual time entry notes")
    func testCLIStopNoteNeverTouchesManualEntries() throws {
        let cli = try locateCLIBinary()
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("handsoff-note.sqlite3")
        let store = try HourhandStore(
            databaseURL: dbURL,
            ledgerURL: dir.appendingPathComponent("events.jsonl"),
            backupDirectory: dir.appendingPathComponent("Backups", isDirectory: true),
            isICloudBackup: false,
            autoScheduleBackup: false
        )
        let client = try store.ensureClient(name: "Acme Corp", colorHex: "#6366f1", defaultHourlyRate: 150, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Develop Portal Create-Quote Page")

        let manualStart = try store.startTimer(clientId: client.id, taskId: task.id, isAuto: false, source: "manual", notes: "Ben manual note")
        guard case .started(let manualEntry) = manualStart else {
            Issue.record("Expected manual timer to start")
            return
        }

        // Source-scoped stop must protect manual timer completely
        let r1 = try runProcess(
            executable: cli.path,
            arguments: ["stop", "--db", dbURL.path, "--source", "ACME PORTAL", "--note", "Portal: Should not overwrite"]
        )
        #expect(r1.exitCode == 0)
        #expect(r1.stdout.hasPrefix("IGNORED_MANUAL_PROTECTED"))
        let stillRunning = try #require(try store.fetchActiveTimers().first(where: { $0.id == manualEntry.id }))
        #expect(stillRunning.notes == "Ben manual note")

        // Even direct --id stop with --note must not overwrite manual entry's notes
        let r2 = try runProcess(
            executable: cli.path,
            arguments: ["stop", "--db", dbURL.path, "--id", manualEntry.id, "--note", "Portal: Should not overwrite"]
        )
        #expect(r2.exitCode == 0)
        let stoppedManual = try #require(try store.fetchTimeEntries().first(where: { $0.id == manualEntry.id }))
        #expect(stoppedManual.endTime != nil)
        #expect(stoppedManual.notes == "Ben manual note")
    }

    @Test("Python unittest suite for orca-watcher.py work summarization passes")
    func testPythonWatcherSummaryUnittestSuite() throws {
        let testScript = Self.repoRoot.appendingPathComponent("Scripts/test_orca_watcher.py")
        let res = try runProcess(
            executable: "/usr/bin/python3",
            arguments: ["-m", "unittest", "-v", testScript.path],
            cwd: Self.repoRoot
        )
        #expect(res.exitCode == 0, "Python unittest failed:\nstdout:\(res.stdout)\nstderr:\(res.stderr)")
    }
}
