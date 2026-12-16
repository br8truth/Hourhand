import SwiftUI
import AppKit
import UniformTypeIdentifiers
import HourhandCore

struct TimeLogView: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue

    @State private var collapsedDays: Set<Date> = []
    @State private var showActiveTimersPopover = false
    @State private var showFilterPopover = false
    @State private var editingEntryId: String? = nil
    @State private var lastPopoverDismissAt: Date = .distantPast
    @State private var hoverPlayButton = false
    @State private var hoverStopButton = false
    @State private var draggedEntryId: String? = nil
    @State private var dropTargetEntryId: String? = nil
    @State private var dropTargetFrame: CGRect? = nil

    private var activeTheme: AppTheme {
        AppTheme.resolved(from: selectedThemeRaw)
    }

    private var isPopoverDismissGuarded: Bool {
        editingEntryId != nil
            || vm.showAddEntrySheet
            || showActiveTimersPopover
            || showFilterPopover
            || Date().timeIntervalSince(lastPopoverDismissAt) < 0.25
    }

    private var groupedDays: [(dayStart: Date, entries: [TimeEntry])] {
        let cal = Calendar.current
        let grouped = Dictionary(grouping: vm.filteredEntries) { entry in
            cal.startOfDay(for: entry.startTime)
        }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0] ?? []) }
    }

    private var entryListAnimationKey: [String] {
        vm.filteredEntries.map(\.id)
    }

    private var entryRowTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .move(edge: .top)),
                removal: .opacity.combined(with: .scale(scale: 0.98))
            )
    }

    private var dayCollapseAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.90)
    }

    private var dayEntriesTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6))
    }

    var body: some View {
        let t = HVTheme(scheme: scheme)

        Group {
            if groupedDays.isEmpty {
                EmptyTimeLogState(
                    hasFilters: vm.hasActiveTimeLogFilter,
                    hasClients: !vm.activeClients.isEmpty,
                    onClearFilters: {
                        vm.selectedClientFilterId = nil
                        vm.filterAutoOnly = false
                    },
                    onAdd: {
                        vm.showAddEntrySheet = true
                    },
                    onGoToClients: {
                        vm.selectedTab = .clients
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(groupedDays.enumerated()), id: \.element.dayStart) { index, group in
                                let isCollapsed = collapsedDays.contains(group.dayStart)

                                VStack(alignment: .leading, spacing: 0) {
                                    WHDayHeaderRow(
                                        dayStart: group.dayStart,
                                        entries: group.entries,
                                        isCollapsed: isCollapsed
                                    ) {
                                        guard !isPopoverDismissGuarded else { return }
                                        withAnimation(dayCollapseAnimation) {
                                            if isCollapsed {
                                                collapsedDays.remove(group.dayStart)
                                            } else {
                                                collapsedDays.insert(group.dayStart)
                                            }
                                        }
                                    }
                                    .zIndex(2)

                                    VStack(spacing: 0) {
                                        if !isCollapsed {
                                            VStack(spacing: 0) {
                                                ForEach(group.entries) { entry in
                                                    WHTimeEntryRow(
                                                        entry: entry,
                                                        editingEntryId: $editingEntryId,
                                                        lastPopoverDismissAt: $lastPopoverDismissAt,
                                                        hasOtherOpenPopover: vm.showAddEntrySheet || showActiveTimersPopover || showFilterPopover,
                                                        draggedEntryId: $draggedEntryId,
                                                        dropTargetEntryId: $dropTargetEntryId
                                                    )
                                                    .transition(entryRowTransition)
                                                }
                                            }
                                            .transition(dayEntriesTransition)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .top)
                                    .clipped()
                                    .zIndex(1)
                                }
                                .padding(.top, index > 0 ? 12 : 0)
                                .id(group.dayStart)
                                .transition(entryRowTransition)
                            }
                        }
                        .frame(maxWidth: 1120, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .animation(
                            reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86),
                            value: entryListAnimationKey
                        )
                        .animation(
                            dayCollapseAnimation,
                            value: collapsedDays
                        )
                    }
                    .padding(.top, 4)
                    .clipped()
                    .coordinateSpace(name: "TimeLogDragSpace")
                    .onPreferenceChange(DropTargetFramePreferenceKey.self) { frame in
                        dropTargetFrame = frame
                    }
                    .overlay {
                        dragMergeOverlay
                    }
                    .onAppear {
                        if let target = vm.scrollToDayTarget {
                            scrollToDay(target, proxy: proxy)
                        }
                    }
                    .onChange(of: vm.scrollToDayTarget) { _, target in
                        if let target {
                            scrollToDay(target, proxy: proxy)
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: groupedDays.isEmpty)
        .background(t.canvasBg)
        .navigationTitle("")
        .onAppear {
            vm.timeLogDidAppear()
            if let target = vm.scrollToDayTarget, groupedDays.isEmpty, vm.hasActiveTimeLogFilter {
                vm.selectedClientFilterId = nil
                vm.filterAutoOnly = false
                _ = target
            }
        }
        .onDisappear {
            draggedEntryId = nil
            dropTargetEntryId = nil
            dropTargetFrame = nil
            vm.timeLogDidDisappear()
        }
        .onChange(of: draggedEntryId) { _, newValue in
            if newValue == nil {
                dropTargetEntryId = nil
                dropTargetFrame = nil
            }
        }
        .onChange(of: dropTargetEntryId) { _, newValue in
            if newValue == nil {
                dropTargetFrame = nil
            }
        }
        .task(id: draggedEntryId) {
            guard draggedEntryId != nil else { return }
            // Grace period for drag session startup before watching for mouse-up / Escape cancellation.
            try? await Task.sleep(nanoseconds: 400_000_000)
            var releasedChecks = 0
            while !Task.isCancelled && draggedEntryId != nil {
                if (NSEvent.pressedMouseButtons & 1) == 0 {
                    releasedChecks += 1
                    if releasedChecks >= 2 {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                            dropTargetEntryId = nil
                            draggedEntryId = nil
                            dropTargetFrame = nil
                        }
                        break
                    }
                } else {
                    releasedChecks = 0
                }
                try? await Task.sleep(nanoseconds: 140_000_000)
            }
        }
        .onChange(of: vm.scrollToDayTarget) { _, target in
            if target != nil, groupedDays.isEmpty, vm.hasActiveTimeLogFilter {
                vm.selectedClientFilterId = nil
                vm.filterAutoOnly = false
            }
        }
        .onChange(of: vm.activeEntries.isEmpty) { _, isEmpty in
            if isEmpty && showActiveTimersPopover {
                showActiveTimersPopover = false
            }
        }
        .onChange(of: vm.showAddEntrySheet) { wasOpen, isOpen in
            if wasOpen && !isOpen { lastPopoverDismissAt = Date() }
        }
        .onChange(of: showActiveTimersPopover) { wasOpen, isOpen in
            if wasOpen && !isOpen { lastPopoverDismissAt = Date() }
        }
        .onChange(of: showFilterPopover) { wasOpen, isOpen in
            if wasOpen && !isOpen { lastPopoverDismissAt = Date() }
        }
        .toolbar {
            // Left: Standalone '+' Add Entry bubble
            ToolbarItem(placement: .navigation) {
                Button {
                    if !vm.showAddEntrySheet && isPopoverDismissGuarded { return }
                    vm.showAddEntrySheet.toggle()
                } label: {
                    HVToolbarIconLabel(icon: .plus, size: 16.5, strokeWidth: 2.0, isDisabled: vm.activeClients.isEmpty)
                }
                .disabled(vm.activeClients.isEmpty)
                .help(vm.activeClients.isEmpty ? "Create a client first to add time entries" : "Add Time Entry (⌘N)")
                .popover(isPresented: $vm.showAddEntrySheet, arrowEdge: .bottom) {
                    EntryEditorPopover(entry: nil, isPresented: $vm.showAddEntrySheet)
                        .environmentObject(vm)
                        .hvThemedPopoverBackground()
                }
            }

            ToolbarSpacer(.fixed, placement: .navigation)

            // Left: Connected Timer Control Pill [ ▶/⏸ | ⏹ ] in ONE ToolbarItem for a single Liquid Glass capsule
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 2) {
                    if let primary = vm.activeEntry {
                        let primaryNote = primary.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                        let primaryLabel = !primaryNote.isEmpty ? primaryNote : (vm.client(for: primary.clientId)?.name ?? "Timer")

                        Button {
                            guard !isPopoverDismissGuarded else { return }
                            vm.togglePauseResume(id: primary.id)
                        } label: {
                            HVToolbarIconLabel(icon: primary.isPaused ? .play : .pause, size: 15.5, filled: true)
                        }
                        .buttonStyle(TimeLogToolbarPillButtonStyle(isHovered: hoverPlayButton, isDisabled: false))
                        .onHover { hoverPlayButton = $0 }
                        .help(primary.isPaused ? "Resume \(primaryLabel)" : "Pause \(primaryLabel)")

                        Button {
                            guard !isPopoverDismissGuarded else { return }
                            vm.stopTimer(id: primary.id)
                        } label: {
                            HVToolbarIconLabel(icon: .stop, size: 14.5, filled: true)
                        }
                        .buttonStyle(TimeLogToolbarPillButtonStyle(isHovered: hoverStopButton, isDisabled: false))
                        .onHover { hoverStopButton = $0 }
                        .help("Stop \(primaryLabel)")
                    } else {
                        let playDisabled = vm.sortedActiveClients.isEmpty
                        let savedEntryPairs: [(task: TaskItem, client: Client)] = vm.activeSavedEntries.compactMap { saved in
                            guard let client = vm.client(for: saved.clientId) else { return nil }
                            return (saved, client)
                        }

                        Button {
                            guard !isPopoverDismissGuarded else { return }
                            vm.startQuickTimer()
                        } label: {
                            HVToolbarIconLabel(icon: .play, size: 15.5, filled: true, isDisabled: playDisabled)
                        }
                        .buttonStyle(TimeLogToolbarPillButtonStyle(isHovered: hoverPlayButton, isDisabled: playDisabled))
                        .background(
                            ToolbarPlayRightClickAnchor(
                                clients: vm.sortedActiveClients,
                                savedEntries: savedEntryPairs,
                                onSelectClient: { client in
                                    vm.startQuickTimer(clientId: client.id)
                                },
                                onSelectSavedEntry: { savedEntry in
                                    vm.startSavedEntryTimer(savedEntry)
                                }
                            )
                        )
                        .disabled(playDisabled)
                        .onHover { hoverPlayButton = $0 }
                        .help(vm.sortedActiveClients.first.map { "Start Timer (\($0.name)) — Right-click for clients & log templates" } ?? "Start Timer")

                        Button {
                            guard !isPopoverDismissGuarded else { return }
                            vm.stopTimer()
                        } label: {
                            HVToolbarIconLabel(icon: .stop, size: 14.5, filled: true, isDisabled: true)
                        }
                        .buttonStyle(TimeLogToolbarPillButtonStyle(isHovered: hoverStopButton, isDisabled: true))
                        .disabled(true)
                        .onHover { hoverStopButton = $0 }
                        .help("Stop Timer")
                    }
                }
                .padding(.horizontal, 2)
            }

            // Compact Live Timer Pill (shows elapsed time + multi-timer count popover)
            if let primary = vm.activeEntry {
                let runningCount = vm.activeEntries.filter { $0.isRunning }.count
                let pausedCount = vm.activeEntries.filter { $0.isPaused }.count
                ToolbarSpacer(.fixed, placement: .navigation)

                ToolbarItem(placement: .navigation) {
                    LiveTimerToolbarPill(
                        primary: primary,
                        activeCount: vm.activeEntries.count,
                        runningCount: runningCount,
                        pausedCount: pausedCount,
                        clientColorHex: vm.client(for: primary.clientId)?.colorHex ?? "#00B4D8"
                    ) {
                        if !showActiveTimersPopover && isPopoverDismissGuarded { return }
                        showActiveTimersPopover.toggle()
                    }
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
                    .help("Active Timers")
                    .popover(isPresented: $showActiveTimersPopover, arrowEdge: .bottom) {
                        ActiveTimersPopover(isPresented: $showActiveTimersPopover)
                            .environmentObject(vm)
                            .hvThemedPopoverBackground()
                    }
                }
            }

            ToolbarSpacer(.flexible)

            // Right: Filter Button
            ToolbarItem(placement: .automatic) {
                Button {
                    if !showFilterPopover && isPopoverDismissGuarded { return }
                    showFilterPopover.toggle()
                } label: {
                    HVToolbarIconLabel(
                        icon: .funnel,
                        size: 14.5,
                        fillOpacity: vm.hasActiveTimeLogFilter ? 0.36 : 0.20,
                        tint: vm.hasActiveTimeLogFilter ? activeTheme.accentColor(for: scheme) : Color.primary
                    )
                }
                .help("Filter Time Log")
                .popover(isPresented: $showFilterPopover, arrowEdge: .bottom) {
                    TimeLogFilterPopover()
                        .environmentObject(vm)
                        .hvThemedPopoverBackground()
                }
            }

            ToolbarSpacer(.fixed)
        }
    }

    @ViewBuilder
    private var dragMergeOverlay: some View {
        GeometryReader { viewportGeo in
            ZStack(alignment: .topLeading) {
                if let sourceId = draggedEntryId,
                   let targetId = dropTargetEntryId,
                   sourceId != targetId,
                   let targetRect = dropTargetFrame,
                   let sourceEntry = vm.entries.first(where: { $0.id == sourceId }),
                   let targetEntry = vm.entries.first(where: { $0.id == targetId }),
                   vm.canMergeEntries(sourceId: sourceId, targetId: targetId) {
                    DragMergeHoverCalloutOverlay(
                        sourceEntry: sourceEntry,
                        targetEntry: targetEntry,
                        targetRect: targetRect,
                        viewportSize: viewportGeo.size
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.84), value: dropTargetEntryId)
        }
        .allowsHitTesting(false)
        .zIndex(50)
    }

    private func scrollToDay(_ target: Date, proxy: ScrollViewProxy) {
        let dayStart = Calendar.current.startOfDay(for: target)
        if !groupedDays.contains(where: { $0.dayStart == dayStart }) && vm.hasActiveTimeLogFilter {
            vm.selectedClientFilterId = nil
            vm.filterAutoOnly = false
        }
        collapsedDays.remove(dayStart)
        DispatchQueue.main.async {
            withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86)) {
                proxy.scrollTo(dayStart, anchor: .top)
            }
            vm.scrollToDayTarget = nil
        }
    }
}

