import Foundation
import Testing
@testable import HourhandCore

@Suite("Drag-Merge Time Entries Tests")
struct DragMergeTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HourhandDragMergeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeStore(in dir: URL, name: String = "dragmerge") throws -> HourhandStore {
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

    private func todayBase(calendar: Calendar = .current) -> Date {
        calendar.startOfDay(for: Date())
    }

    // MARK: - Stopped + Stopped

    @Test("Stopped + Stopped non-overlapping preserves gap in pausedSeconds and target identity")
    func testMergeStoppedIntoStoppedNonOverlapping() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Acme", colorHex: "#6366F1", defaultHourlyRate: 200, roundingMinutes: 15)
        let taskA = try store.ensureTask(clientId: client.id, name: "Backend")
        let taskB = try store.ensureTask(clientId: client.id, name: "Review")

        let base = todayBase()
        // Target: 09:00 - 09:45 with 5m paused => 40m (2400s) active
        let target = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: taskA.id,
            startTime: base.addingTimeInterval(9 * 3600),
            endTime: base.addingTimeInterval(9 * 3600 + 45 * 60),
            pausedSeconds: 5 * 60,
            hourlyRateOverride: 250,
            roundingMinutesOverride: 10,
            isAutoTracked: false,
            source: "manual",
            notes: "API refactor"
        ))
        // Source: 11:00 - 11:30 with 0m paused => 30m (1800s) active
        let source = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: taskB.id,
            startTime: base.addingTimeInterval(11 * 3600),
            endTime: base.addingTimeInterval(11 * 3600 + 30 * 60),
            pausedSeconds: 0,
            hourlyRateOverride: 180,
            roundingMinutesOverride: 30,
            isAutoTracked: false,
            source: "manual",
            notes: "PR review"
        ))

        let now = base.addingTimeInterval(12 * 3600)
        let ledgerCountBefore = store.vaultStatus().ledgerEventCount

        let result = try store.mergeTimeEntries(sourceId: source.id, targetId: target.id, now: now)

        // Target identity preserved
        #expect(result.mergedTarget.id == target.id)
        #expect(result.mergedTarget.clientId == target.clientId)
        #expect(result.mergedTarget.taskId == taskA.id)
        #expect(result.mergedTarget.notes == "API refactor")
        #expect(result.mergedTarget.hourlyRateOverride == 250)
        #expect(result.mergedTarget.roundingMinutesOverride == 10)

        // Exact math: span = 09:00..11:30 = 150m (9000s), combinedWork = 70m (4200s), pausedSeconds = 80m (4800s)
        #expect(result.mergedTarget.startTime == target.startTime)
        #expect(result.mergedTarget.endTime == source.endTime)
        #expect(result.mergedTarget.pausedAt == nil)
        #expect(result.mergedTarget.pausedSeconds == 4800)
        #expect(result.mergedTarget.rawDurationSeconds(at: now) == 4200)
        #expect(!result.mergedTarget.isActive)
        #expect(!result.mergedTarget.isPaused)

        // Source soft-deleted
        #expect(result.deletedSource.id == source.id)
        #expect(result.deletedSource.deletedAt == now)

        // DB state & atomic 2-event ledger flush
        let activeList = try store.fetchTimeEntries(includeDeleted: false)
        #expect(activeList.count == 1)
        #expect(activeList[0].id == target.id)
        #expect(activeList[0].rawDurationSeconds(at: now) == 4200)
        #expect(store.vaultStatus().ledgerEventCount == ledgerCountBefore + 2)
    }

    @Test("Stopped + Stopped overlapping extends endTime with zero pausedSeconds")
    func testMergeStoppedIntoStoppedOverlapping() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Acme", colorHex: "#6366F1", defaultHourlyRate: 200, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Dev")

        let base = todayBase()
        // Target: 10:00 - 11:00 (3600s)
        let target = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(10 * 3600),
            endTime: base.addingTimeInterval(11 * 3600),
            pausedSeconds: 0,
            notes: "Target work"
        ))
        // Source: 10:15 - 10:45 (1800s) — completely overlaps target
        let source = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(10 * 3600 + 15 * 60),
            endTime: base.addingTimeInterval(10 * 3600 + 45 * 60),
            pausedSeconds: 0,
            notes: "Overlap work"
        ))

        let now = base.addingTimeInterval(12 * 3600)
        let result = try store.mergeTimeEntries(sourceId: source.id, targetId: target.id, now: now)

        // maxEnd - minStart = 3600 < combinedWork (5400), so endTime = minStart + 5400, pausedSeconds = 0
        #expect(result.mergedTarget.startTime == target.startTime)
        #expect(result.mergedTarget.endTime == target.startTime.addingTimeInterval(5400))
        #expect(result.mergedTarget.pausedSeconds == 0)
        #expect(result.mergedTarget.pausedAt == nil)
        #expect(result.mergedTarget.rawDurationSeconds(at: now) == 5400)
    }

    // MARK: - Running + Stopped (Both Directions) & Running + Running

    @Test("Running source dragged onto Stopped target keeps target running with exact combined duration")
    func testMergeRunningIntoStoppedKeepsRunning() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Globex", colorHex: "#00B4D8", defaultHourlyRate: 200, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Design")

        let base = todayBase()
        // Stopped target: 09:00 - 09:30 (1800s)
        let target = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(9 * 3600),
            endTime: base.addingTimeInterval(9 * 3600 + 30 * 60),
            notes: "Stopped target"
        ))
        // Running source: started at 10:00, merged at 10:20 => 1200s active
        let source = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(10 * 3600),
            endTime: nil,
            notes: "Running source"
        ))

        let now = base.addingTimeInterval(10 * 3600 + 20 * 60)
        let result = try store.mergeTimeEntries(sourceId: source.id, targetId: target.id, now: now)

        #expect(result.mergedTarget.id == target.id)
        #expect(result.mergedTarget.notes == "Stopped target")
        #expect(result.mergedTarget.endTime == nil)
        #expect(result.mergedTarget.pausedAt == nil)
        #expect(result.mergedTarget.isRunning)
        #expect(result.mergedTarget.rawDurationSeconds(at: now) == 3000)
        // 5 minutes later it ticks up by 300s
        #expect(result.mergedTarget.rawDurationSeconds(at: now.addingTimeInterval(300)) == 3300)

        // Only the merged target is active
        let active = try store.fetchActiveTimers()
        #expect(active.count == 1)
        #expect(active[0].id == target.id)
    }

    @Test("Stopped source dragged onto Running target keeps target running (including overlap adjustment)")
    func testMergeStoppedIntoRunningKeepsRunning() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Globex", colorHex: "#00B4D8", defaultHourlyRate: 200, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Dev")

        let base = todayBase()
        // Running target: started 10:00, now 10:10 => 600s
        let target = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(10 * 3600),
            endTime: nil,
            notes: "Live timer"
        ))
        // Stopped source: 10:00 - 10:25 (1500s) — combinedWork 2100s > now - minStart (600s)
        let source = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(10 * 3600),
            endTime: base.addingTimeInterval(10 * 3600 + 25 * 60),
            notes: "Overlap stopped"
        ))

        let now = base.addingTimeInterval(10 * 3600 + 10 * 60)
        let result = try store.mergeTimeEntries(sourceId: source.id, targetId: target.id, now: now)

        #expect(result.mergedTarget.isRunning)
        #expect(result.mergedTarget.endTime == nil)
        #expect(result.mergedTarget.pausedAt == nil)
        #expect(result.mergedTarget.pausedSeconds == 0)
        #expect(result.mergedTarget.startTime == now.addingTimeInterval(-2100))
        #expect(result.mergedTarget.rawDurationSeconds(at: now) == 2100)
        #expect(result.mergedTarget.rawDurationSeconds(at: now.addingTimeInterval(60)) == 2160)
    }

    @Test("Running + Running merges into single running timer with exact combined duration")
    func testMergeRunningIntoRunning() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Acme", colorHex: "#6366F1", defaultHourlyRate: 150, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Code")

        let base = todayBase()
        let now = base.addingTimeInterval(11 * 3600)
        // Target running since 10:00 => 3600s
        let target = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(10 * 3600),
            endTime: nil,
            notes: "Primary"
        ))
        // Source running since 10:30 => 1800s
        let source = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(10 * 3600 + 30 * 60),
            endTime: nil,
            notes: "Secondary"
        ))

        let result = try store.mergeTimeEntries(sourceId: source.id, targetId: target.id, now: now)

        #expect(result.mergedTarget.isRunning)
        #expect(result.mergedTarget.rawDurationSeconds(at: now) == 5400)
        #expect(result.mergedTarget.rawDurationSeconds(at: now.addingTimeInterval(45)) == 5445)
        #expect(try store.fetchActiveTimers().count == 1)
    }

    // MARK: - Paused Combinations

    @Test("Paused target + Stopped source stays paused with exact duration")
    func testMergeStoppedIntoPaused() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Acme", colorHex: "#6366F1", defaultHourlyRate: 150, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "QA")

        let base = todayBase()
        let pausedAt = base.addingTimeInterval(10 * 3600 + 30 * 60)
        // Target: 10:00 -> paused at 10:30 => 1800s
        let target = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(10 * 3600),
            endTime: nil,
            pausedAt: pausedAt,
            pausedSeconds: 0,
            notes: "Paused target"
        ))
        // Source: stopped 09:00 - 09:20 => 1200s
        let source = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(9 * 3600),
            endTime: base.addingTimeInterval(9 * 3600 + 20 * 60),
            notes: "Morning stopped"
        ))

        let now = base.addingTimeInterval(11 * 3600)
        let result = try store.mergeTimeEntries(sourceId: source.id, targetId: target.id, now: now)

        #expect(result.mergedTarget.isPaused)
        #expect(result.mergedTarget.endTime == nil)
        #expect(result.mergedTarget.pausedAt == pausedAt)
        #expect(result.mergedTarget.rawDurationSeconds(at: now) == 3000)
        // Stays frozen even 1 hour later
        #expect(result.mergedTarget.rawDurationSeconds(at: now.addingTimeInterval(3600)) == 3000)
    }

    @Test("Paused source dragged onto Stopped target stays stopped with exact duration")
    func testMergePausedIntoStopped() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Acme", colorHex: "#6366F1", defaultHourlyRate: 150, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "QA")

        let base = todayBase()
        // Target stopped: 09:00 - 09:30 (1800s)
        let target = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(9 * 3600),
            endTime: base.addingTimeInterval(9 * 3600 + 30 * 60),
            notes: "Stopped target"
        ))
        // Source paused: 10:00 -> paused at 10:25 with 5m paused => 1200s active
        let sourcePausedAt = base.addingTimeInterval(10 * 3600 + 25 * 60)
        let source = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(10 * 3600),
            endTime: nil,
            pausedAt: sourcePausedAt,
            pausedSeconds: 5 * 60,
            notes: "Paused source"
        ))

        let now = base.addingTimeInterval(11 * 3600)
        let result = try store.mergeTimeEntries(sourceId: source.id, targetId: target.id, now: now)

        #expect(!result.mergedTarget.isActive)
        #expect(!result.mergedTarget.isPaused)
        #expect(result.mergedTarget.endTime == sourcePausedAt)
        #expect(result.mergedTarget.pausedAt == nil)
        #expect(result.mergedTarget.rawDurationSeconds(at: now) == 3000)
        #expect(try store.fetchActiveTimers().isEmpty)
    }

    @Test("Running target + Paused source stays running; Paused target + Running source stays paused")
    func testMergeRunningAndPausedBothDirections() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Acme", colorHex: "#6366F1", defaultHourlyRate: 150, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Ops")

        let base = todayBase()
        let now = base.addingTimeInterval(12 * 3600)

        // Direction 1: Paused source into Running target -> stays RUNNING
        let runningTarget = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(11 * 3600),
            endTime: nil,
            notes: "Running target"
        )) // 3600s at 12:00
        let pausedSource = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(9 * 3600),
            endTime: nil,
            pausedAt: base.addingTimeInterval(9 * 3600 + 30 * 60),
            notes: "Paused source"
        )) // 1800s

        let res1 = try store.mergeTimeEntries(sourceId: pausedSource.id, targetId: runningTarget.id, now: now)
        #expect(res1.mergedTarget.isRunning)
        #expect(res1.mergedTarget.rawDurationSeconds(at: now) == 5400)
        #expect(res1.mergedTarget.rawDurationSeconds(at: now.addingTimeInterval(90)) == 5490)

        // Direction 2: Running source into Paused target -> stays PAUSED
        let pausedTarget = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(8 * 3600),
            endTime: nil,
            pausedAt: base.addingTimeInterval(8 * 3600 + 20 * 60),
            notes: "Paused target"
        )) // 1200s, anchor = 08:20
        let runningSource = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(11 * 3600 + 30 * 60),
            endTime: nil,
            notes: "Running source"
        )) // 1800s at 12:00

        let res2 = try store.mergeTimeEntries(sourceId: runningSource.id, targetId: pausedTarget.id, now: now)
        #expect(res2.mergedTarget.isPaused)
        #expect(res2.mergedTarget.pausedAt == base.addingTimeInterval(8 * 3600 + 20 * 60))
        // Combined = 3000s, anchor - minStart = 1200s < 3000s, so startTime shifts back to anchor - 3000s
        #expect(res2.mergedTarget.pausedSeconds == 0)
        #expect(res2.mergedTarget.rawDurationSeconds(at: now) == 3000)
        #expect(res2.mergedTarget.rawDurationSeconds(at: now.addingTimeInterval(600)) == 3000)
    }

    @Test("Paused + Paused stays paused with exact combined duration")
    func testMergePausedIntoPaused() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Acme", colorHex: "#6366F1", defaultHourlyRate: 150, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Research")

        let base = todayBase()
        let now = base.addingTimeInterval(13 * 3600)
        let targetPausedAt = base.addingTimeInterval(11 * 3600)
        let target = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(10 * 3600),
            endTime: nil,
            pausedAt: targetPausedAt,
            pausedSeconds: 600,
            notes: "Paused A"
        )) // 3000s
        let source = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(9 * 3600),
            endTime: nil,
            pausedAt: base.addingTimeInterval(9 * 3600 + 15 * 60),
            pausedSeconds: 0,
            notes: "Paused B"
        )) // 900s

        let result = try store.mergeTimeEntries(sourceId: source.id, targetId: target.id, now: now)
        #expect(result.mergedTarget.isPaused)
        #expect(result.mergedTarget.pausedAt == targetPausedAt)
        #expect(result.mergedTarget.rawDurationSeconds(at: now) == 3900)
    }

    // MARK: - Validation & Rejections

    @Test("Rejects different clients, different days, and self-drop without mutating DB or ledger")
    func testRejectsInvalidMerges() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let clientA = try store.ensureClient(name: "Client A", colorHex: "#6366F1", defaultHourlyRate: 150, roundingMinutes: 15)
        let clientB = try store.ensureClient(name: "Client B", colorHex: "#10B981", defaultHourlyRate: 180, roundingMinutes: 15)
        let taskA = try store.ensureTask(clientId: clientA.id, name: "Task A")
        let taskB = try store.ensureTask(clientId: clientB.id, name: "Task B")

        let calendar = Calendar.current
        let today = todayBase(calendar: calendar)
        let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: today))

        let entryA1 = try store.saveTimeEntry(TimeEntry(
            clientId: clientA.id,
            taskId: taskA.id,
            startTime: today.addingTimeInterval(9 * 3600),
            endTime: today.addingTimeInterval(10 * 3600),
            notes: "Today A"
        ))
        let entryB1 = try store.saveTimeEntry(TimeEntry(
            clientId: clientB.id,
            taskId: taskB.id,
            startTime: today.addingTimeInterval(10 * 3600),
            endTime: today.addingTimeInterval(11 * 3600),
            notes: "Today B"
        ))
        let entryYesterdayA = try store.saveTimeEntry(TimeEntry(
            clientId: clientA.id,
            taskId: taskA.id,
            startTime: yesterday.addingTimeInterval(14 * 3600),
            endTime: yesterday.addingTimeInterval(15 * 3600),
            notes: "Yesterday A"
        ))

        let ledgerCountBefore = store.vaultStatus().ledgerEventCount

        // Different clients
        #expect(throws: StoreError.self) {
            try store.mergeTimeEntries(sourceId: entryB1.id, targetId: entryA1.id)
        }

        // Different calendar days
        #expect(throws: StoreError.self) {
            try store.mergeTimeEntries(sourceId: entryYesterdayA.id, targetId: entryA1.id)
        }

        // Self-drop
        #expect(throws: StoreError.self) {
            try store.mergeTimeEntries(sourceId: entryA1.id, targetId: entryA1.id)
        }

        // Non-existent entry
        #expect(throws: StoreError.self) {
            try store.mergeTimeEntries(sourceId: UUID().uuidString, targetId: entryA1.id)
        }

        // Verify zero side effects
        #expect(try store.fetchTimeEntries().count == 3)
        #expect(store.vaultStatus().ledgerEventCount == ledgerCountBefore)
    }

    // MARK: - Undo & EventLedger Replay Parity

    @Test("undoMergeTimeEntries restores both target and source cleanly with full EventLedger replay parity")
    func testUndoMergeAndLedgerReplayParity() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try makeStore(in: tempDir)
        let client = try store.ensureClient(name: "Initech", colorHex: "#F59E0B", defaultHourlyRate: 225, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Advisory")

        let base = todayBase()
        let targetUUID = UUID()
        let sourceUUID = UUID()

        let originalTarget = try store.saveTimeEntry(TimeEntry(
            id: targetUUID.uuidString,
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(9 * 3600),
            endTime: base.addingTimeInterval(9 * 3600 + 40 * 60),
            pausedSeconds: 120,
            hourlyRateOverride: 240,
            roundingMinutesOverride: 15,
            notes: "Original Target"
        ))
        let originalSource = try store.saveTimeEntry(TimeEntry(
            id: sourceUUID.uuidString,
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(11 * 3600),
            endTime: base.addingTimeInterval(11 * 3600 + 25 * 60),
            pausedSeconds: 60,
            notes: "Original Source"
        ))

        let mergeNow = base.addingTimeInterval(12 * 3600)
        // Exercise UUID overload
        let merged = try store.mergeTimeEntries(sourceId: sourceUUID, targetId: targetUUID, now: mergeNow)
        #expect(merged.mergedTarget.rawDurationSeconds(at: mergeNow) == (40 * 60 - 120) + (25 * 60 - 60))

        // Verify EventLedger replay parity right after merge
        let mergedReplayURL = tempDir.appendingPathComponent("replayed-merged.sqlite3")
        _ = try store.ledger.rebuildDatabase(at: mergedReplayURL, salvageCorruptLines: false)
        let replayedMergedDB = try HourhandDatabase(url: mergedReplayURL)
        let replayedMergedEntries = try replayedMergedDB.fetchTimeEntries(includeDeleted: false)
        #expect(replayedMergedEntries.count == 1)
        #expect(replayedMergedEntries[0].id == originalTarget.id)
        #expect(replayedMergedEntries[0].rawDurationSeconds(at: mergeNow) == merged.mergedTarget.rawDurationSeconds(at: mergeNow))

        // Now undo merge using UUID overload
        let undoNow = mergeNow.addingTimeInterval(10)
        try store.undoMergeTimeEntries(previousTarget: merged.previousTarget, deletedSourceId: sourceUUID, now: undoNow)

        let restoredEntries = try store.fetchTimeEntries(includeDeleted: false)
        #expect(restoredEntries.count == 2)

        let restoredTarget = try #require(restoredEntries.first(where: { $0.id == originalTarget.id }))
        let restoredSource = try #require(restoredEntries.first(where: { $0.id == originalSource.id }))

        #expect(restoredTarget.startTime == originalTarget.startTime)
        #expect(restoredTarget.endTime == originalTarget.endTime)
        #expect(restoredTarget.pausedAt == originalTarget.pausedAt)
        #expect(restoredTarget.pausedSeconds == originalTarget.pausedSeconds)
        #expect(restoredTarget.notes == originalTarget.notes)
        #expect(restoredTarget.hourlyRateOverride == originalTarget.hourlyRateOverride)
        #expect(restoredTarget.roundingMinutesOverride == originalTarget.roundingMinutesOverride)
        #expect(restoredTarget.deletedAt == nil)

        #expect(restoredSource.startTime == originalSource.startTime)
        #expect(restoredSource.endTime == originalSource.endTime)
        #expect(restoredSource.pausedAt == originalSource.pausedAt)
        #expect(restoredSource.pausedSeconds == originalSource.pausedSeconds)
        #expect(restoredSource.notes == originalSource.notes)
        #expect(restoredSource.deletedAt == nil)

        // Verify EventLedger integrity & replay parity after undo
        let vault = store.vaultStatus()
        #expect(vault.sqliteIntegrityOK)
        #expect(vault.ledgerValid)

        let undoneReplayURL = tempDir.appendingPathComponent("replayed-undone.sqlite3")
        _ = try store.ledger.rebuildDatabase(at: undoneReplayURL, salvageCorruptLines: false)
        let replayedUndoneDB = try HourhandDatabase(url: undoneReplayURL)
        let replayedUndoneEntries = try replayedUndoneDB.fetchTimeEntries(includeDeleted: false)
        #expect(replayedUndoneEntries.count == 2)

        let replayedTarget = try #require(replayedUndoneEntries.first(where: { $0.id == originalTarget.id }))
        let replayedSource = try #require(replayedUndoneEntries.first(where: { $0.id == originalSource.id }))
        #expect(replayedTarget.startTime == originalTarget.startTime)
        #expect(replayedTarget.endTime == originalTarget.endTime)
        #expect(replayedTarget.pausedSeconds == originalTarget.pausedSeconds)
        #expect(replayedSource.startTime == originalSource.startTime)
        #expect(replayedSource.endTime == originalSource.endTime)
        #expect(replayedSource.pausedSeconds == originalSource.pausedSeconds)
        #expect(replayedSource.deletedAt == nil)
    }
}
