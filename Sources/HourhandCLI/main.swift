import Foundation
import HourhandCore

struct CLIValidationError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct CLIArgs {
    private static let knownBoolFlags: Set<String> = [
        "json", "auto", "merge-today", "all", "no-rates", "no-notes", "no-rounding",
        "total-row", "backup-now", "help",
    ]
    private static let knownValueFlags: Set<String> = [
        "db", "ledger", "backup-dir", "client", "task", "source", "note", "notes",
        "rounding", "id", "trim-idle-seconds", "start", "end", "rate",
        "file", "color", "task-rate", "rule-name", "bot", "worktree",
        "include-workers", "idle-grace", "out", "format", "from", "to",
        "grouping", "time-format", "title", "currency",
    ]
    private static let allowEmptyValueFlags: Set<String> = [
        "note", "notes", "worktree",
    ]
    private static let pathFlags: Set<String> = [
        "db", "ledger", "backup-dir", "out", "file",
    ]
    static let knownCommands: Set<String> = [
        "status", "start", "stop", "pause", "resume", "add",
        "seed", "rules", "export", "backup", "verify",
        "help", "--help", "-h",
    ]

    private static func isKnownFlagToken(_ token: String) -> Bool {
        guard token.hasPrefix("--") else { return false }
        let body = String(token.dropFirst(2))
        let name = body.split(separator: "=", maxSplits: 1).first.map(String.init) ?? body
        return knownBoolFlags.contains(name) || knownValueFlags.contains(name)
    }

    let command: String
    let flags: [String: String]
    let boolFlags: Set<String>

    init(arguments: [String]) throws {
        let args = Array(arguments.dropFirst())
        self.command = args.first ?? "help"
        var flags: [String: String] = [:]
        var bools: Set<String> = []

        var i = 1
        while i < args.count {
            let token = args[i]
            if token.hasPrefix("--") {
                let key = String(token.dropFirst(2))
                if let eqIdx = key.firstIndex(of: "=") {
                    let k = String(key[..<eqIdx])
                    let v = String(key[key.index(after: eqIdx)...])
                    if Self.knownBoolFlags.contains(k) {
                        throw CLIValidationError(message: "Flag --\(k) does not accept a value.")
                    }
                    if v.isEmpty && !Self.allowEmptyValueFlags.contains(k) {
                        throw CLIValidationError(message: "Empty value for --\(k).")
                    }
                    flags[k] = v
                } else if Self.knownBoolFlags.contains(key) {
                    bools.insert(key)
                } else if Self.knownValueFlags.contains(key) {
                    guard i + 1 < args.count else {
                        throw CLIValidationError(message: "Missing value for --\(key).")
                    }
                    let next = args[i + 1]
                    if Self.isKnownFlagToken(next) || (Self.pathFlags.contains(key) && next.hasPrefix("--")) {
                        throw CLIValidationError(message: "Missing value for --\(key) (got flag '\(next)').")
                    }
                    if next.isEmpty && !Self.allowEmptyValueFlags.contains(key) {
                        throw CLIValidationError(message: "Empty value for --\(key).")
                    }
                    flags[key] = next
                    i += 1
                } else if i + 1 < args.count && !args[i + 1].hasPrefix("--") {
                    flags[key] = args[i + 1]
                    i += 1
                } else {
                    bools.insert(key)
                }
            }
            i += 1
        }
        self.flags = flags
        self.boolFlags = bools
    }

    func validatedFilePath(_ name: String) throws -> String? {
        guard let raw = flags[name] else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CLIValidationError(message: "Empty path for --\(name).")
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        if expanded.hasSuffix("/") {
            throw CLIValidationError(message: "Path for --\(name) must be a file, not a directory ('\(raw)').")
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue {
            throw CLIValidationError(message: "Path for --\(name) is a directory ('\(raw)').")
        }
        return expanded
    }

    func validatedDirectoryPath(_ name: String) throws -> String? {
        guard let raw = flags[name] else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CLIValidationError(message: "Empty path for --\(name).")
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), !isDir.boolValue {
            throw CLIValidationError(message: "Path for --\(name) is a file, not a directory ('\(raw)').")
        }
        return expanded
    }

    func has(_ name: String) -> Bool {
        boolFlags.contains(name) || flags[name] != nil
    }

    func string(_ name: String) -> String? {
        flags[name]
    }

