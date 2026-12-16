import SwiftUI
import AppKit
import HourhandCore

struct ContentView: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var fullScreenTracker = WindowFullScreenTracker()
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue
    @AppStorage(ThemeStorageKeys.animateBackground) private var animateBackground: Bool = true
    @AppStorage(ThemeStorageKeys.appearanceMode) private var appearanceModeRaw: String = AppAppearanceMode.system.rawValue
    @AppStorage(ThemeStorageKeys.translucentWindow) private var translucentWindow: Bool = false
    @AppStorage(ThemeStorageKeys.matchAppIconToTheme) private var matchAppIconToTheme: Bool = true

    private var activeTheme: AppTheme {
        AppTheme.resolved(from: selectedThemeRaw)
    }

    private var activeAppearance: AppAppearanceMode {
        AppAppearanceMode.resolved(from: appearanceModeRaw)
    }

    var body: some View {
        Group {
            if let initError = vm.storeInitError {
                StoreRecoveryView(
                    errorMessage: initError,
                    activeTheme: activeTheme,
                    animateBackground: animateBackground,
                    translucentWindow: translucentWindow
                )
            } else {
                NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(activeTheme: activeTheme, translucentWindow: translucentWindow)
                .navigationSplitViewColumnWidth(min: 180, ideal: 204, max: 250)
        } detail: {
            VStack(spacing: 0) {
                // Non-scrolling 0.5pt top boundary ensures child ScrollViews/Forms never bleed
                // upward into the unified toolbar safe area behind floating toolbar buttons.
                Color.clear
                    .frame(height: 0.5)
                    .allowsHitTesting(false)

                ZStack {
                    switch vm.selectedTab {
                    case .timeLog:
                        TimeLogView()
                            .transition(.opacity)
                    case .tasks:
                        TasksView()
                            .transition(.opacity)
                    case .clients:
                        ClientsView()
                            .transition(.opacity)
                    case .export:
                        ExportView()
                            .transition(.opacity)
                    case .analytics:
                        AnalyticsView()
                            .transition(.opacity)
                    case .settings:
                        VaultSettingsView()
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: vm.selectedTab)
            .scrollContentBackground(.hidden)
            .navigationSplitViewColumnWidth(min: 420, ideal: 760)
            .background {
                ZStack(alignment: .top) {
                    ThemeBackgroundView(
                        theme: activeTheme,
                        animateBackground: animateBackground,
                        translucentWindow: translucentWindow
                    )
                    .ignoresSafeArea(.all)

                    if vm.selectedTab != .settings {
                        GeometryReader { geo in
                            let topBarHeight = geo.safeAreaInsets.top
                            if topBarHeight > 0 {
                                let effectiveTranslucent = translucentWindow && !fullScreenTracker.isFullScreen
                                VStack(spacing: 0) {
                                    Rectangle()
                                        .fill(
                                            scheme == .dark
                                                ? Color.black.opacity(effectiveTranslucent ? 0.10 : 0.14)
                                                : Color.white.opacity(effectiveTranslucent ? 0.18 : 0.28)
                                        )
                                        .frame(height: topBarHeight)
                                    Rectangle()
                                        .fill(scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07))
                                        .frame(height: 0.5)
                                }
                                .offset(y: -topBarHeight)
                            }
                        }
                        .allowsHitTesting(false)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                let bannerTransition: AnyTransition = reduceMotion
                    ? .opacity
                    : .asymmetric(
                        insertion: .move(edge: .bottom)
                            .combined(with: .opacity)
                            .combined(with: .scale(scale: 0.94, anchor: .bottom)),
                        removal: .move(edge: .bottom)
                            .combined(with: .opacity)
                            .combined(with: .scale(scale: 0.96, anchor: .bottom))
                    )
                let bannerAnimation: Animation = reduceMotion
                    ? .easeOut(duration: 0.12)
                    : .spring(response: 0.28, dampingFraction: 0.82)

                let bannerTint: Color? = activeTheme.isGradient
                    ? activeTheme.accentColor(for: scheme).opacity(scheme == .dark ? 0.10 : 0.06)
                    : nil

                VStack(spacing: 8) {
                    if let undo = vm.undoBanner {
                        HStack(spacing: 8) {
                            Text(undo.message)
                                .font(.system(size: 14, weight: .medium))
                            Text("·")
                                .foregroundStyle(.secondary)
                            Button("Undo") {
                                vm.performUndo()
                            }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.tint)
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .hvGlassCapsule(tint: bannerTint)
                        .transition(bannerTransition)
                    }

                    if let toast = vm.toastMessage {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(.tint)
                                .frame(width: 7, height: 7)
                            Text(toast)
                                .font(.system(size: 14, weight: .medium))
                        }
                        .padding(.horizontal, 15)
                        .padding(.vertical, 8)
                        .hvGlassCapsule(tint: bannerTint)
                        .transition(bannerTransition)
                    }
                }
                .padding(.bottom, 20)
                .animation(bannerAnimation, value: vm.undoBanner)
                .animation(bannerAnimation, value: vm.toastMessage)
            }
            .navigationTitle("")
        }
        .navigationSplitViewStyle(.balanced)
        .environment(\.isWindowFullScreen, fullScreenTracker.isFullScreen)
        .background(WindowFullScreenObserver(tracker: fullScreenTracker))
        .background(
            WindowTranslucencyConfigurator(
                isFullScreen: fullScreenTracker.isFullScreen,
                fullScreenBackingColor: activeTheme.fullScreenWindowBackingColor(for: scheme)
            )
        )
        .background(SplitViewCollapseConfigurator(isFullScreen: fullScreenTracker.isFullScreen))
        .containerBackground(.clear, for: .window)
        .sheet(isPresented: $vm.showQuickSwitcher) {
            QuickSwitcherSheet()
                .environmentObject(vm)
                .tint(activeTheme.accentColor(for: scheme))
        }
        .alert("Hourhand", isPresented: Binding(
            get: { vm.errorMessage != nil },
            set: { if !$0 { vm.errorMessage = nil } }
        )) {
            Button("OK") { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
            }
        }
        .tint(activeTheme.accentColor(for: scheme))
        .preferredColorScheme(activeAppearance.preferredColorScheme)
        .onAppear {
            AppIconManager.apply(theme: activeTheme, matchTheme: matchAppIconToTheme)
        }
        .onChange(of: selectedThemeRaw) { _, _ in
            AppIconManager.apply(theme: activeTheme, matchTheme: matchAppIconToTheme)
        }
        .onChange(of: matchAppIconToTheme) { _, newValue in
            AppIconManager.apply(theme: activeTheme, matchTheme: newValue)
        }
    }
}

private struct StoreRecoveryView: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    let errorMessage: String
    let activeTheme: AppTheme
    let animateBackground: Bool
    let translucentWindow: Bool

    var body: some View {
        ZStack {
            ThemeBackgroundView(
                theme: activeTheme,
                animateBackground: animateBackground,
                translucentWindow: translucentWindow
            )
            .ignoresSafeArea(.all)

            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.orange)

                Text("Unable to Open Hourhand Database")
                    .font(.system(size: 18, weight: .semibold))

                Text("Hourhand could not initialize its local database. Check disk space, file permissions, or inspect the data folder before retrying.")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)

                Text(errorMessage)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: 460, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.05))
                    )

                HStack(spacing: 10) {
                    HVButton(title: "Open Data Folder", style: .neutral) {
                        vm.openDataFolder()
                    }
                    HVButton(title: "Retry", style: .accent) {
                        vm.retryStoreInitialization()
                    }
                }
                .padding(.top, 4)
            }
            .padding(28)
            .hvElevatedCard(cornerRadius: 16)
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - NSSplitViewController Sidebar Collapse Stability

