import Foundation
import Darwin
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

internal enum HourhandFileSecurity {
    static func isSymbolicLink(at url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    static func rejectSymbolicLink(at url: URL, context: String) throws {
        if isSymbolicLink(at: url) {
            throw DatabaseError.backupFailed("Refusing to access symlink during \(context): \(url.path)")
        }
    }

    static func ensurePrivateDirectory(at url: URL) throws {
        try rejectSymbolicLink(at: url, context: "directory creation")
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let standardized = url.standardizedFileURL.path
        let sharedTempRoots: Set<String> = [
            "/tmp",
            "/private/tmp",
            FileManager.default.temporaryDirectory.standardizedFileURL.path,
            FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        ]
        if !sharedTempRoots.contains(standardized) {
            _ = chmod(url.path, 0o700)
        }
    }

    static func enforcePrivateFilePermissions(at url: URL) {
        guard !isSymbolicLink(at: url), FileManager.default.fileExists(atPath: url.path) else { return }
        _ = chmod(url.path, 0o600)
    }

    static func enforcePrivateSQLitePermissions(at url: URL) {
        for path in [url.path, url.path + "-wal", url.path + "-shm", url.path + "-journal"] {
            enforcePrivateFilePermissions(at: URL(fileURLWithPath: path))
        }
    }
}

public enum DatabaseError: Error, LocalizedError {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)
    case backupFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let m): return "SQLite open failed: \(m)"
        case .prepareFailed(let m): return "SQLite prepare failed: \(m)"
        case .stepFailed(let m): return "SQLite step failed: \(m)"
        case .backupFailed(let m): return "SQLite backup failed: \(m)"
        }
    }
}

/// Zero-dependency SQLite3 storage engine configured for maximum durability (WAL + synchronous=FULL + foreign_keys=ON).
public final class HourhandDatabase {
    public let url: URL
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    private var transactionDepth: Int = 0

    public init(url: URL = HourhandPaths.defaultDatabaseURL) throws {
        self.url = url
        try HourhandFileSecurity.ensurePrivateDirectory(at: url.deletingLastPathComponent())
        try HourhandFileSecurity.rejectSymbolicLink(at: url, context: "database open")

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(url.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
            if let h = handle { sqlite3_close(h) }
            throw DatabaseError.openFailed(msg)
        }
        self.db = opened

        try configurePragmas()
        try migrateSchema()
        HourhandFileSecurity.enforcePrivateSQLitePermissions(at: url)
    }