// MARK: - Toolbar Motion Helpers

private struct TimeLogToolbarPillButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isHovered: Bool
    let isDisabled: Bool

    func makeBody(configuration: Configuration) -> some View {
        let hoverFill = Color.primary.opacity(scheme == .dark ? 0.11 : 0.08)
        let pressFill = Color.primary.opacity(scheme == .dark ? 0.17 : 0.13)

        configuration.label
            .frame(width: 28, height: 26)
            .background(
                Circle()
                    .fill(
                        isDisabled
                            ? .clear
                            : (configuration.isPressed ? pressFill : (isHovered ? hoverFill : .clear))
                    )
            )
            .scaleEffect(!isDisabled && configuration.isPressed && !reduceMotion ? 0.92 : 1.0)
            .contentShape(Circle())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: configuration.isPressed)
    }
}

struct HVToolbarIconLabel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let icon: PhosphorIconName
    var size: CGFloat = 14.5
    var strokeWidth: CGFloat = 1.85
    var filled: Bool = false
    var fillOpacity: Double = 0.22
    var tint: Color = .primary
    var isDisabled: Bool = false

    var body: some View {
        PhosphorIcon(icon, size: size, strokeWidth: strokeWidth, fillOpacity: fillOpacity, filled: filled)
            .foregroundStyle(tint)
            .opacity(isDisabled ? 0.38 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: tint)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isDisabled)
    }
}

/// Transparent AppKit anchor embedded in the toolbar Play button label.
/// Intercepts right-click / Control-click on the Play toolbar button to present a minimal native
/// `NSMenu` with colored client dots + client names, while leaving left-click and macOS 26
/// unified Liquid Glass `ToolbarItemGroup` capsule grouping completely untouched.
private struct ToolbarPlayRightClickAnchor: NSViewRepresentable {
    let clients: [Client]
    let savedEntries: [(task: TaskItem, client: Client)]
    let onSelectClient: (Client) -> Void
    let onSelectSavedEntry: (TaskItem) -> Void

    func makeNSView(context: Context) -> ToolbarPlayRightClickAnchorView {
        let view = ToolbarPlayRightClickAnchorView()
        view.clients = clients
        view.savedEntries = savedEntries
        view.onSelectClient = onSelectClient
        view.onSelectSavedEntry = onSelectSavedEntry
        return view
    }

    func updateNSView(_ nsView: ToolbarPlayRightClickAnchorView, context: Context) {
        nsView.clients = clients
        nsView.savedEntries = savedEntries
        nsView.onSelectClient = onSelectClient
        nsView.onSelectSavedEntry = onSelectSavedEntry
    }
}

private final class ToolbarPlayRightClickAnchorView: NSView {
    var clients: [Client] = []
    var savedEntries: [(task: TaskItem, client: Client)] = []
    var onSelectClient: ((Client) -> Void)?
    var onSelectSavedEntry: ((TaskItem) -> Void)?

    private var eventMonitor: Any?
    private var activeMenuHandler: ClientMenuActionHandler?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            removeMonitor()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitor()
        } else {
            removeMonitor()
        }
    }

    deinit {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    private func installMonitor() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            return self.handleMouseEvent(event)
        }
    }

    private func removeMonitor() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }

    private func handleMouseEvent(_ event: NSEvent) -> NSEvent? {
        let isSecondaryClick = event.type == .rightMouseDown
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        guard isSecondaryClick else { return event }

        guard let window = self.window,
              event.window === window,
              !self.isHiddenOrHasHiddenAncestor,
              !clients.isEmpty else {
            return event
        }

        let targetView = resolveButtonTargetView()
        let localPoint = targetView.convert(event.locationInWindow, from: nil)
        let hitRect = targetView === self
            ? bounds.insetBy(dx: -1, dy: -3)
            : targetView.bounds

        guard hitRect.contains(localPoint) else { return event }

        DispatchQueue.main.async { [weak self, weak targetView] in
            guard let self, let targetView else { return }
            self.presentClientMenu(from: targetView)
        }
        return nil
    }

    private func resolveButtonTargetView() -> NSView {
        var current: NSView? = self.superview
        for _ in 0..<8 {
            if let button = current as? NSButton, button.bounds.width < 80 {
                return button
            }
            current = current?.superview
        }
        return self
    }

    @MainActor
    private func presentClientMenu(from anchorView: NSView) {
        guard !clients.isEmpty, anchorView.window != nil else { return }

        let menu = NSMenu()
        menu.autoenablesItems = false

        let savedTasks = savedEntries.map(\.task)
        let handler = ClientMenuActionHandler(
            clients: clients,
            savedEntries: savedTasks,
            onSelectClient: { [weak self] client in
                self?.onSelectClient?(client)
            },
            onSelectSavedEntry: { [weak self] savedEntry in
                self?.onSelectSavedEntry?(savedEntry)
            }
        )
        activeMenuHandler = handler

        for (index, client) in clients.enumerated() {
            let item = NSMenuItem(
                title: client.name,
                action: #selector(ClientMenuActionHandler.selectClient(_:)),
                keyEquivalent: ""
            )
            item.target = handler
            item.tag = index
            item.image = ClientDotImage.dot(hex: client.colorHex, size: 9)
            item.isEnabled = true
            menu.addItem(item)
        }

        if !savedEntries.isEmpty {
            menu.addItem(.separator())

            let savedParent = NSMenuItem(title: "Log Templates", action: nil, keyEquivalent: "")
            savedParent.image = PhosphorIconName.listChecks.nsImage(size: 13.5, strokeWidth: 1.8)
            savedParent.isEnabled = true

            let savedMenu = NSMenu()
            savedMenu.autoenablesItems = false
            for (index, pair) in savedEntries.enumerated() {
                let item = NSMenuItem(
                    title: "\(pair.task.name) — \(pair.client.name)",
                    action: #selector(ClientMenuActionHandler.selectSavedEntry(_:)),
                    keyEquivalent: ""
                )
                item.target = handler
                item.tag = index
                item.image = ClientDotImage.dot(hex: pair.client.colorHex, size: 9)
                item.isEnabled = true
                savedMenu.addItem(item)
            }
            savedParent.submenu = savedMenu
            menu.addItem(savedParent)
        }

        let originY = anchorView.isFlipped
            ? anchorView.bounds.maxY + 4
            : anchorView.bounds.minY - 4
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: originY), in: anchorView)
        activeMenuHandler = nil
    }
}

private final class ClientMenuActionHandler: NSObject {
    private let clients: [Client]
    private let savedEntries: [TaskItem]
    private let onSelectClient: (Client) -> Void
    private let onSelectSavedEntry: (TaskItem) -> Void

    init(
        clients: [Client],
        savedEntries: [TaskItem],
        onSelectClient: @escaping (Client) -> Void,
        onSelectSavedEntry: @escaping (TaskItem) -> Void
    ) {
        self.clients = clients
        self.savedEntries = savedEntries
        self.onSelectClient = onSelectClient
        self.onSelectSavedEntry = onSelectSavedEntry
    }

    @objc func selectClient(_ sender: NSMenuItem) {
        guard clients.indices.contains(sender.tag) else { return }
        onSelectClient(clients[sender.tag])
    }

    @objc func selectSavedEntry(_ sender: NSMenuItem) {
        guard savedEntries.indices.contains(sender.tag) else { return }
        onSelectSavedEntry(savedEntries[sender.tag])
    }
}

private struct LiveTimerToolbarPill: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let primary: TimeEntry
    let activeCount: Int
    let runningCount: Int
    let pausedCount: Int
    let clientColorHex: String
    let action: () -> Void

    private var statusSuffix: String? {
        if activeCount > 1 {
            if runningCount > 0 && pausedCount > 0 {
                return "\(runningCount) running · \(pausedCount) paused"
            } else if pausedCount == activeCount {
                return "\(pausedCount) paused"
            } else {
                return "\(activeCount) active"
            }
        } else if primary.isPaused {
            return "Paused"
        }
        return nil
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                LiveStatusDot(
                    color: Color(hex: clientColorHex),
                    isPaused: primary.isPaused
                )
                LiveElapsedClock(
                    entry: primary,
                    font: .system(size: 13.5, weight: .medium, design: .default),
                    foregroundStyle: primary.isPaused ? .secondary : .primary
                )
                if let statusSuffix {
                    HStack(spacing: 3) {
                        Text("·")
                        Text(statusSuffix)
                            .monospacedDigit()
                            .fixedSize(horizontal: true, vertical: true)
                    }
                    .font(.system(size: 13, weight: .medium, design: .default))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: true)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 6)
            .fixedSize(horizontal: true, vertical: false)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86), value: statusSuffix)
        }
    }
}

