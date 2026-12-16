import SwiftUI
import AppKit
import UniformTypeIdentifiers
import HourhandCore

enum ExportWorkUnitGrouping: String, CaseIterable, Identifiable {
    case none = "Don't group"
    case byDay = "By day"
    case byClient = "By client"
    case byTask = "By task"
    var id: String { rawValue }

    var coreGrouping: ExportGrouping {
        switch self {
        case .none: return .chronological
        case .byDay: return .byDay
        case .byClient: return .byClient
        case .byTask: return .byTask
        }
    }
}

private enum ExportNarrowTab: String, CaseIterable, Identifiable {
    case configure = "Configure"
    case preview = "Preview"
    var id: String { rawValue }
}

private struct ExportPreviewColumn: Identifiable {
    let id: String
    let column: ExportColumn
    let title: String
    let width: CGFloat
}

private struct ExportColumnFallbackDropDelegate: DropDelegate {
    @Binding var draggingColumn: ExportColumn?
    let reduceMotion: Bool

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
            draggingColumn = nil
        }
        return true
    }

    func dropExited(info: DropInfo) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
            draggingColumn = nil
        }
    }
}

private struct ExportColumnDropDelegate: DropDelegate {
    let targetColumn: ExportColumn
    @Binding var draggingColumn: ExportColumn?
    let reduceMotion: Bool
    let currentOrder: () -> [ExportColumn]
    let onReorder: ([ExportColumn]) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragged = draggingColumn, dragged != targetColumn else { return }
        var updated = currentOrder()
        guard let from = updated.firstIndex(of: dragged),
              let to = updated.firstIndex(of: targetColumn),
              from != to else { return }
        withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.85)) {
            updated.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
            onReorder(updated)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
            draggingColumn = nil
        }
        return true
    }
}

private struct ExportPreviewSignature: Equatable {
    let columnIds: [String]
    let grouping: ExportWorkUnitGrouping
    let timeSpanFormat: TimeSpanFormat
    let format: ExportFormat
    let includeTotalRow: Bool
    let applyRounding: Bool
}

private struct ExportTableCacheKey: Equatable {
    let format: ExportFormat
    let options: ExportOptions
    let period: PeriodNavigator
    let selectedClientId: String
    let selectedTaskId: String
    let dataFingerprint: Int
}

private struct JSONPreviewCacheKey: Equatable {
    let tableKey: ExportTableCacheKey
}

