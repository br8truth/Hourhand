import Foundation
import Darwin

@_silgen_name("flock")
private func bsdFlock(_ fd: Int32, _ operation: Int32) -> Int32

public enum LedgerEventType: String, Codable, Sendable {
    case upsertClient = "client.upsert"
    case softDeleteClient = "client.soft_delete"
    case restoreClient = "client.restore"
    case upsertTask = "task.upsert"
    case softDeleteTask = "task.soft_delete"
    case restoreTask = "task.restore"
    case upsertEntry = "entry.upsert"
    case softDeleteEntry = "entry.soft_delete"
    case restoreEntry = "entry.restore"
    case upsertRule = "rule.upsert"
    case softDeleteRule = "rule.soft_delete"
    case restoreRule = "rule.restore"
}

public struct LedgerEvent: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var timestamp: Date
    public var type: LedgerEventType
    public var entityType: String
    public var entityId: String
    public var payload: Data // JSON-encoded entity snapshot

    public init(
        id: String = UUID().uuidString,
        timestamp: Date = Date(),
        type: LedgerEventType,
        entityType: String,
        entityId: String,
        payload: Data
    ) {
        self.id = id
        self.timestamp = timestamp
        self.type = type
        self.entityType = entityType
        self.entityId = entityId
        self.payload = payload
    }
}

public struct LedgerSkippedLine: Equatable, Sendable {
    public let lineNumber: Int
    public let reason: String

    public init(lineNumber: Int, reason: String) {
        self.lineNumber = lineNumber
        self.reason = reason
    }
}

public struct LedgerReadResult: Equatable, Sendable {
    public let events: [LedgerEvent]
    public let skippedLines: [LedgerSkippedLine]

    public init(events: [LedgerEvent], skippedLines: [LedgerSkippedLine]) {
        self.events = events
        self.skippedLines = skippedLines
    }
}

/// An open, exclusively locked ledger handle prepared before SQLite COMMIT so that
/// ledger open/lock errors abort the SQLite transaction, SQLite COMMIT failures
/// write zero phantom events, and successful commits flush all buffered events atomically.
internal final class PreparedLedgerBatch {
    private let ledger: EventLedger
    private var fd: Int32
    private var isFinalized = false

    fileprivate init(ledger: EventLedger, fd: Int32) {
        self.ledger = ledger
        self.fd = fd
    }

    deinit {
        abort()
    }

    func commit(events: [LedgerEvent]) throws {
        guard !isFinalized else { return }
        isFinalized = true
        defer {
            _ = bsdFlock(fd, LOCK_UN)
            close(fd)
            fd = -1
            ledger.unlockInternal()
        }
        try ledger.writeAndFullSyncLocked(fd: fd, events: events)
    }

    func abort() {
        guard !isFinalized else { return }
        isFinalized = true
        if fd >= 0 {
            _ = bsdFlock(fd, LOCK_UN)
            close(fd)
            fd = -1
        }
        ledger.unlockInternal()
    }
}