// MARK: - Shared Tactile Row & Circle Button Styles + Live Timer Leaves

struct HVRowButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let isLight = scheme == .light
        configuration.label
            .overlay(
                Color.primary.opacity(configuration.isPressed ? (isLight ? 0.065 : 0.085) : 0)
            )
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct TactileCircleButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.90 : 1.0)
            .animation(reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

struct LiveStatusDot: View {
    let color: Color
    let isPaused: Bool
    var size: CGFloat = 8

    var body: some View {
        Group {
            if isPaused {
                Circle()
                    .strokeBorder(color.opacity(0.8), lineWidth: 1.5)
                    .frame(width: size, height: size)
            } else {
                Circle()
                    .fill(color)
                    .frame(width: size, height: size)
                    .shadow(color: color.opacity(0.65), radius: 3.5)
            }
        }
        .frame(width: 14, height: 14, alignment: .center)
    }
}

private struct LiveElapsedClock: View {
    let entry: TimeEntry
    var font: Font = .system(size: 14.5, weight: .medium, design: .default)
    var foregroundStyle: Color = .primary

    var body: some View {
        if entry.isRunning {
            TimelineView(.periodic(from: .now, by: 1.0)) { context in
                clockLabel(HourhandFormatting.formatCompactClock(entry.rawDurationSeconds(at: context.date)))
            }
        } else {
            clockLabel(HourhandFormatting.formatCompactClock(entry.rawDurationSeconds(at: Date())))
        }
    }

    private func clockLabel(_ clockText: String) -> some View {
        Text(clockText)
            .font(font)
            .monospacedDigit()
            .foregroundStyle(foregroundStyle)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: true)
            .contentTransition(.identity)
            .transaction { $0.animation = nil }
            .frame(minWidth: clockText.count > 5 ? 66 : 48, alignment: .trailing)
            .padding(.vertical, 2)
    }
}

// MARK: - Day Header

private struct WHDayHeaderRow: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let dayStart: Date
    let entries: [TimeEntry]
    let isCollapsed: Bool
    let onToggle: () -> Void

    @State private var isHovered = false

    private static let dayFormatter: DateFormatter = {
        let df = DateFormatter()
        df.timeZone = .autoupdatingCurrent
        df.dateFormat = "EEE, MMM d, yyyy"
        return df
    }()

    var body: some View {
        let t = HVTheme(scheme: scheme)
        let daySeconds = vm.totalSeconds(for: entries)
        let dayAmount = vm.totalAmount(for: entries)
        let formattedAmount = vm.formatCurrency(dayAmount)
        let formattedDuration = vm.formatWHDuration(daySeconds)
        let sectionBand = Color.primary.opacity(t.isLight ? 0.025 : 0.035)

        VStack(spacing: 0) {
            Button(action: onToggle) {
                HStack(alignment: .center, spacing: 10) {
                    PhosphorIcon(.caretDown, size: 12, strokeWidth: 1.9)
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                        .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.90), value: isCollapsed)
                        .accessibilityHidden(true)

                    Text(Self.dayFormatter.string(from: dayStart))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)

                    if isCollapsed {
                        Text("(\(entries.count) \(entries.count == 1 ? "entry" : "entries"))")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .transition(.opacity)
                    }

                    Spacer()

                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(formattedAmount)
                            .font(.system(size: 13.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: formattedAmount)
                        Text("·")
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundStyle(Color.secondary.opacity(0.65))
                        Text(formattedDuration)
                            .font(.system(size: 14.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: formattedDuration)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(isHovered ? t.hover : sectionBand)
                .contentShape(Rectangle())
            }
            .buttonStyle(HVRowButtonStyle())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
            .onHover { isHovered = $0 }
            .accessibilityValue(isCollapsed ? "Collapsed, \(entries.count) entries" : "Expanded, \(entries.count) entries")

            Rectangle()
                .fill(t.hairline)
                .frame(height: 1 / scale)
        }
    }
}

// MARK: - Time Entry Row

private struct WHTimeEntryRow: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue

    let entry: TimeEntry
    @Binding var editingEntryId: String?
    @Binding var lastPopoverDismissAt: Date
    let hasOtherOpenPopover: Bool
    @Binding var draggedEntryId: String?
    @Binding var dropTargetEntryId: String?

    @State private var isHovered = false

    private var isBeingDragged: Bool {
        draggedEntryId == entry.id
    }

    private var isDropTarget: Bool {
        dropTargetEntryId == entry.id && draggedEntryId != nil && draggedEntryId != entry.id
    }

    private var isEditorPresented: Binding<Bool> {
        Binding(
            get: { editingEntryId == entry.id },
            set: { newValue in
                if newValue {
                    editingEntryId = entry.id
                } else if editingEntryId == entry.id {
                    editingEntryId = nil
                    lastPopoverDismissAt = Date()
                }
            }
        )
    }

    private var isActionGuarded: Bool {
        editingEntryId != nil || hasOtherOpenPopover || Date().timeIntervalSince(lastPopoverDismissAt) < 0.25
    }

    private func handleRowClick() {
        if isActionGuarded {
            editingEntryId = nil
            return
        }
        editingEntryId = entry.id
    }

    private var activeTheme: AppTheme {
        AppTheme.resolved(from: selectedThemeRaw)
    }

    var body: some View {
        let activeAccent = activeTheme.accentColor(for: scheme)
        let t = HVTheme(scheme: scheme, accent: activeAccent)
        let client = vm.client(for: entry.clientId)
        let hex = client?.colorHex ?? "#00B4D8"
        let isStartedToday = Calendar.current.isDateInToday(entry.startTime)
        let canResumeToday = !entry.isActive && isStartedToday && !(client?.isArchived ?? true) && client?.deletedAt == nil

        // Display entry.notes (trimmed, single-line) directly.
        let noteLine = entry.notes
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let primaryTitle = !noteLine.isEmpty ? noteLine : (client?.name ?? "(No description)")
        let showClientSuffix = !noteLine.isEmpty && client != nil
        let showHoverActions = isHovered && draggedEntryId == nil
        let dragPreviewDurationText: String = {
            if entry.isActive {
                return HourhandFormatting.formatCompactClock(entry.rawDurationSeconds(at: Date()))
            } else {
                let rawSec = entry.rawDurationSeconds(at: entry.endTime ?? Date())
                let rounding = BillingCalculator.effectiveRoundingMinutes(entry: entry, client: client)
                let displaySec = BillingCalculator.billableSeconds(rawSeconds: rawSec, roundingMinutes: rounding)
                return vm.formatWHDuration(displaySec)
            }
        }()

        VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                // Background tint (smooth fade-in/out of active luminous wash, dimmed when paused, or subtle hover)
                Color.clear
                    .overlay(
                        t.hover
                            .opacity(!entry.isActive && showHoverActions && !isDropTarget ? 1.0 : 0.0)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: showHoverActions)
                    )
                    .overlay(
                        Color.activeRowWashGradient(hex: hex, isLight: t.isLight)
                            .opacity(entry.isActive ? (entry.isPaused ? 0.45 : 1.0) : 0.0)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: entry.isActive)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: entry.isPaused)
                    )

                // Magnetic client-colored drop target highlight (soft translucent fill + 1.5pt rounded border + glow)
                if isDropTarget {
                    let targetShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                    targetShape
                        .fill(Color(hex: hex).opacity(0.14))
                        .overlay(
                            targetShape
                                .strokeBorder(Color(hex: hex).opacity(t.isLight ? 0.80 : 0.90), lineWidth: 1.5)
                        )
                        .shadow(color: Color(hex: hex).opacity(t.isLight ? 0.22 : 0.34), radius: 8, y: 1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                // 4pt rounded vertical client color bar flush on the left edge with luminous gradient
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 3,
                    topTrailingRadius: 3,
                    style: .continuous
                )
                .fill(Color.clientAccentBarGradient(hex: hex))
                .frame(width: 4)
                .padding(.vertical, 2)

                HStack(spacing: 12) {
                    Button {
                        handleRowClick()
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(primaryTitle)
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .layoutPriority(0.6)
                                .help(primaryTitle)

                            if showClientSuffix {
                                Text("·")
                                    .font(.system(size: 13.5, weight: .regular))
                                    .foregroundStyle(Color.secondary.opacity(0.65))
                                    .fixedSize()
                                Text(client?.name ?? "Client")
                                    .font(.system(size: 13.5, weight: .regular))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .layoutPriority(0.8)
                            }

                            if entry.isPaused {
                                HVAutoTag(text: "Paused")
                                    .fixedSize()
                            }

                            if entry.isAutoTracked {
                                HVAutoTag()
                                    .fixedSize()
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    // Fixed-width hover quick-action slot (sibling buttons, not nested inside row Button)
                    // Stopped entries from past days have NO hover Play button — only today's stopped entries can be resumed.
                    if entry.isActive || canResumeToday {
                        Group {
                            if entry.isActive {
                                HStack(spacing: 6) {
                                    RowIconButton(
                                        icon: entry.isPaused ? .play : .pause,
                                        filled: true,
                                        helpText: entry.isPaused ? "Resume" : "Pause"
                                    ) {
                                        guard !isActionGuarded else { return }
                                        vm.togglePauseResume(id: entry.id)
                                    }

                                    RowIconButton(
                                        icon: .stop,
                                        filled: true,
                                        tint: .red,
                                        helpText: "Stop"
                                    ) {
                                        guard !isActionGuarded else { return }
                                        vm.stopTimer(id: entry.id)
                                    }
                                }
                            } else {
                                RowIconButton(
                                    icon: .play,
                                    filled: true,
                                    tint: activeAccent,
                                    helpText: "Resume"
                                ) {
                                    guard !isActionGuarded else { return }
                                    vm.resumeStoppedEntry(id: entry.id)
                                }
                            }
                        }
                        .frame(width: entry.isActive ? 54 : 26, alignment: .trailing)
                        .opacity(showHoverActions ? 1.0 : 0.0)
                        .scaleEffect(showHoverActions || reduceMotion ? 1.0 : 0.94)
                        .allowsHitTesting(showHoverActions)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: showHoverActions)
                    }

                    Button {
                        handleRowClick()
                    } label: {
                        HStack(spacing: 9) {
                            if entry.isActive {
                                LiveElapsedClock(
                                    entry: entry,
                                    font: .system(size: 14.5, weight: .medium, design: .default),
                                    foregroundStyle: entry.isPaused ? .secondary : .primary
                                )
                                LiveStatusDot(
                                    color: Color(hex: hex),
                                    isPaused: entry.isPaused
                                )
                                .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
                                .accessibilityHidden(true)
                            } else {
                                let rawSec = entry.rawDurationSeconds(at: entry.endTime ?? Date())
                                let rounding = BillingCalculator.effectiveRoundingMinutes(entry: entry, client: client)
                                let displaySec = BillingCalculator.billableSeconds(rawSeconds: rawSec, roundingMinutes: rounding)
                                let formattedDuration = vm.formatWHDuration(displaySec)
                                Text(formattedDuration)
                                    .font(.system(size: 14.5, weight: .regular))
                                    .monospacedDigit()
                                    .foregroundStyle(.primary)
                                    .contentTransition(reduceMotion ? .identity : .numericText())
                                    .animation(reduceMotion ? nil : .snappy(duration: 0.20), value: formattedDuration)
                            }
                        }
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: entry.isActive)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: entry.isPaused)
                        .fixedSize()
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.leading, 18)
                .padding(.trailing, 18)
            }
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.82), value: isDropTarget)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .background(
                Group {
                    if isDropTarget {
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: DropTargetFramePreferenceKey.self,
                                value: geo.frame(in: .named("TimeLogDragSpace"))
                            )
                        }
                    }
                }
            )
            .onDrag {
                if draggedEntryId != entry.id {
                    draggedEntryId = entry.id
                }
                if dropTargetEntryId != nil {
                    dropTargetEntryId = nil
                }
                return NSItemProvider(object: entry.id as NSString)
            } preview: {
                DragEntryPreviewPill(
                    title: primaryTitle,
                    clientColorHex: hex,
                    durationText: dragPreviewDurationText,
                    isActive: entry.isActive,
                    isPaused: entry.isPaused
                )
            }
            .onDrop(
                of: [.utf8PlainText],
                delegate: TimeEntryMergeDropDelegate(
                    targetEntry: entry,
                    vm: vm,
                    draggedEntryId: $draggedEntryId,
                    dropTargetEntryId: $dropTargetEntryId,
                    reduceMotion: reduceMotion
                )
            )
            .popover(isPresented: isEditorPresented, arrowEdge: .bottom) {
                EntryEditorPopover(entry: entry, isPresented: isEditorPresented)
                    .environmentObject(vm)
                    .hvThemedPopoverBackground()
            }
            .contextMenu {
                Button {
                    editingEntryId = entry.id
                } label: {
                    Label {
                        Text("Edit…")
                    } icon: {
                        PhosphorIcon.menuImage(.pencilSimple)
                    }
                }

                if entry.isActive {
                    Button {
                        vm.togglePauseResume(id: entry.id)
                    } label: {
                        Label {
                            Text(entry.isPaused ? "Resume Timer" : "Pause Timer")
                        } icon: {
                            PhosphorIcon.menuImage(entry.isPaused ? .play : .pause, size: 12.5, filled: true)
                        }
                    }

                    Button {
                        vm.stopTimer(id: entry.id)
                    } label: {
                        Label {
                            Text("Stop Timer")
                        } icon: {
                            PhosphorIcon.menuImage(.stop, size: 12, filled: true)
                        }
                    }
                } else {
                    if isStartedToday {
                        Button {
                            vm.resumeStoppedEntry(id: entry.id)
                        } label: {
                            Label {
                                Text("Resume")
                            } icon: {
                                PhosphorIcon.menuImage(.play, size: 12.5, filled: true)
                            }
                        }
                        .disabled(!canResumeToday)
                    }

                    Button {
                        vm.duplicateEntry(entry)
                    } label: {
                        Label {
                            Text("Duplicate")
                        } icon: {
                            PhosphorIcon.menuImage(.copy)
                        }
                    }
                }

                Button {
                    vm.copyEntrySummary(entry)
                } label: {
                    Label {
                        Text("Copy Summary")
                    } icon: {
                        PhosphorIcon.menuImage(.list)
                    }
                }

                Divider()

                Button(role: .destructive) {
                    vm.softDeleteEntry(entry)
                } label: {
                    Label {
                        Text("Delete")
                    } icon: {
                        PhosphorIcon.menuImage(.trash)
                    }
                }
            }

            Rectangle()
                .fill(t.hairline)
                .frame(height: 1 / scale)
                .padding(.leading, 18)
        }
        .opacity(isBeingDragged ? 0.38 : 1.0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isBeingDragged)
    }
}