    func int(_ name: String) -> Int? {
        flags[name].flatMap(Int.init)
    }

    func double(_ name: String) -> Double? {
        flags[name].flatMap(Double.init)
    }

    func validatedInt(_ name: String, min: Int = 0) throws -> Int? {
        if boolFlags.contains(name) && flags[name] == nil {
            throw CLIValidationError(message: "Missing integer value for --\(name).")
        }
        guard let raw = flags[name] else { return nil }
        guard let value = Int(raw) else {
            throw CLIValidationError(message: "Invalid integer value '\(raw)' for --\(name).")
        }
        guard value >= min else {
            throw CLIValidationError(message: "Value for --\(name) must be >= \(min) (got \(value)).")
        }
        return value
    }

    func validatedDouble(_ name: String, min: Double = 0) throws -> Double? {
        if boolFlags.contains(name) && flags[name] == nil {
            throw CLIValidationError(message: "Missing numeric value for --\(name).")
        }
        guard let raw = flags[name] else { return nil }
        guard let value = Double(raw), value.isFinite else {
            throw CLIValidationError(message: "Invalid numeric value '\(raw)' for --\(name).")
        }
        guard value >= min else {
            throw CLIValidationError(message: "Value for --\(name) must be >= \(min) (got \(value)).")
        }
        return value
    }
}

func isDateOnlyString(_ str: String) -> Bool {
    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count == 10 else { return false }
    let chars = Array(trimmed)
    guard chars[4] == "-", chars[7] == "-" else { return false }
    for idx in [0, 1, 2, 3, 5, 6, 8, 9] {
        guard chars[idx].isASCII && chars[idx].isNumber else { return false }
    }
    return true
}

func printJSON<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(value)
    if let str = String(data: data, encoding: .utf8) {
        print(str)
    }
}

func printUsage() {
    print("""
    hourhand-cli — Companion CLI for Hourhand Time Tracker

    Usage:
      hourhand-cli status [--json]
      hourhand-cli start --client <name> --task <name> [--auto] [--merge-today] [--source <bot>] [--note <text>] [--rounding <min>] [--start <ISO>]
      hourhand-cli stop [--id <entryId>] [--task <name>] [--source <bot>] [--all] [--trim-idle-seconds <n>] [--note <text>]
      hourhand-cli pause [--id <entryId>]
      hourhand-cli resume [--id <entryId>]
      hourhand-cli add --client <name> --task <name> --start <ISO> --end <ISO> [--note <text>] [--rate <num>]
      hourhand-cli seed --client <name> [--color <hex>] [--rate <num>] [--rounding <min>]
      hourhand-cli seed --client <name> --task <name> [--task-rate <num>]
      hourhand-cli seed --rule-name <name> --bot <pattern> --client <name> --task <name> [--worktree <pattern>] [--include-workers true|false] [--idle-grace <sec>] [--rounding <min>]
      hourhand-cli seed --file <seed.json>
      hourhand-cli rules [--json]
      hourhand-cli export --format csv|json|summary|pdf --out <path> [--from <ISO>] [--to <ISO>] [--client <name>]
      hourhand-cli backup [--json]
      hourhand-cli verify [--json]

    Global options:
      --db <path>          Override SQLite database path
      --ledger <path>      Override events.jsonl ledger path
      --backup-dir <path>  Override backup directory path
      --backup-now         Run an immediate backup after a mutating command
    """)
}

struct SeedFilePayload: Codable {
    struct SeedClient: Codable {
        let name: String
        let colorHex: String?
        let defaultHourlyRate: Double?
        let roundingMinutes: Int?
        let tasks: [SeedTask]?
    }
    struct SeedTask: Codable {
        let name: String
        let hourlyRateOverride: Double?
    }
    struct SeedRule: Codable {
        let name: String
        let botPattern: String
        let worktreePattern: String?
        let includeSpawnedWorkers: Bool?
        let clientName: String
        let taskName: String
        let idleGraceSeconds: Int?
        let roundingMinutes: Int?
        let isEnabled: Bool?
    }
    let clients: [SeedClient]?
    let rules: [SeedRule]?
}

struct ActiveTimerPayload: Codable {
    let entryId: String
    let isPaused: Bool
    let isAutoTracked: Bool
    let source: String?
    let clientName: String?
    let taskName: String?
    let startTime: Date
    let elapsedSeconds: Double
    let elapsedFormatted: String
    let hourlyRate: Double
    let runningAmount: Double
}

