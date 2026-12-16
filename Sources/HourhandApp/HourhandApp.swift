import SwiftUI
import AppKit
import Combine
import HourhandCore

@main
struct HourhandApp: App {
    @StateObject private var vm: AppViewModel
    private let menuBarClock: MenuBarClockModel
    @Environment(\.openWindow) private var openWindow

    init() {
        let viewModel = AppViewModel()
        _vm = StateObject(wrappedValue: viewModel)
        menuBarClock = MenuBarClockModel(vm: viewModel)
        DispatchQueue.main.async {
            AppIconManager.applyFromDefaults()
        }
    }

    private func activateMainWindow() {
        openWindow(id: "main")
        NSApplication.shared.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            if let mainWindow = NSApp.windows.first(where: {
                $0.identifier?.rawValue == "main" || ($0.canBecomeMain && $0.title == "Hourhand")
            }) {
                if mainWindow.isMiniaturized {
                    mainWindow.deminiaturize(nil)
                }
                mainWindow.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func navigateToTab(_ tab: SidebarTab) {
        vm.showQuickSwitcher = false
        vm.showAddEntrySheet = false
        activateMainWindow()
        vm.selectedTab = tab
    }

    var body: some Scene {
        Window("Hourhand", id: "main") {
            ContentView()
                .environmentObject(vm)
                .frame(minWidth: 680, minHeight: 460)
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1060, height: 700)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    navigateToTab((vm.selectedTab == .settings) ? .timeLog : .settings)
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandGroup(replacing: .newItem) {
                Button("New Time Entry…") {
                    vm.showQuickSwitcher = false
                    activateMainWindow()
                    let needsTabSwitch = vm.selectedTab != .timeLog
                    if needsTabSwitch {
                        vm.selectedTab = .timeLog
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                            vm.showAddEntrySheet = true
                        }
                    } else {
                        DispatchQueue.main.async {
                            vm.showAddEntrySheet = true
                        }
                    }
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("Quick Switcher…") {
                    activateMainWindow()
                    if !vm.showAddEntrySheet {
                        vm.showQuickSwitcher.toggle()
                    }
                }
                .keyboardShortcut("k", modifiers: .command)

                Divider()

                Button("Export…") {
                    navigateToTab(.export)
                }
                .keyboardShortcut("e", modifiers: .command)

                Button("Quick Export CSV…") {
                    vm.quickExportCSV()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])

                Button("Back Up Now") {
                    vm.performBackupNowAsync()
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])
            }

            CommandGroup(replacing: .undoRedo) {
                Button(vm.undoBanner.map { "Undo \($0.message)" } ?? "Undo") {
                    if let textView = NSApp.keyWindow?.firstResponder as? NSTextView,
                       textView.undoManager?.canUndo == true {
                        NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
                    } else if vm.undoBanner != nil {
                        vm.performUndo()
                    } else {
                        NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
                    }
                }
                .keyboardShortcut("z", modifiers: .command)

                Button("Redo") {
                    NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
            }

            CommandMenu("Navigate") {
                Button("Time log") {
                    navigateToTab(.timeLog)
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("Log Templates") {
                    navigateToTab(.tasks)
                }
                .keyboardShortcut("2", modifiers: .command)

                Button("Clients") {
                    navigateToTab(.clients)
                }
                .keyboardShortcut("3", modifiers: .command)

                Button("Export") {
                    navigateToTab(.export)
                }
                .keyboardShortcut("4", modifiers: .command)

                Button("Analytics") {
                    navigateToTab(.analytics)
                }
                .keyboardShortcut("5", modifiers: .command)
            }
        }

        MenuBarExtra {
            MenuBarPopoverView(openMainWindow: {
                activateMainWindow()
            })
            .environmentObject(vm)
        } label: {
            MenuBarLabelView(clock: menuBarClock)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
private enum MenuBarIconCache {
    static let idleTimer: NSImage = PhosphorIcon.nsImage(.timer, size: 15, strokeWidth: 1.8)
    private static var activeIcons: [String: NSImage] = [:]

    static func activeIcon(isPaused: Bool, colorHex: String) -> NSImage {
        let key = "\(isPaused ? "p" : "r"):\(colorHex.lowercased())"
        if let cached = activeIcons[key] {
            return cached
        }
        let tint = NSColor(Color(hex: colorHex))
        let image = PhosphorIcon.nsImage(
            isPaused ? .pause : .circle,
            size: isPaused ? 10 : 8.5,
            filled: true,
            tint: tint
        )
        if activeIcons.count > 64 {
            activeIcons.removeAll(keepingCapacity: true)
        }
        activeIcons[key] = image
        return image
    }
}

@MainActor
final class MenuBarClockModel: ObservableObject {
    @Published private(set) var displayText: String = ""
    @Published private(set) var hasActiveEntry: Bool = false
    @Published private(set) var isPaused: Bool = false
    @Published private(set) var colorHex: String = "#007aff"

    private var primaryEntry: TimeEntry?
    private var activeCount: Int = 0
    private var timer: Timer?
    private var cancellable: AnyCancellable?

    init(vm: AppViewModel) {
        sync(activeEntries: vm.activeEntries, clients: vm.clients)
        cancellable = Publishers.CombineLatest(vm.$activeEntries, vm.$clients)
            .sink { [weak self] activeEntries, clients in
                self?.sync(activeEntries: activeEntries, clients: clients)
            }
    }

    deinit {
        timer?.invalidate()
    }

    func sync(activeEntries: [TimeEntry], clients: [Client]) {
        let primary = activeEntries.first(where: { $0.isRunning }) ?? activeEntries.first
        primaryEntry = primary
        activeCount = activeEntries.count

        guard let primary else {
            stopTimer()
            if hasActiveEntry { hasActiveEntry = false }
            if isPaused { isPaused = false }
            if !displayText.isEmpty { displayText = "" }
            return
        }

        let nextColorHex = clients.first(where: { $0.id == primary.clientId })?.colorHex ?? "#007aff"
        let nextIsPaused = primary.isPaused

        if !hasActiveEntry { hasActiveEntry = true }
        if isPaused != nextIsPaused { isPaused = nextIsPaused }
        if colorHex != nextColorHex { colorHex = nextColorHex }

        refreshDisplayText(at: Date())

        if primary.isRunning {
            startTimerIfNeeded()
        } else {
            stopTimer()
        }
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        let newTimer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        newTimer.tolerance = 0.1
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard let primary = primaryEntry, primary.isRunning else {
            stopTimer()
            return
        }
        refreshDisplayText(at: Date())
    }

    private func refreshDisplayText(at now: Date) {
        guard let primary = primaryEntry else {
            if !displayText.isEmpty { displayText = "" }
            return
        }
        let refDate = primary.isPaused ? (primary.pausedAt ?? now) : now
        let clock = HourhandFormatting.formatCompactClock(primary.rawDurationSeconds(at: refDate))
        let formatted = activeCount > 1 ? "\(activeCount) · \(clock)" : clock
        if displayText != formatted {
            displayText = formatted
        }
    }
}

struct MenuBarLabelView: View {
    @ObservedObject var clock: MenuBarClockModel

    var body: some View {
        HStack(spacing: 5) {
            if clock.hasActiveEntry {
                Image(nsImage: MenuBarIconCache.activeIcon(isPaused: clock.isPaused, colorHex: clock.colorHex))
                    .renderingMode(.original)

                Text(clock.displayText)
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
            } else {
                Image(nsImage: MenuBarIconCache.idleTimer)
                    .renderingMode(.template)
            }
        }
    }
}

struct MenuBarPopoverView: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue
    @AppStorage(ThemeStorageKeys.appearanceMode) private var appearanceModeRaw: String = AppAppearanceMode.system.rawValue
    @State private var openHovered = false
    @State private var stopAllHovered = false
    let openMainWindow: () -> Void

    private var activeTheme: AppTheme {
        AppTheme.resolved(from: selectedThemeRaw)
    }

    private var activeAppearance: AppAppearanceMode {
        AppAppearanceMode.resolved(from: appearanceModeRaw)
    }

    var body: some View {
        let activeAccent = activeTheme.accentColor(for: scheme)
        let t = HVTheme(scheme: scheme, accent: activeAccent)

        VStack(alignment: .leading, spacing: 12) {
            if vm.storeInitError != nil {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Database unavailable")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.red)
                    Text("Open Hourhand to inspect the data folder or retry loading your vault.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
            } else if !vm.activeEntries.isEmpty {
                if vm.activeEntries.count > 1 {
                    HStack {
                        Text("\(vm.activeEntries.count) Active Timers")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Stop All") {
                            vm.stopAllTimers()
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(stopAllHovered ? Color.red.opacity(0.12) : .clear)
                        )
                        .buttonStyle(.plain)
                        .onHover { stopAllHovered = $0 }
                    }
                    .padding(.horizontal, 4)
                }

                if vm.activeEntries.count > 2 {
                    ScrollView {
                        activeTimersStack
                    }
                    .frame(height: 250)
                } else {
                    activeTimersStack
                }
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("No active timer")
                            .font(.system(size: 14, weight: .semibold))
                        let today = vm.todayTotals
                        Text("Today: \(vm.formatCurrency(today.amount)) · \(vm.formatWHDuration(today.seconds))")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer()
                }
                .padding(.horizontal, 8)
            }

            if !vm.recentTasks.isEmpty {
                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Text(vm.activeEntries.isEmpty ? "Quick Start" : "Start Another Timer")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 2)

                    let activeTaskIds = Set(vm.activeEntries.map(\.taskId))
                    ForEach(vm.recentTasks.prefix(4), id: \.task.id) { item in
                        let isAlreadyActive = activeTaskIds.contains(item.task.id)
                        MenuBarQuickTaskRow(client: item.client, task: item.task, isActive: isAlreadyActive) {
                            vm.startSavedEntryTimer(item.task)
                        }
                    }
                }
            }

            Divider()

            Button {
                openMainWindow()
            } label: {
                HStack {
                    Text("Open Hourhand…")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.tint)
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(openHovered ? t.hover : .clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { openHovered = $0 }
        }
        .padding(14)
        .frame(width: 336)
        .tint(activeAccent)
        .preferredColorScheme(activeAppearance.preferredColorScheme)
    }

    private var activeTimersStack: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(vm.activeEntries) { active in
                let client = vm.client(for: active.clientId)
                let task = vm.task(for: active.taskId)

                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(Color(hex: client?.colorHex ?? "#00B4D8"))
                            .frame(width: 8, height: 8)
                            .padding(.top, 4)

                        VStack(alignment: .leading, spacing: 2) {
                            let noteLine = active.notes
                                .replacingOccurrences(of: "\r\n", with: " ")
                                .replacingOccurrences(of: "\n", with: " ")
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            let rawTaskName = task?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            let primaryLabel = !noteLine.isEmpty
                                ? noteLine
                                : (!rawTaskName.isEmpty ? rawTaskName : (client?.name ?? "Timer"))
                            let showClientLine = (!noteLine.isEmpty || !rawTaskName.isEmpty) && client != nil

                            Text(primaryLabel)
                                .font(.system(size: 13.5, weight: .semibold))
                                .lineLimit(2)
                            if showClientLine || active.isAutoTracked {
                                HStack(spacing: 5) {
                                    if showClientLine {
                                        Text(client?.name ?? "Client")
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    if active.isAutoTracked {
                                        HVAutoTag()
                                            .fixedSize()
                                    }
                                }
                            }
                        }

                        Spacer()

                        if active.isPaused {
                            let refDate = active.pausedAt ?? vm.now
                            liveTimerReadout(entry: active, task: task, client: client, at: refDate)
                        } else {
                            TimelineView(.periodic(from: .now, by: 1.0)) { timeline in
                                liveTimerReadout(entry: active, task: task, client: client, at: timeline.date)
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        HVButton(title: active.isPaused ? "Resume" : "Pause", style: .neutral, fullWidth: true) {
                            vm.togglePauseResume(id: active.id)
                        }
                        HVButton(title: "Stop", style: .danger, fullWidth: true) {
                            vm.stopTimer(id: active.id)
                        }
                    }
                }
                .padding(11)
                .hvElevatedCard(cornerRadius: 12)
            }
        }
    }

    @ViewBuilder
    private func liveTimerReadout(entry: TimeEntry, task: TaskItem?, client: Client?, at date: Date) -> some View {
        let elapsed = entry.rawDurationSeconds(at: date)
        let amount = BillingCalculator.amount(entry: entry, task: task, client: client, at: date)

        VStack(alignment: .trailing, spacing: 2) {
            Text(HourhandFormatting.formatCompactClock(elapsed))
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .monospacedDigit()
            Text(vm.formatCurrency(amount))
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}

private struct MenuBarQuickTaskRow: View {
    @Environment(\.colorScheme) private var scheme
    let client: Client
    let task: TaskItem
    var isActive: Bool = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let t = HVTheme(scheme: scheme)
        Button(action: action) {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color(hex: client.colorHex))
                    .frame(width: 8, height: 8)
                Text("\(client.name) · \(task.name)")
                    .font(.system(size: 13))
                    .foregroundStyle(isActive ? .secondary : (hovered ? .primary : .secondary))
                    .lineLimit(1)
                Spacer()
                if isActive {
                    HVAutoTag(text: "Active")
                        .fixedSize()
                } else {
                    PhosphorIcon(.play, size: 10.5, filled: true)
                        .foregroundStyle(hovered ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovered && !isActive ? t.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isActive)
        .help("\(client.name) · \(task.name)")
        .onHover { hovered = $0 }
    }
}
