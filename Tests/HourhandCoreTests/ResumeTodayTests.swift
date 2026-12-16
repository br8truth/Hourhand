import Foundation
import Testing
@testable import HourhandCore

@Suite("Resume Today's Ended Entries Tests")
struct ResumeTodayTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HourhandResumeTodayTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeStore(in dir: URL, name: String = "resume") throws -> HourhandStore {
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

    @Test("Resuming a today stopped entry clears endTime and adds idle gap to pausedSeconds")
    func testResumeTodayStoppedEntryPreservesDuration() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Globex", colorHex: "#00B4D8", defaultHourlyRate: 200, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Architecture")

        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let entryStart = todayStart.addingTimeInterval(9 * 3600)          // 09:00 today
        let entryEnd = entryStart.addingTimeInterval(45 * 60)            // 09:45 today (45 min span)
        let priorPaused: Double = 5 * 60                                 // 5 min previously paused => 40 min tracked
        let resumeTime = entryEnd.addingTimeInterval(30 * 60)            // 10:15 today (30 min idle gap)

        let entryUUID = UUID()
        let saved = try store.saveTimeEntry(TimeEntry(
            id: entryUUID.uuidString,
            clientId: client.id,
            taskId: task.id,
            startTime: entryStart,
            endTime: entryEnd,
            pausedSeconds: priorPaused,
            isAutoTracked: false,
            source: "manual",
            notes: "Architecture review"
        ))

        #expect(saved.rawDurationSeconds(at: entryEnd) == 40 * 60)
        let ledgerCountBefore = store.vaultStatus().ledgerEventCount

        // Resume using UUID overload
        let resumed = try store.resumeStoppedEntry(id: entryUUID, now: resumeTime, calendar: calendar)

        #expect(resumed.endTime == nil)
        #expect(resumed.pausedAt == nil)
        #expect(resumed.isActive)
        #expect(resumed.isRunning)
        // pausedSeconds = 5 min prior + 30 min idle gap = 35 min (2100s)
        #expect(resumed.pausedSeconds == (5 + 30) * 60)
        // Working time at exact resume instant is preserved at 40 min (idle gap NOT billed)
        #expect(resumed.rawDurationSeconds(at: resumeTime) == 40 * 60)
        // 15 minutes later, working time is 55 min
        let later = resumeTime.addingTimeInterval(15 * 60)
        #expect(resumed.rawDurationSeconds(at: later) == 55 * 60)

        // Verify persisted to SQLite and appended cleanly to events.jsonl
        let status = store.vaultStatus()
        #expect(status.sqliteIntegrityOK)
        #expect(status.ledgerValid)
        #expect(status.ledgerEventCount == ledgerCountBefore + 1)

        let reopened = try HourhandStore(
            databaseURL: store.database.url,
            ledgerURL: store.ledger.url,
            autoScheduleBackup: false
        )
        let fetched = try #require(try reopened.fetchTimeEntries().first(where: { $0.id == saved.id }))
        #expect(fetched.endTime == nil)
        #expect(fetched.pausedSeconds == 2100.0)
        #expect(fetched.notes == "Architecture review")
    }

    @Test("Resuming a yesterday stopped entry is rejected and leaves entry unchanged")
    func testResumeYesterdayStoppedEntryRejected() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Acme Corp", colorHex: "#F59E0B", defaultHourlyRate: 175, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Strategy")

        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let yesterdayStart = try #require(calendar.date(byAdding: .day, value: -1, to: todayStart))
            .addingTimeInterval(14 * 3600)                               // 14:00 yesterday
        let yesterdayEnd = yesterdayStart.addingTimeInterval(60 * 60)    // 15:00 yesterday
        let nowToday = todayStart.addingTimeInterval(10 * 3600)          // 10:00 today

        let saved = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: yesterdayStart,
            endTime: yesterdayEnd,
            pausedSeconds: 0,
            isAutoTracked: false,
            source: "manual",
            notes: "Yesterday work"
        ))

        let ledgerCountBefore = store.vaultStatus().ledgerEventCount

        #expect(throws: StoreError.self) {
            try store.resumeStoppedEntry(id: saved.id, now: nowToday, calendar: calendar)
        }

        // Verify entry remains stopped and untouched, and ledger had no extra event
        let fetched = try store.fetchTimeEntries().first(where: { $0.id == saved.id })
        #expect(fetched?.endTime != nil)
        #expect(fetched?.pausedSeconds == 0)
        #expect(store.vaultStatus().ledgerEventCount == ledgerCountBefore)
    }

    @Test("Resuming an already active or missing entry throws StoreError")
    func testResumeActiveOrMissingEntryThrows() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Acme", colorHex: "#6366F1", defaultHourlyRate: 150, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Dev")

        let now = Date()
        let outcome = try store.startTimer(clientId: client.id, taskId: task.id, now: now)
        guard case .started(let active) = outcome else {
            Issue.record("Expected timer to start")
            return
        }

        #expect(throws: StoreError.self) {
            try store.resumeStoppedEntry(id: active.id, now: now.addingTimeInterval(60))
        }

        #expect(throws: StoreError.self) {
            try store.resumeStoppedEntry(id: UUID().uuidString, now: now)
        }
    }
}
