import SwiftUI
import HourhandCore

// MARK: - Saved Entries Tab View

struct TasksView: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue

    @State private var showAddSavedEntry = false
    @State private var showArchived = false
    @State private var filterClientId: String? = nil
    @State private var showFilterPopover = false
    @State private var editingSavedEntryId: String? = nil
    @State private var lastPopoverDismissAt: Date = .distantPast

    private var activeTheme: AppTheme {
        AppTheme.resolved(from: selectedThemeRaw)
    }

    private var isPopoverDismissGuarded: Bool {
        editingSavedEntryId != nil
            || showAddSavedEntry
            || showFilterPopover
            || Date().timeIntervalSince(lastPopoverDismissAt) < 0.25
    }

    private var hasFilter: Bool {
        filterClientId != nil || showArchived
    }

    private var visibleSavedEntries: [TaskItem] {
        vm.tasks.filter { task in
            if !AppViewModel.isSavedEntry(task) { return false }
            if !showArchived && task.isArchived { return false }
            if let cid = filterClientId, task.clientId != cid { return false }
            return true
        }
        .sorted { a, b in
            let ca = vm.client(for: a.clientId)?.name ?? ""
            let cb = vm.client(for: b.clientId)?.name ?? ""
            if ca != cb { return ca.localizedCaseInsensitiveCompare(cb) == .orderedAscending }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    private var savedEntryListAnimationKey: [String] {
        visibleSavedEntries.map { "\($0.id)-\($0.isArchived)" }
    }

    private var listRowTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .move(edge: .top)),
                removal: .opacity.combined(with: .scale(scale: 0.98))
            )
    }

    var body: some View {
        let activeAccent = activeTheme.accentColor(for: scheme)
        let t = HVTheme(scheme: scheme, accent: activeAccent)

        Group {
            if visibleSavedEntries.isEmpty {
                VStack(spacing: 10) {
                    HVEmptyStateIcon(.listChecks)
                    if hasFilter {
                        Text("No matching log templates")
                            .font(.system(size: 16, weight: .semibold))
                        Text("Adjust or clear your active filter to see log templates.")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                        HVButton(title: "Clear Filters", style: .neutral) {
                            filterClientId = nil
                            showArchived = false
                        }
                        .padding(.top, 4)
                    } else {
                        Text("No log templates yet")
                            .font(.system(size: 16, weight: .semibold))
                        Text(vm.activeClients.isEmpty ? "Create a client first, then add log templates to track time." : "Add a log template for reusable descriptions, clients, and rates.")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                        if !vm.activeClients.isEmpty {
                            HVButton(title: "New Log Template", icon: .plus, style: .accent) {
                                showAddSavedEntry = true
                            }
                            .padding(.top, 4)
                        } else {
                            HVButton(title: "Go to Clients", icon: .tag, style: .accent) {
                                vm.selectedTab = .clients
                            }
                            .padding(.top, 4)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(visibleSavedEntries) { savedEntry in
                            let client = vm.client(for: savedEntry.clientId)
                            WHSavedEntryListRow(
                                task: savedEntry,
                                client: client,
                                editingSavedEntryId: $editingSavedEntryId,
                                lastPopoverDismissAt: $lastPopoverDismissAt,
                                hasOtherOpenPopover: showAddSavedEntry || showFilterPopover,
                                onStart: {
                                    vm.startSavedEntryTimer(savedEntry)
                                    vm.selectedTab = .timeLog
                                }
                            )
                            .transition(listRowTransition)
                        }
                    }
                    .frame(maxWidth: 1040, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .animation(
                        reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86),
                        value: savedEntryListAnimationKey
                    )
                }
                .padding(.top, 4)
                .clipped()
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: visibleSavedEntries.isEmpty)
        .background(t.canvasBg)
        .onChange(of: showAddSavedEntry) { wasOpen, isOpen in
            if wasOpen && !isOpen { lastPopoverDismissAt = Date() }
        }
        .onChange(of: showFilterPopover) { wasOpen, isOpen in
            if wasOpen && !isOpen { lastPopoverDismissAt = Date() }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    if !showAddSavedEntry && isPopoverDismissGuarded { return }
                    showAddSavedEntry.toggle()
                } label: {
                    HVToolbarIconLabel(icon: .plus, isDisabled: vm.activeClients.isEmpty)
                }
                .disabled(vm.activeClients.isEmpty)
                .help("New Log Template")
                .popover(isPresented: $showAddSavedEntry, arrowEdge: .bottom) {
                    let validFilter = filterClientId.flatMap { fid in
                        vm.activeClients.contains(where: { $0.id == fid }) ? fid : nil
                    }
                    SavedEntryEditorPopover(
                        initialClientId: validFilter ?? vm.activeClients.first?.id ?? "",
                        existing: nil,
                        isPresented: $showAddSavedEntry
                    )
                    .environmentObject(vm)
                    .hvThemedPopoverBackground()
                }
            }

            ToolbarSpacer(.flexible)

            ToolbarItem(placement: .automatic) {
                Button {
                    if !showFilterPopover && isPopoverDismissGuarded { return }
                    showFilterPopover.toggle()
                } label: {
                    HVToolbarIconLabel(
                        icon: .funnel,
                        size: 14.5,
                        fillOpacity: hasFilter ? 0.36 : 0.20,
                        tint: hasFilter ? activeAccent : Color.primary
                    )
                }
                .help("Filter Log Templates")
                .popover(isPresented: $showFilterPopover, arrowEdge: .bottom) {
                    SavedEntriesFilterPopover(
                        filterClientId: $filterClientId,
                        showArchived: $showArchived
                    )
                    .environmentObject(vm)
                    .hvThemedPopoverBackground()
                }
            }

            ToolbarSpacer(.fixed)
        }
    }
}