    deinit {
        lock.lock()
        if let db = db {
            _ = sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_PASSIVE, nil, nil)
            sqlite3_close_v2(db)
            self.db = nil
        }
        lock.unlock()
    }

    private func configurePragmas() throws {
        try execute("PRAGMA busy_timeout = 5000;")
        try execute("PRAGMA journal_mode = WAL;")
        try execute("PRAGMA synchronous = FULL;")
        try execute("PRAGMA fullfsync = ON;")
        try execute("PRAGMA checkpoint_fullfsync = ON;")
        try execute("PRAGMA wal_autocheckpoint = 200;")
        try execute("PRAGMA foreign_keys = ON;")
    }

    private func tableExists(_ name: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, name)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW {
            return true
        }
        if rc == SQLITE_DONE {
            return false
        }
        throw DatabaseError.stepFailed(lastErrorMessage())
    }

    private func migrateSchema() throws {
        // Fast read-only check to avoid a BEGIN IMMEDIATE + FULL fsync write on every CLI invocation.
        // Distinguish SQLITE_BUSY / I/O errors from an absent table or schema_version key.
        if try tableExists("meta"), try getMetaThrowing(key: "schema_version") == "1" {
            return
        }
        try transaction {
            try execute("""
                CREATE TABLE IF NOT EXISTS meta (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );
            """)

            try execute("""
                CREATE TABLE IF NOT EXISTS clients (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    color_hex TEXT NOT NULL,
                    default_hourly_rate REAL NOT NULL DEFAULT 0,
                    rounding_minutes INTEGER NOT NULL DEFAULT 15,
                    is_archived INTEGER NOT NULL DEFAULT 0,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL,
                    deleted_at TEXT
                );
            """)

            try execute("""
                CREATE TABLE IF NOT EXISTS tasks (
                    id TEXT PRIMARY KEY,
                    client_id TEXT NOT NULL,
                    name TEXT NOT NULL,
                    hourly_rate_override REAL,
                    is_archived INTEGER NOT NULL DEFAULT 0,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL,
                    deleted_at TEXT,
                    FOREIGN KEY (client_id) REFERENCES clients(id)
                );
            """)

            try execute("""
                CREATE TABLE IF NOT EXISTS time_entries (
                    id TEXT PRIMARY KEY,
                    client_id TEXT NOT NULL,
                    task_id TEXT NOT NULL,
                    start_time TEXT NOT NULL,
                    end_time TEXT,
                    paused_at TEXT,
                    paused_seconds REAL NOT NULL DEFAULT 0,
                    hourly_rate_override REAL,
                    rounding_minutes_override INTEGER,
                    is_auto_tracked INTEGER NOT NULL DEFAULT 0,
                    source TEXT,
                    notes TEXT NOT NULL DEFAULT '',
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL,
                    deleted_at TEXT,
                    FOREIGN KEY (client_id) REFERENCES clients(id),
                    FOREIGN KEY (task_id) REFERENCES tasks(id)
                );
            """)

            try execute("""
                CREATE TABLE IF NOT EXISTS automation_rules (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    bot_pattern TEXT NOT NULL,
                    worktree_pattern TEXT NOT NULL DEFAULT '',
                    include_spawned_workers INTEGER NOT NULL DEFAULT 1,
                    client_id TEXT NOT NULL,
                    task_id TEXT NOT NULL,
                    idle_grace_seconds INTEGER NOT NULL DEFAULT 300,
                    rounding_minutes INTEGER NOT NULL DEFAULT 15,
                    is_enabled INTEGER NOT NULL DEFAULT 1,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL,
                    deleted_at TEXT,
                    FOREIGN KEY (client_id) REFERENCES clients(id),
                    FOREIGN KEY (task_id) REFERENCES tasks(id)
                );
            """)

            try execute("CREATE INDEX IF NOT EXISTS idx_tasks_client ON tasks(client_id);")
            try execute("CREATE INDEX IF NOT EXISTS idx_entries_start ON time_entries(start_time);")
            try execute("CREATE INDEX IF NOT EXISTS idx_entries_active ON time_entries(end_time, deleted_at);")
            try execute("CREATE INDEX IF NOT EXISTS idx_rules_enabled ON automation_rules(is_enabled, deleted_at);")

            try setMetaUnlocked(key: "schema_version", value: "1")
        }
    }

    // MARK: - Low-level SQL Helpers

    public func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        if transactionDepth == 0 {
            try execute("BEGIN IMMEDIATE;")
            transactionDepth = 1
            do {
                let result = try body()
                try execute("COMMIT;")
                transactionDepth = 0
                return result
            } catch {
                _ = try? execute("ROLLBACK;")
                transactionDepth = 0
                throw error
            }
        } else {
            let savepoint = "sp_\(transactionDepth)"
            try execute("SAVEPOINT \(savepoint);")
            transactionDepth += 1
            do {
                let result = try body()
                try execute("RELEASE SAVEPOINT \(savepoint);")
                transactionDepth -= 1
                return result
            } catch {
                _ = try? execute("ROLLBACK TO SAVEPOINT \(savepoint);")
                _ = try? execute("RELEASE SAVEPOINT \(savepoint);")
                transactionDepth -= 1
                throw error
            }
        }
    }

    /// Executes a read-only consistent snapshot across multiple queries (`BEGIN DEFERRED`).
    public func readTransaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        if transactionDepth > 0 {
            return try body()
        }
        try execute("BEGIN DEFERRED;")
        transactionDepth = 1
        do {
            let result = try body()
            try execute("COMMIT;")
            transactionDepth = 0
            return result
        } catch {
            _ = try? execute("ROLLBACK;")
            transactionDepth = 0
            throw error
        }
    }

    /// Returns SQLite's `PRAGMA data_version`, which increments strictly when another connection commits.
    public func dataVersion() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        guard let stmt = try? prepare("PRAGMA data_version;") else { return 0 }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return sqlite3_column_int64(stmt, 0)
        }
        return 0
    }

    private func execute(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? lastErrorMessage()
            if let errMsg { sqlite3_free(errMsg) }
            throw DatabaseError.stepFailed("\(message) [SQL: \(sql)]")
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let statement = stmt else {
            throw DatabaseError.prepareFailed("\(lastErrorMessage()) [SQL: \(sql)]")
        }
        return statement
    }

    private func lastErrorMessage() -> String {
        guard let db else { return "Database closed" }
        return String(cString: sqlite3_errmsg(db))
    }

    private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindDouble(_ stmt: OpaquePointer, _ index: Int32, _ value: Double?) {
        if let value {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindInt(_ stmt: OpaquePointer, _ index: Int32, _ value: Int?) {
        if let value {
            sqlite3_bind_int64(stmt, index, Int64(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: cStr)
    }

    private func columnDouble(_ stmt: OpaquePointer, _ index: Int32) -> Double? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(stmt, index)
    }

    private func columnInt(_ stmt: OpaquePointer, _ index: Int32) -> Int? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(stmt, index))
    }

    private func parseDate(_ string: String?) -> Date? {
        guard let string else { return nil }
        return HourhandFormatting.parseISO(string)
    }

    private func requireDate(_ string: String?, column: String) throws -> Date {
        guard let string, let parsed = HourhandFormatting.parseISO(string) else {
            throw DatabaseError.stepFailed("Invalid or missing ISO-8601 timestamp in column '\(column)': \(string ?? "NULL")")
        }
        return parsed
    }

    // MARK: - Meta

    private func getMetaThrowing(key: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepare("SELECT value FROM meta WHERE key = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, key)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW {
            return columnText(stmt, 0)
        }
        if rc == SQLITE_DONE {
            return nil
        }
        throw DatabaseError.stepFailed(lastErrorMessage())
    }

    public func getMeta(key: String) -> String? {
        try? getMetaThrowing(key: key)
    }

    public func setMeta(key: String, value: String) throws {
        try transaction {
            try setMetaUnlocked(key: key, value: value)
        }
    }

    private func setMetaUnlocked(key: String, value: String) throws {
        let stmt = try prepare("INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, key)
        bindText(stmt, 2, value)
        if sqlite3_step(stmt) != SQLITE_DONE {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
    }

    // MARK: - Clients

    public func upsertClient(_ client: Client) throws {
        try transaction {
            let stmt = try prepare("""
                INSERT INTO clients (id, name, color_hex, default_hourly_rate, rounding_minutes, is_archived, created_at, updated_at, deleted_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    color_hex = excluded.color_hex,
                    default_hourly_rate = excluded.default_hourly_rate,
                    rounding_minutes = excluded.rounding_minutes,
                    is_archived = excluded.is_archived,
                    updated_at = excluded.updated_at,
                    deleted_at = excluded.deleted_at;
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, client.id)
            bindText(stmt, 2, client.name)
            bindText(stmt, 3, client.colorHex)
            bindDouble(stmt, 4, client.defaultHourlyRate)
            bindInt(stmt, 5, client.roundingMinutes)
            bindInt(stmt, 6, client.isArchived ? 1 : 0)
            bindText(stmt, 7, HourhandFormatting.formatISO(client.createdAt))
            bindText(stmt, 8, HourhandFormatting.formatISO(client.updatedAt))
            bindText(stmt, 9, client.deletedAt.map(HourhandFormatting.formatISO))
            if sqlite3_step(stmt) != SQLITE_DONE {
                throw DatabaseError.stepFailed(lastErrorMessage())
            }
        }
    }

    public func fetchClients(includeDeleted: Bool = false) throws -> [Client] {
        lock.lock()
        defer { lock.unlock() }
        let sql = includeDeleted
            ? "SELECT id, name, color_hex, default_hourly_rate, rounding_minutes, is_archived, created_at, updated_at, deleted_at FROM clients ORDER BY name COLLATE NOCASE ASC;"
            : "SELECT id, name, color_hex, default_hourly_rate, rounding_minutes, is_archived, created_at, updated_at, deleted_at FROM clients WHERE deleted_at IS NULL ORDER BY name COLLATE NOCASE ASC;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var result: [Client] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            let client = Client(
                id: columnText(stmt, 0) ?? "",
                name: columnText(stmt, 1) ?? "",
                colorHex: columnText(stmt, 2) ?? "#6366f1",
                defaultHourlyRate: columnDouble(stmt, 3) ?? 0,
                roundingMinutes: columnInt(stmt, 4) ?? 15,
                isArchived: (columnInt(stmt, 5) ?? 0) != 0,
                createdAt: try requireDate(columnText(stmt, 6), column: "clients.created_at"),
                updatedAt: try requireDate(columnText(stmt, 7), column: "clients.updated_at"),
                deletedAt: parseDate(columnText(stmt, 8))
            )
            result.append(client)
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
        return result
    }

    // MARK: - Tasks

    public func upsertTask(_ task: TaskItem) throws {
        try transaction {
            let stmt = try prepare("""
                INSERT INTO tasks (id, client_id, name, hourly_rate_override, is_archived, created_at, updated_at, deleted_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    client_id = excluded.client_id,
                    name = excluded.name,
                    hourly_rate_override = excluded.hourly_rate_override,
                    is_archived = excluded.is_archived,
                    updated_at = excluded.updated_at,
                    deleted_at = excluded.deleted_at;
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, task.id)
            bindText(stmt, 2, task.clientId)
            bindText(stmt, 3, task.name)
            bindDouble(stmt, 4, task.hourlyRateOverride)
            bindInt(stmt, 5, task.isArchived ? 1 : 0)
            bindText(stmt, 6, HourhandFormatting.formatISO(task.createdAt))
            bindText(stmt, 7, HourhandFormatting.formatISO(task.updatedAt))
            bindText(stmt, 8, task.deletedAt.map(HourhandFormatting.formatISO))
            if sqlite3_step(stmt) != SQLITE_DONE {
                throw DatabaseError.stepFailed(lastErrorMessage())
            }
        }
    }

    public func fetchTasks(includeDeleted: Bool = false) throws -> [TaskItem] {
        lock.lock()
        defer { lock.unlock() }
        let sql = includeDeleted
            ? "SELECT id, client_id, name, hourly_rate_override, is_archived, created_at, updated_at, deleted_at FROM tasks ORDER BY name COLLATE NOCASE ASC;"
            : "SELECT id, client_id, name, hourly_rate_override, is_archived, created_at, updated_at, deleted_at FROM tasks WHERE deleted_at IS NULL ORDER BY name COLLATE NOCASE ASC;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var result: [TaskItem] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            let task = TaskItem(
                id: columnText(stmt, 0) ?? "",
                clientId: columnText(stmt, 1) ?? "",
                name: columnText(stmt, 2) ?? "",
                hourlyRateOverride: columnDouble(stmt, 3),
                isArchived: (columnInt(stmt, 4) ?? 0) != 0,
                createdAt: try requireDate(columnText(stmt, 5), column: "tasks.created_at"),
                updatedAt: try requireDate(columnText(stmt, 6), column: "tasks.updated_at"),
                deletedAt: parseDate(columnText(stmt, 7))
            )
            result.append(task)
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
        return result
    }

    // MARK: - Time Entries

    public func upsertTimeEntry(_ entry: TimeEntry) throws {
        try transaction {
            let stmt = try prepare("""
                INSERT INTO time_entries (
                    id, client_id, task_id, start_time, end_time, paused_at, paused_seconds,
                    hourly_rate_override, rounding_minutes_override, is_auto_tracked, source,
                    notes, created_at, updated_at, deleted_at
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    client_id = excluded.client_id,
                    task_id = excluded.task_id,
                    start_time = excluded.start_time,
                    end_time = excluded.end_time,
                    paused_at = excluded.paused_at,
                    paused_seconds = excluded.paused_seconds,
                    hourly_rate_override = excluded.hourly_rate_override,
                    rounding_minutes_override = excluded.rounding_minutes_override,
                    is_auto_tracked = excluded.is_auto_tracked,
                    source = excluded.source,
                    notes = excluded.notes,
                    updated_at = excluded.updated_at,
                    deleted_at = excluded.deleted_at;
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, entry.id)
            bindText(stmt, 2, entry.clientId)
            bindText(stmt, 3, entry.taskId)
            bindText(stmt, 4, HourhandFormatting.formatISO(entry.startTime))
            bindText(stmt, 5, entry.endTime.map(HourhandFormatting.formatISO))
            bindText(stmt, 6, entry.pausedAt.map(HourhandFormatting.formatISO))
            bindDouble(stmt, 7, entry.pausedSeconds)
            bindDouble(stmt, 8, entry.hourlyRateOverride)
            bindInt(stmt, 9, entry.roundingMinutesOverride)
            bindInt(stmt, 10, entry.isAutoTracked ? 1 : 0)
            bindText(stmt, 11, entry.source)
            bindText(stmt, 12, entry.notes)
            bindText(stmt, 13, HourhandFormatting.formatISO(entry.createdAt))
            bindText(stmt, 14, HourhandFormatting.formatISO(entry.updatedAt))
            bindText(stmt, 15, entry.deletedAt.map(HourhandFormatting.formatISO))
            if sqlite3_step(stmt) != SQLITE_DONE {
                throw DatabaseError.stepFailed(lastErrorMessage())
            }
        }
    }

    public func fetchTimeEntries(includeDeleted: Bool = false) throws -> [TimeEntry] {
        lock.lock()
        defer { lock.unlock() }
        let sql = includeDeleted
            ? """
                SELECT id, client_id, task_id, start_time, end_time, paused_at, paused_seconds,
                       hourly_rate_override, rounding_minutes_override, is_auto_tracked, source,
                       notes, created_at, updated_at, deleted_at
                FROM time_entries
                ORDER BY start_time DESC;
              """
            : """
                SELECT id, client_id, task_id, start_time, end_time, paused_at, paused_seconds,
                       hourly_rate_override, rounding_minutes_override, is_auto_tracked, source,
                       notes, created_at, updated_at, deleted_at
                FROM time_entries
                WHERE deleted_at IS NULL
                ORDER BY start_time DESC;
              """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var result: [TimeEntry] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            let entry = TimeEntry(
                id: columnText(stmt, 0) ?? "",
                clientId: columnText(stmt, 1) ?? "",
                taskId: columnText(stmt, 2) ?? "",
                startTime: try requireDate(columnText(stmt, 3), column: "time_entries.start_time"),
                endTime: parseDate(columnText(stmt, 4)),
                pausedAt: parseDate(columnText(stmt, 5)),
                pausedSeconds: columnDouble(stmt, 6) ?? 0,
                hourlyRateOverride: columnDouble(stmt, 7),
                roundingMinutesOverride: columnInt(stmt, 8),
                isAutoTracked: (columnInt(stmt, 9) ?? 0) != 0,
                source: columnText(stmt, 10),
                notes: columnText(stmt, 11) ?? "",
                createdAt: try requireDate(columnText(stmt, 12), column: "time_entries.created_at"),
                updatedAt: try requireDate(columnText(stmt, 13), column: "time_entries.updated_at"),
                deletedAt: parseDate(columnText(stmt, 14))
            )
            result.append(entry)
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
        return result
    }

    public func fetchActiveTimeEntries() throws -> [TimeEntry] {
        lock.lock()
        defer { lock.unlock() }
        let sql = """
            SELECT id, client_id, task_id, start_time, end_time, paused_at, paused_seconds,
                   hourly_rate_override, rounding_minutes_override, is_auto_tracked, source,
                   notes, created_at, updated_at, deleted_at
            FROM time_entries
            WHERE end_time IS NULL AND deleted_at IS NULL
            ORDER BY start_time DESC;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var result: [TimeEntry] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            let entry = TimeEntry(
                id: columnText(stmt, 0) ?? "",
                clientId: columnText(stmt, 1) ?? "",
                taskId: columnText(stmt, 2) ?? "",
                startTime: try requireDate(columnText(stmt, 3), column: "time_entries.start_time"),
                endTime: parseDate(columnText(stmt, 4)),
                pausedAt: parseDate(columnText(stmt, 5)),
                pausedSeconds: columnDouble(stmt, 6) ?? 0,
                hourlyRateOverride: columnDouble(stmt, 7),
                roundingMinutesOverride: columnInt(stmt, 8),
                isAutoTracked: (columnInt(stmt, 9) ?? 0) != 0,
                source: columnText(stmt, 10),
                notes: columnText(stmt, 11) ?? "",
                createdAt: try requireDate(columnText(stmt, 12), column: "time_entries.created_at"),
                updatedAt: try requireDate(columnText(stmt, 13), column: "time_entries.updated_at"),
                deletedAt: parseDate(columnText(stmt, 14))
            )
            result.append(entry)
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
        return result
    }

    public func fetchActiveTimeEntry() throws -> TimeEntry? {
        try fetchActiveTimeEntries().first
    }

    public func fetchTimeEntry(id: String, includeDeleted: Bool = false) throws -> TimeEntry? {
        lock.lock()
        defer { lock.unlock() }
        let sql = includeDeleted
            ? """
                SELECT id, client_id, task_id, start_time, end_time, paused_at, paused_seconds,
                       hourly_rate_override, rounding_minutes_override, is_auto_tracked, source,
                       notes, created_at, updated_at, deleted_at
                FROM time_entries
                WHERE id = ?;
              """
            : """
                SELECT id, client_id, task_id, start_time, end_time, paused_at, paused_seconds,
                       hourly_rate_override, rounding_minutes_override, is_auto_tracked, source,
                       notes, created_at, updated_at, deleted_at
                FROM time_entries
                WHERE id = ? AND deleted_at IS NULL;
              """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW {
            return TimeEntry(
                id: columnText(stmt, 0) ?? "",
                clientId: columnText(stmt, 1) ?? "",
                taskId: columnText(stmt, 2) ?? "",
                startTime: try requireDate(columnText(stmt, 3), column: "time_entries.start_time"),
                endTime: parseDate(columnText(stmt, 4)),
                pausedAt: parseDate(columnText(stmt, 5)),
                pausedSeconds: columnDouble(stmt, 6) ?? 0,
                hourlyRateOverride: columnDouble(stmt, 7),
                roundingMinutesOverride: columnInt(stmt, 8),
                isAutoTracked: (columnInt(stmt, 9) ?? 0) != 0,
                source: columnText(stmt, 10),
                notes: columnText(stmt, 11) ?? "",
                createdAt: try requireDate(columnText(stmt, 12), column: "time_entries.created_at"),
                updatedAt: try requireDate(columnText(stmt, 13), column: "time_entries.updated_at"),
                deletedAt: parseDate(columnText(stmt, 14))
            )
        }
        guard rc == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
        return nil
    }

    // MARK: - Automation Rules

    public func upsertAutomationRule(_ rule: AutomationRule) throws {
        try transaction {
            let stmt = try prepare("""
                INSERT INTO automation_rules (
                    id, name, bot_pattern, worktree_pattern, include_spawned_workers,
                    client_id, task_id, idle_grace_seconds, rounding_minutes, is_enabled,
                    created_at, updated_at, deleted_at
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    bot_pattern = excluded.bot_pattern,
                    worktree_pattern = excluded.worktree_pattern,
                    include_spawned_workers = excluded.include_spawned_workers,
                    client_id = excluded.client_id,
                    task_id = excluded.task_id,
                    idle_grace_seconds = excluded.idle_grace_seconds,
                    rounding_minutes = excluded.rounding_minutes,
                    is_enabled = excluded.is_enabled,
                    updated_at = excluded.updated_at,
                    deleted_at = excluded.deleted_at;
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, rule.id)
            bindText(stmt, 2, rule.name)
            bindText(stmt, 3, rule.botPattern)
            bindText(stmt, 4, rule.worktreePattern)
            bindInt(stmt, 5, rule.includeSpawnedWorkers ? 1 : 0)
            bindText(stmt, 6, rule.clientId)
            bindText(stmt, 7, rule.taskId)
            bindInt(stmt, 8, rule.idleGraceSeconds)
            bindInt(stmt, 9, rule.roundingMinutes)
            bindInt(stmt, 10, rule.isEnabled ? 1 : 0)
            bindText(stmt, 11, HourhandFormatting.formatISO(rule.createdAt))
            bindText(stmt, 12, HourhandFormatting.formatISO(rule.updatedAt))
            bindText(stmt, 13, rule.deletedAt.map(HourhandFormatting.formatISO))
            if sqlite3_step(stmt) != SQLITE_DONE {
                throw DatabaseError.stepFailed(lastErrorMessage())
            }
        }
    }

    public func fetchAutomationRules(includeDeleted: Bool = false) throws -> [AutomationRule] {
        lock.lock()
        defer { lock.unlock() }
        let sql = includeDeleted
            ? """
                SELECT id, name, bot_pattern, worktree_pattern, include_spawned_workers,
                       client_id, task_id, idle_grace_seconds, rounding_minutes, is_enabled,
                       created_at, updated_at, deleted_at
                FROM automation_rules
                ORDER BY name COLLATE NOCASE ASC;
              """
            : """
                SELECT id, name, bot_pattern, worktree_pattern, include_spawned_workers,
                       client_id, task_id, idle_grace_seconds, rounding_minutes, is_enabled,
                       created_at, updated_at, deleted_at
                FROM automation_rules
                WHERE deleted_at IS NULL
                ORDER BY name COLLATE NOCASE ASC;
              """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var result: [AutomationRule] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            let rule = AutomationRule(
                id: columnText(stmt, 0) ?? "",
                name: columnText(stmt, 1) ?? "",
                botPattern: columnText(stmt, 2) ?? "",
                worktreePattern: columnText(stmt, 3) ?? "",
                includeSpawnedWorkers: (columnInt(stmt, 4) ?? 1) != 0,
                clientId: columnText(stmt, 5) ?? "",
                taskId: columnText(stmt, 6) ?? "",
                idleGraceSeconds: columnInt(stmt, 7) ?? 300,
                roundingMinutes: columnInt(stmt, 8) ?? 15,
                isEnabled: (columnInt(stmt, 9) ?? 1) != 0,
                createdAt: try requireDate(columnText(stmt, 10), column: "automation_rules.created_at"),
                updatedAt: try requireDate(columnText(stmt, 11), column: "automation_rules.updated_at"),
                deletedAt: parseDate(columnText(stmt, 12))
            )
            result.append(rule)
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
        return result
    }

    // MARK: - Integrity & Atomic SQLite Backup

    public func verifyIntegrity() -> (ok: Bool, message: String, journalMode: String) {
        lock.lock()
        defer { lock.unlock() }
        var integrityMessage = "unknown"
        var journalMode = "unknown"

        if let stmt = try? prepare("PRAGMA integrity_check;") {
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                integrityMessage = columnText(stmt, 0) ?? "unknown"
            }
        }

        if let stmt = try? prepare("PRAGMA journal_mode;") {
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                journalMode = columnText(stmt, 0) ?? "unknown"
            }
        }

        return (integrityMessage.lowercased() == "ok", integrityMessage, journalMode)
    }

    /// Verifies a standalone SQLite database file on disk without modifying it.
    public static func verifySnapshot(at snapshotURL: URL) -> (ok: Bool, message: String, journalMode: String, schemaVersion: String?) {
        var handle: OpaquePointer?
        let openRC = sqlite3_open_v2(snapshotURL.path, &handle, SQLITE_OPEN_READONLY, nil)
        guard openRC == SQLITE_OK, let db = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Could not open snapshot"
            if let h = handle { sqlite3_close(h) }
            return (false, msg, "unknown", nil)
        }
        defer { sqlite3_close(db) }

        var integrityMessage = "unknown"
        var journalMode = "unknown"
        var schemaVersion: String?

        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA integrity_check;", -1, &stmt, nil) == SQLITE_OK {
            if sqlite3_step(stmt) == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) {
                integrityMessage = String(cString: cStr)
            }
            sqlite3_finalize(stmt)
        }

        stmt = nil
        if sqlite3_prepare_v2(db, "PRAGMA journal_mode;", -1, &stmt, nil) == SQLITE_OK {
            if sqlite3_step(stmt) == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) {
                journalMode = String(cString: cStr)
            }
            sqlite3_finalize(stmt)
        }

        stmt = nil
        if sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key = 'schema_version';", -1, &stmt, nil) == SQLITE_OK {
            if sqlite3_step(stmt) == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) {
                schemaVersion = String(cString: cStr)
            }
            sqlite3_finalize(stmt)
        }

        return (integrityMessage.lowercased() == "ok", integrityMessage, journalMode, schemaVersion)
    }

    /// Performs an online, atomic SQLite backup using a separate read-only source connection
    /// staged into a local temporary file (never holding `self.lock` across slow iCloud Drive I/O),
    /// converts to DELETE journal mode, verifies integrity, and atomically replaces `destinationURL`.
    public func backup(to destinationURL: URL) throws {
        try HourhandFileSecurity.rejectSymbolicLink(at: destinationURL, context: "database backup")

        // Briefly verify the primary handle is open without holding lock across backup or I/O.
        let isOpen: Bool = {
            lock.lock()
            defer { lock.unlock() }
            return db != nil
        }()
        guard isOpen else {
            throw DatabaseError.backupFailed("Source database is closed")
        }

        // Open an independent read-only connection so backups never contend with `self.lock`.
        var roSource: OpaquePointer?
        let srcRC = sqlite3_open_v2(url.path, &roSource, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil)
        guard srcRC == SQLITE_OK, let sourceDB = roSource else {
            let msg = roSource.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Could not open source database for backup"
            if let s = roSource { sqlite3_close(s) }
            throw DatabaseError.backupFailed(msg)
        }
        defer { sqlite3_close(sourceDB) }
        _ = sqlite3_exec(sourceDB, "PRAGMA busy_timeout = 5000;", nil, nil, nil)

        // Stage the SQLite backup and DELETE-mode conversion in a LOCAL temp file so
        // zero transient -wal/-shm/-journal files are ever created in iCloud Drive.
        let localTempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(".tmp-hourhand-local-backup-\(UUID().uuidString).sqlite3")
        defer {
            try? FileManager.default.removeItem(at: localTempURL)
            try? FileManager.default.removeItem(atPath: localTempURL.path + "-wal")
            try? FileManager.default.removeItem(atPath: localTempURL.path + "-shm")
            try? FileManager.default.removeItem(atPath: localTempURL.path + "-journal")
        }

        var destDB: OpaquePointer?
        let openRC = sqlite3_open_v2(localTempURL.path, &destDB, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil)
        guard openRC == SQLITE_OK, let destination = destDB else {
            let msg = destDB.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Could not open backup destination"
            if let d = destDB { sqlite3_close(d) }
            throw DatabaseError.backupFailed(msg)
        }

        guard let backup = sqlite3_backup_init(destination, "main", sourceDB, "main") else {
            let msg = String(cString: sqlite3_errmsg(destination))
            sqlite3_close(destination)
            throw DatabaseError.backupFailed(msg)
        }

        var stepRC: Int32 = SQLITE_OK
        var retries = 0
        repeat {
            stepRC = sqlite3_backup_step(backup, -1)
            if stepRC == SQLITE_BUSY || stepRC == SQLITE_LOCKED {
                retries += 1
                if retries > 40 { break }
                sqlite3_sleep(50)
            }
        } while stepRC == SQLITE_OK || stepRC == SQLITE_BUSY || stepRC == SQLITE_LOCKED
        let finishRC = sqlite3_backup_finish(backup)

        if stepRC != SQLITE_DONE || finishRC != SQLITE_OK {
            let msg = String(cString: sqlite3_errmsg(destination))
            sqlite3_close(destination)
            throw DatabaseError.backupFailed("Backup failed (\(stepRC)/\(finishRC)): \(msg)")
        }

        // Convert backed-up DB from WAL to DELETE journal mode and assert it succeeded
        // so snapshots are self-contained single files and never spawn -wal/-shm sidecars.
        var journalStmt: OpaquePointer?
        var journalModeResult = ""
        if sqlite3_prepare_v2(destination, "PRAGMA journal_mode = DELETE;", -1, &journalStmt, nil) == SQLITE_OK {
            if sqlite3_step(journalStmt) == SQLITE_ROW, let cStr = sqlite3_column_text(journalStmt, 0) {
                journalModeResult = String(cString: cStr).lowercased()
            }
            while sqlite3_step(journalStmt) == SQLITE_ROW {}
            sqlite3_finalize(journalStmt)
        }
        guard journalModeResult == "delete" else {
            sqlite3_close(destination)
            throw DatabaseError.backupFailed("Failed to switch backup snapshot to DELETE journal mode (got '\(journalModeResult)')")
        }

        // Verify backed-up DB integrity before moving into place
        var checkStmt: OpaquePointer?
        var checkOK = false
        if sqlite3_prepare_v2(destination, "PRAGMA integrity_check;", -1, &checkStmt, nil) == SQLITE_OK {
            if sqlite3_step(checkStmt) == SQLITE_ROW, let cStr = sqlite3_column_text(checkStmt, 0) {
                checkOK = String(cString: cStr).lowercased() == "ok"
            }
            sqlite3_finalize(checkStmt)
        }
        sqlite3_close(destination)

        guard checkOK else {
            throw DatabaseError.backupFailed("Backup integrity verification failed")
        }
        HourhandFileSecurity.enforcePrivateFilePermissions(at: localTempURL)

        // Atomically copy the single verified DELETE-mode file into the target directory (e.g., iCloud Drive).
        let dir = destinationURL.deletingLastPathComponent()
        try HourhandFileSecurity.ensurePrivateDirectory(at: dir)
        try HourhandFileSecurity.rejectSymbolicLink(at: destinationURL, context: "database backup")

        let stageURL = dir.appendingPathComponent(".tmp-hourhand-stage-\(UUID().uuidString).sqlite3")
        defer { try? FileManager.default.removeItem(at: stageURL) }
        try FileManager.default.copyItem(at: localTempURL, to: stageURL)
        HourhandFileSecurity.enforcePrivateFilePermissions(at: stageURL)

        // Remove any stale -wal/-shm/-journal sidecars on destination before and after atomic replacement
        try? FileManager.default.removeItem(atPath: destinationURL.path + "-wal")
        try? FileManager.default.removeItem(atPath: destinationURL.path + "-shm")
        try? FileManager.default.removeItem(atPath: destinationURL.path + "-journal")
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: stageURL)
        } else {
            try FileManager.default.moveItem(at: stageURL, to: destinationURL)
        }
        HourhandFileSecurity.enforcePrivateFilePermissions(at: destinationURL)
        try? FileManager.default.removeItem(atPath: destinationURL.path + "-wal")
        try? FileManager.default.removeItem(atPath: destinationURL.path + "-shm")
        try? FileManager.default.removeItem(atPath: destinationURL.path + "-journal")
    }
}
