import Foundation
import SwiftUI
import AppKit
import Combine
import HourhandCore

enum SidebarTab: String, CaseIterable, Identifiable {
    case timeLog = "Time log"
    case tasks = "Log Templates"
    case clients = "Clients"
    case export = "Export"
    case analytics = "Analytics"
    case settings = "Settings"

    var id: String { rawValue }

    /// Top sidebar navigation items (Settings is pinned at the bottom)
    static let primaryTabs: [SidebarTab] = [
        .timeLog,
        .tasks,
        .clients,
        .export,
        .analytics
    ]

    var phosphorIcon: PhosphorIconName {
        switch self {
        case .timeLog: return .clock
        case .tasks: return .listChecks
        case .clients: return .tag
        case .export: return .export
        case .analytics: return .chartBar
        case .settings: return .gearSix
        }
    }
}

struct UndoBannerItem: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let entityType: String // "entry", "client", "task", "rule", "merge"
    let entityId: String
    var previousTarget: TimeEntry? = nil
}

@MainActor
final class AppViewModel: ObservableObject {
    private(set) var store: HourhandStore?
    @Published var storeInitError: String? = nil

    var isStoreAvailable: Bool {
        store != nil
    }

    @Published var selectedTab: SidebarTab = .timeLog {
        didSet {
            if selectedTab != .timeLog && showAddEntrySheet {
                showAddEntrySheet = false
            }
        }
    }
    @Published var selectedClientFilterId: String? = nil
    @Published var filterAutoOnly: Bool = false
    @Published var showQuickSwitcher: Bool = false
    @Published var showAddEntrySheet: Bool = false {
        didSet {
            guard showAddEntrySheet else { return }
            if activeClients.isEmpty {
                showAddEntrySheet = false
                showToast("Create a client first to log time")
                return
            }
            if showQuickSwitcher {
                showQuickSwitcher = false
                pendingAddEntryPopover = true
                showAddEntrySheet = false
                if isTimeLogMounted {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                        self?.consumePendingAddEntryPopover()
                    }
                }
                return
            }
            if !isTimeLogMounted {
                pendingAddEntryPopover = true
                showAddEntrySheet = false
            }
        }
    }
    @Published var scrollToDayTarget: Date? = nil

    private(set) var isTimeLogMounted: Bool = false
    private var pendingAddEntryPopover: Bool = false

    @Published var currencyCode: String {
        didSet {
            UserDefaults.standard.set(currencyCode, forKey: "hourhand.currencyCode")
        }
    }

    @Published var clients: [Client] = []
    @Published var tasks: [TaskItem] = []
    @Published var entries: [TimeEntry] = []
    @Published var rules: [AutomationRule] = []
    @Published var activeEntries: [TimeEntry] = []
    @Published var vaultStatus: VaultStatus? = nil
    @Published var watcherStatus: WatcherStatus? = nil

    // Cached lookup maps updated on reloadAll() to avoid rebuilding dictionaries on every render
    private(set) var clientsById: [String: Client] = [:]
    private(set) var tasksById: [String: TaskItem] = [:]

    var activeEntry: TimeEntry? {
        activeEntries.first(where: { $0.isRunning }) ?? activeEntries.first
    }

    @Published var now: Date = Date()
    @Published var undoBanner: UndoBannerItem? = nil
    @Published var toastMessage: String? = nil
    @Published var errorMessage: String? = nil

    // Quick start selections when idle
    @Published var quickStartClientId: String = ""
    @Published var quickStartTaskId: String = ""

    private struct FileFingerprint: Equatable {
        let mtime: Date
        let size: UInt64
    }

    private var tickTimer: AnyCancellable?
    private var syncTimer: AnyCancellable?
    private var activationObserver: AnyCancellable?
    private var wakeObserver: AnyCancellable?
    private var clockChangeObserver: AnyCancellable?
    private var dayChangeObserver: AnyCancellable?
    private var lastObservedFingerprint: [String: FileFingerprint] = [:]
    private var lastObservedWatcherFingerprint: FileFingerprint? = nil
    private var lastWatcherHealthy: Bool = false
    private var lastBackgroundPollUptime: TimeInterval = -.infinity
    private var isRefreshingVaultStatus = false
    @Published private(set) var isBackingUp = false
    private var toastId: UUID? = nil

    init() {
        self.currencyCode = UserDefaults.standard.string(forKey: "hourhand.currencyCode") ?? "USD"
        initializeStore()
    }

    private func initializeStore() {
        do {
            let initializedStore = try HourhandStore()
            self.store = initializedStore
            self.storeInitError = nil
            initializedStore.backupManager.startDailySchedule()
            reloadAll()
            refreshVaultStatusAsync()
            startTimers()
        } catch {
            self.store = nil
            self.storeInitError = error.localizedDescription
        }
    }

    func retryStoreInitialization() {
        initializeStore()
        if isStoreAvailable {
            showToast("Database recovered")
        }
    }

    func openDataFolder() {
        let dir = HourhandPaths.appSupportDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    // MARK: - Currency & Duration Formatting

    var currencySymbol: String {
        AppCurrency.symbol(for: currencyCode)
    }

    func formatCurrency(_ amount: Double) -> String {
        AppCurrency.format(amount, code: currencyCode)
    }

    func formatWholeCurrency(_ amount: Double) -> String {
        AppCurrency.formatWhole(amount, code: currencyCode)
    }

    func formatRate(_ rate: Double) -> String {
        AppCurrency.formatRate(rate, code: currencyCode)
    }

    func formatShortRate(_ rate: Double) -> String {
        AppCurrency.formatShortRate(rate, code: currencyCode)
    }

    func formatWHDuration(_ seconds: Double) -> String {
        WHFormatting.duration(seconds)
    }

    func formatCompactDuration(_ seconds: Double) -> String {
        WHFormatting.duration(seconds)
    }

    // MARK: - Timers & Background Sync

    private func startTimers() {
        // Throttle global `now` updates to 60s for aggregate totals & midnight rollover;
        // individual live clocks tick at 1Hz via isolated TimelineView leaves.
        tickTimer = Timer.publish(every: 60.0, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] date in
                guard let self else { return }
                if self.activeEntries.contains(where: { $0.isRunning }) || !Calendar.current.isDate(self.now, inSameDayAs: date) {
                    self.now = date
                }
            }

        syncTimer = Timer.publish(every: 2.0, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.pollExternalChanges()
            }

        activationObserver = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                self?.pollExternalChanges(force: true)
            }

        wakeObserver = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.now = Date()
                self?.pollExternalChanges(force: true)
            }

        clockChangeObserver = NotificationCenter.default.publisher(for: .NSSystemClockDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.now = Date()
                self?.pollExternalChanges(force: true)
            }

        dayChangeObserver = NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.now = Date()
                self?.pollExternalChanges(force: true)
            }
    }

    func timeLogDidAppear() {
        isTimeLogMounted = true
        if pendingAddEntryPopover {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.consumePendingAddEntryPopover()
            }
        }
    }

    func timeLogDidDisappear() {
        isTimeLogMounted = false
        if showAddEntrySheet {
            showAddEntrySheet = false
        }
    }

    private func consumePendingAddEntryPopover() {
        guard pendingAddEntryPopover else { return }
        pendingAddEntryPopover = false
        guard isTimeLogMounted, selectedTab == .timeLog, !activeClients.isEmpty, !showQuickSwitcher else { return }
        showAddEntrySheet = true
    }

    private func computeDatabaseFingerprint() -> [String: FileFingerprint] {
        guard let store else { return [:] }
        let fm = FileManager.default
        let paths = [
            store.database.url.path,
            store.database.url.path + "-wal",
            store.database.url.path + "-shm",
            store.ledger.url.path
        ]
        var result: [String: FileFingerprint] = [:]
        for path in paths {
            if let attrs = try? fm.attributesOfItem(atPath: path),
               let mtime = attrs[.modificationDate] as? Date {
                let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
                result[path] = FileFingerprint(mtime: mtime, size: size)
            }
        }
        return result
    }

    private func computeWatcherFingerprint() -> FileFingerprint? {
        let path = HourhandPaths.watcherStatusURL.path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let mtime = attrs[.modificationDate] as? Date else {
            return nil
        }
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        return FileFingerprint(mtime: mtime, size: size)
    }

    private func pollExternalChanges(force: Bool = false) {
        guard let store else { return }

        if force {
            self.now = Date()
            reloadAll()
            return
        }

        if !NSApp.isActive {
            let uptime = ProcessInfo.processInfo.systemUptime
            guard uptime - lastBackgroundPollUptime >= 10.0 else { return }
            lastBackgroundPollUptime = uptime
        }

        let currentDb = computeDatabaseFingerprint()
        if currentDb != lastObservedFingerprint {
            lastObservedFingerprint = currentDb
            reloadAll()
            return
        }

        let currentWatcher = computeWatcherFingerprint()
        if currentWatcher != lastObservedWatcherFingerprint {
            lastObservedWatcherFingerprint = currentWatcher
            let newStatus = store.readWatcherStatus()
            if newStatus != watcherStatus {
                watcherStatus = newStatus
            }
            lastWatcherHealthy = newStatus?.isHealthy ?? false
        } else {
            let isNowHealthy = watcherStatus?.isHealthy ?? false
            if isNowHealthy != lastWatcherHealthy {
                lastWatcherHealthy = isNowHealthy
                watcherStatus = store.readWatcherStatus()
                objectWillChange.send()
            }
        }
    }

    func reloadAll() {
        guard let store else { return }
        do {
            let allClients = try store.fetchClients(includeArchived: true, includeDeleted: true)
            let allTasks = try store.fetchTasks(includeArchived: true, includeDeleted: true)
            let fetchedClients = allClients.filter { $0.deletedAt == nil }
            let fetchedTasks = allTasks.filter { $0.deletedAt == nil }
            let fetchedEntries = try store.fetchTimeEntries()
            let fetchedRules = try store.fetchAutomationRules()
            let fetchedActiveEntries = fetchedEntries.filter { $0.endTime == nil }
            let fetchedWatcherStatus = store.readWatcherStatus()

            self.clientsById = Dictionary(uniqueKeysWithValues: allClients.map { ($0.id, $0) })
            self.tasksById = Dictionary(uniqueKeysWithValues: allTasks.map { ($0.id, $0) })

            if self.clients != fetchedClients { self.clients = fetchedClients }
            if self.tasks != fetchedTasks { self.tasks = fetchedTasks }
            if self.entries != fetchedEntries { self.entries = fetchedEntries }
            if self.rules != fetchedRules { self.rules = fetchedRules }
            if self.activeEntries != fetchedActiveEntries { self.activeEntries = fetchedActiveEntries }
            if self.watcherStatus != fetchedWatcherStatus { self.watcherStatus = fetchedWatcherStatus }

            self.lastWatcherHealthy = fetchedWatcherStatus?.isHealthy ?? false
            self.now = Date()
            self.lastObservedFingerprint = computeDatabaseFingerprint()
            self.lastObservedWatcherFingerprint = computeWatcherFingerprint()

            // Keep quick-start selection valid
            let activeClients = fetchedClients.filter { !$0.isArchived }
            if quickStartClientId.isEmpty || !activeClients.contains(where: { $0.id == quickStartClientId }) {
                quickStartClientId = activeClients.first?.id ?? ""
            }
            let tasksForClient = fetchedTasks.filter { $0.clientId == quickStartClientId && !$0.isArchived }
            if quickStartTaskId.isEmpty || !tasksForClient.contains(where: { $0.id == quickStartTaskId }) {
                quickStartTaskId = tasksForClient.first?.id ?? ""
            }
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    /// Runs PRAGMA integrity_check and ledger validation off the main thread.
    func refreshVaultStatusAsync() {
        guard let storeRef = self.store, !isRefreshingVaultStatus else { return }
        isRefreshingVaultStatus = true
        Task.detached(priority: .utility) {
            let status = storeRef.vaultStatus()
            await MainActor.run { [weak self] in
                self?.vaultStatus = status
                self?.isRefreshingVaultStatus = false
            }
        }
    }

    // MARK: - Lookup Helpers

    func client(for id: String) -> Client? {
        clientsById[id]
    }

    func task(for id: String) -> TaskItem? {
        tasksById[id]
    }

    func activeTasks(for clientId: String) -> [TaskItem] {
        tasks.filter { $0.clientId == clientId && !$0.isArchived }
    }

    /// Returns true if a TaskItem is a real user-created Saved Entry (excluding hidden internal untitled/blank tasks).
    nonisolated static func isSavedEntry(_ task: TaskItem) -> Bool {
        if task.id.hasPrefix("untitled-") { return false }
        return !task.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Active (non-archived) user-created Saved Entries belonging to active clients, sorted by client then name.
    var activeSavedEntries: [TaskItem] {
        tasks.filter { task in
            guard Self.isSavedEntry(task), !task.isArchived else { return false }
            guard let client = client(for: task.clientId), !client.isArchived, client.deletedAt == nil else { return false }
            return true
        }
        .sorted { a, b in
            let ca = client(for: a.clientId)?.name ?? ""
            let cb = client(for: b.clientId)?.name ?? ""
            if ca != cb { return ca.localizedCaseInsensitiveCompare(cb) == .orderedAscending }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    var activeClients: [Client] {
        clients.filter { !$0.isArchived }
    }

    var hasActiveTimeLogFilter: Bool {
        selectedClientFilterId != nil || filterAutoOnly
    }

    var filteredEntries: [TimeEntry] {
        entries.filter { entry in
            if let filterId = selectedClientFilterId, entry.clientId != filterId {
                return false
            }
            if filterAutoOnly && !entry.isAutoTracked {
                return false
            }
            return true
        }
    }

    // MARK: - Totals Calculations

    var todayEntries: [TimeEntry] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: now)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        return entries.filter { $0.startTime >= start && $0.startTime < end }
    }

    var thisWeekEntries: [TimeEntry] {
        let interval = DateRangePreset.thisWeek.dateInterval(reference: now)
        return entries.filter { $0.startTime >= interval.start && $0.startTime < interval.end }
    }

    func totalSeconds(for list: [TimeEntry], applyRounding: Bool = true) -> Double {
        let cMap = clientsById
        return list.reduce(0) { acc, entry in
            let raw = entry.rawDurationSeconds(at: now)
            if applyRounding && !entry.isActive {
                let r = BillingCalculator.effectiveRoundingMinutes(entry: entry, client: cMap[entry.clientId])
                return acc + BillingCalculator.billableSeconds(rawSeconds: raw, roundingMinutes: r)
            }
            return acc + raw
        }
    }

    func totalAmount(for list: [TimeEntry], applyRounding: Bool = true) -> Double {
        let cMap = clientsById
        let tMap = tasksById
        return list.reduce(0) { acc, entry in
            acc + BillingCalculator.amount(
                entry: entry,
                task: tMap[entry.taskId],
                client: cMap[entry.clientId],
                at: now,
                applyRounding: applyRounding
            )
        }
    }

    var todayTotals: (seconds: Double, amount: Double) {
        (totalSeconds(for: todayEntries), totalAmount(for: todayEntries))
    }

    // MARK: - Recent Tasks (for Menu Bar, Quick Switcher & Toolbar)

    var recentTasks: [(client: Client, task: TaskItem)] {
        var seen = Set<String>()
        var result: [(Client, TaskItem)] = []
        let cMap = clientsById
        let tMap = tasksById

        for entry in entries {
            if !seen.contains(entry.taskId),
               let c = cMap[entry.clientId], !c.isArchived,
               let t = tMap[entry.taskId], !t.isArchived,
               !t.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                seen.insert(entry.taskId)
                result.append((c, t))
            }
            if result.count >= 6 { break }
        }

        if result.count < 6 {
            for t in tasks where !t.isArchived && !t.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if !seen.contains(t.id), let c = cMap[t.clientId], !c.isArchived {
                    seen.insert(t.id)
                    result.append((c, t))
                }
                if result.count >= 6 { break }
            }
        }
        return result
    }

    // MARK: - Actions

    var sortedActiveClients: [Client] {
        activeClients.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Returns (creating if needed) the reusable hidden default/untitled task ID for a client so SQLite foreign keys stay valid.
    func ensureDefaultTaskId(for clientId: String) -> String {
        guard !clientId.isEmpty else { return "" }
        let untitledId = "untitled-\(clientId)"
        if let existing = tasks.first(where: { $0.id == untitledId && !$0.isArchived }) {
            return existing.id
        }
        if let existingBlank = tasks.first(where: {
            $0.clientId == clientId &&
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !$0.isArchived
        }) {
            return existingBlank.id
        }
        guard let store else { return "" }
        do {
            let created = TaskItem(id: untitledId, clientId: clientId, name: "")
            let saved = try store.saveTask(created)
            tasks.append(saved)
            tasksById[saved.id] = saved
            return saved.id
        } catch {
            errorMessage = error.localizedDescription
            return tasks.first(where: { $0.clientId == clientId })?.id ?? ""
        }
    }

    /// Starts a live timer immediately with a blank/untitled description for the given client (or top client in Clients list).
    func startQuickTimer(clientId: String? = nil) {
        guard let store else { return }
        guard let targetClient = (clientId.flatMap { client(for: $0) } ?? sortedActiveClients.first),
              !targetClient.isArchived else {
            showToast("Create a client first to start a timer")
            return
        }
        do {
            let defaultTaskId = ensureDefaultTaskId(for: targetClient.id)
            guard !defaultTaskId.isEmpty else { return }
            let outcome = try store.startTimer(clientId: targetClient.id, taskId: defaultTaskId, isAuto: false, source: "manual", notes: "")
            reloadAll()
            if case .alreadyRunning = outcome {
                showToast("Timer already running for \(targetClient.name)")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func startTimer(clientId: String, taskId: String, notes: String = "") {
        guard let store else { return }
        do {
            let outcome = try store.startTimer(clientId: clientId, taskId: taskId, isAuto: false, source: "manual", notes: notes)
            reloadAll()
            if case .alreadyRunning = outcome {
                let rawTaskName = task(for: taskId)?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let label = !rawTaskName.isEmpty ? rawTaskName : (client(for: clientId)?.name ?? "this entry")
                showToast("Timer already running for \"\(label)\"")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Starts a live timer from a Saved Entry, populating Description (`notes`) with its name,
    /// selecting its client, and linking its taskId so any rate override is applied.
    func startSavedEntryTimer(_ savedEntry: TaskItem) {
        startTimer(
            clientId: savedEntry.clientId,
            taskId: savedEntry.id,
            notes: savedEntry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// Resumes a stopped entry from today in-place, preserving tracked duration without billing the idle gap.
    func resumeStoppedEntry(id: String) {
        guard let store else { return }
        do {
            _ = try store.resumeStoppedEntry(id: id)
            reloadAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func resumeStoppedEntry(id: UUID) {
        resumeStoppedEntry(id: id.uuidString)
    }

    func stopTimer(id: String? = nil) {
        guard let store else { return }
        do {
            let liveActive = try store.fetchActiveTimers()
            if let id {
                guard liveActive.contains(where: { $0.id == id }) else {
                    reloadAll()
                    return
                }
                _ = try store.stopTimer(id: id)
            } else {
                guard let primary = liveActive.first(where: { $0.isRunning }) ?? liveActive.first else {
                    reloadAll()
                    return
                }
                _ = try store.stopTimer(id: primary.id)
            }
            reloadAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func stopAllTimers() {
        guard let store else { return }
        do {
            _ = try store.stopTimer(stopAll: true)
            reloadAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func togglePauseResume(id: String? = nil) {
        guard let store else { return }
        do {
            // Read live DB state so stale UI state never pauses/resumes the wrong concurrent timer.
            let liveActive = try store.fetchActiveTimers()
            let target: TimeEntry?
            if let id {
                target = liveActive.first(where: { $0.id == id })
            } else {
                target = liveActive.first(where: { $0.isRunning }) ?? liveActive.first
            }
            guard let target else {
                reloadAll()
                return
            }
            if target.isPaused {
                _ = try store.resumeActiveTimer(id: target.id)
            } else {
                _ = try store.pauseActiveTimer(id: target.id)
            }
            reloadAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Saves a time entry while checking fresh SQLite state so stale UI snapshots never clobber
    /// external CLI/watcher stop, pause, resume, or soft-delete mutations.
    func saveEntry(_ entry: TimeEntry, didEditTimeRange: Bool = true, wasRunningAtOpen: Bool = false) {
        guard let store else { return }
        do {
            let existing = try store.fetchTimeEntries(includeDeleted: true).first(where: { $0.id == entry.id })
            if let existing {
                if existing.deletedAt != nil {
                    reloadAll()
                    showToast("Entry was deleted externally")
                    return
                }

                var merged = existing
                merged.clientId = entry.clientId
                merged.taskId = entry.taskId
                merged.notes = entry.notes
                merged.hourlyRateOverride = entry.hourlyRateOverride
                merged.roundingMinutesOverride = entry.roundingMinutesOverride

                if didEditTimeRange {
                    if wasRunningAtOpen {
                        if let externalEnd = existing.endTime {
                            // Timer was stopped externally while popover was open: never resurrect it.
                            merged.endTime = externalEnd
                            merged.pausedAt = existing.pausedAt
                            merged.pausedSeconds = existing.pausedSeconds
                            if entry.startTime < externalEnd {
                                merged.startTime = entry.startTime
                            } else {
                                showToast("Timer was stopped externally; kept existing end time")
                            }
                        } else {
                            // Still running: apply edited start time, preserve fresh pause fields from DB.
                            merged.startTime = entry.startTime
                            merged.endTime = nil
                            merged.pausedAt = existing.pausedAt
                            merged.pausedSeconds = existing.pausedSeconds
                        }
                    } else if existing.endTime == nil {
                        // Entry was resumed externally while editing a stopped entry: do not silently stop it.
                        merged.endTime = nil
                        merged.pausedAt = existing.pausedAt
                        merged.pausedSeconds = existing.pausedSeconds
                        if entry.startTime <= (existing.pausedAt ?? Date()) {
                            merged.startTime = entry.startTime
                        }
                        showToast("Timer was resumed externally; kept running state")
                    } else {
                        merged.startTime = entry.startTime
                        merged.endTime = entry.endTime
                        let rawSpan = max(0, (entry.endTime ?? Date()).timeIntervalSince(entry.startTime))
                        merged.pausedSeconds = min(max(0, entry.pausedSeconds), rawSpan)
                        merged.pausedAt = nil
                    }
                }
                _ = try store.saveTimeEntry(merged)
            } else {
                _ = try store.saveTimeEntry(entry)
            }
            reloadAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func softDeleteEntry(_ entry: TimeEntry) {
        guard let store else { return }
        do {
            _ = try store.softDeleteTimeEntry(id: entry.id)
            showUndoBanner(UndoBannerItem(message: "Entry deleted", entityType: "entry", entityId: entry.id))
            reloadAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Drag-Merge Time Entries

    func canMergeEntries(sourceId: String, targetId: String) -> Bool {
        guard sourceId != targetId else { return false }
        guard let source = entries.first(where: { $0.id == sourceId && $0.deletedAt == nil }),
              let target = entries.first(where: { $0.id == targetId && $0.deletedAt == nil }) else {
            return false
        }
        return source.clientId == target.clientId &&
            Calendar.current.isDate(source.startTime, inSameDayAs: target.startTime)
    }

    func canMergeEntries(sourceId: UUID, targetId: UUID) -> Bool {
        canMergeEntries(sourceId: sourceId.uuidString, targetId: targetId.uuidString)
    }

    func mergedDurationPreview(
        sourceId: String,
        targetId: String,
        at now: Date = Date()
    ) -> (addedSeconds: TimeInterval, combinedSeconds: TimeInterval, keepsRunning: Bool)? {
        guard sourceId != targetId,
              let source = entries.first(where: { $0.id == sourceId && $0.deletedAt == nil }),
              let target = entries.first(where: { $0.id == targetId && $0.deletedAt == nil }),
              source.clientId == target.clientId,
              Calendar.current.isDate(source.startTime, inSameDayAs: target.startTime) else {
            return nil
        }
        let added = source.rawDurationSeconds(at: now)
        let combined = target.rawDurationSeconds(at: now) + added
        let keepsRunning = target.isRunning || (target.endTime != nil && source.isRunning)
        return (addedSeconds: added, combinedSeconds: combined, keepsRunning: keepsRunning)
    }

    func mergedDurationPreview(
        sourceId: UUID,
        targetId: UUID,
        at now: Date = Date()
    ) -> (addedSeconds: TimeInterval, combinedSeconds: TimeInterval, keepsRunning: Bool)? {
        mergedDurationPreview(sourceId: sourceId.uuidString, targetId: targetId.uuidString, at: now)
    }

    func mergeEntries(sourceId: String, targetId: String) {
        guard let store else { return }
        guard canMergeEntries(sourceId: sourceId, targetId: targetId) else { return }
        let mergeNow = Date()
        do {
            let result = try store.mergeTimeEntries(sourceId: sourceId, targetId: targetId, now: mergeNow)
            let addedSeconds = result.deletedSource.rawDurationSeconds(at: mergeNow)
            let formattedAdded = formatWHDuration(addedSeconds)
            let targetTitle = mergeDisplayTitle(for: result.mergedTarget)
            reloadAll()
            showUndoBanner(UndoBannerItem(
                message: "Merged +\(formattedAdded) into \(targetTitle)",
                entityType: "merge",
                entityId: result.deletedSource.id,
                previousTarget: result.previousTarget
            ))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func mergeEntries(sourceId: UUID, targetId: UUID) {
        mergeEntries(sourceId: sourceId.uuidString, targetId: targetId.uuidString)
    }

    private func mergeDisplayTitle(for entry: TimeEntry) -> String {
        let trimmedNotes = entry.notes
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNotes.isEmpty {
            return trimmedNotes
        }
        let trimmedTask = task(for: entry.taskId)?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedTask.isEmpty {
            return trimmedTask
        }
        let trimmedClient = client(for: entry.clientId)?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedClient.isEmpty {
            return trimmedClient
        }
        return "entry"
    }

    func duplicateEntry(_ entry: TimeEntry) {
        guard let store, let end = entry.endTime else { return }
        let copy = TimeEntry(
            clientId: entry.clientId,
            taskId: entry.taskId,
            startTime: entry.startTime,
            endTime: end,
            pausedSeconds: entry.pausedSeconds,
            hourlyRateOverride: entry.hourlyRateOverride,
            roundingMinutesOverride: entry.roundingMinutesOverride,
            isAutoTracked: false,
            source: "manual",
            notes: entry.notes
        )
        do {
            _ = try store.saveTimeEntry(copy)
            reloadAll()
            showToast("Duplicated entry")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func copyEntrySummary(_ entry: TimeEntry) {
        let client = client(for: entry.clientId)
        let task = task(for: entry.taskId)
        let referenceDate = Date()
        let rawSec = entry.rawDurationSeconds(at: referenceDate)
        let rounding = BillingCalculator.effectiveRoundingMinutes(entry: entry, client: client)
        let billSec = entry.isActive ? rawSec : BillingCalculator.billableSeconds(rawSeconds: rawSec, roundingMinutes: rounding)
        let amount = BillingCalculator.amount(entry: entry, task: task, client: client, at: referenceDate)
        let noteLine = entry.notes
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let clientName = client?.name ?? "Client"
        let line: String
        if !noteLine.isEmpty {
            line = "\(noteLine) • \(clientName) — \(formatWHDuration(billSec)) (\(formatCurrency(amount)))"
        } else {
            line = "\(clientName) — \(formatWHDuration(billSec)) (\(formatCurrency(amount)))"
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(line, forType: .string)
        showToast("Copied summary to clipboard")
    }

    func saveClient(_ client: Client) {
        guard let store else { return }
        do {
            _ = try store.saveClient(client)
            reloadAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func softDeleteClient(_ client: Client) {
        guard let store else { return }
        do {
            _ = try store.softDeleteClient(id: client.id)
            showUndoBanner(UndoBannerItem(message: "Deleted client \"\(client.name)\"", entityType: "client", entityId: client.id))
            reloadAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func saveTask(_ task: TaskItem) {
        guard let store else { return }
        do {
            _ = try store.saveTask(task)
            reloadAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func softDeleteTask(_ task: TaskItem) {
        guard let store else { return }
        do {
            _ = try store.softDeleteTask(id: task.id)
            showUndoBanner(UndoBannerItem(message: "Deleted log template \"\(task.name)\"", entityType: "task", entityId: task.id))
            reloadAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func saveRule(_ rule: AutomationRule) {
        guard let store else { return }
        do {
            _ = try store.saveAutomationRule(rule)
            reloadAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func softDeleteRule(_ rule: AutomationRule) {
        guard let store else { return }
        do {
            _ = try store.softDeleteAutomationRule(id: rule.id)
            showUndoBanner(UndoBannerItem(message: "Deleted rule \"\(rule.name)\"", entityType: "rule", entityId: rule.id))
            reloadAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func showUndoBanner(_ item: UndoBannerItem) {
        undoBanner = item
        let itemId = item.id
        Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if undoBanner?.id == itemId {
                undoBanner = nil
            }
        }
    }

    func performUndo() {
        guard let store, let item = undoBanner else { return }
        do {
            switch item.entityType {
            case "entry": _ = try store.restoreTimeEntry(id: item.entityId)
            case "client": _ = try store.restoreClient(id: item.entityId)
            case "task": _ = try store.restoreTask(id: item.entityId)
            case "rule": _ = try store.restoreAutomationRule(id: item.entityId)
            case "merge":
                if let previousTarget = item.previousTarget {
                    try store.undoMergeTimeEntries(previousTarget: previousTarget, deletedSourceId: item.entityId)
                }
            default: break
            }
            let wasMerge = item.entityType == "merge"
            undoBanner = nil
            reloadAll()
            showToast(wasMerge ? "Merge undone" : "Restored")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func backupNow() {
        performBackupNowAsync()
    }

    /// Runs SQLite + CSV + iCloud Drive backup off the main thread with a unified in-flight guard.
    func performBackupNowAsync(onComplete: (() -> Void)? = nil) {
        guard let store else {
            onComplete?()
            return
        }
        guard !isBackingUp else {
            showToast("Backup already in progress…")
            onComplete?()
            return
        }
        isBackingUp = true
        let backupManager = store.backupManager

        Task.detached(priority: .userInitiated) {
            let result: Result<BackupResult, Error>
            do {
                result = .success(try backupManager.performBackupNow())
            } catch {
                result = .failure(error)
            }

            await MainActor.run { [weak self] in
                self?.isBackingUp = false
                switch result {
                case .success(let backup):
                    self?.refreshVaultStatusAsync()
                    self?.showToast(backup.isICloud ? "Backed up to iCloud Drive" : "Backed up locally")
                case .failure(let error):
                    self?.errorMessage = error.localizedDescription
                }
                onComplete?()
            }
        }
    }

    func quickExportCSV() {
        let weekList = thisWeekEntries.filter { entry in
            if let filterId = selectedClientFilterId, entry.clientId != filterId {
                return false
            }
            if filterAutoOnly && !entry.isAutoTracked {
                return false
            }
            return true
        }
        guard !weekList.isEmpty else {
            showToast("No entries this week to export")
            return
        }
        exportWithSavePanel(
            entries: weekList,
            format: .csv,
            options: ExportOptions(title: "Hourhand Timesheet — This Week", currencyCode: currencyCode)
        )
    }

    func exportWithSavePanel(entries exportEntries: [TimeEntry], format: ExportFormat, options: ExportOptions) {
        let panel = NSSavePanel()
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        panel.nameFieldStringValue = "Hourhand-\(df.string(from: Date())).\(format.fileExtension)"
        panel.canCreateDirectories = true

        if panel.runModal() == .OK, let url = panel.url {
            let cMap = clientsById
            let tMap = tasksById
            let referenceDate = now
            let count = exportEntries.count
            Task.detached(priority: .userInitiated) {
                do {
                    switch format {
                    case .csv:
                        let csv = ReportExporter.generateCSV(entries: exportEntries, clientsById: cMap, tasksById: tMap, options: options, referenceDate: referenceDate)
                        try Data(csv.utf8).write(to: url, options: [.atomic])
                    case .json:
                        let data = try ReportExporter.generateJSON(entries: exportEntries, clientsById: cMap, tasksById: tMap, options: options, referenceDate: referenceDate)
                        try data.write(to: url, options: [.atomic])
                    case .summary:
                        let txt = ReportExporter.generateSummary(entries: exportEntries, clientsById: cMap, tasksById: tMap, options: options, referenceDate: referenceDate)
                        try Data(txt.utf8).write(to: url, options: [.atomic])
                    case .pdf:
                        let pdf = ReportExporter.generatePDF(entries: exportEntries, clientsById: cMap, tasksById: tMap, options: options, referenceDate: referenceDate)
                        try pdf.write(to: url, options: [.atomic])
                    }
                    await MainActor.run { [weak self] in
                        self?.showToast("Exported \(count) entries to \(url.lastPathComponent)")
                    }
                } catch {
                    await MainActor.run { [weak self] in
                        self?.errorMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    func saveCustomExportText(_ text: String, fileExtension: String, count: Int) {
        let panel = NSSavePanel()
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        panel.nameFieldStringValue = "Hourhand-\(df.string(from: Date())).\(fileExtension)"
        panel.canCreateDirectories = true

        if panel.runModal() == .OK, let url = panel.url {
            do {
                try Data(text.utf8).write(to: url, options: [.atomic])
                showToast("Exported \(count) entries to \(url.lastPathComponent)")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func copySummary(entries exportEntries: [TimeEntry], options: ExportOptions) {
        let summary = ReportExporter.generateSummary(
            entries: exportEntries,
            clientsById: clientsById,
            tasksById: tasksById,
            options: options,
            referenceDate: now
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(summary, forType: .string)
        showToast("Summary copied to clipboard")
    }

    func showToast(_ message: String) {
        let id = UUID()
        toastId = id
        toastMessage = message
        Task {
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            if toastId == id {
                toastMessage = nil
                toastId = nil
            }
        }
    }
}