private struct WHSavedEntryListRow: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue

    let task: TaskItem
    let client: Client?
    @Binding var editingSavedEntryId: String?
    @Binding var lastPopoverDismissAt: Date
    let hasOtherOpenPopover: Bool
    let onStart: () -> Void

    @State private var isHovered = false

    private var isEditorPresented: Binding<Bool> {
        Binding(
            get: { editingSavedEntryId == task.id },
            set: { newValue in
                if newValue {
                    editingSavedEntryId = task.id
                } else if editingSavedEntryId == task.id {
                    editingSavedEntryId = nil
                    lastPopoverDismissAt = Date()
                }
            }
        )
    }

    private var isActionGuarded: Bool {
        editingSavedEntryId != nil || hasOtherOpenPopover || Date().timeIntervalSince(lastPopoverDismissAt) < 0.25
    }

    private func handleRowClick() {
        if isActionGuarded {
            editingSavedEntryId = nil
            return
        }
        editingSavedEntryId = task.id
    }

    private var activeTheme: AppTheme {
        AppTheme.resolved(from: selectedThemeRaw)
    }

    var body: some View {
        let activeAccent = activeTheme.accentColor(for: scheme)
        let t = HVTheme(scheme: scheme, accent: activeAccent)
        let hex = client?.colorHex ?? "#00B4D8"
        let effectiveRate = task.hourlyRateOverride ?? client?.defaultHourlyRate ?? 0
        let formattedRate = vm.formatRate(effectiveRate)
        let canStart = !task.isArchived && !(client?.isArchived ?? true)

        VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                Color.clear
                    .overlay(
                        t.hover
                            .opacity(isHovered ? 1.0 : 0.0)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
                    )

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
                            Text(task.name)
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundStyle(task.isArchived ? .secondary : .primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .layoutPriority(1)

                            if let client {
                                Text("·")
                                    .font(.system(size: 13.5, weight: .regular))
                                    .foregroundStyle(Color.secondary.opacity(0.65))
                                Text(client.name)
                                    .font(.system(size: 13.5, weight: .regular))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .layoutPriority(0.5)
                            }

                            if task.isArchived {
                                HVAutoTag(text: "Archived")
                                    .fixedSize()
                                    .transition(.opacity)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if canStart {
                        RowIconButton(
                            icon: .play,
                            filled: true,
                            tint: activeAccent,
                            helpText: "Start Timer"
                        ) {
                            guard !isActionGuarded else { return }
                            onStart()
                        }
                        .frame(width: 26, alignment: .trailing)
                        .opacity(isHovered ? 1.0 : 0.0)
                        .scaleEffect(isHovered || reduceMotion ? 1.0 : 0.94)
                        .allowsHitTesting(isHovered)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHovered)
                    }

                    Button {
                        handleRowClick()
                    } label: {
                        Text(formattedRate)
                            .font(.system(size: 14.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .snappy(duration: 0.20), value: formattedRate)
                            .fixedSize()
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.leading, 18)
                .padding(.trailing, 18)
            }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .popover(isPresented: isEditorPresented, arrowEdge: .bottom) {
                SavedEntryEditorPopover(
                    initialClientId: task.clientId,
                    existing: task,
                    isPresented: isEditorPresented
                )
                .environmentObject(vm)
                .hvThemedPopoverBackground()
            }
            .contextMenu {
                Button {
                    editingSavedEntryId = task.id
                } label: {
                    Label {
                        Text("Edit…")
                    } icon: {
                        PhosphorIcon.menuImage(.pencilSimple)
                    }
                }

                if canStart {
                    Button {
                        onStart()
                    } label: {
                        Label {
                            Text("Start Timer")
                        } icon: {
                            PhosphorIcon.menuImage(.play, size: 12.5, filled: true)
                        }
                    }
                }

                Button {
                    var updated = task
                    updated.isArchived.toggle()
                    vm.saveTask(updated)
                } label: {
                    Label {
                        Text(task.isArchived ? "Unarchive" : "Archive")
                    } icon: {
                        PhosphorIcon.menuImage(.archive)
                    }
                }

                Divider()

                Button(role: .destructive) {
                    vm.softDeleteTask(task)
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
    }
}

// MARK: - Clients Tab View

struct ClientsView: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue

    @State private var showAddClient = false
    @State private var showArchived = false
    @State private var showFilterPopover = false
    @State private var editingClientId: String? = nil
    @State private var lastPopoverDismissAt: Date = .distantPast

    private var activeTheme: AppTheme {
        AppTheme.resolved(from: selectedThemeRaw)
    }

    private var visibleClients: [Client] {
        (showArchived ? vm.clients : vm.clients.filter { !$0.isArchived })
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var isPopoverDismissGuarded: Bool {
        editingClientId != nil
            || showAddClient
            || showFilterPopover
            || Date().timeIntervalSince(lastPopoverDismissAt) < 0.25
    }

    private var clientListAnimationKey: [String] {
        visibleClients.map { "\($0.id)-\($0.isArchived)" }
    }

    private var listRowTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .move(edge: .top)),
                removal: .opacity.combined(with: .scale(scale: 0.98))
            )
    }

    var body: some View {
        let activeAccent = activeTheme.accentColor(for: scheme)
        let t = HVTheme(scheme: scheme, accent: activeAccent)

        Group {
            if visibleClients.isEmpty {
                VStack(spacing: 10) {
                    HVEmptyStateIcon(.tag)
                    if !vm.clients.isEmpty && !showArchived {
                        Text("All clients are archived")
                            .font(.system(size: 16, weight: .semibold))
                        Text("Show archived clients or create a new active client.")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            HVButton(title: "Show Archived", style: .neutral) {
                                showArchived = true
                            }
                            HVButton(title: "New Client", icon: .plus, style: .accent) {
                                showAddClient = true
                            }
                        }
                        .padding(.top, 4)
                    } else {
                        Text("No clients yet")
                            .font(.system(size: 16, weight: .semibold))
                        Text("Add a client to configure hourly rates, rounding, and color.")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                        HVButton(title: "New Client", icon: .plus, style: .accent) {
                            showAddClient = true
                        }
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(visibleClients) { client in
                            let savedEntryCount = vm.tasks.filter {
                                $0.clientId == client.id
                                    && !$0.isArchived
                                    && AppViewModel.isSavedEntry($0)
                            }.count
                            WHClientListRow(
                                client: client,
                                savedEntryCount: savedEntryCount,
                                editingClientId: $editingClientId,
                                lastPopoverDismissAt: $lastPopoverDismissAt,
                                hasOtherOpenPopover: showAddClient || showFilterPopover
                            )
                            .transition(listRowTransition)
                        }
                    }
                    .frame(maxWidth: 1040, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .animation(
                        reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86),
                        value: clientListAnimationKey
                    )
                }
                .padding(.top, 4)
                .clipped()
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: visibleClients.isEmpty)
        .background(t.canvasBg)
        .onChange(of: showAddClient) { wasOpen, isOpen in
            if wasOpen && !isOpen { lastPopoverDismissAt = Date() }
        }
        .onChange(of: showFilterPopover) { wasOpen, isOpen in
            if wasOpen && !isOpen { lastPopoverDismissAt = Date() }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    if !showAddClient && isPopoverDismissGuarded { return }
                    showAddClient.toggle()
                } label: {
                    HVToolbarIconLabel(icon: .plus)
                }
                .help("New Client")
                .popover(isPresented: $showAddClient, arrowEdge: .bottom) {
                    ClientEditorPopover(existing: nil, isPresented: $showAddClient)
                        .environmentObject(vm)
                        .hvThemedPopoverBackground()
                }
            }

            ToolbarSpacer(.flexible)

            ToolbarItem(placement: .automatic) {
                Button {
                    if !showFilterPopover && isPopoverDismissGuarded { return }
                    showFilterPopover.toggle()
                } label: {
                    HVToolbarIconLabel(
                        icon: .funnel,
                        size: 14.5,
                        fillOpacity: showArchived ? 0.36 : 0.20,
                        tint: showArchived ? activeAccent : Color.primary
                    )
                }
                .help("Filter Clients")
                .popover(isPresented: $showFilterPopover, arrowEdge: .bottom) {
                    ClientsFilterPopover(showArchived: $showArchived)
                        .hvThemedPopoverBackground()
                }
            }

            ToolbarSpacer(.fixed)
        }
    }
}