struct StatusPayload: Codable {
    let active: Bool
    let activeCount: Int
    let activeTimers: [ActiveTimerPayload]
    let isPaused: Bool
    let isAutoTracked: Bool
    let source: String?
    let entryId: String?
    let clientName: String?
    let taskName: String?
    let startTime: Date?
    let elapsedSeconds: Double
    let elapsedFormatted: String
    let hourlyRate: Double
    let runningAmount: Double
}

struct RuleOutput: Codable {
    let id: String
    let name: String
    let botPattern: String
    let worktreePattern: String
    let includeSpawnedWorkers: Bool
    let clientName: String
    let taskName: String
    let idleGraceSeconds: Int
    let roundingMinutes: Int
    let clientRoundingMinutes: Int
    let isEnabled: Bool
}

func validateSeedPayload(_ payload: SeedFilePayload) throws {
    for c in payload.clients ?? [] {
        guard !c.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CLIValidationError(message: "Seed file contains a client with an empty name.")
        }
        if let rate = c.defaultHourlyRate {
            guard rate.isFinite && rate >= 0 else {
                throw CLIValidationError(message: "Invalid defaultHourlyRate (\(rate)) for client '\(c.name)'; must be finite and >= 0.")
            }
        }
        if let rounding = c.roundingMinutes {
            guard rounding >= 0 else {
                throw CLIValidationError(message: "Invalid roundingMinutes (\(rounding)) for client '\(c.name)'; must be >= 0.")
            }
        }
        for t in c.tasks ?? [] {
            guard !t.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CLIValidationError(message: "Seed file contains a task with an empty name under client '\(c.name)'.")
            }
            if let overrideRate = t.hourlyRateOverride {
                guard overrideRate.isFinite && overrideRate >= 0 else {
                    throw CLIValidationError(message: "Invalid hourlyRateOverride (\(overrideRate)) for task '\(t.name)'; must be finite and >= 0.")
                }
            }
        }
    }
    for r in payload.rules ?? [] {
        guard !r.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CLIValidationError(message: "Seed file contains a rule with an empty name.")
        }
        guard !r.clientName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !r.taskName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CLIValidationError(message: "Seed rule '\(r.name)' must specify non-empty clientName and taskName.")
        }
        if let grace = r.idleGraceSeconds {
            guard grace >= 0 else {
                throw CLIValidationError(message: "Invalid idleGraceSeconds (\(grace)) for rule '\(r.name)'; must be >= 0.")
            }
        }
        if let rounding = r.roundingMinutes {
            guard rounding >= 0 else {
                throw CLIValidationError(message: "Invalid roundingMinutes (\(rounding)) for rule '\(r.name)'; must be >= 0.")
            }
        }
    }
}