// MARK: - Drag-to-Merge Support & Hover Explanation Callout

private struct DropTargetFramePreferenceKey: PreferenceKey {
    static var defaultValue: CGRect? = nil

    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        if let next = nextValue() {
            value = next
        }
    }
}

@MainActor
private struct TimeEntryMergeDropDelegate: DropDelegate {
    let targetEntry: TimeEntry
    let vm: AppViewModel
    @Binding var draggedEntryId: String?
    @Binding var dropTargetEntryId: String?
    let reduceMotion: Bool

    private func isValidTarget() -> Bool {
        guard let sourceId = draggedEntryId, sourceId != targetEntry.id else {
            return false
        }
        return vm.canMergeEntries(sourceId: sourceId, targetId: targetEntry.id)
    }

    func validateDrop(info: DropInfo) -> Bool {
        isValidTarget()
    }

    func dropEntered(info: DropInfo) {
        guard isValidTarget() else { return }
        if dropTargetEntryId != targetEntry.id {
            withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.84)) {
                dropTargetEntryId = targetEntry.id
            }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if isValidTarget() {
            if dropTargetEntryId != targetEntry.id {
                withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.84)) {
                    dropTargetEntryId = targetEntry.id
                }
            }
            return DropProposal(operation: .move)
        } else {
            if dropTargetEntryId == targetEntry.id {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                    dropTargetEntryId = nil
                }
            }
            return DropProposal(operation: .forbidden)
        }
    }

    func dropExited(info: DropInfo) {
        if dropTargetEntryId == targetEntry.id {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                dropTargetEntryId = nil
            }
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        guard let sourceId = draggedEntryId,
              sourceId != targetEntry.id,
              vm.canMergeEntries(sourceId: sourceId, targetId: targetEntry.id) else {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                dropTargetEntryId = nil
                draggedEntryId = nil
            }
            return false
        }

        withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86)) {
            dropTargetEntryId = nil
            draggedEntryId = nil
            vm.mergeEntries(sourceId: sourceId, targetId: targetEntry.id)
        }
        return true
    }
}

private struct DragEntryPreviewPill: View {
    @Environment(\.colorScheme) private var scheme

    let title: String
    let clientColorHex: String
    let durationText: String
    let isActive: Bool
    let isPaused: Bool

    var body: some View {
        let isLight = scheme == .light
        let clientColor = Color(hex: clientColorHex)
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)

        HStack(spacing: 10) {
            Capsule(style: .continuous)
                .fill(Color.clientAccentBarGradient(hex: clientColorHex))
                .frame(width: 4, height: 22)

            Text(title)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 210, alignment: .leading)

            HStack(spacing: 6) {
                Text(durationText)
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(isPaused ? .secondary : .primary)

                if isActive {
                    LiveStatusDot(color: clientColor, isPaused: isPaused, size: 6.5)
                        .frame(width: 10, height: 10)
                }
            }
            .fixedSize()
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .padding(.vertical, 7)
        .background {
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(clientColor.opacity(isLight ? 0.08 : 0.14))
            }
        }
        .overlay(
            shape.strokeBorder(
                Color.white.opacity(isLight ? 0.65 : 0.20),
                lineWidth: 0.5
            )
        )
        .shadow(color: Color.black.opacity(isLight ? 0.14 : 0.35), radius: 10, y: 4)
    }
}

private struct DragMergeHoverCalloutOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let sourceEntry: TimeEntry
    let targetEntry: TimeEntry
    let targetRect: CGRect
    let viewportSize: CGSize

    var body: some View {
        let showBelow = targetRect.minY < 108
        let horizontalMargin: CGFloat = 16
        let maxCalloutWidth = min(440, max(260, viewportSize.width - horizontalMargin * 2))

        let callout = DragMergeHoverCallout(
            sourceEntry: sourceEntry,
            targetEntry: targetEntry
        )
        .frame(maxWidth: maxCalloutWidth)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, horizontalMargin)
        .transition(
            reduceMotion
                ? .opacity
                : .opacity.combined(with: .scale(scale: 0.94, anchor: showBelow ? .top : .bottom))
        )

        if showBelow {
            VStack(spacing: 0) {
                callout
                Spacer(minLength: 0)
            }
            .padding(.top, targetRect.maxY + 8)
            .frame(width: viewportSize.width, alignment: .top)
        } else {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                callout
            }
            .frame(width: viewportSize.width, height: max(0, targetRect.minY - 8), alignment: .bottom)
        }
    }
}

private struct DragMergeHoverCallout: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue

    let sourceEntry: TimeEntry
    let targetEntry: TimeEntry

    private var activeTheme: AppTheme {
        AppTheme.resolved(from: selectedThemeRaw)
    }

    private func displayTitle(for entry: TimeEntry, client: Client?) -> String {
        let noteLine = entry.notes
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = !noteLine.isEmpty ? noteLine : (client?.name ?? "(No description)")
        if raw.count > 26 {
            return String(raw.prefix(25)) + "…"
        }
        return raw
    }

    var body: some View {
        if sourceEntry.isRunning || targetEntry.isRunning {
            TimelineView(.periodic(from: .now, by: 1.0)) { context in
                calloutBody(at: context.date)
            }
        } else {
            calloutBody(at: Date())
        }
    }

    @ViewBuilder
    private func calloutBody(at referenceDate: Date) -> some View {
        if let preview = vm.mergedDurationPreview(sourceId: sourceEntry.id, targetId: targetEntry.id, at: referenceDate) {
            let isLight = scheme == .light
            let client = vm.client(for: targetEntry.clientId)
            let hex = client?.colorHex ?? "#00B4D8"
            let clientColor = Color(hex: hex)
            let targetTitle = displayTitle(for: targetEntry, client: client)
            let draggedTitle = displayTitle(for: sourceEntry, client: client)
            let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
            let themeMesh = activeTheme.meshColors(for: scheme)
            let themeTintStart = themeMesh.indices.contains(1) ? themeMesh[1] : activeTheme.accentColor(for: scheme)
            let themeTintEnd = themeMesh.indices.contains(4) ? themeMesh[4] : activeTheme.bloomColor(for: scheme)

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(clientColor.opacity(isLight ? 0.16 : 0.24))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(clientColor.opacity(isLight ? 0.30 : 0.42), lineWidth: 0.5)
                            )
                            .frame(width: 22, height: 22)

                        PhosphorIcon(.plus, size: 13, strokeWidth: 2.1)
                            .foregroundStyle(clientColor)
                    }

                    Text("Release to merge")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)

                    Spacer(minLength: 8)

                    HStack(spacing: 5) {
                        Text("+ \(vm.formatWHDuration(preview.addedSeconds))")
                            .font(.system(size: 12.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(clientColor)
                        Text("→")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("\(vm.formatWHDuration(preview.combinedSeconds)) total")
                            .font(.system(size: 12.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(isLight ? 0.045 : 0.08))
                    )
                    .fixedSize()
                }

                HStack(spacing: 5) {
                    Text("Adds time to \"\(targetTitle)\" and removes \"\(draggedTitle)\"")
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if preview.keepsRunning {
                        HStack(spacing: 4) {
                            Text("·")
                                .foregroundStyle(Color.secondary.opacity(0.65))
                            Circle()
                                .fill(clientColor)
                                .frame(width: 5, height: 5)
                                .shadow(color: clientColor.opacity(0.6), radius: 2)
                            Text("Keeps timer running")
                                .foregroundStyle(clientColor)
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .fixedSize()
                    }
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if activeTheme.isGradient {
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    themeTintStart.opacity(isLight ? 0.18 : 0.28),
                                    themeTintEnd.opacity(isLight ? 0.14 : 0.22)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    }
                    shape.fill(
                        LinearGradient(
                            colors: isLight
                                ? [Color.white.opacity(0.45), clientColor.opacity(0.06)]
                                : [Color.white.opacity(0.07), clientColor.opacity(0.09)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: isLight
                            ? [Color.white.opacity(0.85), Color.black.opacity(0.08)]
                            : [Color.white.opacity(0.26), Color.white.opacity(0.07)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.5
                )
            )
            .shadow(color: Color.black.opacity(isLight ? 0.14 : 0.42), radius: 18, y: 8)
            .shadow(color: clientColor.opacity(isLight ? 0.12 : 0.20), radius: 8, y: 2)
        }
    }
}

// MARK: - Inline Row Action Button

struct RowIconButton: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let icon: PhosphorIconName
    var filled: Bool = false
    var tint: Color = .primary
    let helpText: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        let t = HVTheme(scheme: scheme)
        Button(action: action) {
            PhosphorIcon(icon, size: filled ? 10.5 : 12, strokeWidth: 1.85, filled: filled)
                .foregroundStyle(isHovered ? tint : .primary)
                .frame(width: 24, height: 24)
                .background(isHovered ? t.border : t.elev2, in: Circle())
                .scaleEffect(isHovered && !reduceMotion ? 1.05 : 1.0)
                .contentShape(Circle())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
        }
        .buttonStyle(TactileCircleButtonStyle())
        .onHover { isHovered = $0 }
        .help(helpText)
    }
}

// MARK: - Toolbar Popovers

private struct ActiveTimersPopover: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isPresented: Bool

    private var activeClientIds: Set<String> {
        Set(vm.activeEntries.map(\.clientId))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(vm.activeEntries.count == 1 ? "Active Timer" : "\(vm.activeEntries.count) Active Timers")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if vm.activeEntries.count > 1 {
                    Button("Stop All") {
                        vm.stopAllTimers()
                        isPresented = false
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.red)
                    .buttonStyle(.plain)
                }
            }

            if vm.activeEntries.count > 3 {
                ScrollView {
                    activeEntriesList
                }
                .frame(height: 170)
            } else {
                activeEntriesList
            }

            if !vm.sortedActiveClients.isEmpty {
                Divider()

                VStack(alignment: .leading, spacing: 2) {
                    Text("Start Another Timer")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 2)

                    if vm.sortedActiveClients.count > 5 {
                        ScrollView {
                            quickClientList
                        }
                        .frame(maxHeight: 180)
                    } else {
                        quickClientList
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    private var quickClientList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(vm.sortedActiveClients) { client in
                QuickClientStartRow(
                    client: client,
                    isActive: activeClientIds.contains(client.id)
                ) {
                    vm.startQuickTimer(clientId: client.id)
                }
            }
        }
    }

    private var activeEntriesList: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(vm.activeEntries) { entry in
                let client = vm.client(for: entry.clientId)
                let noteLine = entry.notes
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let displayName = !noteLine.isEmpty ? noteLine : (client?.name ?? "(No description)")
                let showClientSubline = !noteLine.isEmpty && client != nil

                HStack(spacing: 10) {
                    LiveStatusDot(
                        color: Color(hex: client?.colorHex ?? "#00B4D8"),
                        isPaused: entry.isPaused
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayName)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                        if showClientSubline || entry.isAutoTracked || entry.isPaused {
                            HStack(spacing: 4) {
                                if showClientSubline {
                                    Text(client?.name ?? "Client")
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                if entry.isPaused {
                                    HVAutoTag(text: "Paused")
                                        .fixedSize()
                                }
                                if entry.isAutoTracked {
                                    HVAutoTag()
                                        .fixedSize()
                                }
                            }
                        }
                    }
                    Spacer()
                    LiveElapsedClock(
                        entry: entry,
                        font: .system(size: 13.5, weight: .medium, design: .default),
                        foregroundStyle: entry.isPaused ? .secondary : .primary
                    )

                    RowIconButton(
                        icon: entry.isPaused ? .play : .pause,
                        filled: true,
                        helpText: entry.isPaused ? "Resume" : "Pause"
                    ) {
                        vm.togglePauseResume(id: entry.id)
                    }

                    RowIconButton(
                        icon: .stop,
                        filled: true,
                        tint: .red,
                        helpText: "Stop"
                    ) {
                        vm.stopTimer(id: entry.id)
                        if vm.activeEntries.isEmpty { isPresented = false }
                    }
                }
                .padding(.vertical, 4)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity.combined(with: .move(edge: .top)),
                            removal: .opacity.combined(with: .scale(scale: 0.96))
                        )
                )
            }
        }
        .animation(
            reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.86),
            value: vm.activeEntries.map(\.id)
        )
    }
}