/// Prevents macOS 26 `NavigationSplitView` from inflating the detail pane's frame
/// (`windowWidth -> windowWidth + sidebarWidth`) during sidebar expand animations
/// and then snapping it back at completion, which causes `ScrollView`/`LazyVStack`
/// detail content to flash blank at narrow window widths (~680px).
private struct SplitViewCollapseConfigurator: NSViewRepresentable {
    var isFullScreen: Bool = false

    func makeNSView(context: Context) -> ConfigView {
        ConfigView()
    }

    func updateNSView(_ nsView: ConfigView, context: Context) {
        nsView.configureIfNeeded()
        if nsView.lastKnownFullScreen != isFullScreen {
            nsView.lastKnownFullScreen = isFullScreen
            DispatchQueue.main.async { [weak nsView] in
                nsView?.configureIfNeeded()
            }
        }
    }

    final class ConfigView: NSView {
        private weak var configuredController: NSSplitViewController?
        private weak var observedWindow: NSWindow?
        var lastKnownFullScreen: Bool = false

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attachWindowObservers()
            configuredController = nil
            configureIfNeeded()
            DispatchQueue.main.async { [weak self] in
                self?.configureIfNeeded()
            }
        }

        private func attachWindowObservers() {
            let center = NotificationCenter.default
            if let previous = observedWindow {
                center.removeObserver(self, name: NSWindow.didEnterFullScreenNotification, object: previous)
                center.removeObserver(self, name: NSWindow.didExitFullScreenNotification, object: previous)
            }
            observedWindow = window
            guard let window else { return }
            center.addObserver(self, selector: #selector(handleFullScreenTransitionDidFinish), name: NSWindow.didEnterFullScreenNotification, object: window)
            center.addObserver(self, selector: #selector(handleFullScreenTransitionDidFinish), name: NSWindow.didExitFullScreenNotification, object: window)
        }

        @objc private func handleFullScreenTransitionDidFinish(_ notification: Notification) {
            configureIfNeeded()
            DispatchQueue.main.async { [weak self] in
                self?.configureIfNeeded()
            }
        }

        func configureIfNeeded() {
            configureToolbar()
            if let existing = configuredController {
                applySplitItemRules(to: existing)
                return
            }
            guard let contentView = window?.contentView,
                  let splitViewController = Self.findSplitViewController(in: contentView) else {
                return
            }
            configuredController = splitViewController
            applySplitItemRules(to: splitViewController)
        }

        private func configureToolbar() {
            guard let toolbar = window?.toolbar else { return }
            if toolbar.allowsUserCustomization {
                toolbar.allowsUserCustomization = false
            }
            if toolbar.displayMode != .iconOnly {
                toolbar.displayMode = .iconOnly
            }
            if toolbar.allowsDisplayModeCustomization {
                toolbar.allowsDisplayModeCustomization = false
            }
        }

        private func applySplitItemRules(to controller: NSSplitViewController) {
            for item in controller.splitViewItems {
                if item.behavior == .sidebar {
                    if item.collapseBehavior != .useConstraints {
                        item.collapseBehavior = .useConstraints
                    }
                } else if item.titlebarSeparatorStyle != .none {
                    item.titlebarSeparatorStyle = .none
                }
            }
        }

        private static func findSplitViewController(in view: NSView) -> NSSplitViewController? {
            if let splitView = view as? NSSplitView,
               let controller = splitView.delegate as? NSSplitViewController {
                return controller
            }
            if let controller = view.nextResponder as? NSSplitViewController {
                return controller
            }
            for subview in view.subviews {
                if let found = findSplitViewController(in: subview) {
                    return found
                }
            }
            return nil
        }
    }
}

// MARK: - Unified Theme-Coordinated macOS Sidebar

struct SidebarView: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isWindowFullScreen) private var isWindowFullScreen
    let activeTheme: AppTheme
    let translucentWindow: Bool

    var body: some View {
        let accent = activeTheme.accentColor(for: scheme)
        let isInactive = controlActiveState == .inactive

        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 2) {
                ForEach(SidebarTab.primaryTabs) { tab in
                    SidebarNavRow(
                        tab: tab,
                        isSelected: vm.selectedTab == tab,
                        accent: accent
                    ) {
                        vm.selectedTab = tab
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SidebarNavRow(
                tab: .settings,
                isSelected: vm.selectedTab == .settings,
                accent: accent
            ) {
                vm.selectedTab = .settings
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .padding(.top, 4)
            .clipped()
        }
        .background {
            let showGlassTint = translucentWindow && !isWindowFullScreen
            ZStack {
                WindowGlassBackdrop(material: .hudWindow, state: .followsWindowActiveState)
                if showGlassTint {
                    activeTheme.sidebarTint(for: scheme)
                        .opacity(isInactive ? 0.5 : 1.0)
                        .transition(.opacity)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: activeTheme)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: showGlassTint)
            .ignoresSafeArea(.all)
        }
    }
}

private struct ShellTactileRowButtonStyle: ButtonStyle {
    let reduceMotion: Bool
    var pressedScale: CGFloat = 0.98

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? pressedScale : 1.0))
            .opacity(configuration.isPressed ? 0.90 : 1.0)
            .animation(
                reduceMotion ? nil : .spring(response: 0.20, dampingFraction: 0.82),
                value: configuration.isPressed
            )
    }
}

