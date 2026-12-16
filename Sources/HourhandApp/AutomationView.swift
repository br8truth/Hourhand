import SwiftUI
import HourhandCore

struct AutomationView: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isWindowFullScreen) private var isWindowFullScreen
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue

    @State private var showAddRule = false
    @State private var showEmptyAddRule = false
    @State private var editingRuleId: String? = nil
    @State private var lastPopoverDismissAt: Date = .distantPast

    private var isPopoverDismissGuarded: Bool {
        editingRuleId != nil
            || showAddRule
            || showEmptyAddRule
            || Date().timeIntervalSince(lastPopoverDismissAt) < 0.25
    }

    var body: some View {
        let activeAccent = AppTheme.resolved(from: selectedThemeRaw).accentColor(for: scheme)
        let t = HVTheme(scheme: scheme, accent: activeAccent)
        let healthy = vm.watcherStatus?.isHealthy ?? false

        Form {
            Section("Orca Watcher") {
                HStack(spacing: 12) {
                    Circle()
                        .fill(healthy ? t.green : t.amber)
                        .frame(width: 8.5, height: 8.5)
                        .frame(width: 18, alignment: .center)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(healthy ? "Active" : "Standby")
                            .font(.system(size: 14.5, weight: .medium))
                        if let status = vm.watcherStatus {
                            let count = status.activeWorktrees.count
                            Text("Watching Orca activity · \(count) active \(count == 1 ? "worktree" : "worktrees")")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Background watcher polls Orca every 15 seconds.")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .padding(.vertical, 2)

                HStack(spacing: 12) {
                    PhosphorIcon(.shieldCheck, size: 16, strokeWidth: 1.8)
                        .foregroundStyle(activeAccent)
                        .frame(width: 18, alignment: .center)
                    Text("Automation never stops, pauses, or overrides a manual timer.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }

            Section("Rules") {
                if vm.rules.isEmpty {
                    HStack {
                        Text("No automation rules configured.")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Add Rule…") {
                            if !showEmptyAddRule && isPopoverDismissGuarded { return }
                            showEmptyAddRule = true
                        }
                        .disabled(vm.activeClients.isEmpty)
                        .popover(isPresented: $showEmptyAddRule, arrowEdge: .bottom) {
                            RuleEditorPopover(existing: nil, isPresented: $showEmptyAddRule)
                                .environmentObject(vm)
                                .hvThemedPopoverBackground()
                        }
                    }
                } else {
                    ForEach(vm.rules) { rule in
                        WHAutomationRuleRow(
                            rule: rule,
                            editingRuleId: $editingRuleId,
                            lastPopoverDismissAt: $lastPopoverDismissAt,
                            hasOtherOpenPopover: showAddRule || showEmptyAddRule
                        )
                    }
                }
            }

            if let events = vm.watcherStatus?.recentEvents, !events.isEmpty {
                Section("Recent Activity") {
                    ForEach(events.prefix(10)) { ev in
                        HStack(spacing: 12) {
                            PhosphorIcon(
                                ev.action == "started" ? .play : (ev.action == "stopped" ? .stop : .lightning),
                                size: 14,
                                strokeWidth: 1.8,
                                filled: ev.action == "started" || ev.action == "stopped"
                            )
                            .foregroundStyle(ev.action == "started" ? activeAccent : .secondary)
                            .frame(width: 18, alignment: .center)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(ev.botName) — \(ev.detail)")
                                    .font(.system(size: 14, weight: .medium))
                                Text(ev.ruleName)
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(ev.timestamp, style: .relative)
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .tint(activeAccent)
        .safeAreaPadding(.vertical, isWindowFullScreen ? 20 : 0)
        .frame(maxWidth: 680)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: showAddRule) { wasOpen, isOpen in
            if wasOpen && !isOpen { lastPopoverDismissAt = Date() }
        }
        .onChange(of: showEmptyAddRule) { wasOpen, isOpen in
            if wasOpen && !isOpen { lastPopoverDismissAt = Date() }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    if !showAddRule && isPopoverDismissGuarded { return }
                    showAddRule.toggle()
                } label: {
                    HVToolbarIconLabel(icon: .plus, isDisabled: vm.activeClients.isEmpty)
                }
                .disabled(vm.activeClients.isEmpty)
                .help("Add Automation Rule")
                .popover(isPresented: $showAddRule, arrowEdge: .bottom) {
                    RuleEditorPopover(existing: nil, isPresented: $showAddRule)
                        .environmentObject(vm)
                        .hvThemedPopoverBackground()
                }
            }
        }
    }
}

private struct WHAutomationRuleRow: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue

    let rule: AutomationRule
    @Binding var editingRuleId: String?
    @Binding var lastPopoverDismissAt: Date
    let hasOtherOpenPopover: Bool

    private var isEditorPresented: Binding<Bool> {
        Binding(
            get: { editingRuleId == rule.id },
            set: { newValue in
                if newValue {
                    editingRuleId = rule.id
                } else if editingRuleId == rule.id {
                    editingRuleId = nil
                    lastPopoverDismissAt = Date()
                }
            }
        )
    }

    private var isActionGuarded: Bool {
        editingRuleId != nil || hasOtherOpenPopover || Date().timeIntervalSince(lastPopoverDismissAt) < 0.25
    }

    private func handleRowClick() {
        if isActionGuarded {
            editingRuleId = nil
            return
        }
        editingRuleId = rule.id
    }

    var body: some View {
        let activeAccent = AppTheme.resolved(from: selectedThemeRaw).accentColor(for: scheme)
        let client = vm.client(for: rule.clientId)
        let task = vm.task(for: rule.taskId)
        let rawTaskName = task?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let effectiveRate = task?.hourlyRateOverride ?? client?.defaultHourlyRate ?? 0
        let graceLabel: String = {
            let s = max(0, rule.idleGraceSeconds)
            if s < 60 { return "\(s)s" }
            if s % 60 == 0 { return "\(s / 60)m" }
            return "\(s / 60)m \(s % 60)s"
        }()
        let clientSummary = "\(client?.name ?? "Client") (\(vm.formatRate(effectiveRate))) · \(graceLabel) idle grace"
        let subtitle = rawTaskName.isEmpty ? clientSummary : "\(rawTaskName) · \(clientSummary)"

        HStack(spacing: 12) {
            Button {
                handleRowClick()
            } label: {
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color.clientAccentBarGradient(hex: client?.colorHex ?? "#00B4D8"))
                        .frame(width: 4, height: 34)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(rule.name)
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .layoutPriority(1)
                            Text("Bot: \(rule.botPattern)")
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        Text(subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button("Edit") {
                handleRowClick()
            }
            .buttonStyle(.borderless)
            .foregroundStyle(activeAccent)

            Toggle("", isOn: Binding(
                get: { rule.isEnabled },
                set: { enabled in
                    guard !isActionGuarded else { return }
                    var updated = rule
                    updated.isEnabled = enabled
                    vm.saveRule(updated)
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityLabel("Enable \(rule.name)")
        }
        .padding(.vertical, 3)
        .popover(isPresented: isEditorPresented, arrowEdge: .bottom) {
            RuleEditorPopover(existing: rule, isPresented: isEditorPresented)
                .environmentObject(vm)
                .hvThemedPopoverBackground()
        }
        .contextMenu {
            Button {
                editingRuleId = rule.id
            } label: {
                Label {
                    Text("Edit…")
                } icon: {
                    PhosphorIcon.menuImage(.pencilSimple)
                }
            }

            Button {
                var updated = rule
                updated.isEnabled.toggle()
                vm.saveRule(updated)
            } label: {
                Label {
                    Text(rule.isEnabled ? "Disable Rule" : "Enable Rule")
                } icon: {
                    PhosphorIcon.menuImage(.lightning)
                }
            }

            Divider()

            Button(role: .destructive) {
                vm.softDeleteRule(rule)
            } label: {
                Label {
                    Text("Delete")
                } icon: {
                    PhosphorIcon.menuImage(.trash)
                }
            }
        }
    }
}

// MARK: - Rule Editor Popover Controls

private struct RuleTaskMenuControl: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tasks: [TaskItem]
    @Binding var selection: String

    @State private var isHovered = false

    private var currentLabel: String {
        guard let task = tasks.first(where: { $0.id == selection }) else {
            return "Select task"
        }
        let trimmed = task.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "Untitled" : trimmed
        return task.isArchived ? "\(base) (Archived)" : base
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let borderOpacity: Double = scheme == .dark
            ? (isHovered ? 0.24 : 0.14)
            : (isHovered ? 0.18 : 0.10)

        Menu {
            ForEach(tasks) { task in
                let trimmed = task.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let base = trimmed.isEmpty ? "Untitled" : trimmed
                let label = task.isArchived ? "\(base) (Archived)" : base
                Button {
                    selection = task.id
                } label: {
                    if selection == task.id {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(currentLabel)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                PhosphorIcon(.caretUpDown, size: 11, strokeWidth: 1.85)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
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

private struct RuleRoundingMenuControl: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var selection: Int

    @State private var isHovered = false

    private static let options: [(minutes: Int, label: String)] = [
        (0, "Exact (0 min)"),
        (5, "5 min"),
        (15, "15 min")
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
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                PhosphorIcon(.caretUpDown, size: 11, strokeWidth: 1.85)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .frame(width: 142, alignment: .leading)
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

// MARK: - Rule Editor Popover

struct RuleEditorPopover: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue
    @AppStorage("hourhand.defaultRoundingMinutes") private var defaultRoundingMinutes: Int = 15

    let existing: AutomationRule?
    @Binding var isPresented: Bool

    @State private var name: String
    @State private var botPattern: String
    @State private var worktreePattern: String
    @State private var includeSpawnedWorkers: Bool
    @State private var clientId: String
    @State private var taskId: String
    @State private var idleGraceSeconds: Int
    @State private var roundingMinutes: Int
    @State private var isEnabled: Bool

    @State private var isNameHovered = false
    @State private var isBotHovered = false
    @State private var isWorktreeHovered = false
    @State private var hasAppeared = false
    @State private var didDelete = false
    @State private var didCancelNew = false
    @State private var didCreateNew = false
    @State private var debounceTask: Task<Void, Never>? = nil
    @FocusState private var isNameFocused: Bool
    @FocusState private var isBotFocused: Bool
    @FocusState private var isWorktreeFocused: Bool

    init(existing: AutomationRule?, isPresented: Binding<Bool>) {
        self.existing = existing
        self._isPresented = isPresented
        if let existing {
            _name = State(initialValue: existing.name)
            _botPattern = State(initialValue: existing.botPattern)
            _worktreePattern = State(initialValue: existing.worktreePattern)
            _includeSpawnedWorkers = State(initialValue: existing.includeSpawnedWorkers)
            _clientId = State(initialValue: existing.clientId)
            _taskId = State(initialValue: existing.taskId)
            _idleGraceSeconds = State(initialValue: max(15, existing.idleGraceSeconds))
            _roundingMinutes = State(initialValue: existing.roundingMinutes)
            _isEnabled = State(initialValue: existing.isEnabled)
        } else {
            _name = State(initialValue: "")
            _botPattern = State(initialValue: "")
            _worktreePattern = State(initialValue: "")
            _includeSpawnedWorkers = State(initialValue: true)
            _clientId = State(initialValue: "")
            _taskId = State(initialValue: "")
            _idleGraceSeconds = State(initialValue: 45)
            _roundingMinutes = State(initialValue: 15)
            _isEnabled = State(initialValue: true)
        }
    }

    private var availableClients: [Client] {
        vm.clients.filter { !$0.isArchived || $0.id == existing?.clientId }
    }

    private func visibleTasks(for targetClientId: String) -> [TaskItem] {
        vm.tasks.filter { task in
            task.clientId == targetClientId
                && (!task.isArchived || task.id == existing?.taskId)
                && (!task.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || task.id == existing?.taskId)
        }
    }

    private var availableTasks: [TaskItem] {
        visibleTasks(for: clientId)
    }

    var body: some View {
        let activeAccent = AppTheme.resolved(from: selectedThemeRaw).accentColor(for: scheme)
        let t = HVTheme(scheme: scheme, accent: activeAccent)

        VStack(alignment: .leading, spacing: 12) {
            // Top plain-text Rule Name field matching ClientEditorPopover & EntryEditorPopover
            TextField("Rule Name", text: $name, prompt: Text("Rule Name (e.g. Auto · MyBot)"))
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
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 9) {
                GridRow {
                    Text("Bot pattern:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)

                    TextField("e.g. MyBot", text: $botPattern)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.primary)
                        .focused($isBotFocused)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(hvPopoverFieldFill(scheme: scheme, isFocused: isBotFocused, isHovered: isBotHovered))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(isBotFocused ? activeAccent.opacity(0.85) : t.border, lineWidth: isBotFocused ? 1.5 : 1)
                        )
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isBotFocused)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isBotHovered)
                        .onHover { isBotHovered = $0 }
                        .onSubmit {
                            handleSubmit()
                        }
                        .gridColumnAlignment(.leading)
                }

                GridRow {
                    Text("Worktree:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)

                    TextField("Optional substring", text: $worktreePattern)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .foregroundStyle(.primary)
                        .focused($isWorktreeFocused)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(hvPopoverFieldFill(scheme: scheme, isFocused: isWorktreeFocused, isHovered: isWorktreeHovered))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(isWorktreeFocused ? activeAccent.opacity(0.85) : t.border, lineWidth: isWorktreeFocused ? 1.5 : 1)
                        )
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isWorktreeFocused)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isWorktreeHovered)
                        .onHover { isWorktreeHovered = $0 }
                        .onSubmit {
                            handleSubmit()
                        }
                }

                GridRow {
                    Text("Client:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)

                    ClientPickerControl(
                        clients: availableClients,
                        selection: $clientId,
                        currencyCode: vm.currencyCode,
                        placeholder: "Client"
                    )
                    .padding(.leading, -9)
                    .onChange(of: clientId) { _, newId in
                        let available = visibleTasks(for: newId)
                        if !available.contains(where: { $0.id == taskId }) {
                            taskId = available.first?.id ?? ""
                        }
                        if existing != nil && hasAppeared {
                            flushExistingEdits()
                        }
                    }
                }

                GridRow {
                    Text("Task:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)

                    if availableTasks.isEmpty {
                        Text("Create a task first")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                    } else {
                        RuleTaskMenuControl(tasks: availableTasks, selection: $taskId)
                    }
                }

                GridRow(alignment: .center) {
                    Text("Idle grace:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 6) {
                        Button {
                            if idleGraceSeconds > 60 {
                                idleGraceSeconds = max(60, idleGraceSeconds - 60)
                            } else if idleGraceSeconds > 15 {
                                idleGraceSeconds = max(15, idleGraceSeconds - 15)
                            }
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 24, height: 24)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(hvPopoverFieldFill(scheme: scheme))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(t.border, lineWidth: 0.5)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(idleGraceSeconds <= 15)
                        .opacity(idleGraceSeconds <= 15 ? 0.45 : 1.0)
                        .accessibilityLabel("Decrease idle grace")

                        Text(idleGraceSeconds < 60 ? "\(idleGraceSeconds) sec" : (idleGraceSeconds % 60 == 0 ? "\(idleGraceSeconds / 60) min" : "\(idleGraceSeconds / 60)m \(idleGraceSeconds % 60)s"))
                            .font(.system(size: 14, weight: .medium))
                            .monospacedDigit()
                            .frame(minWidth: 56, alignment: .center)

                        Button {
                            if idleGraceSeconds < 60 {
                                idleGraceSeconds = min(60, idleGraceSeconds + 15)
                            } else if idleGraceSeconds < 1800 {
                                idleGraceSeconds = min(1800, idleGraceSeconds + 60)
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 24, height: 24)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(hvPopoverFieldFill(scheme: scheme))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(t.border, lineWidth: 0.5)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(idleGraceSeconds >= 1800)
                        .opacity(idleGraceSeconds >= 1800 ? 0.45 : 1.0)
                        .accessibilityLabel("Increase idle grace")
                    }
                }

                GridRow {
                    Text("Rounding:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)

                    RuleRoundingMenuControl(selection: $roundingMinutes)
                }

                GridRow(alignment: .center) {
                    Text("Workers:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        Toggle("", isOn: $includeSpawnedWorkers)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .accessibilityLabel("Include spawned workers")
                        Text("Include spawned")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                    }
                }

                GridRow(alignment: .center) {
                    Text("Enabled:")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        Toggle("", isOn: $isEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .accessibilityLabel("Rule enabled")
                        if let existing {
                            Spacer()
                            PopoverDeleteIconButton {
                                deleteExisting(existing)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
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
        .onChange(of: botPattern) { _, _ in
            scheduleDebouncedSave()
        }
        .onChange(of: worktreePattern) { _, _ in
            scheduleDebouncedSave()
        }
        .onChange(of: taskId) { _, _ in
            if existing != nil && hasAppeared {
                flushExistingEdits()
            }
        }
        .onChange(of: idleGraceSeconds) { _, _ in
            if existing != nil && hasAppeared {
                flushExistingEdits()
            }
        }
        .onChange(of: roundingMinutes) { _, _ in
            if existing != nil && hasAppeared {
                flushExistingEdits()
            }
        }
        .onChange(of: includeSpawnedWorkers) { _, _ in
            if existing != nil && hasAppeared {
                flushExistingEdits()
            }
        }
        .onChange(of: isEnabled) { _, _ in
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
                botPattern = existing.botPattern
                worktreePattern = existing.worktreePattern
                includeSpawnedWorkers = existing.includeSpawnedWorkers
                clientId = existing.clientId
                taskId = existing.taskId
                idleGraceSeconds = max(15, existing.idleGraceSeconds)
                roundingMinutes = existing.roundingMinutes
                isEnabled = existing.isEnabled
            } else {
                name = ""
                botPattern = ""
                worktreePattern = ""
                includeSpawnedWorkers = true
                clientId = vm.activeClients.first?.id ?? ""
                taskId = visibleTasks(for: clientId).first?.id ?? ""
                idleGraceSeconds = 45
                roundingMinutes = vm.client(for: clientId)?.roundingMinutes ?? defaultRoundingMinutes
                isEnabled = true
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
        let trimmedBot = botPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBot.isEmpty, !clientId.isEmpty, !taskId.isEmpty else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? "Auto · \(trimmedBot)" : trimmedName
        let trimmedWorktree = worktreePattern.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = vm.rules.first(where: { $0.id == existing.id }) ?? existing
        guard current.name != resolvedName
            || current.botPattern != trimmedBot
            || current.worktreePattern != trimmedWorktree
            || current.includeSpawnedWorkers != includeSpawnedWorkers
            || current.clientId != clientId
            || current.taskId != taskId
            || current.idleGraceSeconds != idleGraceSeconds
            || current.roundingMinutes != roundingMinutes
            || current.isEnabled != isEnabled else {
            return
        }
        var updated = current
        updated.name = resolvedName
        updated.botPattern = trimmedBot
        updated.worktreePattern = trimmedWorktree
        updated.includeSpawnedWorkers = includeSpawnedWorkers
        updated.clientId = clientId
        updated.taskId = taskId
        updated.idleGraceSeconds = idleGraceSeconds
        updated.roundingMinutes = roundingMinutes
        updated.isEnabled = isEnabled
        vm.saveRule(updated)
    }

    private func createNewIfValid() {
        guard existing == nil, !didCreateNew, !didCancelNew, !didDelete else { return }
        let trimmedBot = botPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBot.isEmpty, !clientId.isEmpty, !taskId.isEmpty else { return }
        didCreateNew = true
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? "Auto · \(trimmedBot)" : trimmedName
        var rule = AutomationRule(
            name: resolvedName,
            botPattern: trimmedBot,
            clientId: clientId,
            taskId: taskId
        )
        rule.worktreePattern = worktreePattern.trimmingCharacters(in: .whitespacesAndNewlines)
        rule.includeSpawnedWorkers = includeSpawnedWorkers
        rule.idleGraceSeconds = idleGraceSeconds
        rule.roundingMinutes = roundingMinutes
        rule.isEnabled = isEnabled
        vm.saveRule(rule)
    }

    private func handleSubmit() {
        if existing != nil {
            flushExistingEdits()
            isPresented = false
        } else {
            let trimmedBot = botPattern.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedBot.isEmpty && trimmedName.isEmpty {
                isPresented = false
            } else if !trimmedBot.isEmpty && !clientId.isEmpty && !taskId.isEmpty {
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

    private func deleteExisting(_ rule: AutomationRule) {
        debounceTask?.cancel()
        debounceTask = nil
        didDelete = true
        vm.softDeleteRule(rule)
        isPresented = false
    }
}