private struct QuickClientStartRow: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue
    let client: Client
    var isActive: Bool = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        let activeAccent = AppTheme.resolved(from: selectedThemeRaw).accentColor(for: scheme)
        let t = HVTheme(scheme: scheme, accent: activeAccent)
        Button(action: action) {
            HStack(spacing: 8) {
                ClientColorDot(hex: client.colorHex, size: 8)
                Text(client.name)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                if isActive {
                    HVAutoTag(text: "Active")
                        .fixedSize()
                }
                Spacer()
                PhosphorIcon(.play, size: 10.5, filled: true)
                    .foregroundStyle(isHovered ? activeAccent : .secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isHovered ? t.hover : .clear))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(HVRowButtonStyle())
        .onHover { isHovered = $0 }
    }
}

private struct TimeLogFilterPopover: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue

    private var displayedClients: [Client] {
        var list = vm.sortedActiveClients
        if let selectedId = vm.selectedClientFilterId,
           !list.contains(where: { $0.id == selectedId }),
           let archivedSelected = vm.client(for: selectedId) {
            list.append(archivedSelected)
        }
        return list
    }

    var body: some View {
        let activeAccent = AppTheme.resolved(from: selectedThemeRaw).accentColor(for: scheme)
        let t = HVTheme(scheme: scheme, accent: activeAccent)

        VStack(alignment: .leading, spacing: 10) {
            // Header row: "Filter" + conditional "Reset"
            HStack(alignment: .center) {
                Text("Filter")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if vm.hasActiveTimeLogFilter {
                    Button("Reset") {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                            vm.selectedClientFilterId = nil
                            vm.filterAutoOnly = false
                        }
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(activeAccent)
                    .buttonStyle(.plain)
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 4)

            // Direct-select Client list
            Group {
                if displayedClients.count > 7 {
                    ScrollView {
                        clientRows(activeAccent: activeAccent)
                    }
                    .frame(maxHeight: 220)
                } else {
                    clientRows(activeAccent: activeAccent)
                }
            }

            Rectangle()
                .fill(t.hairline)
                .frame(height: max(0.5, 1 / scale))
                .padding(.vertical, 2)

            // Bottom row: Auto-tracked only switch
            HStack(spacing: 8) {
                PhosphorIcon(.lightning, size: 13, strokeWidth: 1.8, fillOpacity: vm.filterAutoOnly ? 0.32 : 0.18)
                    .foregroundStyle(vm.filterAutoOnly ? activeAccent : .secondary)
                    .frame(width: 14, alignment: .center)
                Text("Auto-tracked only")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                Toggle("", isOn: $vm.filterAutoOnly)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel("Auto-tracked only")
            }
            .padding(.horizontal, 4)
        }
        .padding(14)
        .frame(width: 260)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: vm.hasActiveTimeLogFilter)
    }

    private func clientRows(activeAccent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            FilterClientRow(
                title: "All Clients",
                colorHex: nil,
                isSelected: vm.selectedClientFilterId == nil,
                accentColor: activeAccent
            ) {
                vm.selectedClientFilterId = nil
            }

            ForEach(displayedClients) { client in
                let label = client.isArchived ? "\(client.name) (Archived)" : client.name
                FilterClientRow(
                    title: label,
                    colorHex: client.colorHex,
                    isSelected: vm.selectedClientFilterId == client.id,
                    accentColor: activeAccent
                ) {
                    vm.selectedClientFilterId = client.id
                }
            }
        }
    }
}

private struct FilterClientRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let colorHex: String?
    let isSelected: Bool
    let accentColor: Color
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let colorHex {
                    ClientColorDot(hex: colorHex, size: 8)
                        .frame(width: 14, alignment: .center)
                } else {
                    PhosphorIcon(.tag, size: 12.5, strokeWidth: 1.8)
                        .foregroundStyle(.secondary)
                        .frame(width: 14, alignment: .center)
                }

                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                if isSelected {
                    PhosphorIcon(.check, size: 12, strokeWidth: 2.1)
                        .foregroundStyle(accentColor)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.07) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isSelected)
    }
}

// MARK: - Empty State

struct EmptyTimeLogState: View {
    let hasFilters: Bool
    let hasClients: Bool
    let onClearFilters: () -> Void
    let onAdd: () -> Void
    let onGoToClients: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HVEmptyStateIcon(.clock)
            Text(hasFilters ? "No matching entries" : "No time entries yet")
                .font(.system(size: 16, weight: .semibold))
            Text(
                hasFilters
                    ? "Adjust or clear your active filter to see entries."
                    : (hasClients
                        ? "Start a timer from the toolbar, press ⌘K, or add a manual entry."
                        : "Create a client first to start tracking time.")
            )
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            if hasFilters {
                HVButton(title: "Clear Filters", style: .neutral, action: onClearFilters)
                    .padding(.top, 4)
            } else if hasClients {
                HVButton(title: "Add Entry", icon: .plus, style: .accent, action: onAdd)
                    .padding(.top, 4)
            } else {
                HVButton(title: "Create Client", icon: .tag, style: .accent, action: onGoToClients)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 52)
    }
}

// MARK: - Inline Click Editor Popover (Add & Edit)

private struct EntryEditorPopover: View {
    private enum DurationError: Equatable {
        case syntax
        case tooShort
    }

    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue
    let entry: TimeEntry?
    @Binding var isPresented: Bool

    @State private var clientId: String
    @State private var taskId: String
    @State private var startTime: Date
    @State private var endTime: Date
    @State private var isRunningEntry: Bool
    @State private var preservedPausedSeconds: Double
    @State private var didEditTimeRange: Bool = false
    @State private var notes: String
    @State private var durationText: String
    @State private var durationTextAtFocus: String
    @State private var durationError: DurationError? = nil
    @State private var editorNow: Date = Date()
    @State private var isDescriptionHovered: Bool = false
    @State private var isDurationHovered: Bool = false
    @State private var isAnyDatePickerFocused: Bool = false
    @State private var isInitializing: Bool = true
    @State private var hasUserEdited: Bool = false
    @State private var hasUnsavedChanges: Bool = false
    @State private var didDelete: Bool = false
    @State private var didCancelNewEntry: Bool = false
    @State private var didCommitNewEntry: Bool = false
    @State private var clearRateOverrideOnSave: Bool = false
    @State private var initialDayStart: Date = Calendar.current.startOfDay(for: Date())
    @State private var durationSecondsAtFocus: Double = 0
    @State private var autoSaveTask: Task<Void, Never>? = nil
    @FocusState private var isDescriptionFocused: Bool
    @FocusState private var isDurationFieldFocused: Bool

    init(entry: TimeEntry?, isPresented: Binding<Bool>) {
        self.entry = entry
        self._isPresented = isPresented
        let freshNow = Date()
        _editorNow = State(initialValue: freshNow)
        if let entry {
            let start = entry.startTime
            let end = entry.endTime ?? freshNow
            let running = entry.endTime == nil
            let paused = entry.pausedSeconds
            let initialSeconds = running
                ? entry.rawDurationSeconds(at: freshNow)
                : entry.rawDurationSeconds(at: end)
            let formatted = Self.formatDisplayDuration(
                seconds: initialSeconds,
                isRunning: running,
                hasPositiveRange: end > start
            )
            _clientId = State(initialValue: entry.clientId)
            _taskId = State(initialValue: entry.taskId)
            _startTime = State(initialValue: start)
            _endTime = State(initialValue: end)
            _isRunningEntry = State(initialValue: running)
            _preservedPausedSeconds = State(initialValue: paused)
            _notes = State(initialValue: entry.notes)
            _durationText = State(initialValue: formatted)
            _durationTextAtFocus = State(initialValue: formatted)
        } else {
            let start = freshNow.addingTimeInterval(-3600)
            _clientId = State(initialValue: "")
            _taskId = State(initialValue: "")
            _startTime = State(initialValue: start)
            _endTime = State(initialValue: freshNow)
            _isRunningEntry = State(initialValue: false)
            _preservedPausedSeconds = State(initialValue: 0)
            _notes = State(initialValue: "")
            _durationText = State(initialValue: "01:00")
            _durationTextAtFocus = State(initialValue: "01:00")
        }
    }