// MARK: - Direct-Select Filter Popovers (Matching TimeLogFilterPopover)

private struct SavedEntriesFilterPopover: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue

    @Binding var filterClientId: String?
    @Binding var showArchived: Bool

    private var hasFilter: Bool {
        filterClientId != nil || showArchived
    }

    private var displayedClients: [Client] {
        var list = vm.sortedActiveClients
        if let selectedId = filterClientId,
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
            HStack(alignment: .center) {
                Text("Filter")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if hasFilter {
                    Button("Reset") {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                            filterClientId = nil
                            showArchived = false
                        }
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(activeAccent)
                    .buttonStyle(.plain)
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 4)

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

            HStack(spacing: 8) {
                PhosphorIcon(.archive, size: 13, strokeWidth: 1.8, fillOpacity: showArchived ? 0.32 : 0.18)
                    .foregroundStyle(showArchived ? activeAccent : .secondary)
                    .frame(width: 14, alignment: .center)
                Text("Show archived")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                Toggle("", isOn: $showArchived)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel("Show archived log templates")
            }
            .padding(.horizontal, 4)
        }
        .padding(14)
        .frame(width: 260)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hasFilter)
    }

    private func clientRows(activeAccent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SavedEntriesFilterClientRow(
                title: "All Clients",
                colorHex: nil,
                isSelected: filterClientId == nil,
                accentColor: activeAccent
            ) {
                filterClientId = nil
            }

            ForEach(displayedClients) { client in
                let label = client.isArchived ? "\(client.name) (Archived)" : client.name
                SavedEntriesFilterClientRow(
                    title: label,
                    colorHex: client.colorHex,
                    isSelected: filterClientId == client.id,
                    accentColor: activeAccent
                ) {
                    filterClientId = client.id
                }
            }
        }
    }
}

private struct SavedEntriesFilterClientRow: View {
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

private struct ClientsFilterPopover: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue

    @Binding var showArchived: Bool

    var body: some View {
        let activeAccent = AppTheme.resolved(from: selectedThemeRaw).accentColor(for: scheme)
        let t = HVTheme(scheme: scheme, accent: activeAccent)

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                Text("Filter")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if showArchived {
                    Button("Reset") {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                            showArchived = false
                        }
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(activeAccent)
                    .buttonStyle(.plain)
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 4)

            Rectangle()
                .fill(t.hairline)
                .frame(height: max(0.5, 1 / scale))
                .padding(.vertical, 2)

            HStack(spacing: 8) {
                PhosphorIcon(.archive, size: 13, strokeWidth: 1.8, fillOpacity: showArchived ? 0.32 : 0.18)
                    .foregroundStyle(showArchived ? activeAccent : .secondary)
                    .frame(width: 14, alignment: .center)
                Text("Show archived")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                Toggle("", isOn: $showArchived)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel("Show archived clients")
            }
            .padding(.horizontal, 4)
        }
        .padding(14)
        .frame(width: 260)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: showArchived)
    }
}

private struct WHClientListRow: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue

    let client: Client
    let savedEntryCount: Int
    @Binding var editingClientId: String?
    @Binding var lastPopoverDismissAt: Date
    let hasOtherOpenPopover: Bool

    @State private var isHovered = false

    private var isEditorPresented: Binding<Bool> {
        Binding(
            get: { editingClientId == client.id },
            set: { newValue in
                if newValue {
                    editingClientId = client.id
                } else if editingClientId == client.id {
                    editingClientId = nil
                    lastPopoverDismissAt = Date()
                }
            }
        )
    }

    private func handleRowClick() {
        if editingClientId != nil || hasOtherOpenPopover || Date().timeIntervalSince(lastPopoverDismissAt) < 0.25 {
            editingClientId = nil
            return
        }
        editingClientId = client.id
    }

    private var activeTheme: AppTheme {
        AppTheme.resolved(from: selectedThemeRaw)
    }

    var body: some View {
        let t = HVTheme(scheme: scheme)
        let formattedRate = vm.formatRate(client.defaultHourlyRate)

        VStack(spacing: 0) {
            Button {
                handleRowClick()
            } label: {
                ZStack(alignment: .leading) {
                    Color.clear
                        .overlay(
                            t.hover
                                .opacity(isHovered ? 1.0 : 0.0)
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
                        )

                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 3,
                        topTrailingRadius: 3,
                        style: .continuous
                    )
                    .fill(Color.clientAccentBarGradient(hex: client.colorHex))
                    .frame(width: 4)
                    .padding(.vertical, 2)

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text(client.name)
                                    .font(.system(size: 15.5, weight: .semibold))
                                    .foregroundStyle(client.isArchived ? .secondary : .primary)
                                if client.isArchived {
                                    HVAutoTag(text: "Archived")
                                        .transition(.opacity)
                                }
                            }

                            let roundingText = client.roundingMinutes > 0 ? "\(client.roundingMinutes)-min rounding" : "Exact billing"
                            HStack(spacing: 4) {
                                Text("\(savedEntryCount)")
                                    .monospacedDigit()
                                    .contentTransition(reduceMotion ? .identity : .numericText())
                                    .animation(reduceMotion ? nil : .snappy(duration: 0.20), value: savedEntryCount)
                                Text("\(savedEntryCount == 1 ? "log template" : "log templates") · \(roundingText)")
                            }
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Text(formattedRate)
                            .font(.system(size: 15, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .snappy(duration: 0.20), value: formattedRate)
                    }
                    .padding(.leading, 18)
                    .padding(.trailing, 18)
                    .padding(.vertical, 11)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(HVRowButtonStyle())
            .onHover { isHovered = $0 }
            .popover(isPresented: isEditorPresented, arrowEdge: .bottom) {
                ClientEditorPopover(existing: client, isPresented: isEditorPresented)
                    .environmentObject(vm)
                    .hvThemedPopoverBackground()
            }
            .contextMenu {
                Button {
                    editingClientId = client.id
                } label: {
                    Label {
                        Text("Edit…")
                    } icon: {
                        PhosphorIcon.menuImage(.pencilSimple)
                    }
                }

                if !client.isArchived {
                    Button {
                        vm.startQuickTimer(clientId: client.id)
                        vm.selectedTab = .timeLog
                    } label: {
                        Label {
                            Text("Start Timer")
                        } icon: {
                            PhosphorIcon.menuImage(.play, size: 12.5, filled: true)
                        }
                    }
                }

                Button {
                    var updated = client
                    updated.isArchived.toggle()
                    vm.saveClient(updated)
                } label: {
                    Label {
                        Text(client.isArchived ? "Unarchive" : "Archive")
                    } icon: {
                        PhosphorIcon.menuImage(.archive)
                    }
                }

                Divider()

                Button(role: .destructive) {
                    vm.softDeleteClient(client)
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
    }
}

// MARK: - Client & Saved Entry Editor Popovers

private struct ClientColorSwatchButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let name: String
    let hex: String
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isHovered = false
    @State private var isPopping = false

    private var swatchScale: CGFloat {
        guard !reduceMotion else { return 1.0 }
        if isPopping { return 1.12 }
        if isSelected { return 1.05 }
        if isHovered { return 1.06 }
        return 1.0
    }

    var body: some View {
        Button {
            onSelect()
            guard !reduceMotion else { return }
            withAnimation(.spring(response: 0.16, dampingFraction: 0.68)) {
                isPopping = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) {
                    isPopping = false
                }
            }
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(Color.primary, lineWidth: 1.75)
                    .frame(width: 21, height: 21)
                    .opacity(isSelected ? 1.0 : 0.0)
                    .scaleEffect(isSelected || reduceMotion ? 1.0 : 0.85)
                    .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.82), value: isSelected)

                Circle()
                    .fill(Color(hex: hex))
                    .frame(width: 16, height: 16)
            }
            .frame(width: 21, height: 21)
            .scaleEffect(swatchScale)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.76), value: isSelected)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(name)
    }
}