struct ExportView: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var period = PeriodNavigator(scope: .month, anchorDate: Date())
    @State private var selectedClientId: String = "__all__"
    @State private var selectedTaskId: String = "__all__"
    @State private var showFilterPopover = false
    @State private var isCompactToolbar = false
    @State private var isExportCTAHovered = false

    @AppStorage("hourhand.export.timeSpanFormat") private var timeSpanFormat: TimeSpanFormat = .decimal
    @AppStorage("hourhand.export.workUnitGrouping") private var workUnitGrouping: ExportWorkUnitGrouping = .none
    @AppStorage("hourhand.export.format") private var format: ExportFormat = .csv
    @AppStorage("hourhand.export.applyRounding") private var applyRounding: Bool = true

    // Timesheet Column Checkboxes
    @AppStorage("hourhand.export.colTotalRow") private var colTotalRow: Bool = true
    @AppStorage("hourhand.export.colSeparateHoursMinutes") private var colSeparateHoursMinutes: Bool = false
    @AppStorage("hourhand.export.colStart") private var colStart: Bool = false
    @AppStorage("hourhand.export.colEnd") private var colEnd: Bool = false
    @AppStorage("hourhand.export.colDescription") private var colDescription: Bool = true
    @AppStorage("hourhand.export.colWorkingTime") private var colWorkingTime: Bool = true
    @AppStorage("hourhand.export.colEarnings") private var colEarnings: Bool = true
    @AppStorage("hourhand.export.colTask") private var colTask: Bool = true
    @AppStorage("hourhand.export.colClient") private var colClient: Bool = true

    @State private var draggingColumn: ExportColumn?
    @State private var hoveredColumn: ExportColumn?
    @State private var narrowTab: ExportNarrowTab = .configure
    @State private var cachedJSONPreview: String = ""
    @State private var cachedTableData: ExportTimesheetTable? = nil
    @State private var cachedTableKey: ExportTableCacheKey? = nil

    @AppStorage("hourhand.export.columnTitles") private var columnTitlesJSON: String = "{}"
    @AppStorage("hourhand.export.columnOrder") private var columnOrderJSON: String = ""
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue
    @AppStorage(ThemeStorageKeys.translucentWindow) private var translucentWindow: Bool = false

    private var activeTheme: AppTheme {
        AppTheme.resolved(from: selectedThemeRaw)
    }

    private var isEffectivelyTranslucent: Bool {
        translucentWindow
    }

    private var themeAccent: Color {
        activeTheme.accentColor(for: scheme)
    }

    private let formats: [ExportFormat] = [.csv, .pdf, .json]

    private static let defaultPrimaryColumnOrder: [ExportColumn] = [
        .date, .start, .end, .client, .task, .description, .workingTime, .earnings
    ]

    private var orderedColumns: [ExportColumn] {
        guard !columnOrderJSON.isEmpty,
              let data = columnOrderJSON.data(using: .utf8),
              let raw = try? JSONDecoder().decode([String].self, from: data) else {
            return Self.defaultPrimaryColumnOrder
        }
        let allowed = Set(Self.defaultPrimaryColumnOrder)
        var seen = Set<ExportColumn>()
        var result: [ExportColumn] = []
        for key in raw {
            if let col = ExportColumn(rawValue: key), allowed.contains(col), seen.insert(col).inserted {
                result.append(col)
            }
        }
        for col in Self.defaultPrimaryColumnOrder where seen.insert(col).inserted {
            result.append(col)
        }
        return result
    }

    private func saveColumnOrder(_ columns: [ExportColumn]) {
        let raw = columns.map(\.rawValue)
        if let encoded = try? JSONEncoder().encode(raw),
           let str = String(data: encoded, encoding: .utf8) {
            columnOrderJSON = str
        }
    }

    private var reorderSpring: Animation? {
        reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.85)
    }

    private var snappyPreview: Animation? {
        reduceMotion ? nil : .snappy(duration: 0.22)
    }

    private var hoverEase: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.14)
    }

    private var quickFade: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.16)
    }

    private var layoutTransition: Animation? {
        reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.88)
    }

    private func moveColumn(_ column: ExportColumn, by delta: Int) {
        var updated = orderedColumns
        guard let idx = updated.firstIndex(of: column) else { return }
        let target = idx + delta
        guard updated.indices.contains(target) else { return }
        withAnimation(reorderSpring) {
            updated.swapAt(idx, target)
            saveColumnOrder(updated)
        }
    }

    private var customColumnTitles: [ExportColumn: String] {
        guard let data = columnTitlesJSON.data(using: .utf8),
              let raw = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        var result: [ExportColumn: String] = [:]
        for (key, value) in raw {
            if let col = ExportColumn(rawValue: key) {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    result[col] = trimmed
                }
            }
        }
        return result
    }

    private var hasCustomColumnTitles: Bool {
        !customColumnTitles.isEmpty
    }

    private var hasCustomColumnOrder: Bool {
        orderedColumns != Self.defaultPrimaryColumnOrder
    }

    private var hasCustomColumns: Bool {
        hasCustomColumnTitles || hasCustomColumnOrder
    }

    private func titleBinding(for column: ExportColumn) -> Binding<String> {
        Binding(
            get: {
                guard let data = columnTitlesJSON.data(using: .utf8),
                      let raw = try? JSONDecoder().decode([String: String].self, from: data) else {
                    return ""
                }
                return raw[column.rawValue] ?? ""
            },
            set: { newValue in
                var dict: [String: String] = [:]
                if let data = columnTitlesJSON.data(using: .utf8),
                   let existing = try? JSONDecoder().decode([String: String].self, from: data) {
                    dict = existing
                }
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    dict.removeValue(forKey: column.rawValue)
                } else {
                    dict[column.rawValue] = newValue
                }
                if let encoded = try? JSONEncoder().encode(dict),
                   let str = String(data: encoded, encoding: .utf8) {
                    columnTitlesJSON = str
                }
            }
        )
    }

    private var hasFilter: Bool {
        selectedClientId != "__all__" || selectedTaskId != "__all__"
    }

    private var filteredEntries: [TimeEntry] {
        let range = period.dateInterval
        return vm.entries.filter { entry in
            guard entry.startTime >= range.start && entry.startTime < range.end else { return false }
            if selectedClientId != "__all__" && entry.clientId != selectedClientId { return false }
            if selectedTaskId != "__all__" && entry.taskId != selectedTaskId { return false }
            return true
        }
    }

    private var availableTasksForFilter: [TaskItem] {
        if selectedClientId == "__all__" { return vm.tasks }
        return vm.tasks.filter { $0.clientId == selectedClientId }
    }

    private var coreOptions: ExportOptions {
        ExportOptions(
            includeRatesAndTotals: colEarnings,
            includeNotes: colDescription,
            applyRounding: applyRounding,
            grouping: workUnitGrouping.coreGrouping,
            title: "Hourhand Timesheet — \(period.displayLabel)",
            timeSpanFormat: timeSpanFormat,
            includeTotalRow: colTotalRow,
            currencyCode: vm.currencyCode,
            includeStartTime: colStart,
            includeEndTime: colEnd,
            includeClient: colClient,
            includeTask: colTask,
            includeWorkingTime: colWorkingTime,
            separateHoursMinutes: format == .csv && colSeparateHoursMinutes,
            columnTitles: customColumnTitles,
            columnOrder: orderedColumns
        )
    }

    private var dataFingerprint: Int {
        var hasher = Hasher()
        hasher.combine(vm.entries.count)
        let nowTick = Int(vm.now.timeIntervalSince1970)
        for e in vm.entries {
            hasher.combine(e.id)
            hasher.combine(e.updatedAt.timeIntervalSinceReferenceDate)
            hasher.combine(e.roundingMinutesOverride)
            if e.isActive {
                hasher.combine(nowTick)
            }
        }
        hasher.combine(vm.clients.count)
        for c in vm.clients {
            hasher.combine(c.id)
            hasher.combine(c.updatedAt.timeIntervalSinceReferenceDate)
            hasher.combine(c.roundingMinutes)
            hasher.combine(c.defaultHourlyRate)
        }
        hasher.combine(vm.tasks.count)
        for t in vm.tasks {
            hasher.combine(t.id)
            hasher.combine(t.updatedAt.timeIntervalSinceReferenceDate)
        }
        return hasher.finalize()
    }

    private var tableCacheKey: ExportTableCacheKey {
        ExportTableCacheKey(
            format: format,
            options: coreOptions,
            period: period,
            selectedClientId: selectedClientId,
            selectedTaskId: selectedTaskId,
            dataFingerprint: dataFingerprint
        )
    }

    private func computeTableData() -> ExportTimesheetTable {
        ReportExporter.buildTimesheetTable(
            entries: filteredEntries,
            clientsById: vm.clientsById,
            tasksById: vm.tasksById,
            options: coreOptions,
            format: format,
            formatCurrencyForDisplay: true,
            referenceDate: vm.now
        )
    }

    private func refreshTableCache(for key: ExportTableCacheKey) {
        guard cachedTableKey != key else { return }
        cachedTableData = computeTableData()
        cachedTableKey = key
    }

    private var jsonPreviewCacheKey: JSONPreviewCacheKey? {
        guard format == .json else { return nil }
        return JSONPreviewCacheKey(tableKey: tableCacheKey)
    }

    var body: some View {
        let t = HVTheme(scheme: scheme, isTranslucent: isEffectivelyTranslucent, accent: themeAccent)
        let currentKey = tableCacheKey
        let previewTableData = (cachedTableKey == currentKey ? cachedTableData : nil) ?? computeTableData()
        let totalSec = previewTableData.totalBillableSeconds
        let totalAmt = previewTableData.totalAmount

        GeometryReader { geo in
            let isWide = geo.size.width >= 840
            let maxWideWidth: CGFloat = 1360
            let wideContainerWidth = min(geo.size.width, maxWideWidth)
            let settingsWidth = min(380, max(344, wideContainerWidth * 0.38))
            let previewAvailableWidth = isWide
                ? max(320, wideContainerWidth - settingsWidth - 64)
                : max(320, geo.size.width - 40)

            Group {
                if isWide {
                    HStack(alignment: .top, spacing: 16) {
                        ScrollView {
                            settingsColumn(theme: t, totalSec: totalSec, totalAmt: totalAmt)
                                .padding(.leading, 22)
                                .padding(.trailing, 4)
                                .padding(.vertical, 20)
                        }
                        .frame(width: settingsWidth)

                        previewCard(theme: t, tableData: previewTableData, availableWidth: previewAvailableWidth, isNarrow: false)
                            .padding(.trailing, 22)
                            .padding(.vertical, 20)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(maxWidth: maxWideWidth, maxHeight: .infinity)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .transition(.opacity)
                } else {
                    VStack(spacing: 12) {
                        Picker("Export Mode", selection: $narrowTab) {
                            ForEach(ExportNarrowTab.allCases) { tab in
                                Text(tab.rawValue).tag(tab)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .padding(.horizontal, 20)
                        .padding(.top, 14)

                        if narrowTab == .configure {
                            ScrollView {
                                settingsColumn(theme: t, totalSec: totalSec, totalAmt: totalAmt)
                                    .padding(.horizontal, 20)
                                    .padding(.bottom, 18)
                            }
                            .transition(.opacity)
                        } else {
                            previewCard(theme: t, tableData: previewTableData, availableWidth: previewAvailableWidth, isNarrow: true)
                                .padding(.horizontal, 20)
                                .padding(.bottom, 18)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .transition(.opacity)
                        }
                    }
                    .animation(quickFade, value: narrowTab)
                    .transition(.opacity)
                }
            }
            .animation(layoutTransition, value: isWide)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                isCompactToolbar = geo.size.width < 760
            }
            .onChange(of: geo.size.width) { _, newWidth in
                let compact = newWidth < 760
                if compact != isCompactToolbar {
                    withAnimation(quickFade) {
                        isCompactToolbar = compact
                    }
                }
            }
        }
        .onAppear {
            refreshTableCache(for: currentKey)
        }
        .onChange(of: currentKey) { _, newKey in
            refreshTableCache(for: newKey)
        }
        .task(id: jsonPreviewCacheKey) {
            guard format == .json else {
                if !cachedJSONPreview.isEmpty { cachedJSONPreview = "" }
                return
            }
            let allFiltered = filteredEntries
            guard !allFiltered.isEmpty else {
                cachedJSONPreview = ""
                return
            }
            let maxPreviewEntries = 100
            let truncatedCount = max(0, allFiltered.count - maxPreviewEntries)
            let data = (try? ReportExporter.generateJSON(
                entries: allFiltered,
                clientsById: vm.clientsById,
                tasksById: vm.tasksById,
                options: coreOptions,
                referenceDate: vm.now,
                maxEntries: maxPreviewEntries
            )) ?? Data()
            var text = String(data: data, encoding: .utf8) ?? ""
            if truncatedCount > 0 {
                text += "\n// Preview showing first \(maxPreviewEntries) of \(allFiltered.count) entries (\(truncatedCount) more included in exported JSON)."
            }
            cachedJSONPreview = text
        }
        .onDisappear {
            draggingColumn = nil
        }
        .background(t.canvasBg)
        .tint(themeAccent)
        .navigationTitle("")
        .toolbar {
            // Left: Prominent Export pill button with icon + text
            ToolbarItem(placement: .navigation) {
                Button {
                    performExport()
                } label: {
                    HStack(spacing: 6) {
                        PhosphorIcon(.export, size: 15, strokeWidth: 1.9)
                        Text(isCompactToolbar ? "Export…" : "Export \(format.rawValue)…")
                            .font(.system(size: 14, weight: .medium))
                            .lineLimit(1)
                            .contentTransition(reduceMotion ? .identity : .interpolate)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                }
                .labelStyle(.titleAndIcon)
                .disabled(filteredEntries.isEmpty)
                .help("Export \(format.rawValue)")
            }

            ToolbarSpacer(.flexible)

            // Unified Period Navigator: [ ‹ | Dec 2026 ⌄ | › ]
            ToolbarItem(placement: .automatic) {
                WHPeriodNavigatorControl(period: $period)
            }

            ToolbarSpacer(.flexible)

            // Right: Filter Button
            ToolbarItem(placement: .automatic) {
                Button {
                    showFilterPopover.toggle()
                } label: {
                    HVToolbarIconLabel(
                        icon: .funnel,
                        size: 14.5,
                        fillOpacity: hasFilter ? 0.36 : 0.20,
                        tint: hasFilter ? themeAccent : Color.primary
                    )
                }
                .help("Filter Export")
                .popover(isPresented: $showFilterPopover, arrowEdge: .bottom) {
                    ExportFilterPopover(
                        selectedClientId: $selectedClientId,
                        selectedTaskId: $selectedTaskId,
                        availableTasks: availableTasksForFilter,
                        accent: themeAccent
                    )
                    .environmentObject(vm)
                    .hvThemedPopoverBackground()
                }
            }

            ToolbarSpacer(.fixed)
        }
    }

    // MARK: - Settings Column (Grouped Translucent Sections)

    private func settingsColumn(theme t: HVTheme, totalSec: Double, totalAmt: Double) -> some View {
        let timeSpanDisabled = !colWorkingTime || (format == .csv && colSeparateHoursMinutes)
        let currentOrdered = orderedColumns

        return VStack(alignment: .leading, spacing: 16) {
            // Options Section
            VStack(alignment: .leading, spacing: 8) {
                Text("Options")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)

                VStack(spacing: 0) {
                    optionRow(label: "Time span format", isDisabled: timeSpanDisabled) {
                        UniformExportMenu(title: timeSpanFormat.rawValue, isDisabled: timeSpanDisabled) {
                            ForEach(TimeSpanFormat.allCases) { fmt in
                                Button {
                                    timeSpanFormat = fmt
                                } label: {
                                    HStack {
                                        Text(fmt.rawValue)
                                        if timeSpanFormat == fmt {
                                            PhosphorIcon.menuImage(.check, size: 12, strokeWidth: 1.9)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Divider().padding(.leading, 14)

                    optionRow(label: "Work unit grouping") {
                        UniformExportMenu(title: workUnitGrouping.rawValue) {
                            ForEach(ExportWorkUnitGrouping.allCases) { grp in
                                Button {
                                    workUnitGrouping = grp
                                } label: {
                                    HStack {
                                        Text(grp.rawValue)
                                        if workUnitGrouping == grp {
                                            PhosphorIcon.menuImage(.check, size: 12, strokeWidth: 1.9)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Divider().padding(.leading, 14)

                    optionRow(label: "Format") {
                        UniformExportMenu(title: format.rawValue) {
                            ForEach(formats) { f in
                                Button {
                                    format = f
                                } label: {
                                    HStack {
                                        Text(f.rawValue)
                                        if format == f {
                                            PhosphorIcon.menuImage(.check, size: 12, strokeWidth: 1.9)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .background(exportFrostedCardBackground(theme: t))
                .overlay(exportFrostedCardBorder(theme: t))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            // Columns Section
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Columns")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if hasCustomColumns {
                        Button("Reset Order & Titles") {
                            withAnimation(reorderSpring) {
                                columnTitlesJSON = "{}"
                                columnOrderJSON = ""
                            }
                        }
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.tint)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .buttonStyle(ExportTactileLinkButtonStyle(reduceMotion: reduceMotion))
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
                    }
                }
                .animation(quickFade, value: hasCustomColumns)
                .padding(.leading, 4)
                .padding(.trailing, 8)

                VStack(alignment: .leading, spacing: 7) {
                    Toggle("Total row", isOn: $colTotalRow)
                        .toggleStyle(ExportTactileCheckboxStyle(reduceMotion: reduceMotion))
                        .font(.system(size: 14))
                        .disabled(format == .json)
                    Toggle("Hours and minutes in separate columns", isOn: $colSeparateHoursMinutes)
                        .toggleStyle(ExportTactileCheckboxStyle(reduceMotion: reduceMotion))
                        .font(.system(size: 14))
                        .disabled(format != .csv || !colWorkingTime)

                    Divider().padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(currentOrdered.enumerated()), id: \.element) { idx, column in
                            columnRow(
                                for: column,
                                canMoveUp: idx > 0,
                                canMoveDown: idx < currentOrdered.count - 1
                            )
                            .onDrop(
                                of: [.text],
                                delegate: ExportColumnDropDelegate(
                                    targetColumn: column,
                                    draggingColumn: $draggingColumn,
                                    reduceMotion: reduceMotion,
                                    currentOrder: { orderedColumns },
                                    onReorder: { updated in
                                        saveColumnOrder(updated)
                                    }
                                )
                            )
                        }
                    }
                    .animation(reorderSpring, value: currentOrdered)
                    .onDrop(
                        of: [.text],
                        delegate: ExportColumnFallbackDropDelegate(
                            draggingColumn: $draggingColumn,
                            reduceMotion: reduceMotion
                        )
                    )

                    Divider().padding(.vertical, 2)

                    Toggle("Apply client billing rounding", isOn: $applyRounding)
                        .toggleStyle(ExportTactileCheckboxStyle(reduceMotion: reduceMotion))
                        .font(.system(size: 14))
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(exportFrostedCardBackground(theme: t))
                .overlay(exportFrostedCardBorder(theme: t))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            // Footer Summary & Export CTA (Clean 2-line readout, no font shrinking)
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text("\(filteredEntries.count)")
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .identity : .numericText(value: Double(filteredEntries.count)))
                        Text(filteredEntries.count == 1 ? "entry" : "entries")
                        Text("·")
                        Text(vm.formatWHDuration(totalSec))
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .identity : .numericText(value: totalSec))
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .animation(snappyPreview, value: filteredEntries.count)
                    .animation(snappyPreview, value: totalSec)

                    Text(vm.formatCurrency(totalAmt))
                        .font(.system(size: 14.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .contentTransition(reduceMotion ? .identity : .numericText(value: totalAmt))
                        .animation(snappyPreview, value: totalAmt)
                }

                Spacer(minLength: 8)

                HVButton(
                    title: "Export \(format.rawValue)…",
                    icon: .export,
                    style: .accent,
                    isDisabled: filteredEntries.isEmpty
                ) {
                    performExport()
                }
                .fixedSize()
                .scaleEffect(isExportCTAHovered && !filteredEntries.isEmpty && !reduceMotion ? 1.018 : 1.0)
                .brightness(isExportCTAHovered && !filteredEntries.isEmpty ? 0.03 : 0)
                .animation(reduceMotion ? nil : .spring(response: 0.2, dampingFraction: 0.8), value: isExportCTAHovered)
                .animation(quickFade, value: format)
                .animation(quickFade, value: filteredEntries.isEmpty)
                .onHover { hovering in
                    isExportCTAHovered = hovering
                }
            }
            .padding(.horizontal, 4)
            .padding(.top, 2)
        }
    }

    private func optionRow<Control: View>(
        label: String,
        isDisabled: Bool = false,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.system(size: 14))
                .foregroundStyle(isDisabled ? .secondary : .primary)
                .lineLimit(1)
                .animation(hoverEase, value: isDisabled)
            Spacer(minLength: 8)
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func columnDisplayLabel(for column: ExportColumn) -> String {
        switch column {
        case .date: return "Date"
        case .start: return "Start"
        case .end: return "End"
        case .client: return "Client"
        case .task: return "Task"
        case .description: return "Description"
        case .workingTime: return "Working time"
        case .earnings: return "Earnings"
        case .hours: return "Hours"
        case .minutes: return "Minutes"
        }
    }

    private func columnToggleBinding(for column: ExportColumn) -> Binding<Bool>? {
        switch column {
        case .date: return nil
        case .start: return $colStart
        case .end: return $colEnd
        case .client: return $colClient
        case .task: return $colTask
        case .description: return $colDescription
        case .workingTime: return $colWorkingTime
        case .earnings: return $colEarnings
        case .hours, .minutes: return $colWorkingTime
        }
    }

    private func columnRow(
        for column: ExportColumn,
        canMoveUp: Bool,
        canMoveDown: Bool
    ) -> some View {
        let label = columnDisplayLabel(for: column)
        let isOn = columnToggleBinding(for: column)
        let placeholder = column == .earnings ? "Earnings (\(vm.currencyCode))" : column.defaultTitle
        let enabled = isOn?.wrappedValue ?? true
        let isHovered = hoveredColumn == column
        let isDragging = draggingColumn == column
        let rowHighlightFill: Color = isDragging
            ? themeAccent.opacity(scheme == .dark ? 0.14 : 0.10)
            : (isHovered ? Color.primary.opacity(scheme == .dark ? 0.05 : 0.035) : Color.clear)
        let rowHighlightStroke: Color = isDragging
            ? themeAccent.opacity(scheme == .dark ? 0.35 : 0.28)
            : Color.clear

        return HStack(spacing: 4) {
            PhosphorIcon(.dotsSixVertical, size: 13.5, strokeWidth: 1.8)
                .foregroundStyle(isDragging ? themeAccent : (isHovered ? Color.primary.opacity(0.68) : Color.secondary.opacity(0.45)))
                .frame(width: 14, height: 20)
                .contentShape(Rectangle())
                .scaleEffect((isHovered || isDragging) && !reduceMotion ? 1.06 : 1.0)
                .animation(hoverEase, value: isHovered)
                .animation(hoverEase, value: isDragging)
                .help("Drag to reorder \(label)")
                .onDrag {
                    withAnimation(hoverEase) {
                        draggingColumn = column
                    }
                    return NSItemProvider(object: column.rawValue as NSString)
                }

            if let isOn {
                Toggle(label, isOn: isOn)
                    .toggleStyle(ExportTactileCheckboxStyle(reduceMotion: reduceMotion))
                    .font(.system(size: 14))
                    .lineLimit(1)
            } else {
                HStack(spacing: 6) {
                    PhosphorIcon(.checkSquare, size: 15, strokeWidth: 1.85, fillOpacity: 0.28)
                        .foregroundStyle(.tint.opacity(0.75))
                    Text(label)
                        .font(.system(size: 14))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 1) {
                Button {
                    moveColumn(column, by: -1)
                } label: {
                    PhosphorIcon(.caretUp, size: 10, strokeWidth: 1.9)
                        .frame(width: 16, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ExportTactileIconButtonStyle(reduceMotion: reduceMotion, isEnabled: canMoveUp))
                .disabled(!canMoveUp)
                .help("Move \(label) up")
                .accessibilityLabel("Move \(label) up")

                Button {
                    moveColumn(column, by: 1)
                } label: {
                    PhosphorIcon(.caretDown, size: 10, strokeWidth: 1.9)
                        .frame(width: 16, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ExportTactileIconButtonStyle(reduceMotion: reduceMotion, isEnabled: canMoveDown))
                .disabled(!canMoveDown)
                .help("Move \(label) down")
                .accessibilityLabel("Move \(label) down")
            }
            .opacity(isHovered ? 1 : 0.35)
            .animation(hoverEase, value: isHovered)

            if enabled {
                if column == .workingTime && format == .csv && colSeparateHoursMinutes {
                    HStack(spacing: 4) {
                        ExportInlineTitleField(placeholder: "Hours", text: titleBinding(for: .hours), width: 52)
                            .help("Custom header title for Hours column")
                        ExportInlineTitleField(placeholder: "Minutes", text: titleBinding(for: .minutes), width: 60)
                            .help("Custom header title for Minutes column")
                    }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .trailing)))
                } else {
                    ExportInlineTitleField(placeholder: placeholder, text: titleBinding(for: column))
                        .help("Custom header title for \(label)")
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .trailing)))
                }
            }
        }
        .animation(quickFade, value: enabled)
        .padding(.vertical, 2)
        .padding(.horizontal, 3)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(rowHighlightFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(rowHighlightStroke, lineWidth: 0.75)
        )
        .scaleEffect(isDragging && !reduceMotion ? 1.012 : 1.0)
        .shadow(
            color: isDragging ? Color.black.opacity(scheme == .dark ? 0.24 : 0.09) : .clear,
            radius: isDragging ? 4 : 0,
            x: 0,
            y: isDragging ? 2 : 0
        )
        .opacity(isDragging ? 0.62 : 1.0)
        .animation(hoverEase, value: isHovered)
        .animation(hoverEase, value: isDragging)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredColumn = column
                if draggingColumn != nil && NSEvent.pressedMouseButtons == 0 {
                    withAnimation(hoverEase) {
                        draggingColumn = nil
                    }
                }
            } else if hoveredColumn == column {
                hoveredColumn = nil
            }
        }
    }

    // MARK: - Native Translucent Card Surfaces

    private func exportFrostedCardBackground(theme t: HVTheme) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ZStack {
            shape.fill(Color.white.opacity(t.isLight ? 0.50 : 0.055))
            if activeTheme.isGradient {
                shape.fill(themeAccent.opacity(t.isLight ? 0.025 : 0.04))
            }
        }
    }

    private func exportFrostedCardBorder(theme t: HVTheme) -> some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.primary.opacity(t.isLight ? 0.08 : 0.10), lineWidth: 0.5)
    }

    // MARK: - Live Export Preview Card

    private func previewCard(theme t: HVTheme, tableData: ExportTimesheetTable, availableWidth: CGFloat, isNarrow: Bool) -> some View {
        let table = buildPreviewTable(from: tableData, availableWidth: availableWidth)
        let totalTableWidth = max(availableWidth, table.columns.reduce(0) { $0 + $1.width + 16 })
        let previewSignature = ExportPreviewSignature(
            columnIds: table.columns.map(\.id),
            grouping: workUnitGrouping,
            timeSpanFormat: timeSpanFormat,
            format: format,
            includeTotalRow: colTotalRow,
            applyRounding: applyRounding
        )

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Live Preview")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Text(format.rawValue)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.tint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.tint.opacity(0.14)))
                    .contentTransition(reduceMotion ? .identity : .interpolate)
                    .animation(quickFade, value: format)

                Spacer()

                Text(period.displayLabel)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .contentTransition(reduceMotion ? .identity : .interpolate)
                    .animation(quickFade, value: period.displayLabel)
            }
            .padding(.horizontal, 4)

            Group {
                if filteredEntries.isEmpty {
                    VStack(spacing: 10) {
                        HVEmptyStateIcon(.magnifyingGlass)
                        Text("No entries in \(period.displayLabel)")
                            .font(.system(size: 15, weight: .semibold))
                        Text("Switch the date range or clear filters to preview your export.")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
                } else if format == .json {
                    ScrollView([.vertical, .horizontal]) {
                        Text(cachedJSONPreview)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
                } else {
                    // Horizontal ScrollView wrapping vertical ScrollView with pinned section header
                    ScrollView(.horizontal) {
                        ScrollView(.vertical) {
                            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                                Section {
                                    ForEach(table.rows) { row in
                                        previewRowView(row: row, columns: table.columns, totalTableWidth: totalTableWidth, theme: t)

                                        Rectangle()
                                            .fill(t.border.opacity(0.65))
                                            .frame(height: 0.5)
                                    }
                                } header: {
                                    VStack(spacing: 0) {
                                        HStack(spacing: 0) {
                                            ForEach(table.columns) { col in
                                                let isNumeric = isNumericColumn(col.column)
                                                Text(col.title)
                                                    .font(.system(size: 12.5, weight: .semibold))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                                    .frame(width: col.width, alignment: isNumeric ? .trailing : .leading)
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 9)
                                                    .transition(.opacity)
                                            }
                                        }
                                        .animation(snappyPreview, value: previewSignature)
                                        .background {
                                            ZStack {
                                                Rectangle().fill(Color.white.opacity(t.isLight ? 0.50 : 0.055))
                                                Rectangle().fill(themeAccent.opacity(t.isLight ? 0.05 : 0.08))
                                            }
                                        }

                                        Rectangle()
                                            .fill(Color.primary.opacity(t.isLight ? 0.10 : 0.14))
                                            .frame(height: 0.5)
                                    }
                                }
                            }
                            .frame(minWidth: totalTableWidth, alignment: .topLeading)
                            .animation(snappyPreview, value: previewSignature)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(.opacity)
                }
            }
            .animation(snappyPreview, value: format)
            .animation(snappyPreview, value: filteredEntries.isEmpty)
            .background(exportFrostedCardBackground(theme: t))
            .overlay(exportFrostedCardBorder(theme: t))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    @ViewBuilder
    private func previewRowView(row: ExportTimesheetRow, columns: [ExportPreviewColumn], totalTableWidth: CGFloat, theme t: HVTheme) -> some View {
        let isSummary = row.isTotal || row.isSubtotal
        let isOddDataRow = !isSummary && !row.isGroupHeader && ((row.dataRowIndex ?? 0) % 2 == 1)
        let rowBg: Color = row.isTotal
            ? themeAccent.opacity(t.isLight ? 0.09 : 0.16)
            : (row.isGroupHeader
                ? Color.primary.opacity(t.isLight ? 0.05 : 0.07)
                : (row.isSubtotal
                    ? Color.primary.opacity(t.isLight ? 0.035 : 0.05)
                    : (isOddDataRow ? Color.primary.opacity(t.isLight ? 0.022 : 0.03) : Color.clear)))

        ExportPreviewRowWrapper(isLight: t.isLight, baseBackground: rowBg) {
            if row.isGroupHeader, let label = row.summaryLabel {
                Text(label)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: max(80, totalTableWidth - 16), alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            } else if isSummary, let label = row.summaryLabel {
                let spanRange = summaryLabelSpanRange(in: columns)
                HStack(spacing: 0) {
                    ForEach(Array(columns.enumerated()), id: \.element.id) { idx, col in
                        if let spanRange, spanRange.contains(idx) {
                            if idx == spanRange.lowerBound {
                                let combinedOuterWidth = spanRange.reduce(CGFloat(0)) { $0 + columns[$1].width + 16 }
                                Text(label)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(row.isTotal ? .primary : .secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(width: max(40, combinedOuterWidth - 16), alignment: .leading)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 7)
                                    .transition(.opacity)
                            }
                        } else {
                            let cell = row.cells.indices.contains(idx) ? row.cells[idx] : ""
                            let isNumeric = isNumericColumn(col.column)
                            let cellText = Text(cell)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(row.isTotal ? .primary : .secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Group {
                                if usesMonospacedDigits(col.column) {
                                    cellText
                                        .monospacedDigit()
                                        .contentTransition(reduceMotion ? .identity : .numericText())
                                } else {
                                    cellText
                                }
                            }
                            .frame(width: col.width, alignment: isNumeric ? .trailing : .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 7)
                            .transition(.opacity)
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) {
                        ForEach(Array(columns.enumerated()), id: \.element.id) { idx, col in
                            let cell = row.cells.indices.contains(idx) ? row.cells[idx] : ""
                            let isNumeric = isNumericColumn(col.column)
                            let cellText = Text(cell)
                                .font(.system(size: 13, weight: .regular))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Group {
                                if usesMonospacedDigits(col.column) {
                                    cellText
                                        .monospacedDigit()
                                        .contentTransition(reduceMotion ? .identity : .numericText())
                                } else {
                                    cellText
                                }
                            }
                            .frame(width: col.width, alignment: isNumeric ? .trailing : .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, row.noteLine != nil ? 5 : 7)
                            .transition(.opacity)
                        }
                    }

                    if let noteLine = row.noteLine {
                        Text(noteLine)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(width: max(80, totalTableWidth - 28), alignment: .leading)
                            .padding(.leading, 16)
                            .padding(.trailing, 8)
                            .padding(.bottom, 6)
                    }
                }
            }
        }
    }

    private func isSummaryValueColumn(_ column: ExportColumn) -> Bool {
        switch column {
        case .workingTime, .hours, .minutes, .earnings:
            return true
        case .date, .start, .end, .client, .task, .description:
            return false
        }
    }

    /// Picks the widest contiguous run of non-summary columns so subtotal/total labels
    /// never truncate into a narrow column when numeric columns are reordered left.
    private func summaryLabelSpanRange(in columns: [ExportPreviewColumn]) -> Range<Int>? {
        var bestRange: Range<Int>? = nil
        var bestWidth: CGFloat = 0
        var idx = 0
        while idx < columns.count {
            if !isSummaryValueColumn(columns[idx].column) {
                let start = idx
                var runWidth: CGFloat = 0
                while idx < columns.count && !isSummaryValueColumn(columns[idx].column) {
                    runWidth += columns[idx].width + 16
                    idx += 1
                }
                if runWidth > bestWidth {
                    bestWidth = runWidth
                    bestRange = start..<idx
                }
            } else {
                idx += 1
            }
        }
        return bestRange
    }

    private func isNumericColumn(_ column: ExportColumn) -> Bool {
        switch column {
        case .workingTime, .hours, .minutes, .earnings, .start, .end:
            return true
        case .date, .client, .task, .description:
            return false
        }
    }

    private func usesMonospacedDigits(_ column: ExportColumn) -> Bool {
        switch column {
        case .date, .start, .end, .workingTime, .hours, .minutes, .earnings:
            return true
        case .client, .task, .description:
            return false
        }
    }

    private func baseColumnWidth(for column: ExportColumn) -> CGFloat {
        switch column {
        case .date: return 88
        case .start, .end: return 70
        case .client: return 94
        case .task: return 138
        case .description: return 124
        case .workingTime: return 92
        case .hours, .minutes: return 62
        case .earnings: return 98
        }
    }

    private func buildPreviewTable(
        from tableData: ExportTimesheetTable,
        availableWidth: CGFloat
    ) -> (columns: [ExportPreviewColumn], rows: [ExportTimesheetRow]) {
        let activeCols = tableData.columns.map(\.column)

        // Distribute extra width on wide monitors to flexible text columns (Description & Task),
        // falling back to Client, or proportionally across all columns if all text columns are unchecked.
        let baseTotalWidth = activeCols.reduce(CGFloat(0)) { $0 + baseColumnWidth(for: $1) + 16 }
        let extraSpace = max(0, availableWidth - baseTotalWidth)
        let primaryFlex = activeCols.filter { $0 == .description || $0 == .task }
        let flexSet: Set<ExportColumn>
        if !primaryFlex.isEmpty {
            flexSet = Set(primaryFlex)
        } else if activeCols.contains(.client) {
            flexSet = [.client]
        } else {
            flexSet = Set(activeCols)
        }
        let extraPerFlex: CGFloat = flexSet.isEmpty ? 0 : (extraSpace / CGFloat(flexSet.count))

        let columns: [ExportPreviewColumn] = tableData.columns.map { col in
            let w = baseColumnWidth(for: col.column) + (flexSet.contains(col.column) ? extraPerFlex : 0)
            return ExportPreviewColumn(id: col.id, column: col.column, title: col.title, width: w)
        }

        return (columns, tableData.rows)
    }

    // MARK: - Export Execution

    private var exportContentType: UTType {
        switch format {
        case .csv: return .commaSeparatedText
        case .pdf: return .pdf
        case .json: return .json
        case .summary: return .plainText
        }
    }

    private func performExport() {
        let entriesSnapshot = filteredEntries
        guard !entriesSnapshot.isEmpty else { return }
        let clientsSnapshot = vm.clientsById
        let tasksSnapshot = vm.tasksById
        let optionsSnapshot = coreOptions
        let formatSnapshot = format
        let referenceDate = vm.now
        let periodLabelSnapshot = period.displayLabel
        let contentType = exportContentType
        let suggestedName = ReportExporter.suggestedFilename(
            entries: entriesSnapshot,
            clientsById: clientsSnapshot,
            periodLabel: periodLabelSnapshot,
            format: formatSnapshot
        )

        if showFilterPopover {
            showFilterPopover = false
        }

        // Present NSSavePanel asynchronously on the next main run-loop turn so any
        // active SwiftUI transaction or dismissing Filter popover finishes cleanly
        // (avoids NSCGSTransactionCreatedDuringCommitError and blocked modal loops).
        DispatchQueue.main.async {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [contentType]
            panel.nameFieldStringValue = suggestedName
            panel.canCreateDirectories = true

            let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
                guard response == .OK, let url = panel.url else { return }
                let count = entriesSnapshot.count
                let filename = url.lastPathComponent

                Task.detached(priority: .userInitiated) {
                    do {
                        let payload: Data
                        switch formatSnapshot {
                        case .csv:
                            let csv = ReportExporter.generateTimesheetCSV(
                                entries: entriesSnapshot,
                                clientsById: clientsSnapshot,
                                tasksById: tasksSnapshot,
                                options: optionsSnapshot,
                                referenceDate: referenceDate
                            )
                            payload = Data(csv.utf8)
                        case .json:
                            payload = try ReportExporter.generateJSON(
                                entries: entriesSnapshot,
                                clientsById: clientsSnapshot,
                                tasksById: tasksSnapshot,
                                options: optionsSnapshot,
                                referenceDate: referenceDate
                            )
                        case .pdf:
                            payload = ReportExporter.generatePDF(
                                entries: entriesSnapshot,
                                clientsById: clientsSnapshot,
                                tasksById: tasksSnapshot,
                                options: optionsSnapshot,
                                referenceDate: referenceDate
                            )
                        case .summary:
                            let txt = ReportExporter.generateSummary(
                                entries: entriesSnapshot,
                                clientsById: clientsSnapshot,
                                tasksById: tasksSnapshot,
                                options: optionsSnapshot,
                                referenceDate: referenceDate
                            )
                            payload = Data(txt.utf8)
                        }
                        try payload.write(to: url, options: [.atomic])
                        await MainActor.run {
                            vm.showToast("Exported \(count) entries to \(filename)")
                        }
                    } catch {
                        await MainActor.run {
                            vm.errorMessage = error.localizedDescription
                        }
                    }
                }
            }

            let hostWindow = [NSApp.mainWindow, NSApp.keyWindow]
                .compactMap { $0 }
                .first { $0.isVisible && $0.canBecomeMain && $0.attachedSheet == nil }
            if let window = hostWindow {
                panel.beginSheetModal(for: window, completionHandler: handleResponse)
            } else {
                panel.begin(completionHandler: handleResponse)
            }
        }
    }
}

private struct ExportPreviewRowWrapper<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isLight: Bool
    let baseBackground: Color
    @ViewBuilder let content: () -> Content
    @State private var isHovered = false

    var body: some View {
        content()
            .background(baseBackground)
            .overlay(
                Color.primary.opacity(isHovered ? (isLight ? 0.04 : 0.06) : 0)
                    .allowsHitTesting(false)
            )
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

private struct ExportTactileIconButtonStyle: ButtonStyle {
    let reduceMotion: Bool
    let isEnabled: Bool
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let active = isEnabled
        configuration.label
            .foregroundStyle(active ? (isHovered ? Color.primary : Color.secondary) : Color.secondary.opacity(0.32))
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(active && (isHovered || configuration.isPressed)
                          ? Color.primary.opacity(configuration.isPressed ? 0.12 : 0.07)
                          : Color.clear)
            )
            .scaleEffect(active && configuration.isPressed && !reduceMotion ? 0.86 : 1.0)
            .animation(reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 0.76), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

private struct ExportTactileLinkButtonStyle: ButtonStyle {
    let reduceMotion: Bool
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.65 : (isHovered ? 0.82 : 1.0))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1.0)
            .animation(reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 0.8), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

private struct ExportTactileCheckboxStyle: ToggleStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue
    let reduceMotion: Bool
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let activeTheme = AppTheme.resolved(from: selectedThemeRaw)
        Button {
            withAnimation(reduceMotion ? nil : .spring(response: 0.2, dampingFraction: 0.78)) {
                configuration.isOn.toggle()
            }
        } label: {
            HStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(
                            configuration.isOn
                                ? AnyShapeStyle(.tint)
                                : AnyShapeStyle(Color.white.opacity(isHovered && isEnabled ? (scheme == .dark ? 0.10 : 0.72) : (scheme == .dark ? 0.06 : 0.55)))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(
                                    configuration.isOn
                                        ? AnyShapeStyle(.tint)
                                        : AnyShapeStyle(Color.primary.opacity(isHovered && isEnabled ? (scheme == .dark ? 0.30 : 0.26) : (scheme == .dark ? 0.20 : 0.18))),
                                    lineWidth: 0.9
                                )
                        )

                    if configuration.isOn {
                        PhosphorIcon(.check, size: 10, strokeWidth: 2.1)
                            .foregroundStyle(activeTheme.prominentForeground(for: scheme))
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.55).combined(with: .opacity))
                    }
                }
                .frame(width: 15, height: 15)

                configuration.label
                    .foregroundStyle(isEnabled ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(ExportCheckboxPressStyle(reduceMotion: reduceMotion))
        .opacity(isEnabled ? 1.0 : 0.5)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: isEnabled)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct ExportCheckboxPressStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1.0, anchor: .leading)
            .animation(reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 0.76), value: configuration.isPressed)
    }
}

private struct ExportMenuButtonStyle: ButtonStyle {
    let reduceMotion: Bool
    let isDisabled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !isDisabled && !reduceMotion ? 0.985 : 1.0)
            .brightness(configuration.isPressed && !isDisabled ? -0.025 : 0)
            .animation(reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 0.8), value: configuration.isPressed)
    }
}

private struct UniformExportMenu<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    var isDisabled: Bool = false
    @ViewBuilder let content: () -> Content
    @State private var isHovered = false

    var body: some View {
        let isLight = scheme == .light
        let baseFill = isLight ? 0.55 : 0.06
        let hoverFill = isLight ? 0.72 : 0.10
        let baseStroke = isLight ? 0.10 : 0.12
        let hoverStroke = isLight ? 0.18 : 0.20

        Menu {
            content()
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 14))
                    .foregroundStyle(isDisabled ? .secondary : .primary)
                    .lineLimit(1)
                    .contentTransition(reduceMotion ? .identity : .interpolate)
                Spacer(minLength: 4)
                PhosphorIcon.menuImage(.caretUpDown, size: 11, strokeWidth: 1.85)
                    .foregroundStyle(isHovered && !isDisabled ? .primary : .secondary)
            }
            .padding(.horizontal, 10)
            .frame(width: 164, height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.white.opacity(isHovered && !isDisabled ? hoverFill : baseFill))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.primary.opacity(isHovered && !isDisabled ? hoverStroke : baseStroke), lineWidth: 0.5)
            )
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(ExportMenuButtonStyle(reduceMotion: reduceMotion, isDisabled: isDisabled))
        .menuIndicator(.hidden)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.5 : 1.0)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: isDisabled)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: title)
        .fixedSize()
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct ExportInlineTitleField: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let placeholder: String
    @Binding var text: String
    var width: CGFloat = 102
    @State private var isHovered = false

    var body: some View {
        let isLight = scheme == .light
        let fillOpacity = isHovered ? (isLight ? 0.72 : 0.10) : (isLight ? 0.55 : 0.06)
        let borderOpacity = isHovered ? (isLight ? 0.16 : 0.18) : (isLight ? 0.10 : 0.12)

        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(.primary)
            .multilineTextAlignment(.trailing)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .frame(width: width)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(fillOpacity))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(borderOpacity), lineWidth: 0.5)
            )
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