    private var latestEntry: TimeEntry? {
        guard let entry else { return nil }
        return vm.entries.first(where: { $0.id == entry.id }) ?? entry
    }

    private var isEntryPaused: Bool {
        (latestEntry?.isPaused ?? entry?.isPaused) == true
    }

    private var availableClients: [Client] {
        vm.clients.filter { !$0.isArchived || $0.id == entry?.clientId }
    }

    private var selectedClient: Client? {
        vm.client(for: clientId)
    }

    private var selectedTask: TaskItem? {
        vm.task(for: taskId)
    }

    private var isStartTimeInFuture: Bool {
        guard isRunningEntry else { return false }
        let referenceEnd = latestEntry?.pausedAt ?? Date()
        return startTime > referenceEnd.addingTimeInterval(1)
    }

    private var isTimeRangeInvalid: Bool {
        if isRunningEntry {
            return isStartTimeInFuture
        }
        return endTime <= startTime
    }

    private var spansNextDay: Bool {
        !isRunningEntry && !Calendar.current.isDate(startTime, inSameDayAs: endTime) && endTime > startTime
    }

    private var dayBinding: Binding<Date> {
        Binding(
            get: { startTime },
            set: { newDay in
                let cal = Calendar.current
                let dayComps = cal.dateComponents([.year, .month, .day], from: newDay)
                let startComps = cal.dateComponents([.hour, .minute, .second], from: startTime)
                var mergedStart = DateComponents()
                mergedStart.year = dayComps.year
                mergedStart.month = dayComps.month
                mergedStart.day = dayComps.day
                mergedStart.hour = startComps.hour
                mergedStart.minute = startComps.minute
                mergedStart.second = startComps.second
                if let updatedStart = cal.date(from: mergedStart) {
                    let span = endTime.timeIntervalSince(startTime)
                    didEditTimeRange = true
                    startTime = updatedStart
                    if !isRunningEntry {
                        endTime = updatedStart.addingTimeInterval(max(60, span))
                    }
                    markEditedAndSaveImmediately()
                }
            }
        )
    }

    private var startTimeBinding: Binding<Date> {
        Binding(
            get: { startTime },
            set: { newStart in
                didEditTimeRange = true
                startTime = newStart
                markEditedAndSaveImmediately()
            }
        )
    }

    private var endTimeBinding: Binding<Date> {
        Binding(
            get: { endTime },
            set: { newEnd in
                let cal = Calendar.current
                let startDayComps = cal.dateComponents([.year, .month, .day], from: startTime)
                let timeComps = cal.dateComponents([.hour, .minute, .second], from: newEnd)
                var merged = DateComponents()
                merged.year = startDayComps.year
                merged.month = startDayComps.month
                merged.day = startDayComps.day
                merged.hour = timeComps.hour
                merged.minute = timeComps.minute
                merged.second = timeComps.second
                didEditTimeRange = true
                if let sameDayCandidate = cal.date(from: merged) {
                    if sameDayCandidate > startTime {
                        endTime = sameDayCandidate
                    } else {
                        // Check for DST fall-back second occurrence of the same wall-clock hour before jumping +1 day.
                        let dstFallbackCandidate = sameDayCandidate.addingTimeInterval(3600)
                        let fallbackComps = cal.dateComponents([.hour, .minute], from: dstFallbackCandidate)
                        if dstFallbackCandidate > startTime,
                           fallbackComps.hour == timeComps.hour,
                           fallbackComps.minute == timeComps.minute {
                            endTime = dstFallbackCandidate
                        } else if let nextDayCandidate = cal.date(byAdding: .day, value: 1, to: sameDayCandidate) {
                            endTime = nextDayCandidate
                        } else {
                            endTime = sameDayCandidate
                        }
                    }
                } else {
                    endTime = newEnd
                }
                let rawSpan = max(0, endTime.timeIntervalSince(startTime))
                if rawSpan < preservedPausedSeconds {
                    preservedPausedSeconds = rawSpan
                }
                markEditedAndSaveImmediately()
            }
        )
    }

    private var previewEntry: TimeEntry {
        var copy = latestEntry ?? entry ?? TimeEntry(
            clientId: clientId,
            taskId: taskId,
            startTime: startTime,
            endTime: endTime,
            isAutoTracked: false,
            source: "manual"
        )
        copy.clientId = clientId
        copy.taskId = taskId
        copy.startTime = startTime
        copy.endTime = isRunningEntry ? nil : endTime
        if !isRunningEntry {
            let maxPaused = max(0, endTime.timeIntervalSince(startTime))
            copy.pausedSeconds = min(preservedPausedSeconds, maxPaused)
            copy.pausedAt = nil
        }
        copy.notes = notes
        if clearRateOverrideOnSave {
            copy.hourlyRateOverride = nil
        }
        return copy
    }

    private var liveWorkingSeconds: Double {
        if isRunningEntry {
            return previewEntry.rawDurationSeconds(at: editorNow)
        } else {
            return previewEntry.rawDurationSeconds(at: endTime)
        }
    }

    private var liveEarnings: Double {
        var earningsEntry = previewEntry
        if isDurationFieldFocused {
            let trimmed = durationText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let parsed = DurationParser.parseSeconds(trimmed), (isRunningEntry || parsed >= minDurationSeconds) {
                let clamped = max(minDurationSeconds, min(DurationParser.maxDurationSeconds, parsed))
                if isRunningEntry {
                    let paused = latestEntry?.pausedSeconds ?? preservedPausedSeconds
                    let referenceEnd = latestEntry?.pausedAt ?? editorNow
                    earningsEntry.startTime = referenceEnd.addingTimeInterval(-(clamped + paused))
                } else {
                    earningsEntry.endTime = earningsEntry.startTime.addingTimeInterval(clamped + preservedPausedSeconds)
                    earningsEntry.pausedSeconds = preservedPausedSeconds
                }
            }
        }
        return BillingCalculator.amount(
            entry: earningsEntry,
            task: selectedTask,
            client: selectedClient,
            at: editorNow
        )
    }

    private static func formatDisplayDuration(seconds: Double, isRunning: Bool, hasPositiveRange: Bool) -> String {
        if !isRunning && hasPositiveRange && seconds > 0 && seconds < 60 {
            return "00:01"
        }
        return DurationParser.formatHHMM(seconds)
    }

    private var workingTimeFormatted: String {
        Self.formatDisplayDuration(
            seconds: liveWorkingSeconds,
            isRunning: isRunningEntry,
            hasPositiveRange: endTime > startTime
        )
    }

    private var minDurationSeconds: Double {
        isRunningEntry ? 0 : 60
    }

    private var canDecrementDuration: Bool {
        let currentMinutes = Int(round(max(0, liveWorkingSeconds) / 60.0))
        let minMinutes = Int(ceil(minDurationSeconds / 60.0))
        return currentMinutes > minMinutes
    }

    var body: some View {
        let activeAccent = AppTheme.resolved(from: selectedThemeRaw).accentColor(for: scheme)
        let t = HVTheme(scheme: scheme, accent: activeAccent)
        VStack(alignment: .leading, spacing: 12) {
            // Header: Clean plain-text Description field with trailing Saved Entries quick-select menu
            HStack(alignment: .center, spacing: 6) {
                TextField("Description", text: $notes, prompt: Text("Description"), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1...4)
                    .fixedSize(horizontal: false, vertical: true)
                    .focused($isDescriptionFocused)
                    .onSubmit {
                        commitAndClose()
                    }
                    .onChange(of: notes) { _, _ in
                        guard !isInitializing else { return }
                        hasUserEdited = true
                        hasUnsavedChanges = true
                        scheduleDebouncedAutoSave(applyDurationIfValid: false)
                    }

                SavedEntryQuickSelectMenu(
                    savedEntries: vm.activeSavedEntries,
                    currentNotes: notes,
                    currentClientId: clientId,
                    onSelect: { savedEntry in
                        notes = savedEntry.name
                        clientId = savedEntry.clientId
                        taskId = savedEntry.id
                        clearRateOverrideOnSave = true
                        markEditedAndSaveImmediately()
                    },
                    onSaveCurrent: { title in
                        let targetClientId = !clientId.isEmpty ? clientId : (vm.activeClients.first?.id ?? "")
                        guard !targetClientId.isEmpty else { return }
                        let newSavedEntry = TaskItem(clientId: targetClientId, name: title)
                        vm.saveTask(newSavedEntry)
                        clientId = targetClientId
                        taskId = newSavedEntry.id
                        notes = title
                        markEditedAndSaveImmediately()
                    },
                    onManage: {
                        isPresented = false
                        vm.selectedTab = .tasks
                    }
                )
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hvPopoverFieldFill(scheme: scheme, isFocused: isDescriptionFocused, isHovered: isDescriptionHovered))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(isDescriptionFocused ? activeAccent.opacity(0.85) : t.border, lineWidth: isDescriptionFocused ? 1.5 : 1)
            )
            .padding(.horizontal, -2)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isDescriptionHovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isDescriptionFocused)
            .onHover { isDescriptionHovered = $0 }

            Rectangle()
                .fill(t.hairline)
                .frame(height: 1 / scale)

            // Middle: Right-aligned label grid (all value glyphs aligned on a single crisp vertical axis)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow(alignment: .center) {
                    Text("Client:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)

                    ClientPickerControl(
                        clients: availableClients,
                        selection: $clientId,
                        currencyCode: vm.currencyCode,
                        placeholder: "Client"
                    ) { selected in
                        clientId = selected.id
                        if let entry, selected.id == entry.clientId, !entry.taskId.isEmpty {
                            taskId = entry.taskId
                        } else {
                            taskId = vm.ensureDefaultTaskId(for: selected.id)
                        }
                        markEditedAndSaveImmediately()
                    }
                    .padding(.leading, -9)
                    .gridColumnAlignment(.leading)
                }