/// Append-only, F_FULLFSYNC-durable JSONL ledger for zero-data-loss durability and full DB reconstruction.
public final class EventLedger {
    public let url: URL
    private let lock = NSLock()
    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(HourhandFormatting.formatISO(date))
        }
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let str = try container.decode(String.self)
            guard let date = HourhandFormatting.parseISO(str) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Invalid ISO-8601 date string: \(str)"
                )
            }
            return date
        }
        return decoder
    }

    private static func flockWithRetry(_ fd: Int32, _ operation: Int32) throws {
        while bsdFlock(fd, operation) != 0 {
            if errno == EINTR {
                continue
            }
            throw NSError(domain: "Hourhand.EventLedger", code: Int(errno), userInfo: [
                NSLocalizedDescriptionKey: "Failed to lock ledger: \(String(cString: strerror(errno)))"
            ])
        }
    }

    private static func fullSync(_ fd: Int32) throws {
        while true {
            if fcntl(fd, F_FULLFSYNC) == 0 {
                return
            }
            let err = errno
            if err == EINTR {
                continue
            }
            if err == ENOTSUP || err == EINVAL {
                while fsync(fd) != 0 {
                    if errno == EINTR {
                        continue
                    }
                    throw NSError(domain: "Hourhand.EventLedger", code: Int(errno), userInfo: [
                        NSLocalizedDescriptionKey: "Failed to fsync ledger: \(String(cString: strerror(errno)))"
                    ])
                }
                return
            }
            throw NSError(domain: "Hourhand.EventLedger", code: Int(err), userInfo: [
                NSLocalizedDescriptionKey: "Failed to F_FULLFSYNC ledger: \(String(cString: strerror(err)))"
            ])
        }
    }

    public init(url: URL = HourhandPaths.defaultLedgerURL) throws {
        self.url = url

        try HourhandFileSecurity.ensurePrivateDirectory(at: url.deletingLastPathComponent())
        try HourhandFileSecurity.rejectSymbolicLink(at: url, context: "ledger open")

        // Atomic O_CREAT | O_APPEND without O_TRUNC to eliminate TOCTOU truncation race across processes.
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else {
            throw NSError(domain: "Hourhand.EventLedger", code: Int(errno), userInfo: [
                NSLocalizedDescriptionKey: "Failed to initialize ledger at \(url.path): \(String(cString: strerror(errno)))"
            ])
        }
        _ = fchmod(fd, 0o600)
        close(fd)
    }

    public func makeEvent<T: Encodable>(
        type: LedgerEventType,
        entityType: String,
        entityId: String,
        entity: T
    ) throws -> LedgerEvent {
        let encoder = Self.makeEncoder()
        let payload = try encoder.encode(entity)
        return LedgerEvent(
            type: type,
            entityType: entityType,
            entityId: entityId,
            payload: payload
        )
    }

    internal func unlockInternal() {
        lock.unlock()
    }

    internal func prepareBatchHandle() throws -> PreparedLedgerBatch {
        try HourhandFileSecurity.rejectSymbolicLink(at: url, context: "ledger append")
        lock.lock()
        let fd = open(url.path, O_RDWR | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else {
            let err = errno
            lock.unlock()
            throw NSError(domain: "Hourhand.EventLedger", code: Int(err), userInfo: [
                NSLocalizedDescriptionKey: "Failed to open ledger at \(url.path): \(String(cString: strerror(err)))"
            ])
        }
        _ = fchmod(fd, 0o600)
        do {
            try Self.flockWithRetry(fd, LOCK_EX)
        } catch {
            close(fd)
            lock.unlock()
            throw error
        }
        return PreparedLedgerBatch(ledger: self, fd: fd)
    }

    fileprivate func writeAndFullSyncLocked(fd: Int32, events: [LedgerEvent]) throws {
        guard !events.isEmpty else { return }
        let encoder = Self.makeEncoder()
        var batch = Data()
        for event in events {
            let encoded = try encoder.encode(event)
            batch.append(encoded)
            batch.append(0x0A)
        }

        let originalSize = lseek(fd, 0, SEEK_END)
        guard originalSize >= 0 else {
            throw NSError(domain: "Hourhand.EventLedger", code: Int(errno), userInfo: [
                NSLocalizedDescriptionKey: "Failed to seek ledger: \(String(cString: strerror(errno)))"
            ])
        }

        // If the existing file does not end with a newline (e.g., after a prior torn write),
        // prepend 0x0A so the new event never fuses onto a corrupt trailing fragment.
        if originalSize > 0 {
            var lastByte: UInt8 = 0
            if pread(fd, &lastByte, 1, originalSize - 1) == 1 && lastByte != 0x0A {
                var separated = Data([0x0A])
                separated.append(batch)
                batch = separated
            }
        }

        do {
            try batch.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                var remaining = rawBuf.count
                var offset = 0
                while remaining > 0 {
                    let written = Darwin.write(fd, base.advanced(by: offset), remaining)
                    if written < 0 {
                        if errno == EINTR {
                            continue
                        }
                        throw NSError(domain: "Hourhand.EventLedger", code: Int(errno), userInfo: [
                            NSLocalizedDescriptionKey: "Failed to write ledger: \(String(cString: strerror(errno)))"
                        ])
                    }
                    offset += written
                    remaining -= written
                }
            }
            try Self.fullSync(fd)
        } catch {
            _ = ftruncate(fd, originalSize)
            throw error
        }
    }

    public func append<T: Encodable>(
        type: LedgerEventType,
        entityType: String,
        entityId: String,
        entity: T
    ) throws {
        let event = try makeEvent(type: type, entityType: entityType, entityId: entityId, entity: entity)
        try appendBatch([event])
    }

    public func appendBatch(_ events: [LedgerEvent]) throws {
        guard !events.isEmpty else { return }
        let handle = try prepareBatchHandle()
        try handle.commit(events: events)
    }

    /// Reads the raw ledger bytes under a shared cross-process `flock(LOCK_SH)` so backups
    /// never capture a partially written line.
    public func readRawData() throws -> Data {
        try HourhandFileSecurity.rejectSymbolicLink(at: url, context: "ledger read")
        lock.lock()
        defer { lock.unlock() }

        let fd = open(url.path, O_RDONLY)
        if fd < 0 {
            if errno == ENOENT {
                return Data()
            }
            throw NSError(domain: "Hourhand.EventLedger", code: Int(errno), userInfo: [
                NSLocalizedDescriptionKey: "Failed to open ledger for reading at \(url.path): \(String(cString: strerror(errno)))"
            ])
        }
        defer { close(fd) }

        try Self.flockWithRetry(fd, LOCK_SH)
        defer { _ = bsdFlock(fd, LOCK_UN) }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuf in
                Darwin.read(fd, rawBuf.baseAddress, rawBuf.count)
            }
            if bytesRead > 0 {
                data.append(contentsOf: buffer[0..<bytesRead])
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw NSError(domain: "Hourhand.EventLedger", code: Int(errno), userInfo: [
                    NSLocalizedDescriptionKey: "Failed to read ledger: \(String(cString: strerror(errno)))"
                ])
            }
        }
        return data
    }

    private func parseEvents(from data: Data, salvageCorruptLines: Bool) throws -> LedgerReadResult {
        guard !data.isEmpty else {
            return LedgerReadResult(events: [], skippedLines: [])
        }

        let decoder = Self.makeDecoder()
        var events: [LedgerEvent] = []
        var skipped: [LedgerSkippedLine] = []

        var lineNumber = 0
        var sliceStart = data.startIndex
        while sliceStart < data.endIndex {
            let sliceEnd = data[sliceStart...].firstIndex(of: 0x0A) ?? data.endIndex
            lineNumber += 1
            var lineData = Data(data[sliceStart..<sliceEnd])
            if lineData.last == 0x0D { // strip optional CR
                lineData.removeLast()
            }
            sliceStart = sliceEnd < data.endIndex ? data.index(after: sliceEnd) : data.endIndex

            guard !lineData.isEmpty else { continue }

            // Strictly validate UTF-8 without silent U+FFFD replacement.
            guard String(data: lineData, encoding: .utf8) != nil else {
                let reason = "Invalid UTF-8 on ledger line \(lineNumber)"
                if salvageCorruptLines {
                    skipped.append(LedgerSkippedLine(lineNumber: lineNumber, reason: reason))
                    continue
                }
                throw NSError(domain: "Hourhand.EventLedger", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: reason
                ])
            }

            do {
                let event = try decoder.decode(LedgerEvent.self, from: lineData)
                events.append(event)
            } catch {
                if salvageCorruptLines {
                    skipped.append(LedgerSkippedLine(lineNumber: lineNumber, reason: error.localizedDescription))
                    continue
                }
                throw error
            }
        }
        return LedgerReadResult(events: events, skippedLines: skipped)
    }

    public func readAllEvents() throws -> [LedgerEvent] {
        let data = try readRawData()
        return try parseEvents(from: data, salvageCorruptLines: false).events
    }

    /// Reads all valid events from the ledger, salvaging around any torn or corrupt lines
    /// and reporting the exact line numbers and reasons skipped.
    public func readEventsWithSalvage() throws -> LedgerReadResult {
        let data = try readRawData()
        return try parseEvents(from: data, salvageCorruptLines: true)
    }

    public func verify() -> (valid: Bool, count: Int, error: String?) {
        do {
            let events = try readAllEvents()
            let decoder = Self.makeDecoder()
            for (idx, event) in events.enumerated() {
                do {
                    switch event.type {
                    case .upsertClient, .softDeleteClient, .restoreClient:
                        _ = try decoder.decode(Client.self, from: event.payload)
                    case .upsertTask, .softDeleteTask, .restoreTask:
                        _ = try decoder.decode(TaskItem.self, from: event.payload)
                    case .upsertEntry, .softDeleteEntry, .restoreEntry:
                        _ = try decoder.decode(TimeEntry.self, from: event.payload)
                    case .upsertRule, .softDeleteRule, .restoreRule:
                        _ = try decoder.decode(AutomationRule.self, from: event.payload)
                    }
                } catch {
                    return (false, idx, "Invalid payload on event #\(idx + 1) (\(event.type.rawValue)): \(error.localizedDescription)")
                }
            }
            return (true, events.count, nil)
        } catch {
            return (false, 0, error.localizedDescription)
        }
    }

    /// Replays all events in this ledger into a target SQLite database in a single atomic transaction.
    public func replay(into database: HourhandDatabase) throws -> Int {
        let events = try readAllEvents()
        return try replayEvents(events, into: database, salvageCorruptPayloads: false).replayedCount
    }

    /// Replays all valid events in this ledger into `database`, salvaging around any torn/corrupt lines
    /// or malformed payloads and returning both the replayed count and skipped line details.
    public func replayWithSalvage(into database: HourhandDatabase) throws -> (replayedCount: Int, skippedLines: [LedgerSkippedLine]) {
        let readResult = try readEventsWithSalvage()
        let replayResult = try replayEvents(readResult.events, into: database, salvageCorruptPayloads: true)
        return (replayResult.replayedCount, readResult.skippedLines + replayResult.skippedPayloads)
    }

    /// Rebuilds a fresh, verified SQLite database at `targetURL` from this ledger via local staging,
    /// replacing any existing database file atomically and removing stale WAL/SHM sidecars.
    public func rebuildDatabase(
        at targetURL: URL,
        salvageCorruptLines: Bool = true
    ) throws -> (replayedCount: Int, skippedLines: [LedgerSkippedLine]) {
        try HourhandFileSecurity.rejectSymbolicLink(at: targetURL, context: "ledger database rebuild")
        try HourhandFileSecurity.ensurePrivateDirectory(at: targetURL.deletingLastPathComponent())

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hourhand-rebuild-\(UUID().uuidString)", isDirectory: true)
        try HourhandFileSecurity.ensurePrivateDirectory(at: stagingDir)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let stagingDBURL = stagingDir.appendingPathComponent("rebuilt.sqlite3")
        let snapshotURL = stagingDir.appendingPathComponent("rebuilt-clean.sqlite3")

        let replayedCount: Int
        let skippedLines: [LedgerSkippedLine]
        do {
            let stagingDB = try HourhandDatabase(url: stagingDBURL)
            if salvageCorruptLines {
                let res = try replayWithSalvage(into: stagingDB)
                replayedCount = res.replayedCount
                skippedLines = res.skippedLines
            } else {
                replayedCount = try replay(into: stagingDB)
                skippedLines = []
            }
            let check = stagingDB.verifyIntegrity()
            guard check.ok else {
                throw DatabaseError.backupFailed("Rebuilt database failed integrity check: \(check.message)")
            }
            // Export a clean single-file DELETE-mode copy before moving into targetURL.
            try stagingDB.backup(to: snapshotURL)
        }

        let targetStageURL = targetURL.deletingLastPathComponent()
            .appendingPathComponent(".tmp-hourhand-rebuild-\(UUID().uuidString).sqlite3")
        defer { try? FileManager.default.removeItem(at: targetStageURL) }
        try FileManager.default.copyItem(at: snapshotURL, to: targetStageURL)
        HourhandFileSecurity.enforcePrivateFilePermissions(at: targetStageURL)

        try? FileManager.default.removeItem(atPath: targetURL.path + "-wal")
        try? FileManager.default.removeItem(atPath: targetURL.path + "-shm")
        try? FileManager.default.removeItem(atPath: targetURL.path + "-journal")
        if FileManager.default.fileExists(atPath: targetURL.path) {
            _ = try FileManager.default.replaceItemAt(targetURL, withItemAt: targetStageURL)
        } else {
            try FileManager.default.moveItem(at: targetStageURL, to: targetURL)
        }
        HourhandFileSecurity.enforcePrivateSQLitePermissions(at: targetURL)
        return (replayedCount, skippedLines)
    }

    private func replayEvents(
        _ events: [LedgerEvent],
        into database: HourhandDatabase,
        salvageCorruptPayloads: Bool
    ) throws -> (replayedCount: Int, skippedPayloads: [LedgerSkippedLine]) {
        let decoder = Self.makeDecoder()
        var replayed = 0
        var skipped: [LedgerSkippedLine] = []
        try database.transaction {
            for (idx, event) in events.enumerated() {
                do {
                    switch event.type {
                    case .upsertClient, .softDeleteClient, .restoreClient:
                        let client = try decoder.decode(Client.self, from: event.payload)
                        try database.upsertClient(client)
                    case .upsertTask, .softDeleteTask, .restoreTask:
                        let task = try decoder.decode(TaskItem.self, from: event.payload)
                        try database.upsertTask(task)
                    case .upsertEntry, .softDeleteEntry, .restoreEntry:
                        let entry = try decoder.decode(TimeEntry.self, from: event.payload)
                        try database.upsertTimeEntry(entry)
                    case .upsertRule, .softDeleteRule, .restoreRule:
                        let rule = try decoder.decode(AutomationRule.self, from: event.payload)
                        try database.upsertAutomationRule(rule)
                    }
                    replayed += 1
                } catch {
                    if salvageCorruptPayloads {
                        skipped.append(LedgerSkippedLine(
                            lineNumber: idx + 1,
                            reason: "Invalid payload for \(event.type.rawValue): \(error.localizedDescription)"
                        ))
                        continue
                    }
                    throw error
                }
            }
        }
        return (replayed, skipped)
    }
}