func run() throws {
    let args = try CLIArgs(arguments: CommandLine.arguments)
    if args.command == "help" || args.command == "--help" || args.command == "-h" {
        printUsage()
        return
    }
    guard CLIArgs.knownCommands.contains(args.command) else {
        fputs("Unknown command: \(args.command)\n", stderr)
        printUsage()
        exit(1)
    }

    let customDBPath = try args.validatedFilePath("db")
    let dbURL = customDBPath.map { URL(fileURLWithPath: $0) } ?? HourhandPaths.defaultDatabaseURL
    let ledgerURL: URL
    if let customLedger = try args.validatedFilePath("ledger") {
        ledgerURL = URL(fileURLWithPath: customLedger)
    } else if customDBPath != nil {
        // Avoid writing test/custom-DB events into the user's real live events.jsonl ledger.
        ledgerURL = dbURL.deletingLastPathComponent().appendingPathComponent("events.jsonl")
    } else {
        ledgerURL = HourhandPaths.defaultLedgerURL
    }
    let backupDirURL: URL?
    let isICloudBackup: Bool?
    if let customBackup = try args.validatedDirectoryPath("backup-dir") {
        backupDirURL = URL(fileURLWithPath: customBackup, isDirectory: true)
        isICloudBackup = false
    } else if customDBPath != nil {
        // Avoid writing test/custom-DB backups into the user's real iCloud Drive backup folder.
        backupDirURL = dbURL.deletingLastPathComponent().appendingPathComponent("Backups", isDirectory: true)
        isICloudBackup = false
    } else {
        backupDirURL = nil
        isICloudBackup = nil
    }
    // CLI exits immediately, so don't schedule async debounced backups that would get dropped on exit;
    // instead run backup explicitly when requested or after mutations if --backup-now is passed.
    let store = try HourhandStore(
        databaseURL: dbURL,
        ledgerURL: ledgerURL,
        backupDirectory: backupDirURL,
        isICloudBackup: isICloudBackup,
        autoScheduleBackup: false
    )

    switch args.command {
    case "status":
        let activeTimers = try store.fetchActiveTimers()
        let clients = Dictionary(uniqueKeysWithValues: try store.fetchClients(includeDeleted: true).map { ($0.id, $0) })
        let tasks = Dictionary(uniqueKeysWithValues: try store.fetchTasks(includeDeleted: true).map { ($0.id, $0) })

        let timerPayloads: [ActiveTimerPayload] = activeTimers.map { entry in
            let client = clients[entry.clientId]
            let task = tasks[entry.taskId]
            let elapsed = entry.rawDurationSeconds()
            let rate = BillingCalculator.effectiveHourlyRate(entry: entry, task: task, client: client)
            let amount = BillingCalculator.amount(entry: entry, task: task, client: client)
            return ActiveTimerPayload(
                entryId: entry.id,
                isPaused: entry.isPaused,
                isAutoTracked: entry.isAutoTracked,
                source: entry.source,
                clientName: client?.name,
                taskName: task?.name,
                startTime: entry.startTime,
                elapsedSeconds: elapsed,
                elapsedFormatted: HourhandFormatting.formatClock(elapsed),
                hourlyRate: rate,
                runningAmount: (amount * 100).rounded() / 100
            )
        }

        let primary = timerPayloads.first
        let payload = StatusPayload(
            active: !timerPayloads.isEmpty,
            activeCount: timerPayloads.count,
            activeTimers: timerPayloads,
            isPaused: primary?.isPaused ?? false,
            isAutoTracked: primary?.isAutoTracked ?? false,
            source: primary?.source,
            entryId: primary?.entryId,
            clientName: primary?.clientName,
            taskName: primary?.taskName,
            startTime: primary?.startTime,
            elapsedSeconds: primary?.elapsedSeconds ?? 0,
            elapsedFormatted: primary?.elapsedFormatted ?? "00:00:00",
            hourlyRate: primary?.hourlyRate ?? 0,
            runningAmount: primary?.runningAmount ?? 0
        )

        if args.has("json") {
            try printJSON(payload)
        } else if timerPayloads.isEmpty {
            print("IDLE")
        } else {
            for t in timerPayloads {
                let state = t.isPaused ? "PAUSED" : "RUNNING"
                let autoTag = t.isAutoTracked ? " [Auto: \(t.source ?? "bot")]" : ""
                print("\(state)\(autoTag)  \(t.clientName ?? "?") / \(t.taskName ?? "?")  \(t.elapsedFormatted)  (\(HourhandFormatting.formatCurrency(t.runningAmount)))")
            }
        }

    case "start":
        guard let clientName = args.string("client"), let taskName = args.string("task") else {
            fputs("Error: --client and --task are required.\n", stderr)
            exit(1)
        }
        guard let client = try store.findClient(named: clientName) else {
            fputs("Error: Client '\(clientName)' not found.\n", stderr)
            exit(1)
        }
        guard let task = try store.findTask(named: taskName, clientId: client.id) else {
            fputs("Error: Task '\(taskName)' not found under client '\(clientName)'.\n", stderr)
            exit(1)
        }
        let isAuto = args.has("auto")
        let mergeToday = args.has("merge-today")
        let source = args.string("source")
        let note = args.string("note") ?? args.string("notes") ?? ""
        let roundingOverride = try args.validatedInt("rounding", min: 0)
        var startDate = Date()
        if let startStr = args.string("start") {
            guard let parsedStart = HourhandFormatting.parseISO(startStr) else {
                throw CLIValidationError(message: "Invalid ISO timestamp '\(startStr)' for --start.")
            }
            // Clamp backdated start to never exceed wall-clock now
            startDate = min(parsedStart, startDate)
        }

        let outcome = try store.startTimer(
            clientId: client.id,
            taskId: task.id,
            isAuto: isAuto,
            source: source,
            notes: note,
            roundingMinutesOverride: roundingOverride,
            mergeToday: mergeToday,
            now: startDate
        )
        switch outcome {
        case .started(let entry):
            if args.has("backup-now") { _ = try store.backupManager.performBackupNow() }
            print("STARTED \(entry.id)  \(client.name) / \(task.name)")
        case .alreadyRunning(let entry):
            print("ALREADY_RUNNING \(entry.id)  \(client.name) / \(task.name)")
        case .ignoredManualTimerActive(let entry):
            print("IGNORED_MANUAL_ACTIVE \(entry.id)")
        }

    case "stop":
        let entryId = args.string("id")
        let source = args.string("source")
        let stopAll = args.has("all")
        let trimIdle = try args.validatedInt("trim-idle-seconds", min: 0) ?? 0
        let stopNote = args.string("note") ?? args.string("notes")
        var targetTaskId: String? = nil
        if let taskName = args.string("task") {
            let allTasks: [TaskItem]
            if let clientName = args.string("client") {
                guard let client = try store.findClient(named: clientName) else {
                    fputs("Error: Client '\(clientName)' not found.\n", stderr)
                    exit(1)
                }
                allTasks = try store.fetchTasks(clientId: client.id)
            } else {
                allTasks = try store.fetchTasks()
            }
            let matchingTasks = allTasks.filter { $0.name.caseInsensitiveCompare(taskName) == .orderedSame }
            guard !matchingTasks.isEmpty else {
                fputs("Error: Task '\(taskName)' not found.\n", stderr)
                exit(1)
            }
            let activeTaskIds = Set(try store.fetchActiveTimers().map(\.taskId))
            targetTaskId = matchingTasks.first(where: { activeTaskIds.contains($0.id) })?.id ?? matchingTasks.first?.id
        }
        var resolvedEntryId = entryId
        var resolvedTaskId = targetTaskId
        if let requestedSource = source, resolvedEntryId == nil, let taskId = resolvedTaskId {
            // Hands-Off Rule defense-in-depth: never let a --source scoped stop match a manual timer by taskId.
            let active = try store.fetchActiveTimers()
            if let matchedAuto = active.first(where: {
                $0.isAutoTracked &&
                $0.taskId == taskId &&
                ($0.source?.caseInsensitiveCompare(requestedSource) == .orderedSame)
            }) {
                resolvedEntryId = matchedAuto.id
            }
            resolvedTaskId = nil
        }
        let outcome = try store.stopTimer(
            id: resolvedEntryId,
            taskId: resolvedTaskId,
            source: source,
            stopAll: stopAll,
            trimIdleSeconds: trimIdle,
            notes: stopNote
        )
        switch outcome {
        case .stopped(let entry):
            if args.has("backup-now") { _ = try store.backupManager.performBackupNow() }
            let dur = HourhandFormatting.formatClock(entry.rawDurationSeconds())
            print("STOPPED \(entry.id)  duration=\(dur)")
        case .stoppedMultiple(let entries):
            if args.has("backup-now") { _ = try store.backupManager.performBackupNow() }
            print("STOPPED_ALL count=\(entries.count)")
        case .noActiveTimer:
            print("NO_ACTIVE_TIMER")
        case .ignoredManualTimerProtected(let entry):
            print("IGNORED_MANUAL_PROTECTED \(entry.id)")
        case .ignoredDifferentSource(let entry):
            print("IGNORED_DIFFERENT_SOURCE \(entry.id)")
        }

    case "pause":
        if let entry = try store.pauseActiveTimer(id: args.string("id")) {
            if args.has("backup-now") { _ = try store.backupManager.performBackupNow() }
            print("PAUSED \(entry.id)")
        } else {
            print("NO_ACTIVE_TIMER")
        }

    case "resume":
        if let entry = try store.resumeActiveTimer(id: args.string("id")) {
            if args.has("backup-now") { _ = try store.backupManager.performBackupNow() }
            print("RESUMED \(entry.id)")
        } else {
            print("NO_ACTIVE_TIMER")
        }

    case "add":
        guard let clientName = args.string("client"),
              let taskName = args.string("task"),
              let startStr = args.string("start"),
              let endStr = args.string("end"),
              let startDate = HourhandFormatting.parseISO(startStr),
              let endDate = HourhandFormatting.parseISO(endStr) else {
            fputs("Error: --client, --task, --start <ISO>, and --end <ISO> are required.\n", stderr)
            exit(1)
        }
        guard let client = try store.findClient(named: clientName) else {
            fputs("Error: Client '\(clientName)' not found.\n", stderr)
            exit(1)
        }
        guard let task = try store.findTask(named: taskName, clientId: client.id) else {
            fputs("Error: Task '\(taskName)' not found under client '\(clientName)'.\n", stderr)
            exit(1)
        }
        guard endDate >= startDate else {
            throw CLIValidationError(message: "--end must be greater than or equal to --start.")
        }
        let rateOverride = try args.validatedDouble("rate", min: 0)
        let roundingOverride = try args.validatedInt("rounding", min: 0)
        let entry = TimeEntry(
            clientId: client.id,
            taskId: task.id,
            startTime: startDate,
            endTime: endDate,
            hourlyRateOverride: rateOverride,
            roundingMinutesOverride: roundingOverride,
            isAutoTracked: false,
            source: "manual",
            notes: args.string("note") ?? ""
        )
        let saved = try store.saveTimeEntry(entry)
        if args.has("backup-now") { _ = try store.backupManager.performBackupNow() }
        print("ADDED \(saved.id)  \(client.name) / \(task.name)  (\(HourhandFormatting.formatHoursMinutes(saved.rawDurationSeconds())))")

    case "seed":
        if let filePath = try args.validatedFilePath("file") {
            let data = try Data(contentsOf: URL(fileURLWithPath: filePath))
            let payload = try JSONDecoder().decode(SeedFilePayload.self, from: data)
            try validateSeedPayload(payload)
            var clientsCreated = 0
            var tasksCreated = 0
            var rulesCreated = 0

            for c in payload.clients ?? [] {
                let clientExisted = try store.findClient(named: c.name) != nil
                let client = try store.ensureClient(
                    name: c.name,
                    colorHex: c.colorHex ?? "#6366f1",
                    defaultHourlyRate: c.defaultHourlyRate ?? 0,
                    roundingMinutes: c.roundingMinutes ?? 15
                )
                if !clientExisted { clientsCreated += 1 }
                for t in c.tasks ?? [] {
                    let taskExisted = try store.findTask(named: t.name, clientId: client.id) != nil
                    _ = try store.ensureTask(
                        clientId: client.id,
                        name: t.name,
                        hourlyRateOverride: t.hourlyRateOverride
                    )
                    if !taskExisted { tasksCreated += 1 }
                }
            }
            for r in payload.rules ?? [] {
                guard let client = try store.findClient(named: r.clientName),
                      let task = try store.findTask(named: r.taskName, clientId: client.id) else {
                    fputs("Warning: Skipping rule '\(r.name)' — client or task not found.\n", stderr)
                    continue
                }
                let worktreePattern = r.worktreePattern ?? ""
                let ruleExisted = try store.fetchAutomationRules().contains {
                    $0.botPattern.caseInsensitiveCompare(r.botPattern) == .orderedSame &&
                    $0.worktreePattern.caseInsensitiveCompare(worktreePattern) == .orderedSame &&
                    $0.clientId == client.id &&
                    $0.taskId == task.id
                }
                _ = try store.ensureAutomationRule(
                    name: r.name,
                    botPattern: r.botPattern,
                    worktreePattern: worktreePattern,
                    includeSpawnedWorkers: r.includeSpawnedWorkers ?? true,
                    clientId: client.id,
                    taskId: task.id,
                    idleGraceSeconds: r.idleGraceSeconds ?? 45,
                    roundingMinutes: r.roundingMinutes ?? client.roundingMinutes,
                    isEnabled: r.isEnabled ?? true
                )
                if !ruleExisted { rulesCreated += 1 }
            }
            if args.has("backup-now") { _ = try store.backupManager.performBackupNow() }
            print("SEEDED clients=\(clientsCreated) tasks=\(tasksCreated) rules=\(rulesCreated)")
        } else if let botPattern = args.string("bot"),
                  let clientName = args.string("client"),
                  let taskName = args.string("task") {
            guard let client = try store.findClient(named: clientName),
                  let task = try store.findTask(named: taskName, clientId: client.id) else {
                fputs("Error: Client or task not found for rule seeding.\n", stderr)
                exit(1)
            }
            let includeWorkers = (args.string("include-workers") ?? "true").lowercased() != "false"
            let idleGrace = try args.validatedInt("idle-grace", min: 0) ?? 45
            let rounding = try args.validatedInt("rounding", min: 0) ?? client.roundingMinutes
            let rule = try store.ensureAutomationRule(
                name: args.string("rule-name") ?? "Auto · \(botPattern)",
                botPattern: botPattern,
                worktreePattern: args.string("worktree") ?? "",
                includeSpawnedWorkers: includeWorkers,
                clientId: client.id,
                taskId: task.id,
                idleGraceSeconds: idleGrace,
                roundingMinutes: rounding,
                isEnabled: true
            )
            if args.has("backup-now") { _ = try store.backupManager.performBackupNow() }
            print("SEEDED_RULE \(rule.id)  \(rule.name)")
        } else if let clientName = args.string("client") {
            let rate = try args.validatedDouble("rate", min: 0) ?? 0
            let rounding = try args.validatedInt("rounding", min: 0) ?? 15
            let taskRate = try args.validatedDouble("task-rate", min: 0)
            let client = try store.ensureClient(
                name: clientName,
                colorHex: args.string("color") ?? "#6366f1",
                defaultHourlyRate: rate,
                roundingMinutes: rounding
            )
            if let taskName = args.string("task") {
                let task = try store.ensureTask(
                    clientId: client.id,
                    name: taskName,
                    hourlyRateOverride: taskRate
                )
                if args.has("backup-now") { _ = try store.backupManager.performBackupNow() }
                print("SEEDED_TASK \(task.id)  \(client.name) / \(task.name)")
            } else {
                if args.has("backup-now") { _ = try store.backupManager.performBackupNow() }
                print("SEEDED_CLIENT \(client.id)  \(client.name)")
            }
        } else {
            fputs("Error: Provide --file <json>, or --client [--task], or --bot --client --task.\n", stderr)
            exit(1)
        }

    case "rules":
        let rules = try store.fetchAutomationRules(onlyEnabled: !args.has("all"))
        let clients = Dictionary(uniqueKeysWithValues: try store.fetchClients().map { ($0.id, $0) })
        let tasks = Dictionary(uniqueKeysWithValues: try store.fetchTasks().map { ($0.id, $0) })
        let output = rules.compactMap { r -> RuleOutput? in
            guard let c = clients[r.clientId], let t = tasks[r.taskId] else { return nil }
            return RuleOutput(
                id: r.id,
                name: r.name,
                botPattern: r.botPattern,
                worktreePattern: r.worktreePattern,
                includeSpawnedWorkers: r.includeSpawnedWorkers,
                clientName: c.name,
                taskName: t.name,
                idleGraceSeconds: r.idleGraceSeconds,
                roundingMinutes: r.roundingMinutes,
                clientRoundingMinutes: c.roundingMinutes,
                isEnabled: r.isEnabled
            )
        }
        if args.has("json") {
            try printJSON(output)
        } else {
            for r in output {
                print("\(r.isEnabled ? "[ON]" : "[OFF]") \(r.name): bot=\(r.botPattern) -> \(r.clientName) / \(r.taskName) (grace=\(r.idleGraceSeconds)s)")
            }
        }

    case "export":
        guard let outPath = try args.validatedFilePath("out") else {
            fputs("Error: --out <path> is required.\n", stderr)
            exit(1)
        }
        let formatStr = (args.string("format") ?? "csv").lowercased()
        let clients = try store.fetchClients(includeDeleted: true)
        let tasks = try store.fetchTasks(includeDeleted: true)
        let clientsById = Dictionary(uniqueKeysWithValues: clients.map { ($0.id, $0) })
        let tasksById = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })

        var entries = try store.fetchTimeEntries()
        if let fromStr = args.string("from") {
            guard let fromDate = HourhandFormatting.parseISO(fromStr) else {
                fputs("Error: Invalid --from date '\(fromStr)'. Use ISO-8601 (e.g. 2026-12-15 or 2026-12-15T00:00:00Z).\n", stderr)
                exit(1)
            }
            entries = entries.filter { $0.startTime >= fromDate }
        }
        if let toStr = args.string("to") {
            guard let toDate = HourhandFormatting.parseISO(toStr) else {
                fputs("Error: Invalid --to date '\(toStr)'. Use ISO-8601 (e.g. 2026-12-15 or 2026-12-15T23:59:59Z).\n", stderr)
                exit(1)
            }
            if isDateOnlyString(toStr) {
                let startOfDay = Calendar.current.startOfDay(for: toDate)
                let endExclusive = Calendar.current.date(byAdding: .day, value: 1, to: startOfDay) ?? toDate
                entries = entries.filter { $0.startTime < endExclusive }
            } else {
                entries = entries.filter { $0.startTime <= toDate }
            }
        }
        if let clientName = args.string("client") {
            let hasMatchingClient = clients.contains {
                $0.name.caseInsensitiveCompare(clientName) == .orderedSame
            }
            guard hasMatchingClient else {
                fputs("Error: Client '\(clientName)' not found.\n", stderr)
                exit(1)
            }
            entries = entries.filter {
                clientsById[$0.clientId]?.name.caseInsensitiveCompare(clientName) == .orderedSame
            }
        }

        let grouping: ExportGrouping
        switch (args.string("grouping") ?? "day").lowercased() {
        case "chronological", "none": grouping = .chronological
        case "day", "byday": grouping = .byDay
        case "client", "byclient": grouping = .byClient
        case "task", "bytask": grouping = .byTask
        default:
            fputs("Error: Unsupported --grouping value. Use chronological, day, client, or task.\n", stderr)
            exit(1)
        }

        let timeFormat: TimeSpanFormat
        switch (args.string("time-format") ?? "decimal").lowercased() {
        case "decimal", "10.55": timeFormat = .decimal
        case "colon", "10:33": timeFormat = .colon
        case "verbose", "10 h 33 min": timeFormat = .verbose
        default:
            fputs("Error: Unsupported --time-format value. Use decimal, colon, or verbose.\n", stderr)
            exit(1)
        }

        let options = ExportOptions(
            includeRatesAndTotals: !args.has("no-rates"),
            includeNotes: !args.has("no-notes"),
            applyRounding: !args.has("no-rounding"),
            grouping: grouping,
            title: args.string("title") ?? "Hourhand Timesheet",
            timeSpanFormat: timeFormat,
            includeTotalRow: args.has("total-row"),
            currencyCode: args.string("currency")
        )

        let outURL = URL(fileURLWithPath: outPath)
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        switch formatStr {
        case "csv":
            let csv = ReportExporter.generateCSV(entries: entries, clientsById: clientsById, tasksById: tasksById, options: options)
            try Data(csv.utf8).write(to: outURL, options: [.atomic])
        case "json":
            let json = try ReportExporter.generateJSON(entries: entries, clientsById: clientsById, tasksById: tasksById, options: options)
            try json.write(to: outURL, options: [.atomic])
        case "summary", "txt":
            let txt = ReportExporter.generateSummary(entries: entries, clientsById: clientsById, tasksById: tasksById, options: options)
            try Data(txt.utf8).write(to: outURL, options: [.atomic])
        case "pdf":
            let pdf = ReportExporter.generatePDF(entries: entries, clientsById: clientsById, tasksById: tasksById, options: options)
            try pdf.write(to: outURL, options: [.atomic])
        default:
            fputs("Error: Unsupported format '\(formatStr)'. Use csv, json, summary, or pdf.\n", stderr)
            exit(1)
        }
        print("EXPORTED \(entries.count) entries to \(outURL.path)")

    case "backup":
        let result = try store.backupManager.performBackupNow()
        if args.has("json") {
            try printJSON(result)
        } else {
            print("BACKUP_OK dir=\(result.directory) iCloud=\(result.isICloud) snapshot=\(result.sqliteSnapshotPath)")
        }

    case "verify":
        let status = store.vaultStatus()
        if args.has("json") {
            try printJSON(status)
        } else {
            print("SQLite Integrity: \(status.sqliteIntegrityOK ? "OK" : "FAILED") (\(status.sqliteIntegrityMessage), mode=\(status.journalMode))")
            print("Ledger (events.jsonl): \(status.ledgerValid ? "OK" : "INVALID") (\(status.ledgerEventCount) events)")
            print("Backup Directory: \(status.backupDirectory) (\(status.isICloudBackup ? "iCloud Drive" : "Local"))")
            if let last = status.lastBackupAt {
                print("Last Backup: \(HourhandFormatting.formatISO(last)) (\(status.snapshotCount) snapshots)")
            } else {
                print("Last Backup: Never")
            }
        }
        if !status.sqliteIntegrityOK || !status.ledgerValid {
            exit(2)
        }

    default:
        fputs("Unknown command: \(args.command)\n", stderr)
        printUsage()
        exit(1)
    }
}

do {
    try run()
} catch {
    fputs("Error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
