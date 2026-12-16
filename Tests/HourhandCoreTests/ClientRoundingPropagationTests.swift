import Foundation
import Testing
@testable import HourhandCore

@Suite("Client Rounding Propagation Tests")
struct ClientRoundingPropagationTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HourhandRoundingPropagationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeStore(in dir: URL, name: String = "rounding") throws -> (store: HourhandStore, dbURL: URL, ledgerURL: URL) {
        let dbURL = dir.appendingPathComponent("\(name).sqlite3")
        let ledgerURL = dir.appendingPathComponent("\(name)-events.jsonl")
        let backupDir = dir.appendingPathComponent("\(name)-backups", isDirectory: true)
        let store = try HourhandStore(
            databaseURL: dbURL,
            ledgerURL: ledgerURL,
            backupDirectory: backupDir,
            isICloudBackup: false,
            autoScheduleBackup: false
        )
        return (store, dbURL, ledgerURL)
    }

    @Test("Changing client rounding from 15 min to 5 min propagates across store, exporters, rules, and new timers")
    func testClientRoundingChangeFrom15To5PropagatesEverywhere() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (store, _, ledgerURL) = try makeStore(in: tempDir)

        // $120/hr => $2/min => 15 min = $30, 5 min = $10, 1 min exact = $2
        var client = try store.ensureClient(name: "Acme", colorHex: "#00B4D8", defaultHourlyRate: 120, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Portal")

        let base = Date(timeIntervalSince1970: 1_765_800_000)

        // 1) Entry inheriting client default (nil override), 60s raw
        let inheritedEntry = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base,
            endTime: base.addingTimeInterval(60),
            roundingMinutesOverride: nil,
            isAutoTracked: false,
            source: "manual",
            notes: "Inherited rounding entry"
        ))

        // 2) Auto-tracked entry that previously snapshotted old client rounding (15 min), 60s raw
        let snapshottedEntry = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(600),
            endTime: base.addingTimeInterval(660),
            roundingMinutesOverride: 15,
            isAutoTracked: true,
            source: "ACME PORTAL",
            notes: "Snapshotted 15m auto entry"
        ))

        // 3) Entry with an explicit different override (0 = exact), 60s raw — must be preserved
        let customOverrideEntry = try store.saveTimeEntry(TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: base.addingTimeInterval(1200),
            endTime: base.addingTimeInterval(1260),
            roundingMinutesOverride: 0,
            isAutoTracked: false,
            source: "manual",
            notes: "Explicit exact billing override"
        ))

        // 4) Linked automation rules: one matching old 15m default, one with explicit custom 30m
        let defaultRule = try store.ensureAutomationRule(
            name: "Auto · ACME PORTAL",
            botPattern: "ACME PORTAL",
            clientId: client.id,
            taskId: task.id,
            roundingMinutes: 15
        )
        let customRule = try store.ensureAutomationRule(
            name: "Auto · Acme Custom 30m",
            botPattern: "ACME CUSTOM",
            clientId: client.id,
            taskId: task.id,
            roundingMinutes: 30
        )

        // Verify baseline at 15-min rounding
        #expect(BillingCalculator.billableSeconds(rawSeconds: 60, roundingMinutes: BillingCalculator.effectiveRoundingMinutes(entry: inheritedEntry, client: client)) == 900)
        #expect(BillingCalculator.amount(entry: inheritedEntry, task: task, client: client) == 30.0)
        #expect(BillingCalculator.amount(entry: snapshottedEntry, task: task, client: client) == 30.0)
        #expect(BillingCalculator.amount(entry: customOverrideEntry, task: task, client: client) == 2.0)

        // Change client rounding from 15 min -> 5 min
        client.roundingMinutes = 5
        let updatedClient = try store.saveClient(client)
        #expect(updatedClient.roundingMinutes == 5)

        // Fetch fresh state from SQLite
        let clientsById = Dictionary(uniqueKeysWithValues: try store.fetchClients().map { ($0.id, $0) })
        let tasksById = Dictionary(uniqueKeysWithValues: try store.fetchTasks().map { ($0.id, $0) })
        let entriesById = Dictionary(uniqueKeysWithValues: try store.fetchTimeEntries().map { ($0.id, $0) })
        let rulesById = Dictionary(uniqueKeysWithValues: try store.fetchAutomationRules().map { ($0.id, $0) })

        let freshClient = try #require(clientsById[client.id])
        let freshInherited = try #require(entriesById[inheritedEntry.id])
        let freshSnapshotted = try #require(entriesById[snapshottedEntry.id])
        let freshCustom = try #require(entriesById[customOverrideEntry.id])
        let freshDefaultRule = try #require(rulesById[defaultRule.id])
        let freshCustomRule = try #require(rulesById[customRule.id])

        #expect(freshClient.roundingMinutes == 5)
        #expect(freshInherited.roundingMinutesOverride == nil)
        #expect(freshSnapshotted.roundingMinutesOverride == nil)
        #expect(freshCustom.roundingMinutesOverride == 0)
        #expect(freshDefaultRule.roundingMinutes == 5)
        #expect(freshCustomRule.roundingMinutes == 30)

        // Verify BillingCalculator reflects 5-min rounding immediately
        #expect(BillingCalculator.effectiveRoundingMinutes(entry: freshInherited, client: freshClient) == 5)
        #expect(BillingCalculator.effectiveRoundingMinutes(entry: freshSnapshotted, client: freshClient) == 5)
        #expect(BillingCalculator.effectiveRoundingMinutes(entry: freshCustom, client: freshClient) == 0)

        #expect(BillingCalculator.billableSeconds(rawSeconds: 60, roundingMinutes: BillingCalculator.effectiveRoundingMinutes(entry: freshInherited, client: freshClient)) == 300)
        #expect(BillingCalculator.billableSeconds(rawSeconds: 60, roundingMinutes: BillingCalculator.effectiveRoundingMinutes(entry: freshSnapshotted, client: freshClient)) == 300)
        #expect(BillingCalculator.amount(entry: freshInherited, task: task, client: freshClient) == 10.0)
        #expect(BillingCalculator.amount(entry: freshSnapshotted, task: task, client: freshClient) == 10.0)
        #expect(BillingCalculator.amount(entry: freshCustom, task: task, client: freshClient) == 2.0)

        // Verify ReportExporter reflects 5-min rounding immediately
        let rows = ReportExporter.buildRows(
            entries: [freshInherited, freshSnapshotted, freshCustom],
            clientsById: clientsById,
            tasksById: tasksById,
            options: ExportOptions(includeRatesAndTotals: true, includeNotes: true, applyRounding: true)
        )
        let rowsById = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        #expect(rowsById[freshInherited.id]?.exactBillableSeconds == 300)
        #expect(rowsById[freshInherited.id]?.amount == 10.0)
        #expect(rowsById[freshSnapshotted.id]?.exactBillableSeconds == 300)
        #expect(rowsById[freshSnapshotted.id]?.amount == 10.0)
        #expect(rowsById[freshCustom.id]?.exactBillableSeconds == 60)
        #expect(rowsById[freshCustom.id]?.amount == 2.0)

        // Verify new timers default to nil override and immediately inherit 5-min rounding
        let timerStart = base.addingTimeInterval(3600)
        let startOutcome = try store.startTimer(
            clientId: client.id,
            taskId: task.id,
            isAuto: true,
            source: "ACME PORTAL",
            notes: "New timer after rounding change",
            now: timerStart
        )
        guard case .started(let startedTimer) = startOutcome else {
            Issue.record("Expected new timer to start")
            return
        }
        #expect(startedTimer.roundingMinutesOverride == nil)
        let stopOutcome = try store.stopTimer(id: startedTimer.id, now: timerStart.addingTimeInterval(60))
        guard case .stopped(let stoppedTimer) = stopOutcome else {
            Issue.record("Expected timer to stop")
            return
        }
        #expect(stoppedTimer.roundingMinutesOverride == nil)
        #expect(BillingCalculator.effectiveRoundingMinutes(entry: stoppedTimer, client: freshClient) == 5)
        #expect(BillingCalculator.amount(entry: stoppedTimer, task: task, client: freshClient) == 10.0)

        // Verify events.jsonl ledger replay reconstructs the exact same state
        let rebuiltDBURL = tempDir.appendingPathComponent("rebuilt.sqlite3")
        let ledger = try EventLedger(url: ledgerURL)
        _ = try ledger.rebuildDatabase(at: rebuiltDBURL)
        let rebuiltDB = try HourhandDatabase(url: rebuiltDBURL)
        let replayedClient = try #require(try rebuiltDB.fetchClients().first(where: { $0.id == client.id }))
        let replayedEntries = Dictionary(uniqueKeysWithValues: try rebuiltDB.fetchTimeEntries().map { ($0.id, $0) })
        let replayedRules = Dictionary(uniqueKeysWithValues: try rebuiltDB.fetchAutomationRules().map { ($0.id, $0) })
        #expect(replayedClient.roundingMinutes == 5)
        #expect(replayedEntries[snapshottedEntry.id]?.roundingMinutesOverride == nil)
        #expect(replayedEntries[customOverrideEntry.id]?.roundingMinutesOverride == 0)
        #expect(replayedRules[defaultRule.id]?.roundingMinutes == 5)
        #expect(replayedRules[customRule.id]?.roundingMinutes == 30)
    }
}