                GridRow {
                    Text("Day:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)

                    BorderlessDatePicker(
                        selection: dayBinding,
                        elements: .yearMonthDay,
                        helpText: "Click a date segment to edit",
                        onFocusChanged: { focused in isAnyDatePickerFocused = focused }
                    )
                    .padding(.leading, -6)
                }

                GridRow {
                    Text("Start of work:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)

                    BorderlessDatePicker(
                        selection: startTimeBinding,
                        elements: .hourMinute,
                        helpText: "Click hour, minute, or AM/PM to edit",
                        onFocusChanged: { focused in isAnyDatePickerFocused = focused }
                    )
                    .padding(.leading, -6)
                }

                GridRow {
                    Text("End of work:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)

                    if isRunningEntry {
                        Text(isEntryPaused ? "Paused" : "Running")
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(isEntryPaused ? AnyShapeStyle(.secondary) : AnyShapeStyle(activeAccent))
                    } else {
                        HStack(spacing: 6) {
                            BorderlessDatePicker(
                                selection: endTimeBinding,
                                elements: .hourMinute,
                                helpText: "Click hour, minute, or AM/PM to edit",
                                onFocusChanged: { focused in isAnyDatePickerFocused = focused }
                            )
                            if spansNextDay {
                                HVAutoTag(text: "+1d")
                                    .fixedSize()
                                    .help("Ends the next day")
                            }
                        }
                        .padding(.leading, -6)
                    }
                }

                GridRow {
                    Text("Working time:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            ZStack(alignment: .leading) {
                                TextField("00:00", text: $durationText)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 14.5, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(durationError != nil ? .red : .primary)
                                    .multilineTextAlignment(.leading)
                                    .focused($isDurationFieldFocused)
                                    .opacity(isDurationFieldFocused ? 1.0 : 0.01)
                                    .onSubmit {
                                        if commitDurationText(revertOnInvalid: false) {
                                            isDurationFieldFocused = false
                                            commitAndClose()
                                        }
                                    }
                                    .onKeyPress(.upArrow) {
                                        stepDuration(by: 1)
                                        return .handled
                                    }
                                    .onKeyPress(.downArrow) {
                                        stepDuration(by: -1)
                                        return .handled
                                    }
                                    .onChange(of: durationText) { _, newValue in
                                        if durationError != nil {
                                            durationError = nil
                                        }
                                        guard !isInitializing, isDurationFieldFocused else { return }
                                        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                                        if trimmed != durationTextAtFocus {
                                            hasUserEdited = true
                                            hasUnsavedChanges = true
                                            scheduleDebouncedAutoSave(applyDurationIfValid: true)
                                        }
                                    }

                                if !isDurationFieldFocused {
                                    Text(durationText)
                                        .font(.system(size: 14.5, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(durationError != nil ? .red : .primary)
                                        .contentTransition(reduceMotion ? .identity : .numericText())
                                        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: durationText)
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                            }
                            .frame(width: 86, alignment: .leading)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3.5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(hvPopoverFieldFill(scheme: scheme, isFocused: isDurationFieldFocused, isHovered: isDurationHovered))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(
                                        durationError != nil
                                            ? Color.red.opacity(0.75)
                                            : (isDurationFieldFocused ? activeAccent.opacity(0.85) : t.border),
                                        lineWidth: isDurationFieldFocused ? 1.5 : 1
                                    )
                            )
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isDurationFieldFocused)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isDurationHovered)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: durationError != nil)
                            .onHover { isDurationHovered = $0 }
                            .help("Type duration (e.g. 1:30, 1.5, 45m, 1h 30m) or use ↑/↓ for 15-min steps")

                            HStack(spacing: 0) {
                                DurationStepButton(
                                    icon: .minus,
                                    helpText: "Decrease working time (15 min)",
                                    isDisabled: !canDecrementDuration
                                ) {
                                    stepDuration(by: -1)
                                }

                                Rectangle()
                                    .fill(t.border)
                                    .frame(width: 1 / scale, height: 14)

                                DurationStepButton(
                                    icon: .plus,
                                    helpText: "Increase working time (15 min)",
                                    isDisabled: false
                                ) {
                                    stepDuration(by: 1)
                                }
                            }
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(hvPopoverFieldFill(scheme: scheme))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(t.border, lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }

                        if !isRunningEntry && preservedPausedSeconds >= 60 {
                            Text("Excludes \(vm.formatWHDuration(preservedPausedSeconds)) paused")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 6)
                        }
                    }
                    .padding(.leading, -6)
                }

                GridRow(alignment: .center) {
                    Text("Earnings:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        let formattedEarnings = vm.formatCurrency(liveEarnings)
                        Text(formattedEarnings)
                            .font(.system(size: 14.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: formattedEarnings)

                        if let entry, entry.isAutoTracked {
                            HVAutoTag(text: entry.source ?? "Auto")
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        Spacer(minLength: 4)

                        if let entry {
                            PopoverDeleteIconButton(helpText: "Delete Entry") {
                                deleteEntryAndClose(entry)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if durationError != nil || isTimeRangeInvalid {
                Group {
                    if durationError == .tooShort {
                        Text("Minimum duration is 1 minute.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.red)
                    } else if durationError == .syntax {
                        Text("Enter a valid duration (e.g. 1:30, 1.5, 45m, 1h 30m).")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.red)
                    } else if isStartTimeInFuture {
                        Text(isEntryPaused ? "Start of work must be before pause time." : "Start of work cannot be in the future.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.red)
                    } else if isTimeRangeInvalid {
                        Text("End of work must be after start of work.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.red)
                    }
                }
                .transition(.opacity)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: durationError != nil || isTimeRangeInvalid)
            }
        }
        .padding(16)
        .frame(width: 344)
        .background {
            if !isDurationFieldFocused && !isAnyDatePickerFocused {
                Button("") {
                    commitAndClose()
                }
                .keyboardShortcut(.defaultAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .onKeyPress(.return) {
            commitAndClose()
            return .handled
        }
        .onExitCommand {
            handleEscape()
        }
        .onKeyPress(.escape) {
            handleEscape()
            return .handled
        }
        .background {
            if isRunningEntry && !isEntryPaused {
                TimelineView(.periodic(from: .now, by: 1.0)) { context in
                    Color.clear
                        .onChange(of: context.date) { _, tickDate in
                            editorNow = tickDate
                            if !isDurationFieldFocused && durationError == nil {
                                durationText = workingTimeFormatted
                            }
                        }
                }
            }
        }
        .onAppear {
            isInitializing = true
            autoSaveTask?.cancel()
            autoSaveTask = nil
            didDelete = false
            didCancelNewEntry = false
            didCommitNewEntry = false
            hasUserEdited = false
            hasUnsavedChanges = false
            didEditTimeRange = false
            clearRateOverrideOnSave = false
            let freshNow = Date()
            editorNow = freshNow
            if let entry {
                let current = latestEntry ?? entry
                clientId = current.clientId
                taskId = current.taskId
                startTime = current.startTime
                endTime = current.endTime ?? freshNow
                isRunningEntry = current.endTime == nil
                preservedPausedSeconds = current.pausedSeconds
                notes = current.notes
                initialDayStart = Calendar.current.startOfDay(for: current.startTime)
            } else {
                let validFilter = vm.selectedClientFilterId.flatMap { fid in
                    vm.activeClients.contains(where: { $0.id == fid }) ? fid : nil
                }
                clientId = validFilter ?? vm.activeClients.first?.id ?? ""
                taskId = vm.ensureDefaultTaskId(for: clientId)
                endTime = freshNow
                startTime = freshNow.addingTimeInterval(-3600)
                isRunningEntry = false
                preservedPausedSeconds = 0
                notes = ""
                initialDayStart = Calendar.current.startOfDay(for: startTime)
            }
            let initialFormatted = workingTimeFormatted
            durationText = initialFormatted
            durationTextAtFocus = initialFormatted
            durationSecondsAtFocus = liveWorkingSeconds
            durationError = nil
            DispatchQueue.main.async {
                if entry == nil {
                    isDescriptionFocused = true
                }
                isInitializing = false
            }
        }
        .onDisappear {
            flushOnDismiss()
        }
        .onChange(of: startTime) { _, _ in
            if !isDurationFieldFocused {
                durationText = workingTimeFormatted
                durationError = nil
            }
        }
        .onChange(of: endTime) { _, _ in
            if !isDurationFieldFocused {
                durationText = workingTimeFormatted
                durationError = nil
            }
        }
        .onChange(of: isDurationFieldFocused) { _, focused in
            if focused {
                durationTextAtFocus = durationText.trimmingCharacters(in: .whitespacesAndNewlines)
                durationSecondsAtFocus = liveWorkingSeconds
                durationError = nil
            } else {
                if commitDurationText(revertOnInvalid: false) {
                    if hasUnsavedChanges {
                        autoSaveImmediately()
                    }
                }
            }
        }
    }

    private var wouldDetachPopover: Bool {
        guard entry != nil else { return false }
        if !Calendar.current.isDate(startTime, inSameDayAs: initialDayStart) {
            return true
        }
        if let filterClientId = vm.selectedClientFilterId, clientId != filterClientId {
            return true
        }
        return false
    }

    private func markEditedAndSaveImmediately() {
        guard !isInitializing, !didDelete else { return }
        hasUserEdited = true
        hasUnsavedChanges = true
        autoSaveImmediately()
    }

    private func autoSaveImmediately() {
        guard entry != nil, !didDelete else { return }
        autoSaveTask?.cancel()
        autoSaveTask = nil
        persistEntry(allowDetach: false)
    }

    private func scheduleDebouncedAutoSave(applyDurationIfValid: Bool) {
        guard entry != nil, !didDelete else { return }
        autoSaveTask?.cancel()
        autoSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, !didDelete else { return }
            if applyDurationIfValid, isDurationFieldFocused {
                applyTypedDurationSilentlyIfValid()
            }
            persistEntry(allowDetach: false)
        }
    }

    private func applyTypedDurationSilentlyIfValid() {
        let trimmed = durationText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = DurationParser.parseSeconds(trimmed) else { return }
        guard isRunningEntry || parsed >= minDurationSeconds else { return }
        let clamped = max(minDurationSeconds, min(DurationParser.maxDurationSeconds, parsed))
        let freshNow = Date()
        editorNow = freshNow
        didEditTimeRange = true
        if isRunningEntry {
            let paused = latestEntry?.pausedSeconds ?? preservedPausedSeconds
            let referenceEnd = latestEntry?.pausedAt ?? freshNow
            startTime = referenceEnd.addingTimeInterval(-(clamped + paused))
        } else {
            endTime = startTime.addingTimeInterval(clamped + preservedPausedSeconds)
        }
        hasUserEdited = true
        hasUnsavedChanges = true
    }

    private func handleEscape() {
        if isDurationFieldFocused {
            autoSaveTask?.cancel()
            autoSaveTask = nil
            durationText = durationTextAtFocus
            durationError = nil
            isDurationFieldFocused = false
            if abs(liveWorkingSeconds - durationSecondsAtFocus) > 1 {
                applyDuration(durationSecondsAtFocus, autoSave: true)
            }
            return
        }

        if entry == nil {
            didCancelNewEntry = true
            autoSaveTask?.cancel()
            autoSaveTask = nil
            isPresented = false
        } else {
            flushOnDismiss()
            isPresented = false
        }
    }

    private func deleteEntryAndClose(_ target: TimeEntry) {
        autoSaveTask?.cancel()
        autoSaveTask = nil
        didDelete = true
        hasUnsavedChanges = false
        vm.softDeleteEntry(target)
        isPresented = false
    }

    private func commitAndClose() {
        autoSaveTask?.cancel()
        autoSaveTask = nil
        guard !didDelete else { return }

        // Flush any uncommitted NSDatePicker segment edit before reading startTime/endTime.
        if isAnyDatePickerFocused {
            NSApp.keyWindow?.makeFirstResponder(nil)
        }

        if isDurationFieldFocused || durationText.trimmingCharacters(in: .whitespacesAndNewlines) != workingTimeFormatted || durationError != nil {
            guard commitDurationText(revertOnInvalid: false) else { return }
        }
        guard !clientId.isEmpty, !isTimeRangeInvalid else { return }

        if entry == nil {
            if !didCommitNewEntry {
                if persistEntry(allowDetach: true) {
                    didCommitNewEntry = true
                } else {
                    return
                }
            }
        } else if hasUnsavedChanges {
            guard persistEntry(allowDetach: true) else { return }
        }

        isPresented = false
    }

    private func flushOnDismiss() {
        autoSaveTask?.cancel()
        autoSaveTask = nil
        guard !didDelete else { return }

        if isAnyDatePickerFocused {
            NSApp.keyWindow?.makeFirstResponder(nil)
        }

        if let _ = entry {
            if isDurationFieldFocused || durationText.trimmingCharacters(in: .whitespacesAndNewlines) != workingTimeFormatted {
                _ = commitDurationText(revertOnInvalid: true)
            }
            if hasUnsavedChanges {
                _ = persistEntry(allowDetach: true)
            }
        } else {
            guard !didCancelNewEntry, !didCommitNewEntry, hasUserEdited else { return }
            if isDurationFieldFocused || durationText.trimmingCharacters(in: .whitespacesAndNewlines) != workingTimeFormatted {
                _ = commitDurationText(revertOnInvalid: true)
            }
            if persistEntry(allowDetach: true) {
                didCommitNewEntry = true
            }
        }
    }

    @discardableResult
    private func commitDurationText(revertOnInvalid: Bool) -> Bool {
        let trimmed = durationText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == durationTextAtFocus && durationError == nil {
            durationText = workingTimeFormatted
            return true
        }
        guard let parsedSeconds = DurationParser.parseSeconds(trimmed) else {
            if revertOnInvalid {
                durationText = workingTimeFormatted
                durationError = nil
            } else {
                durationError = .syntax
            }
            return false
        }
        if !isRunningEntry && parsedSeconds < minDurationSeconds {
            if revertOnInvalid {
                durationText = workingTimeFormatted
                durationError = nil
            } else {
                durationError = .tooShort
            }
            return false
        }
        applyDuration(parsedSeconds, autoSave: false)
        return true
    }

    private func applyDuration(_ newSeconds: Double, autoSave: Bool = true) {
        let clamped = max(minDurationSeconds, min(DurationParser.maxDurationSeconds, newSeconds))
        let freshNow = Date()
        editorNow = freshNow
        didEditTimeRange = true

        if isRunningEntry {
            let paused = latestEntry?.pausedSeconds ?? preservedPausedSeconds
            let referenceEnd = latestEntry?.pausedAt ?? freshNow
            startTime = referenceEnd.addingTimeInterval(-(clamped + paused))
        } else {
            endTime = startTime.addingTimeInterval(clamped + preservedPausedSeconds)
        }

        let formatted = DurationParser.formatHHMM(clamped)
        durationText = formatted
        durationTextAtFocus = formatted
        durationError = nil
        hasUserEdited = true
        hasUnsavedChanges = true

        if autoSave {
            autoSaveImmediately()
        }
    }

    private func stepDuration(by direction: Int) {
        var baseSeconds = liveWorkingSeconds
        if isDurationFieldFocused {
            let trimmed = durationText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != durationTextAtFocus, let parsed = DurationParser.parseSeconds(trimmed) {
                baseSeconds = parsed
            }
        }
        let nextSeconds = DurationParser.steppedSeconds(
            from: baseSeconds,
            direction: direction,
            stepMinutes: 15,
            minSeconds: minDurationSeconds
        )
        applyDuration(nextSeconds, autoSave: true)
    }

    @discardableResult
    private func persistEntry(allowDetach: Bool) -> Bool {
        guard !didDelete else { return false }
        guard !clientId.isEmpty, !isTimeRangeInvalid else { return false }
        if !allowDetach && wouldDetachPopover {
            return false
        }

        // Re-fetch latest entry from store state so we never clobber concurrent external pause/resume/stop.
        let latest = entry.flatMap { e in vm.entries.first(where: { $0.id == e.id }) } ?? entry

        let resolvedTaskId: String
        if !taskId.isEmpty,
           let chosenTask = vm.task(for: taskId),
           chosenTask.clientId == clientId {
            resolvedTaskId = chosenTask.id
        } else if let latest, latest.clientId == clientId, !latest.taskId.isEmpty {
            resolvedTaskId = latest.taskId
        } else {
            resolvedTaskId = vm.ensureDefaultTaskId(for: clientId)
        }
        guard !resolvedTaskId.isEmpty else { return false }

        var updated = latest ?? TimeEntry(
            clientId: clientId,
            taskId: resolvedTaskId,
            startTime: startTime,
            endTime: endTime,
            isAutoTracked: false,
            source: "manual"
        )
        updated.clientId = clientId
        updated.taskId = resolvedTaskId
        updated.notes = notes
        if clearRateOverrideOnSave {
            updated.hourlyRateOverride = nil
        }

        let timeRangeEdited = didEditTimeRange
        if isRunningEntry {
            if let latest, latest.endTime != nil, !timeRangeEdited {
                // Timer was stopped externally while popover was open and user only edited metadata.
                updated.startTime = latest.startTime
                updated.endTime = latest.endTime
                updated.pausedSeconds = latest.pausedSeconds
                updated.pausedAt = latest.pausedAt
            } else {
                updated.startTime = startTime
                updated.endTime = latest?.endTime
                updated.pausedSeconds = latest?.pausedSeconds ?? preservedPausedSeconds
                updated.pausedAt = latest?.pausedAt
            }
        } else {
            updated.startTime = startTime
            updated.endTime = endTime
            let rawSpan = max(0, endTime.timeIntervalSince(startTime))
            updated.pausedSeconds = min(preservedPausedSeconds, rawSpan)
            updated.pausedAt = nil
        }

        vm.saveEntry(updated, didEditTimeRange: timeRangeEdited, wasRunningAtOpen: isRunningEntry)
        hasUnsavedChanges = false
        didEditTimeRange = false
        clearRateOverrideOnSave = false
        return true
    }
}

private struct SavedEntryQuickSelectMenu: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let savedEntries: [TaskItem]
    let currentNotes: String
    let currentClientId: String
    let onSelect: (TaskItem) -> Void
    let onSaveCurrent: (String) -> Void
    let onManage: () -> Void

    @State private var isHovered = false

    private var trimmedNotes: String {
        currentNotes.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasMatchingSavedEntry: Bool {
        guard !trimmedNotes.isEmpty else { return false }
        return savedEntries.contains {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                .localizedCaseInsensitiveCompare(trimmedNotes) == .orderedSame
        }
    }

    private var canSaveCurrentNotes: Bool {
        !trimmedNotes.isEmpty
            && !hasMatchingSavedEntry
            && (!currentClientId.isEmpty || !vm.activeClients.isEmpty)
    }

    var body: some View {
        Menu {
            if savedEntries.isEmpty {
                Button("No Log Templates yet") {}
                    .disabled(true)
            } else {
                ForEach(savedEntries) { savedEntry in
                    let client = vm.client(for: savedEntry.clientId)
                    let clientName = client?.name ?? "Client"
                    let rateSuffix = savedEntry.hourlyRateOverride.map { " (\(vm.formatShortRate($0)))" } ?? ""
                    let isSelected = !trimmedNotes.isEmpty
                        && savedEntry.name.trimmingCharacters(in: .whitespacesAndNewlines)
                            .localizedCaseInsensitiveCompare(trimmedNotes) == .orderedSame

                    Toggle(
                        isOn: Binding(
                            get: { isSelected },
                            set: { _ in onSelect(savedEntry) }
                        )
                    ) {
                        Label {
                            Text("\(savedEntry.name) — \(clientName)\(rateSuffix)")
                        } icon: {
                            Image(nsImage: ClientDotImage.dot(hex: client?.colorHex ?? "#00B4D8", size: 9))
                        }
                    }
                }
            }

            if canSaveCurrentNotes {
                Divider()
                Button {
                    onSaveCurrent(trimmedNotes)
                } label: {
                    Label("Save \"\(trimmedNotes)\" as Log Template", systemImage: "plus.circle")
                }
            }

            Divider()
            Button("Manage Log Templates…", action: onManage)
        } label: {
            HStack(spacing: 3) {
                PhosphorIcon(.listChecks, size: 14.5, strokeWidth: 1.85, fillOpacity: isHovered ? 0.30 : 0.18)
                PhosphorIcon(.caretDown, size: 9, strokeWidth: 2.1)
            }
            .foregroundStyle(isHovered ? Color.primary : Color.secondary)
            .padding(.horizontal, 6)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(
                        isHovered
                            ? Color.primary.opacity(scheme == .dark ? 0.14 : 0.09)
                            : Color.primary.opacity(scheme == .dark ? 0.06 : 0.04)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(
                            scheme == .dark
                                ? (isHovered ? 0.22 : 0.12)
                                : (isHovered ? 0.16 : 0.09)
                        ),
                        lineWidth: 0.75
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .layoutPriority(1)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .help("Choose Log Template")
        .accessibilityLabel("Choose Log Template")
    }
}

private struct BorderlessDatePicker: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue
    @Binding var selection: Date
    let elements: NSDatePicker.ElementFlags
    var helpText: String = ""
    var onFocusChanged: ((Bool) -> Void)? = nil

    @State private var isHovered = false
    @State private var isFocused = false

    var body: some View {
        let activeAccent = AppTheme.resolved(from: selectedThemeRaw).accentColor(for: scheme)
        BorderlessNSDatePicker(
            selection: $selection,
            elements: elements,
            isFocused: $isFocused
        )
        .fixedSize()
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isFocused || isHovered ? hvPopoverFieldFill(scheme: scheme, isFocused: isFocused, isHovered: isHovered) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(isFocused ? activeAccent.opacity(0.85) : Color.clear, lineWidth: 1.5)
        )
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isFocused)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
        .onHover { isHovered = $0 }
        .onChange(of: isFocused) { _, focused in
            onFocusChanged?(focused)
        }
        .help(helpText)
    }
}

private struct BorderlessNSDatePicker: NSViewRepresentable {
    @Binding var selection: Date
    let elements: NSDatePicker.ElementFlags
    @Binding var isFocused: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> FocusAwareDatePicker {
        let picker = FocusAwareDatePicker()
        picker.datePickerStyle = .textField
        picker.datePickerElements = elements
        picker.drawsBackground = false
        picker.isBordered = false
        picker.isBezeled = false
        picker.backgroundColor = .clear
        picker.font = NSFont.monospacedDigitSystemFont(ofSize: 14.5, weight: .medium)
        picker.textColor = .labelColor
        picker.calendar = .current
        picker.timeZone = .current
        picker.locale = .current
        picker.focusRingType = .none
        picker.setContentHuggingPriority(.required, for: .horizontal)
        picker.setContentHuggingPriority(.required, for: .vertical)
        picker.dateValue = selection
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.dateChanged(_:))
        picker.onFocusChange = { focused in
            DispatchQueue.main.async {
                isFocused = focused
            }
        }
        return picker
    }

    func updateNSView(_ nsView: FocusAwareDatePicker, context: Context) {
        context.coordinator.parent = self
        if nsView.datePickerElements != elements {
            nsView.datePickerElements = elements
        }
        let firstResponder = nsView.window?.firstResponder
        let isEditing = (firstResponder === nsView) || ((firstResponder as? NSView)?.isDescendant(of: nsView) == true)
        if !isEditing && abs(nsView.dateValue.timeIntervalSince(selection)) > 0.5 {
            nsView.dateValue = selection
        }
    }

    final class Coordinator: NSObject {
        var parent: BorderlessNSDatePicker

        init(parent: BorderlessNSDatePicker) {
            self.parent = parent
        }

        @objc func dateChanged(_ sender: NSDatePicker) {
            parent.selection = sender.dateValue
        }
    }
}

private final class FocusAwareDatePicker: NSDatePicker {
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChange?(false) }
        return ok
    }
}

private struct DurationStepButton: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let icon: PhosphorIconName
    let helpText: String
    let isDisabled: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        let t = HVTheme(scheme: scheme)
        Button(action: action) {
            PhosphorIcon(icon, size: 11.5, strokeWidth: 1.9)
                .foregroundStyle(isDisabled ? Color.secondary.opacity(0.35) : (isHovered ? Color.primary : Color.secondary))
                .frame(width: 23, height: 22)
                .background(isHovered && !isDisabled ? t.hover : .clear)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactileCircleButtonStyle())
        .disabled(isDisabled)
        .onHover { isHovered = $0 }
        .help(helpText)
    }
}