private struct ClientRoundingMenuControl: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var selection: Int

    @State private var isHovered = false

    private static let options: [(minutes: Int, label: String)] = [
        (0, "None"),
        (5, "5 min"),
        (15, "15 min"),
        (30, "30 min"),
        (60, "60 min")
    ]

    private var currentLabel: String {
        Self.options.first(where: { $0.minutes == selection })?.label ?? "\(selection) min"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let borderOpacity: Double = scheme == .dark
            ? (isHovered ? 0.24 : 0.14)
            : (isHovered ? 0.18 : 0.10)

        Menu {
            ForEach(Self.options, id: \.minutes) { option in
                Button {
                    selection = option.minutes
                } label: {
                    if selection == option.minutes {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Text(option.label)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(currentLabel)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                PhosphorIcon(.caretUpDown, size: 11, strokeWidth: 1.85)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .frame(width: 124, alignment: .leading)
            .background(
                shape.fill(hvPopoverFieldFill(scheme: scheme, isHovered: isHovered))
            )
            .overlay(
                shape.strokeBorder(Color.primary.opacity(borderOpacity), lineWidth: 0.5)
            )
            .contentShape(shape)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: isHovered)
    }
}

struct PopoverDeleteIconButton: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var helpText: String = "Delete"
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Button(action: action) {
            PhosphorIcon(.trash, size: 15, strokeWidth: 1.75, fillOpacity: isHovered ? 0.24 : 0.12)
                .foregroundStyle(isHovered ? Color.red : Color.secondary)
                .frame(width: 28, height: 26)
                .background(
                    shape.fill(
                        isHovered
                            ? Color.red.opacity(scheme == .dark ? 0.18 : 0.11)
                            : Color.clear
                    )
                )
                .overlay(
                    shape.strokeBorder(
                        isHovered
                            ? Color.red.opacity(scheme == .dark ? 0.30 : 0.20)
                            : Color.clear,
                        lineWidth: 0.5
                    )
                )
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
        .help(helpText)
        .accessibilityLabel(helpText)
    }
}

struct ClientEditorPopover: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue
    let existing: Client?
    @Binding var isPresented: Bool

    @AppStorage("hourhand.defaultRoundingMinutes") private var defaultRoundingMinutes: Int = 15

    @State private var name: String
    @State private var colorHex: String
    @State private var rateText: String
    @State private var roundingMinutes: Int
    @State private var isArchived: Bool

    @State private var isNameHovered = false
    @State private var isRateHovered = false
    @State private var isHexHovered = false
    @State private var hasAppeared = false
    @State private var didDelete = false
    @State private var didCancelNew = false
    @State private var didCreateNew = false
    @State private var debounceTask: Task<Void, Never>? = nil
    @FocusState private var isNameFocused: Bool
    @FocusState private var isRateFocused: Bool
    @FocusState private var isHexFocused: Bool

    init(existing: Client?, isPresented: Binding<Bool>) {
        self.existing = existing
        self._isPresented = isPresented
        if let existing {
            _name = State(initialValue: existing.name)
            _colorHex = State(initialValue: existing.colorHex)
            _rateText = State(initialValue: Self.formatRateForInput(existing.defaultHourlyRate))
            _roundingMinutes = State(initialValue: existing.roundingMinutes)
            _isArchived = State(initialValue: existing.isArchived)
        } else {
            _name = State(initialValue: "")
            _colorHex = State(initialValue: "#00B4D8")
            _rateText = State(initialValue: "150")
            _roundingMinutes = State(initialValue: 15)
            _isArchived = State(initialValue: false)
        }
    }

    private static func formatRateForInput(_ rate: Double) -> String {
        if rate.truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "%.0f", rate)
        }
        return String(format: "%.2f", rate)
    }

    private var parsedRate: Double? {
        AppCurrency.parseRate(rateText)
    }

    private var normalizedHex: String? {
        let trimmed = colorHex.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard raw.count == 3 || raw.count == 6 else { return nil }
        let hexChars = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        guard raw.unicodeScalars.allSatisfy({ hexChars.contains($0) }) else { return nil }
        return "#\(raw.uppercased())"
    }

    var body: some View {
        let activeAccent = AppTheme.resolved(from: selectedThemeRaw).accentColor(for: scheme)
        let t = HVTheme(scheme: scheme, accent: activeAccent)

        VStack(alignment: .leading, spacing: 12) {
            // Top plain-text Client Name field matching EntryEditorPopover's Description field
            TextField("Client Name", text: $name, prompt: Text("Client Name"))
                .textFieldStyle(.plain)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.primary)
                .focused($isNameFocused)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hvPopoverFieldFill(scheme: scheme, isFocused: isNameFocused, isHovered: isNameHovered))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(isNameFocused ? activeAccent.opacity(0.85) : t.border, lineWidth: isNameFocused ? 1.5 : 1)
                )
                .padding(.horizontal, -2)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isNameHovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isNameFocused)
                .onHover { isNameHovered = $0 }
                .onSubmit {
                    handleSubmit()
                }

            Rectangle()
                .fill(t.hairline)
                .frame(height: 1 / scale)

            // Clean 2-column Grid with right-aligned secondary labels
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Hourly rate:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)

                    HStack(spacing: 5) {
                        HStack(spacing: 4) {
                            Text(vm.currencySymbol)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.secondary)
                            TextField("150", text: $rateText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 14.5, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(parsedRate == nil ? .red : .primary)
                                .focused($isRateFocused)
                                .onSubmit {
                                    handleSubmit()
                                }
                        }
                        .frame(width: 100, alignment: .leading)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(hvPopoverFieldFill(scheme: scheme, isFocused: isRateFocused, isHovered: isRateHovered))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(
                                    parsedRate == nil
                                        ? Color.red.opacity(0.75)
                                        : (isRateFocused ? activeAccent.opacity(0.85) : t.border),
                                    lineWidth: isRateFocused ? 1.5 : 1
                                )
                        )
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isRateFocused)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isRateHovered)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: parsedRate == nil)
                        .onHover { isRateHovered = $0 }

                        Text("/hr")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .gridColumnAlignment(.leading)
                }

                GridRow {
                    Text("Rounding:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)

                    ClientRoundingMenuControl(selection: $roundingMinutes)
                }

                GridRow(alignment: .top) {
                    Text("Color:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 3.5) {
                            ForEach(ClientColorPalette.presets, id: \.hex) { swatch in
                                let isSelected = colorHex.lowercased() == swatch.hex.lowercased()
                                ClientColorSwatchButton(
                                    name: swatch.name,
                                    hex: swatch.hex,
                                    isSelected: isSelected
                                ) {
                                    colorHex = swatch.hex
                                    if existing != nil {
                                        flushExistingEdits()
                                    }
                                }
                            }
                        }

                        HStack(spacing: 7) {
                            Circle()
                                .fill(Color(hex: normalizedHex ?? "#007AFF"))
                                .frame(width: 12, height: 12)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5)
                                )
                                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: normalizedHex)

                            TextField("#00B4D8", text: $colorHex)
                                .textFieldStyle(.plain)
                                .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(normalizedHex == nil ? .red : .primary)
                                .focused($isHexFocused)
                                .onSubmit {
                                    handleSubmit()
                                }
                        }
                        .frame(width: 112, alignment: .leading)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(hvPopoverFieldFill(scheme: scheme, isFocused: isHexFocused, isHovered: isHexHovered))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(
                                    normalizedHex == nil
                                        ? Color.red.opacity(0.75)
                                        : (isHexFocused ? activeAccent.opacity(0.85) : t.border),
                                    lineWidth: isHexFocused ? 1.5 : 1
                                )
                        )
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHexFocused)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHexHovered)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: normalizedHex == nil)
                        .onHover { isHexHovered = $0 }
                    }
                }

                if let existing {
                    GridRow(alignment: .center) {
                        Text("Archived:")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 8) {
                            Toggle("", isOn: $isArchived)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .accessibilityLabel("Archived")
                            Spacer()
                            PopoverDeleteIconButton {
                                deleteExisting(existing)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

            Group {
                if parsedRate == nil {
                    Text("Enter a valid non-negative hourly rate.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.red)
                        .transition(.opacity)
                } else if normalizedHex == nil {
                    Text("Enter a valid 3- or 6-digit hex color (e.g. #00B4D8).")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.red)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: parsedRate == nil || normalizedHex == nil)
        }
        .padding(16)
        .frame(width: 336)
        .onExitCommand { handleEscape() }
        .onKeyPress(.escape) {
            handleEscape()
            return .handled
        }
        .onChange(of: name) { _, _ in
            scheduleDebouncedSave()
        }
        .onChange(of: rateText) { _, _ in
            scheduleDebouncedSave()
        }
        .onChange(of: colorHex) { _, _ in
            scheduleDebouncedSave()
        }
        .onChange(of: roundingMinutes) { _, _ in
            if existing != nil && hasAppeared {
                flushExistingEdits()
            }
        }
        .onChange(of: isArchived) { _, _ in
            if existing != nil && hasAppeared {
                flushExistingEdits()
            }
        }
        .onAppear {
            debounceTask?.cancel()
            debounceTask = nil
            hasAppeared = false
            didDelete = false
            didCancelNew = false
            didCreateNew = false
            if let existing {
                name = existing.name
                colorHex = existing.colorHex
                rateText = Self.formatRateForInput(existing.defaultHourlyRate)
                roundingMinutes = existing.roundingMinutes
                isArchived = existing.isArchived
            } else {
                name = ""
                colorHex = "#00B4D8"
                rateText = "150"
                roundingMinutes = defaultRoundingMinutes
                isArchived = false
                DispatchQueue.main.async {
                    isNameFocused = true
                }
            }
            hasAppeared = true
        }
        .onDisappear {
            debounceTask?.cancel()
            debounceTask = nil
            guard !didDelete else { return }
            if existing != nil {
                flushExistingEdits()
            } else if !didCancelNew && !didCreateNew {
                createNewIfValid()
            }
        }
    }

    private func scheduleDebouncedSave() {
        guard existing != nil, hasAppeared, !didDelete else { return }
        debounceTask?.cancel()
        debounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            flushExistingEdits()
        }
    }

    private func flushExistingEdits() {
        debounceTask?.cancel()
        debounceTask = nil
        guard let existing, !didDelete else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, let rate = parsedRate, let validHex = normalizedHex else { return }
        let current = vm.client(for: existing.id) ?? existing
        guard current.name != trimmedName
            || current.colorHex != validHex
            || current.defaultHourlyRate != rate
            || current.roundingMinutes != roundingMinutes
            || current.isArchived != isArchived else {
            return
        }
        var updated = current
        updated.name = trimmedName
        updated.colorHex = validHex
        updated.defaultHourlyRate = rate
        updated.roundingMinutes = roundingMinutes
        updated.isArchived = isArchived
        vm.saveClient(updated)
    }

    private func createNewIfValid() {
        guard existing == nil, !didCreateNew, !didCancelNew, !didDelete else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, let rate = parsedRate, let validHex = normalizedHex else { return }
        didCreateNew = true
        var client = Client(name: trimmedName)
        client.colorHex = validHex
        client.defaultHourlyRate = rate
        client.roundingMinutes = roundingMinutes
        client.isArchived = isArchived
        vm.saveClient(client)
    }

    private func handleSubmit() {
        if existing != nil {
            flushExistingEdits()
            isPresented = false
        } else {
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedName.isEmpty {
                isPresented = false
            } else if parsedRate != nil && normalizedHex != nil {
                createNewIfValid()
                isPresented = false
            }
        }
    }

    private func handleEscape() {
        if existing != nil {
            flushExistingEdits()
        } else {
            didCancelNew = true
        }
        isPresented = false
    }

    private func deleteExisting(_ client: Client) {
        debounceTask?.cancel()
        debounceTask = nil
        didDelete = true
        vm.softDeleteClient(client)
        isPresented = false
    }
}

