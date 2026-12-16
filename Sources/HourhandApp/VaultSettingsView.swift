import SwiftUI
import AppKit
import ServiceManagement
import HourhandCore

struct VaultSettingsView: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isWindowFullScreen) private var isWindowFullScreen

    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue
    @AppStorage(ThemeStorageKeys.animateBackground) private var animateBackground: Bool = true
    @AppStorage(ThemeStorageKeys.appearanceMode) private var appearanceModeRaw: String = AppAppearanceMode.system.rawValue
    @AppStorage(ThemeStorageKeys.translucentWindow) private var translucentWindow: Bool = false
    @AppStorage(ThemeStorageKeys.matchAppIconToTheme) private var matchAppIconToTheme: Bool = true
    @AppStorage("hourhand.defaultRoundingMinutes") private var defaultRoundingMinutes: Int = 15
    @State private var launchAtLogin: Bool = false
    @State private var showAddRule: Bool = false
    @State private var editingRuleId: String? = nil
    @State private var lastPopoverDismissAt: Date = .distantPast
    @State private var isBackingUp: Bool = false

    @ViewBuilder
    private func themeSwatchesGrid(columns: Int, activeTheme: AppTheme) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(minimum: 56), spacing: 8), count: columns),
            spacing: 10
        ) {
            ForEach(AppTheme.allCases) { theme in
                SettingsThemeSwatchOrb(
                    theme: theme,
                    isSelected: activeTheme == theme
                ) {
                    if reduceMotion {
                        selectedThemeRaw = theme.rawValue
                    } else {
                        withAnimation(.easeInOut(duration: 0.34)) {
                            selectedThemeRaw = theme.rawValue
                        }
                    }
                }
            }
        }
    }

    var body: some View {
        let activeTheme = AppTheme.resolved(from: selectedThemeRaw)
        let activeAccent = activeTheme.accentColor(for: scheme)
        let t = HVTheme(scheme: scheme, accent: activeAccent)
        let effectiveTranslucent = translucentWindow && !isWindowFullScreen
        let motionUnavailable = effectiveTranslucent || !activeTheme.isGradient

        Form {
            Section {
                ViewThatFits(in: .horizontal) {
                    themeSwatchesGrid(columns: 6, activeTheme: activeTheme)
                        .frame(minWidth: 420)
                    themeSwatchesGrid(columns: 3, activeTheme: activeTheme)
                }
                .padding(.vertical, 6)

                Picker("Appearance", selection: $appearanceModeRaw) {
                    ForEach(AppAppearanceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)

                Toggle(isOn: $translucentWindow) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Translucent Window")
                        if translucentWindow && isWindowFullScreen {
                            Text("Full-opacity theme active in Full Screen")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Toggle(isOn: Binding(
                    get: { motionUnavailable ? false : animateBackground },
                    set: { animateBackground = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Subtle Background Motion")
                        if effectiveTranslucent {
                            Text("Unavailable while Translucent Window is on")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if !activeTheme.isGradient {
                            Text("Unavailable with System theme")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(motionUnavailable)
                .opacity(motionUnavailable ? 0.6 : 1.0)

                Toggle("Match App Icon to Theme", isOn: $matchAppIconToTheme)
            } header: {
                Text("Appearance")
            } footer: {
                Text("Every theme includes tailored Dark and Light palettes.")
            }

            Section {
                Picker("Default Rounding", selection: $defaultRoundingMinutes) {
                    Text("Off").tag(0)
                    Text("5 min").tag(5)
                    Text("15 min").tag(15)
                }
                .pickerStyle(.segmented)

                Picker("Currency", selection: $vm.currencyCode) {
                    Text("USD ($)").tag("USD")
                    Text("EUR (€)").tag("EUR")
                    Text("GBP (£)").tag("GBP")
                    Text("CAD (CA$)").tag("CAD")
                }

                Toggle("Launch at Login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        setLaunchAtLogin(enabled)
                    }
            } header: {
                Text("General")
            } footer: {
                Text("Default rounding applies to newly created clients and automation rules.")
            }

            Section("Backups") {
                HStack(spacing: 12) {
                    if let status = vm.vaultStatus {
                        let isHealthy = (status.lastBackupAt != nil)
                            && status.sqliteIntegrityOK
                            && status.ledgerValid

                        PhosphorIcon(isHealthy ? .shieldCheck : .lightning, size: 20, strokeWidth: 1.8, fillOpacity: 0.24)
                            .foregroundStyle(isHealthy ? t.green : t.amber)

                        VStack(alignment: .leading, spacing: 2) {
                            if let last = status.lastBackupAt {
                                let target = status.isICloudBackup ? "iCloud" : "this Mac"
                                Text("Backed up to \(target) · \(last, style: .relative) ago")
                                    .font(.system(size: 14.5, weight: .medium))
                            } else {
                                Text("No backup created yet")
                                    .font(.system(size: 14.5, weight: .medium))
                            }

                            Text("\(status.snapshotCount) \(status.snapshotCount == 1 ? "snapshot" : "snapshots") saved · Automatic backups run after changes and daily.")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ProgressView()
                            .controlSize(.small)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Checking backup status…")
                                .font(.system(size: 14.5, weight: .medium))
                            Text("Your time log is backed up automatically after changes and daily.")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .padding(.vertical, 2)

                HStack(spacing: 10) {
                    Button {
                        guard !isBackingUp else { return }
                        isBackingUp = true
                        vm.performBackupNowAsync {
                            isBackingUp = false
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if isBackingUp {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                PhosphorIcon(.cloudArrowUp, size: 14.5, strokeWidth: 1.8)
                            }
                            Text(isBackingUp ? "Backing Up…" : "Back Up Now")
                        }
                        .foregroundStyle(
                            isBackingUp
                                ? Color.primary.opacity(0.55)
                                : activeTheme.prominentForeground(for: scheme, controlActiveState: controlActiveState)
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(activeAccent)
                    .disabled(isBackingUp)
                    .help("Back up vault now (⌘⇧B)")

                    if let backupDir = vm.vaultStatus?.backupDirectory {
                        Button {
                            NSWorkspace.shared.open(URL(fileURLWithPath: backupDir))
                        } label: {
                            HStack(spacing: 6) {
                                PhosphorIcon(.folder, size: 14.5, strokeWidth: 1.8)
                                Text("Open Backups Folder")
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.vertical, 2)
            }

            Section {
                let watcherHealthy = vm.watcherStatus?.isHealthy ?? false
                HStack(spacing: 10) {
                    Circle()
                        .fill(watcherHealthy ? t.green : t.amber)
                        .frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(watcherHealthy ? "Orca Watcher Active" : "Orca Watcher Standby")
                            .font(.system(size: 14.5, weight: .medium))
                        if let status = vm.watcherStatus {
                            let count = status.activeWorktrees.count
                            Text("\(count) active \(count == 1 ? "worktree" : "worktrees") · Never overrides manual timers")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Polls Orca every 15 seconds · Never overrides manual timers")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button {
                        showAddRule.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            PhosphorIcon(.plus, size: 13.5, strokeWidth: 1.8)
                            Text("Add Rule")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(vm.activeClients.isEmpty)
                    .popover(isPresented: $showAddRule, arrowEdge: .bottom) {
                        RuleEditorPopover(existing: nil, isPresented: $showAddRule)
                            .environmentObject(vm)
                            .hvThemedPopoverBackground()
                    }
                }
                .padding(.vertical, 2)

                if vm.rules.isEmpty {
                    Text("No automation rules configured.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(vm.rules) { rule in
                        SettingsAutomationRuleRow(
                            rule: rule,
                            editingRuleId: $editingRuleId,
                            lastPopoverDismissAt: $lastPopoverDismissAt,
                            hasOtherOpenPopover: showAddRule
                        )
                    }
                }
            } header: {
                Text("Automation")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .tint(activeAccent)
        .safeAreaPadding(.vertical, isWindowFullScreen ? 20 : 0)
        .frame(maxWidth: 680)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            vm.refreshVaultStatusAsync()
        }
        .onChange(of: showAddRule) { wasOpen, isOpen in
            if wasOpen && !isOpen { lastPopoverDismissAt = Date() }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        let current = (SMAppService.mainApp.status == .enabled)
        guard enabled != current else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            vm.showToast("Launch at Login failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - Settings Automation Rule Row

private struct SettingsAutomationRuleRow: View {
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

    private func handleRowClick() {
        if editingRuleId != nil || hasOtherOpenPopover || Date().timeIntervalSince(lastPopoverDismissAt) < 0.25 {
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

        HStack(spacing: 10) {
            Button {
                handleRowClick()
            } label: {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color.clientAccentBarGradient(hex: client?.colorHex ?? "#00B4D8"))
                        .frame(width: 4, height: 32)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 7) {
                            Text(rule.name)
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .layoutPriority(1)
                            Text("Bot: \(rule.botPattern)")
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        Text(subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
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
        .padding(.vertical, 2)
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

// MARK: - Tactile Theme Swatch Orb

private struct TactileSwatchOrbButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed
        configuration.label
            .scaleEffect(reduceMotion ? 1.0 : (isPressed ? 0.96 : 1.0))
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.74), value: isPressed)
    }
}

private struct SettingsThemeSwatchOrb: View {
    let theme: AppTheme
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isWindowFullScreen) private var isWindowFullScreen
    @State private var isHovered = false

    private static let swatchPoints: [SIMD2<Float>] = [
        SIMD2(0.0, 0.0), SIMD2(0.50, 0.0), SIMD2(1.0, 0.0),
        SIMD2(0.0, 0.50), SIMD2(0.54, 0.46), SIMD2(1.0, 0.50),
        SIMD2(0.0, 1.0), SIMD2(0.50, 1.0), SIMD2(1.0, 1.0)
    ]

    var body: some View {
        let accent = theme.accentColor(for: scheme)
        let orbScale: CGFloat = reduceMotion ? 1.0 : ((isHovered || isSelected) ? 1.04 : 1.0)

        Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    if theme.isGradient {
                        MeshGradient(
                            width: 3,
                            height: 3,
                            points: Self.swatchPoints,
                            colors: theme.swatchColors(for: scheme),
                            smoothsColors: true,
                            colorSpace: .perceptual
                        )
                        .clipShape(Circle())
                    } else {
                        Circle()
                            .fill(scheme == .dark ? Color(hex: "#262629") : Color(hex: "#F2F2F5"))
                            .overlay {
                                PhosphorIcon(.monitor, size: 18, strokeWidth: 1.75)
                                    .foregroundStyle(.secondary)
                            }
                    }

                    Circle()
                        .strokeBorder(
                            Color.primary.opacity(scheme == .dark ? 0.18 : 0.12),
                            lineWidth: 1
                        )
                }
                .frame(width: 44, height: 44)
                .padding(3.5)
                .overlay {
                    Circle()
                        .strokeBorder(
                            isSelected
                                ? accent
                                : (isHovered ? Color.primary.opacity(0.24) : Color.clear),
                            lineWidth: isSelected ? 2.25 : 1.25
                        )
                        .scaleEffect(isSelected ? 1.0 : (isHovered ? 0.99 : 0.94))
                        .opacity(isSelected || isHovered ? 1.0 : 0.0)
                        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.82), value: isSelected)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
                }
                .scaleEffect(orbScale)
                .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.76), value: isHovered)
                .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.78), value: isSelected)

                Text(theme.displayName)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isSelected)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(TactileSwatchOrbButtonStyle(reduceMotion: reduceMotion))
        .accessibilityLabel("\(theme.displayName) theme")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .onHover { isHovered = $0 }
    }
}