private struct SidebarNavRow: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tab: SidebarTab
    let isSelected: Bool
    let accent: Color
    let action: () -> Void
    @State private var isHovered = false

    private var displayTitle: String {
        tab == .tasks ? "Log Templates" : tab.rawValue
    }

    var body: some View {
        let isInactive = controlActiveState == .inactive
        let selectedFill: Color = isInactive
            ? Color.primary.opacity(scheme == .dark ? 0.10 : 0.07)
            : accent.opacity(scheme == .dark ? 0.22 : 0.14)
        let selectedBorder: Color = isInactive
            ? .clear
            : accent.opacity(scheme == .dark ? 0.30 : 0.24)
        let hoverFill: Color = Color.primary.opacity(scheme == .dark ? 0.08 : 0.05)

        Button(action: action) {
            HStack(spacing: 10) {
                PhosphorIcon(
                    tab.phosphorIcon,
                    size: 20,
                    strokeWidth: 1.9,
                    fillOpacity: isSelected ? 0.30 : 0.22
                )
                .foregroundStyle(isInactive && isSelected ? accent.opacity(0.75) : accent)
                .frame(width: 22, alignment: .center)

                Text(displayTitle)
                    .font(.system(size: 14.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? selectedFill : (isHovered ? hoverFill : .clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(isSelected ? selectedBorder : .clear, lineWidth: 0.5)
            )
            .clipped()
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isSelected)
        }
        .buttonStyle(ShellTactileRowButtonStyle(reduceMotion: reduceMotion, pressedScale: 0.98))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .onHover { isHovered = $0 }
    }
}

// MARK: - ⌘K Command Palette Overlay

private struct CmdKItem: Identifiable {
    let id: String
    let icon: PhosphorIconName
    let filled: Bool
    let iconColor: Color
    let title: String
    let trailing: String
    let searchKeywords: String
    let action: () -> Void

    init(
        id: String,
        icon: PhosphorIconName,
        filled: Bool = false,
        iconColor: Color,
        title: String,
        trailing: String,
        searchKeywords: String,
        action: @escaping () -> Void
    ) {
        self.id = id
        self.icon = icon
        self.filled = filled
        self.iconColor = iconColor
        self.title = title
        self.trailing = trailing
        self.searchKeywords = searchKeywords
        self.action = action
    }
}

struct QuickSwitcherSheet: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue
    @State private var query = ""
    @State private var selectedIndex: Int = 0
    @State private var didExecute: Bool = false
    @FocusState private var isSearchFocused: Bool

    private func execute(_ item: CmdKItem) {
        guard !didExecute else { return }
        didExecute = true
        item.action()
    }

    private var activeAccent: Color {
        AppTheme.resolved(from: selectedThemeRaw).accentColor(for: scheme)
    }

    private func buildItems() -> [CmdKItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var items: [CmdKItem] = []

        if !vm.activeEntries.isEmpty {
            for active in vm.activeEntries {
                let noteLine = active.notes
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let rawTaskName = vm.task(for: active.taskId)?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let clientName = vm.client(for: active.clientId)?.name ?? "Client"
                let displayName = !noteLine.isEmpty ? noteLine : (!rawTaskName.isEmpty ? rawTaskName : clientName)
                items.append(CmdKItem(
                    id: "toggle-\(active.id)",
                    icon: active.isPaused ? .play : .pause,
                    filled: true,
                    iconColor: .orange,
                    title: "\(active.isPaused ? "Resume" : "Pause") \(displayName)",
                    trailing: clientName,
                    searchKeywords: "pause resume active timer \(displayName) \(rawTaskName) \(clientName)",
                    action: {
                        vm.togglePauseResume(id: active.id)
                        vm.showQuickSwitcher = false
                    }
                ))
                items.append(CmdKItem(
                    id: "stop-\(active.id)",
                    icon: .stop,
                    filled: true,
                    iconColor: .red,
                    title: "Stop \(displayName)",
                    trailing: clientName,
                    searchKeywords: "stop end timer \(displayName) \(rawTaskName) \(clientName)",
                    action: {
                        vm.stopTimer(id: active.id)
                        vm.showQuickSwitcher = false
                    }
                ))
            }

            if vm.activeEntries.count > 1 {
                items.append(CmdKItem(
                    id: "stop-all",
                    icon: .stop,
                    filled: true,
                    iconColor: .red,
                    title: "Stop All Active Timers (\(vm.activeEntries.count))",
                    trailing: "STOP ALL",
                    searchKeywords: "stop all pause timer end",
                    action: {
                        vm.stopAllTimers()
                        vm.showQuickSwitcher = false
                    }
                ))
            }
        }

        let activeTaskIds = Set(vm.activeEntries.map(\.taskId))
        let cMap = vm.clientsById
        let taskPairs = vm.tasks.filter { !$0.isArchived && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.compactMap { task -> (Client, TaskItem)? in
            guard let c = cMap[task.clientId], !c.isArchived else { return nil }
            return (c, task)
        }
        for (client, task) in taskPairs {
            let isRunning = activeTaskIds.contains(task.id)
            items.append(CmdKItem(
                id: "task-\(task.id)",
                icon: isRunning ? .circle : .play,
                filled: true,
                iconColor: Color(hex: client.colorHex),
                title: task.name,
                trailing: isRunning ? "\(client.name) · Active" : client.name,
                searchKeywords: "\(client.name) \(task.name) start timer",
                action: {
                    vm.startSavedEntryTimer(task)
                    vm.selectedTab = .timeLog
                    vm.showQuickSwitcher = false
                }
            ))
        }

        items.append(CmdKItem(
            id: "open-saved-entries",
            icon: .listChecks,
            iconColor: activeAccent,
            title: "Open Log Templates",
            trailing: "TAB",
            searchKeywords: "log templates saved entries tasks presets",
            action: {
                vm.selectedTab = .tasks
                vm.showQuickSwitcher = false
            }
        ))

        items.append(CmdKItem(
            id: "open-export",
            icon: .export,
            iconColor: activeAccent,
            title: "Open Export",
            trailing: "TAB",
            searchKeywords: "export pdf csv json timesheet invoice",
            action: {
                vm.selectedTab = .export
                vm.showQuickSwitcher = false
            }
        ))

        items.append(CmdKItem(
            id: "export-week-csv",
            icon: .downloadSimple,
            iconColor: .secondary,
            title: "Export This Week to CSV",
            trailing: "⌘⇧E",
            searchKeywords: "export week csv download",
            action: {
                vm.showQuickSwitcher = false
                DispatchQueue.main.async {
                    vm.quickExportCSV()
                }
            }
        ))

        items.append(CmdKItem(
            id: "backup-now",
            icon: .cloudArrowUp,
            iconColor: activeAccent,
            title: "Back Up Now",
            trailing: "⌘⇧B",
            searchKeywords: "backup icloud save snapshot",
            action: {
                vm.showQuickSwitcher = false
                vm.performBackupNowAsync()
            }
        ))

        if q.isEmpty { return items }
        return items.filter {
            $0.title.lowercased().contains(q)
                || $0.trailing.lowercased().contains(q)
                || $0.searchKeywords.lowercased().contains(q)
        }
    }

    var body: some View {
        let t = HVTheme(scheme: scheme)
        let items = buildItems()

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                PhosphorIcon(.magnifyingGlass, size: 16, strokeWidth: 1.8)
                    .foregroundStyle(.secondary)

                TextField("Start timer, switch log template, or jump to Export…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($isSearchFocused)
                    .onChange(of: query) { _, _ in
                        selectedIndex = 0
                    }
                    .onExitCommand { dismiss() }
                    .onKeyPress(.downArrow) {
                        if !items.isEmpty {
                            selectedIndex = (selectedIndex + 1) % items.count
                        }
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        if !items.isEmpty {
                            selectedIndex = (selectedIndex - 1 + items.count) % items.count
                        }
                        return .handled
                    }
                    .onSubmit {
                        if items.indices.contains(selectedIndex) {
                            execute(items[selectedIndex])
                        }
                    }

                Button {
                    dismiss()
                } label: {
                    Text("ESC")
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(t.elev2, in: Capsule())
                        .overlay(Capsule().strokeBorder(t.hairline, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)

            Divider()

            if items.isEmpty {
                VStack(spacing: 6) {
                    Text("No matching log templates or actions")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .transition(.opacity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                CmdKRow(
                                    icon: item.icon,
                                    filled: item.filled,
                                    iconColor: item.iconColor,
                                    title: item.title,
                                    trailing: item.trailing,
                                    isSelected: idx == selectedIndex
                                ) {
                                    execute(item)
                                }
                                .id(item.id)
                                .onHover { hovering in
                                    if hovering { selectedIndex = idx }
                                }
                            }
                        }
                        .padding(8)
                    }
                    .frame(height: min(340, max(120, CGFloat(items.count) * 38 + 16)))
                    .onChange(of: selectedIndex) { _, newIdx in
                        if items.indices.contains(newIdx) {
                            if reduceMotion {
                                proxy.scrollTo(items[newIdx].id, anchor: .center)
                            } else {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    proxy.scrollTo(items[newIdx].id, anchor: .center)
                                }
                            }
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: items.isEmpty)
        .frame(width: 480)
        .hvThemedPopoverBackground()
        .onExitCommand { dismiss() }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
        .onKeyPress(.downArrow) {
            if !items.isEmpty {
                selectedIndex = (selectedIndex + 1) % items.count
            }
            return .handled
        }
        .onKeyPress(.upArrow) {
            if !items.isEmpty {
                selectedIndex = (selectedIndex - 1 + items.count) % items.count
            }
            return .handled
        }
        .onKeyPress(.return) {
            if items.indices.contains(selectedIndex) {
                execute(items[selectedIndex])
                return .handled
            }
            return .ignored
        }
        .onChange(of: items.count) { _, newCount in
            if newCount == 0 {
                selectedIndex = 0
            } else if selectedIndex >= newCount {
                selectedIndex = newCount - 1
            }
        }
        .onAppear {
            didExecute = false
            selectedIndex = 0
            DispatchQueue.main.async {
                isSearchFocused = true
            }
        }
    }
}

private struct CmdKRow: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let icon: PhosphorIconName
    let filled: Bool
    let iconColor: Color
    let title: String
    let trailing: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        let t = HVTheme(scheme: scheme)
        Button(action: action) {
            HStack(spacing: 10) {
                PhosphorIcon(icon, size: filled ? 12.5 : 14.5, strokeWidth: 1.8, filled: filled)
                    .foregroundStyle(iconColor)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 14.5, weight: .medium))
                    .lineLimit(1)
                Spacer()
                Text(trailing)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(isSelected ? t.selected : .clear))
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isSelected)
        }
        .buttonStyle(ShellTactileRowButtonStyle(reduceMotion: reduceMotion, pressedScale: 0.985))
    }
}