struct SavedEntryEditorPopover: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue

    let initialClientId: String
    let existing: TaskItem?
    @Binding var isPresented: Bool

    @State private var clientId: String
    @State private var name: String
    @State private var rateOverrideText: String
    @State private var isArchived: Bool
    @State private var isNameHovered = false
    @State private var isRateHovered = false
    @State private var hasAppeared = false
    @State private var didDelete = false
    @State private var didCancelNew = false
    @State private var didCreateNew = false
    @State private var debounceTask: Task<Void, Never>? = nil
    @FocusState private var isNameFocused: Bool
    @FocusState private var isRateFocused: Bool

    init(initialClientId: String, existing: TaskItem?, isPresented: Binding<Bool>) {
        self.initialClientId = initialClientId
        self.existing = existing
        self._isPresented = isPresented
        if let existing {
            _clientId = State(initialValue: existing.clientId)
            _name = State(initialValue: existing.name)
            _rateOverrideText = State(initialValue: existing.hourlyRateOverride.map(Self.formatRateForInput) ?? "")
            _isArchived = State(initialValue: existing.isArchived)
        } else {
            _clientId = State(initialValue: initialClientId)
            _name = State(initialValue: "")
            _rateOverrideText = State(initialValue: "")
            _isArchived = State(initialValue: false)
        }
    }

    private static func formatRateForInput(_ rate: Double) -> String {
        if rate.truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "%.0f", rate)
        }
        return String(format: "%.2f", rate)
    }

    private var availableClients: [Client] {
        vm.clients.filter { !$0.isArchived || $0.id == existing?.clientId }
    }

    private var isRateInvalid: Bool {
        let trimmed = rateOverrideText.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && AppCurrency.parseRate(trimmed) == nil
    }

    private var inheritedRatePlaceholder: String {
        if let client = vm.client(for: clientId) {
            return Self.formatRateForInput(client.defaultHourlyRate)
        }
        return "Inherit"
    }

    var body: some View {
        let activeAccent = AppTheme.resolved(from: selectedThemeRaw).accentColor(for: scheme)
        let t = HVTheme(scheme: scheme, accent: activeAccent)

        VStack(alignment: .leading, spacing: 12) {
            // Top plain-text Saved Entry Name field matching ClientEditorPopover & EntryEditorPopover
            TextField("Log Template Name", text: $name, prompt: Text("Log Template Name"))
                .textFieldStyle(.plain)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.primary)
                .focused($isNameFocused)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hvPopoverFieldFill(scheme: scheme, isFocused: isNameFocused, isHovered: isNameHovered))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(isNameFocused ? activeAccent.opacity(0.85) : t.border, lineWidth: isNameFocused ? 1.5 : 1)
                )
                .padding(.horizontal, -2)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isNameHovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isNameFocused)
                .onHover { isNameHovered = $0 }
                .onSubmit {
                    handleSubmit()
                }

            Rectangle()
                .fill(t.hairline)
                .frame(height: 1 / scale)

            // Clean 2-column Grid with right-aligned secondary labels
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Client:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)

                    ClientPickerControl(
                        clients: availableClients,
                        selection: $clientId,
                        currencyCode: vm.currencyCode,
                        placeholder: "Client"
                    )
                    .padding(.leading, -9)
                    .gridColumnAlignment(.leading)
                }

                GridRow {
                    Text("Rate override:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 5) {
                        HStack(spacing: 4) {
                            Text(vm.currencySymbol)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.secondary)
                            TextField(inheritedRatePlaceholder, text: $rateOverrideText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 14.5, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(isRateInvalid ? .red : .primary)
                                .focused($isRateFocused)
                                .onSubmit {
                                    handleSubmit()
                                }
                        }
                        .frame(width: 100, alignment: .leading)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(hvPopoverFieldFill(scheme: scheme, isFocused: isRateFocused, isHovered: isRateHovered))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(
                                    isRateInvalid
                                        ? Color.red.opacity(0.75)
                                        : (isRateFocused ? activeAccent.opacity(0.85) : t.border),
                                    lineWidth: isRateFocused ? 1.5 : 1
                                )
                        )
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isRateFocused)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isRateHovered)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isRateInvalid)
                        .onHover { isRateHovered = $0 }

                        Text("/hr")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                }

                if let existing {
                    GridRow(alignment: .center) {
                        Text("Archived:")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 8) {
                            Toggle("", isOn: $isArchived)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .accessibilityLabel("Archived")
                            Spacer()
                            PopoverDeleteIconButton {
                                deleteExisting(existing)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

            if isRateInvalid {
                Text("Enter a valid non-negative hourly rate.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.red)
                    .transition(.opacity)
            }
        }
        .padding(16)
        .frame(width: 336)
        .onExitCommand { handleEscape() }
        .onKeyPress(.escape) {
            handleEscape()
            return .handled
        }
        .onChange(of: name) { _, _ in
            scheduleDebouncedSave()
        }
        .onChange(of: rateOverrideText) { _, _ in
            scheduleDebouncedSave()
        }
        .onChange(of: clientId) { _, _ in
            if existing != nil && hasAppeared {
                flushExistingEdits()
            }
        }
        .onChange(of: isArchived) { _, _ in
            if existing != nil && hasAppeared {
                flushExistingEdits()
            }
        }
        .onAppear {
            debounceTask?.cancel()
            debounceTask = nil
            hasAppeared = false
            didDelete = false
            didCancelNew = false
            didCreateNew = false
            if let existing {
                clientId = existing.clientId
                name = existing.name
                rateOverrideText = existing.hourlyRateOverride.map(Self.formatRateForInput) ?? ""
                isArchived = existing.isArchived
            } else {
                clientId = initialClientId.isEmpty ? (vm.activeClients.first?.id ?? "") : initialClientId
                name = ""
                rateOverrideText = ""
                isArchived = false
                DispatchQueue.main.async {
                    isNameFocused = true
                }
            }
            hasAppeared = true
        }
        .onDisappear {
            debounceTask?.cancel()
            debounceTask = nil
            guard !didDelete else { return }
            if existing != nil {
                flushExistingEdits()
            } else if !didCancelNew && !didCreateNew {
                createNewIfValid()
            }
        }
    }

    private func scheduleDebouncedSave() {
        guard existing != nil, hasAppeared, !didDelete else { return }
        debounceTask?.cancel()
        debounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            flushExistingEdits()
        }
    }

    private func flushExistingEdits() {
        debounceTask?.cancel()
        debounceTask = nil
        guard let existing, !didDelete else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRate = rateOverrideText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientId.isEmpty, !trimmedName.isEmpty else { return }
        let parsedOverride: Double?
        if trimmedRate.isEmpty {
            parsedOverride = nil
        } else {
            guard let rate = AppCurrency.parseRate(trimmedRate) else { return }
            parsedOverride = rate
        }
        let current = vm.task(for: existing.id) ?? existing
        guard current.clientId != clientId
            || current.name != trimmedName
            || current.hourlyRateOverride != parsedOverride
            || current.isArchived != isArchived else {
            return
        }
        var updated = current
        updated.clientId = clientId
        updated.name = trimmedName
        updated.hourlyRateOverride = parsedOverride
        updated.isArchived = isArchived
        vm.saveTask(updated)
    }

    private func createNewIfValid() {
        guard existing == nil, !didCreateNew, !didCancelNew, !didDelete else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRate = rateOverrideText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientId.isEmpty, !trimmedName.isEmpty else { return }
        let parsedOverride: Double?
        if trimmedRate.isEmpty {
            parsedOverride = nil
        } else {
            guard let rate = AppCurrency.parseRate(trimmedRate) else { return }
            parsedOverride = rate
        }
        didCreateNew = true
        var task = TaskItem(clientId: clientId, name: trimmedName)
        task.hourlyRateOverride = parsedOverride
        task.isArchived = isArchived
        vm.saveTask(task)
    }

    private func handleSubmit() {
        if existing != nil {
            flushExistingEdits()
            isPresented = false
        } else {
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedName.isEmpty {
                isPresented = false
            } else if !clientId.isEmpty && !isRateInvalid {
                createNewIfValid()
                isPresented = false
            }
        }
    }

    private func handleEscape() {
        if existing != nil {
            flushExistingEdits()
        } else {
            didCancelNew = true
        }
        isPresented = false
    }

    private func deleteExisting(_ task: TaskItem) {
        debounceTask?.cancel()
        debounceTask = nil
        didDelete = true
        vm.softDeleteTask(task)
        isPresented = false
    }
}
