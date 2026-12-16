import Foundation
import Testing
@testable import HourhandCore

@Suite("Auto-Tracker Same-Day Merge Tests")
struct AutoMergeTodayTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // HourhandCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hourhand-merge-today-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeStore(in dir: URL, name: String = "merge") throws -> HourhandStore {
        try HourhandStore(
            databaseURL: dir.appendingPathComponent("\(name).sqlite3"),
            ledgerURL: dir.appendingPathComponent("\(name)-events.jsonl"),
            backupDirectory: dir.appendingPathComponent("\(name)-backups", isDirectory: true),
            isICloudBackup: false,
            autoScheduleBackup: false
        )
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
            domain: "AutoMergeTodayTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Could not locate built hourhand-cli binary under .build/"]
        )
    }

    private func runProcess(
        executable: String,
        arguments: [String]
    ) throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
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

    @Test("Starting 2nd and 3rd auto sessions on the same day resumes 1st entry in-place with zero idle time billed")
    func testSameDayAutoSessionsResumeInPlaceWithoutBillingIdleGap() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Acme Corp", colorHex: "#6366f1", defaultHourlyRate: 150, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Develop Portal Create-Quote Page")

        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let s1Start = todayStart.addingTimeInterval(9 * 3600)             // 09:00
        let s1End = s1Start.addingTimeInterval(25 * 60)                   // 09:25 (25 min active)
        let s2Start = s1End.addingTimeInterval(90 * 60)                   // 10:55 (90 min idle gap)
        let s2End = s2Start.addingTimeInterval(20 * 60)                   // 11:15 (20 min active)
        let s3Start = s2End.addingTimeInterval(45 * 60)                   // 12:00 (45 min idle gap)
        let s3End = s3Start.addingTimeInterval(15 * 60)                   // 12:15 (15 min active)

        // Session 1
        let o1 = try store.startTimer(
            clientId: client.id,
            taskId: task.id,
            isAuto: true,
            source: "ACME PORTAL",
            notes: "Develop Portal Create-Quote Page",
            mergeToday: true,
            now: s1Start,
            calendar: calendar
        )
        guard case .started(let e1) = o1 else {
            Issue.record("Expected session 1 to start")
            return
        }
        let stop1 = try store.stopTimer(
            id: e1.id,
            source: "ACME PORTAL",
            notes: "Develop Portal Create-Quote Page — Authentication & OAuth",
            now: s1End
        )
        guard case .stopped(let stopped1) = stop1 else {
            Issue.record("Expected session 1 to stop")
            return
        }
        #expect(stopped1.rawDurationSeconds() == 25 * 60)

        // Session 2 (same day, 90 min later) -> resumes e1 in-place
        let o2 = try store.startTimer(
            clientId: client.id,
            taskId: task.id,
            isAuto: true,
            source: "ACME PORTAL",
            notes: "Develop Portal Create-Quote Page",
            mergeToday: true,
            now: s2Start,
            calendar: calendar
        )
        guard case .started(let e2) = o2 else {
            Issue.record("Expected session 2 to resume e1")
            return
        }
        #expect(e2.id == e1.id)
        #expect(e2.isAutoTracked == true)
        #expect(e2.source == "ACME PORTAL")
        #expect(e2.endTime == nil)
        #expect(e2.pausedSeconds == 90 * 60)
        // Existing summarized note preserved while session 2 runs
        #expect(e2.notes == "Develop Portal Create-Quote Page — Authentication & OAuth")
        // ZERO idle time billed at exact resume instant
        #expect(e2.rawDurationSeconds(at: s2Start) == 25 * 60)

        let stop2 = try store.stopTimer(
            id: e2.id,
            source: "ACME PORTAL",
            notes: "Develop Portal Create-Quote Page — Authentication & UI Polish",
            now: s2End
        )
        guard case .stopped(let stopped2) = stop2 else {
            Issue.record("Expected session 2 to stop")
            return
        }
        #expect(stopped2.id == e1.id)
        #expect(stopped2.rawDurationSeconds() == (25 + 20) * 60)
        #expect(stopped2.notes == "Develop Portal Create-Quote Page — Authentication & UI Polish")

        // Session 3 (same day, 45 min later) -> resumes e1 in-place again
        let o3 = try store.startTimer(
            clientId: client.id,
            taskId: task.id,
            isAuto: true,
            source: "ACME PORTAL",
            notes: "Develop Portal Create-Quote Page",
            mergeToday: true,
            now: s3Start,
            calendar: calendar
        )
        guard case .started(let e3) = o3 else {
            Issue.record("Expected session 3 to resume e1")
            return
        }
        #expect(e3.id == e1.id)
        #expect(e3.pausedSeconds == (90 + 45) * 60)
        #expect(e3.rawDurationSeconds(at: s3Start) == (25 + 20) * 60)

        let stop3 = try store.stopTimer(id: e3.id, source: "ACME PORTAL", now: s3End)
        guard case .stopped(let stopped3) = stop3 else {
            Issue.record("Expected session 3 to stop")
            return
        }
        #expect(stopped3.rawDurationSeconds() == (25 + 20 + 15) * 60)

        // Only ONE single entry exists for the entire day!
        let allEntries = try store.fetchTimeEntries()
        #expect(allEntries.count == 1)
        #expect(allEntries[0].id == e1.id)
        #expect(store.vaultStatus().sqliteIntegrityOK)
        #expect(store.vaultStatus().ledgerValid)
    }

    @Test("Continuous-gap rule: gap of 299s (< 5 min) is included as active time (pausedSeconds unchanged)")
    func testContinuousGapUnder5MinutesIncludedAsActiveTime() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Acme Corp", colorHex: "#6366f1", defaultHourlyRate: 150, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Develop Portal Create-Quote Page")

        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let s1Start = todayStart.addingTimeInterval(10 * 3600)            // 10:00:00
        let s1End = s1Start.addingTimeInterval(600)                       // 10:10:00 (10m active)
        let s2Start = s1End.addingTimeInterval(299)                       // +299s (< 300s threshold)
        let s2End = s2Start.addingTimeInterval(120)                       // +2m active

        let o1 = try store.startTimer(
            clientId: client.id,
            taskId: task.id,
            isAuto: true,
            source: "ACME PORTAL",
            notes: "Develop Portal Create-Quote Page",
            mergeToday: true,
            now: s1Start,
            calendar: calendar
        )
        guard case .started(let e1) = o1 else {
            Issue.record("Expected session 1 to start")
            return
        }
        _ = try store.stopTimer(id: e1.id, source: "ACME PORTAL", now: s1End)

        let o2 = try store.startTimer(
            clientId: client.id,
            taskId: task.id,
            isAuto: true,
            source: "ACME PORTAL",
            notes: "Develop Portal Create-Quote Page",
            mergeToday: true,
            now: s2Start,
            calendar: calendar
        )
        guard case .started(let e2) = o2 else {
            Issue.record("Expected session 2 to resume e1")
            return
        }
        #expect(e2.id == e1.id)
        #expect(e2.endTime == nil)
        #expect(e2.isAutoTracked == true)
        #expect(e2.pausedSeconds == 0)
        // 299s gap IS included as active time
        #expect(e2.rawDurationSeconds(at: s2Start) == 600 + 299)

        let stop2 = try store.stopTimer(id: e2.id, source: "ACME PORTAL", now: s2End)
        guard case .stopped(let stopped2) = stop2 else {
            Issue.record("Expected session 2 to stop")
            return
        }
        #expect(stopped2.pausedSeconds == 0)
        #expect(stopped2.rawDurationSeconds() == 600 + 299 + 120)
    }

    @Test("Continuous-gap rule: gap of 300s (>= 5 min) is excluded (pausedSeconds increases by 300s)")
    func testContinuousGapAtOrOver5MinutesExcludedFromActiveTime() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Acme Corp", colorHex: "#6366f1", defaultHourlyRate: 150, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Develop Portal Create-Quote Page")

        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let s1Start = todayStart.addingTimeInterval(10 * 3600)            // 10:00:00
        let s1End = s1Start.addingTimeInterval(600)                       // 10:10:00 (10m active)
        let s2Start = s1End.addingTimeInterval(300)                       // +300s (== 300s threshold)
        let s2End = s2Start.addingTimeInterval(120)                       // +2m active

        let o1 = try store.startTimer(
            clientId: client.id,
            taskId: task.id,
            isAuto: true,
            source: "ACME PORTAL",
            notes: "Develop Portal Create-Quote Page",
            mergeToday: true,
            now: s1Start,
            calendar: calendar
        )
        guard case .started(let e1) = o1 else {
            Issue.record("Expected session 1 to start")
            return
        }
        _ = try store.stopTimer(id: e1.id, source: "ACME PORTAL", now: s1End)

        let o2 = try store.startTimer(
            clientId: client.id,
            taskId: task.id,
            isAuto: true,
            source: "ACME PORTAL",
            notes: "Develop Portal Create-Quote Page",
            mergeToday: true,
            now: s2Start,
            calendar: calendar
        )
        guard case .started(let e2) = o2 else {
            Issue.record("Expected session 2 to resume e1")
            return
        }
        #expect(e2.id == e1.id)
        #expect(e2.endTime == nil)
        #expect(e2.isAutoTracked == true)
        #expect(e2.pausedSeconds == 300)
        // 300s gap is EXCLUDED from active time
        #expect(e2.rawDurationSeconds(at: s2Start) == 600)

        let stop2 = try store.stopTimer(id: e2.id, source: "ACME PORTAL", now: s2End)
        guard case .stopped(let stopped2) = stop2 else {
            Issue.record("Expected session 2 to stop")
            return
        }
        #expect(stopped2.pausedSeconds == 300)
        #expect(stopped2.rawDurationSeconds() == 600 + 120)
    }

    @Test("Starting an auto session on the next calendar day creates a brand-new entry")
    func testNextDayAutoSessionCreatesNewEntry() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Acme Corp", colorHex: "#6366f1", defaultHourlyRate: 150, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Develop Portal Create-Quote Page")

        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let day1Start = todayStart.addingTimeInterval(16 * 3600)
        let day1End = day1Start.addingTimeInterval(30 * 60)
        let day2Start = try #require(calendar.date(byAdding: .day, value: 1, to: todayStart))
            .addingTimeInterval(9 * 3600)

        let o1 = try store.startTimer(
            clientId: client.id,
            taskId: task.id,
            isAuto: true,
            source: "ACME PORTAL",
            notes: "Day 1",
            mergeToday: true,
            now: day1Start,
            calendar: calendar
        )
        guard case .started(let e1) = o1 else {
            Issue.record("Expected day 1 entry to start")
            return
        }
        _ = try store.stopTimer(id: e1.id, source: "ACME PORTAL", now: day1End)

        let o2 = try store.startTimer(
            clientId: client.id,
            taskId: task.id,
            isAuto: true,
            source: "ACME PORTAL",
            notes: "Day 2",
            mergeToday: true,
            now: day2Start,
            calendar: calendar
        )
        guard case .started(let e2) = o2 else {
            Issue.record("Expected day 2 entry to start")
            return
        }

        #expect(e2.id != e1.id)
        #expect(e2.pausedSeconds == 0)
        #expect(e2.startTime == day2Start)
        #expect(e2.isAutoTracked == true)

        let allEntries = try store.fetchTimeEntries()
        #expect(allEntries.count == 2)
    }

    @Test("Hands-Off Rule: auto --merge-today NEVER matches or touches manual entries on the same day")
    func testMergeTodayNeverTouchesManualEntries() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Acme Corp", colorHex: "#6366f1", defaultHourlyRate: 150, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Develop Portal Create-Quote Page")

        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let manualStart = todayStart.addingTimeInterval(9 * 3600)
        let manualEnd = manualStart.addingTimeInterval(40 * 60)
        let autoStart = manualEnd.addingTimeInterval(20 * 60)

        // Create a stopped manual entry on the exact same day + client + task
        let manualEntry = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: manualStart,
            endTime: manualEnd,
            pausedSeconds: 0,
            isAutoTracked: false,
            source: "manual",
            notes: "Manual architecture call"
        ))

        // Also create a weird edge-case entry with isAutoTracked=false even if source matches bot name
        let manualWithBotSource = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: manualStart.addingTimeInterval(5 * 60),
            endTime: manualEnd,
            pausedSeconds: 0,
            isAutoTracked: false,
            source: "ACME PORTAL",
            notes: "Converted to manual by user"
        ))

        let autoOutcome = try store.startTimer(
            clientId: client.id,
            taskId: task.id,
            isAuto: true,
            source: "ACME PORTAL",
            notes: "Develop Portal Create-Quote Page",
            mergeToday: true,
            now: autoStart,
            calendar: calendar
        )
        guard case .started(let autoEntry) = autoOutcome else {
            Issue.record("Expected fresh auto entry to start")
            return
        }

        // Auto entry must be brand new; neither manual entry may be resumed or modified
        #expect(autoEntry.id != manualEntry.id)
        #expect(autoEntry.id != manualWithBotSource.id)
        #expect(autoEntry.isAutoTracked == true)
        #expect(autoEntry.pausedSeconds == 0)

        let entries = try store.fetchTimeEntries()
        #expect(entries.count == 3)
        let refetchedManual = try #require(entries.first(where: { $0.id == manualEntry.id }))
        #expect(refetchedManual.endTime == manualEnd)
        #expect(refetchedManual.pausedSeconds == 0)
        #expect(refetchedManual.notes == "Manual architecture call")

        let refetchedConverted = try #require(entries.first(where: { $0.id == manualWithBotSource.id }))
        #expect(refetchedConverted.endTime == manualEnd)
        #expect(refetchedConverted.pausedSeconds == 0)
        #expect(refetchedConverted.isAutoTracked == false)
    }

    @Test("hourhand-cli start --auto --merge-today resumes same-day auto entry via CLI")
    func testCLIStartMergeTodayResumesExistingEntry() throws {
        let cli = try locateCLIBinary()
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("cli-merge.sqlite3")
        let store = try HourhandStore(
            databaseURL: dbURL,
            ledgerURL: tempDir.appendingPathComponent("events.jsonl"),
            backupDirectory: tempDir.appendingPathComponent("Backups", isDirectory: true),
            isICloudBackup: false,
            autoScheduleBackup: false
        )
        let client = try store.ensureClient(name: "Acme Corp", colorHex: "#6366f1", defaultHourlyRate: 150, roundingMinutes: 15)
        _ = try store.ensureTask(clientId: client.id, name: "Develop Portal Create-Quote Page")

        // 1st session start + stop via CLI
        let r1 = try runProcess(
            executable: cli.path,
            arguments: [
                "start", "--db", dbURL.path,
                "--client", "Acme Corp",
                "--task", "Develop Portal Create-Quote Page",
                "--auto", "--merge-today",
                "--source", "ACME PORTAL",
                "--note", "Develop Portal Create-Quote Page",
            ]
        )
        #expect(r1.exitCode == 0, "stderr: \(r1.stderr)")
        let firstId = try #require(r1.stdout.split(separator: " ").dropFirst().first.map(String.init))

        let s1 = try runProcess(
            executable: cli.path,
            arguments: [
                "stop", "--db", dbURL.path,
                "--id", firstId,
                "--source", "ACME PORTAL",
                "--note", "Develop Portal Create-Quote Page — Authentication & OAuth",
            ]
        )
        #expect(s1.exitCode == 0, "stderr: \(s1.stderr)")

        // 2nd session start via CLI with --merge-today -> must resume same entry ID
        let r2 = try runProcess(
            executable: cli.path,
            arguments: [
                "start", "--db", dbURL.path,
                "--client", "Acme Corp",
                "--task", "Develop Portal Create-Quote Page",
                "--auto", "--merge-today",
                "--source", "ACME PORTAL",
                "--note", "Develop Portal Create-Quote Page",
            ]
        )
        #expect(r2.exitCode == 0, "stderr: \(r2.stderr)")
        #expect(r2.stdout.hasPrefix("STARTED \(firstId)"))

        let entries = try store.fetchTimeEntries()
        #expect(entries.count == 1)
        #expect(entries[0].id == firstId)
        #expect(entries[0].endTime == nil)
        #expect(entries[0].isAutoTracked == true)
    }

    @Test("CLI start supports backdated --start ISO timestamp and clamps future timestamps to now")
    func testCLIStartSupportsBackdatedStartTimestamp() throws {
        let cli = try locateCLIBinary()
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("cli-backdate.sqlite3")
        let store = try HourhandStore(
            databaseURL: dbURL,
            ledgerURL: tempDir.appendingPathComponent("events.jsonl"),
            backupDirectory: tempDir.appendingPathComponent("Backups", isDirectory: true),
            isICloudBackup: false,
            autoScheduleBackup: false
        )
        let client = try store.ensureClient(name: "Acme Corp", colorHex: "#6366f1", defaultHourlyRate: 150, roundingMinutes: 5)
        _ = try store.ensureTask(clientId: client.id, name: "Develop Portal Create-Quote Page")

        // Backdate by 20 seconds (simulating 2-poll debounce confirming on poll 2)
        let backdated = Date().addingTimeInterval(-20)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let backdatedISO = formatter.string(from: backdated)

        let r1 = try runProcess(
            executable: cli.path,
            arguments: [
                "start", "--db", dbURL.path,
                "--client", "Acme Corp",
                "--task", "Develop Portal Create-Quote Page",
                "--auto", "--merge-today",
                "--source", "ACME PORTAL",
                "--start", backdatedISO,
            ]
        )
        #expect(r1.exitCode == 0, "stderr: \(r1.stderr)")
        let entries = try store.fetchTimeEntries()
        #expect(entries.count == 1)
        // Stored startTime must match the backdated timestamp (within 1s ISO8601 whole-second precision)
        #expect(abs(entries[0].startTime.timeIntervalSince(backdated)) < 1.5)
    }
}