private struct ExportFilterPopover: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Binding var selectedClientId: String
    @Binding var selectedTaskId: String
    let availableTasks: [TaskItem]
    let accent: Color

    private var hasFilter: Bool {
        selectedClientId != "__all__" || selectedTaskId != "__all__"
    }

    private var displayedClients: [Client] {
        var list = vm.sortedActiveClients
        if selectedClientId != "__all__",
           !list.contains(where: { $0.id == selectedClientId }),
           let archivedSelected = vm.client(for: selectedClientId) {
            list.append(archivedSelected)
        }
        return list
    }

    private var displayedTasks: [TaskItem] {
        availableTasks.filter { task in
            let hasName = !task.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return (hasName && !task.isArchived) || task.id == selectedTaskId
        }
    }

    var body: some View {
        let t = HVTheme(scheme: scheme, accent: accent)

        VStack(alignment: .leading, spacing: 10) {
            HVFilterPopoverHeader(showReset: hasFilter, accent: accent) {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                    selectedClientId = "__all__"
                    selectedTaskId = "__all__"
                }
            }

            Group {
                if displayedClients.count > 7 {
                    ScrollView {
                        clientRows
                    }
                    .frame(maxHeight: 220)
                } else {
                    clientRows
                }
            }

            if !displayedTasks.isEmpty {
                Rectangle()
                    .fill(t.hairline)
                    .frame(height: max(0.5, 1 / scale))
                    .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Task")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)

                    Group {
                        if displayedTasks.count > 4 {
                            ScrollView {
                                taskRows
                            }
                            .frame(maxHeight: 156)
                        } else {
                            taskRows
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 248)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hasFilter)
    }

    private var clientRows: some View {
        VStack(alignment: .leading, spacing: 2) {
            HVFilterOptionRow(
                title: "All Clients",
                colorHex: nil,
                icon: .tag,
                isSelected: selectedClientId == "__all__",
                accent: accent
            ) {
                if selectedClientId != "__all__" {
                    selectedClientId = "__all__"
                    selectedTaskId = "__all__"
                }
            }

            ForEach(displayedClients) { client in
                let label = client.isArchived ? "\(client.name) (Archived)" : client.name
                HVFilterOptionRow(
                    title: label,
                    colorHex: client.colorHex,
                    isSelected: selectedClientId == client.id,
                    accent: accent
                ) {
                    if selectedClientId != client.id {
                        selectedClientId = client.id
                        selectedTaskId = "__all__"
                    }
                }
            }
        }
    }

    private var taskRows: some View {
        VStack(alignment: .leading, spacing: 2) {
            HVFilterOptionRow(
                title: "All Tasks",
                colorHex: nil,
                icon: .listChecks,
                isSelected: selectedTaskId == "__all__",
                accent: accent
            ) {
                selectedTaskId = "__all__"
            }

            ForEach(displayedTasks) { task in
                let trimmed = task.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let label = trimmed.isEmpty ? "Untitled Task" : trimmed
                HVFilterOptionRow(
                    title: task.isArchived ? "\(label) (Archived)" : label,
                    colorHex: nil,
                    icon: .listChecks,
                    isSelected: selectedTaskId == task.id,
                    accent: accent
                ) {
                    selectedTaskId = task.id
                }
            }
        }
    }
}
