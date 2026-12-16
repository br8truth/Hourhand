import SwiftUI
import Charts
import HourhandCore

enum AnalyticsMetric: String, CaseIterable, Identifiable {
    case duration = "Duration"
    case earnings = "Earnings"
    var id: String { rawValue }
}

enum AnalyticsChartType: String, CaseIterable, Identifiable {
    case bar = "Bar"
    case line = "Line"
    case pie = "Pie"
    var id: String { rawValue }

    var phosphorIcon: PhosphorIconName {
        switch self {
        case .bar: return .chartBar
        case .line: return .chartLineUp
        case .pie: return .chartPie
        }
    }
}

enum AnalyticsGroupBy: String, CaseIterable, Identifiable {
    case clients = "Clients"
    case tasks = "Tasks"
    var id: String { rawValue }

    var phosphorIcon: PhosphorIconName {
        switch self {
        case .clients: return .tag
        case .tasks: return .listChecks
        }
    }
}

private struct AnalyticsSeries: Identifiable {
    let id: String
    let name: String
    let colorHex: String
    let hours: Double
    let dollars: Double
}

private struct AnalyticsBucket: Identifiable {
    let id: String
    let date: Date
    let seriesId: String
    let seriesName: String
    let colorHex: String
    let hours: Double
    let dollars: Double
}

private struct AnalyticsDerivedKey: Equatable {
    let dataFingerprint: Int
    let currencyCode: String
    let metric: AnalyticsMetric
    let chartType: AnalyticsChartType
    let groupBy: AnalyticsGroupBy
    let period: PeriodNavigator
    let filterClientId: String?
    let filterAutoOnly: Bool
    let hiddenSeriesIds: Set<String>
}

private struct AnalyticsDerivedData {
    let allSeries: [AnalyticsSeries]
    let visibleSeries: [AnalyticsSeries]
    let chartBuckets: [AnalyticsBucket]
    let bucketsByDate: [Date: [AnalyticsBucket]]
    let firstJumpDayByBucketDate: [Date: Date]
    let xDomain: ClosedRange<Date>
    let yAxisScale: (ceiling: Double, stride: Double)
    let xAxisTickDates: [Date]
    let bucketSlotCount: Int
    let visibleTotalHours: Double
    let visibleTotalDollars: Double
}

struct AnalyticsView: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue

    @State private var metric: AnalyticsMetric = .earnings
    @State private var chartType: AnalyticsChartType = .bar
    @State private var groupBy: AnalyticsGroupBy = .clients
    @State private var period = PeriodNavigator(scope: .month, anchorDate: Date())
    @State private var filterClientId: String? = nil
    @State private var filterAutoOnly: Bool = false
    @State private var hiddenSeriesIds: Set<String> = []
    @State private var hoveredDate: Date? = nil
    @State private var hoverLocation: CGPoint? = nil
    @State private var calloutSize: CGSize = CGSize(width: 240, height: 128)
    @State private var isCompactToolbar: Bool = false
    @State private var showFilterPopover = false
    @State private var cachedDerived: AnalyticsDerivedData? = nil
    @State private var cachedDerivedKey: AnalyticsDerivedKey? = nil

    private var activeTheme: AppTheme {
        AppTheme.resolved(from: selectedThemeRaw)
    }

    private var hasFilter: Bool {
        filterClientId != nil || filterAutoOnly
    }

    private var scopedEntries: [TimeEntry] {
        let range = period.dateInterval
        return vm.entries.filter { entry in
            guard entry.startTime >= range.start && entry.startTime < range.end else { return false }
            if let cid = filterClientId, entry.clientId != cid { return false }
            if filterAutoOnly && !entry.isAutoTracked { return false }
            return true
        }
    }

    private var bucketUnit: Calendar.Component {
        switch period.scope {
        case .week, .month: return .day
        case .year, .allTime: return .month
        case .custom:
            let range = period.dateInterval
            let days = Calendar.current.dateComponents([.day], from: range.start, to: range.end).day ?? 0
            return days <= 62 ? .day : .month
        }
    }

    private func bucketStart(for date: Date) -> Date {
        let cal = Calendar.current
        switch bucketUnit {
        case .month:
            return cal.dateInterval(of: .month, for: date)?.start ?? cal.startOfDay(for: date)
        default:
            return cal.startOfDay(for: date)
        }
    }

    private static let monthYearFormatter: DateFormatter = {
        let df = DateFormatter()
        df.timeZone = .autoupdatingCurrent
        df.dateFormat = "MMM yyyy"
        return df
    }()

    private static let monthDayFormatter: DateFormatter = {
        let df = DateFormatter()
        df.timeZone = .autoupdatingCurrent
        df.dateFormat = "MMM d"
        return df
    }()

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

    private var currentDerivedKey: AnalyticsDerivedKey {
        AnalyticsDerivedKey(
            dataFingerprint: dataFingerprint,
            currencyCode: vm.currencyCode,
            metric: metric,
            chartType: chartType,
            groupBy: groupBy,
            period: period,
            filterClientId: filterClientId,
            filterAutoOnly: filterAutoOnly,
            hiddenSeriesIds: hiddenSeriesIds
        )
    }

    private func computeDerivedData() -> AnalyticsDerivedData {
        let cal = Calendar.current
        let scoped = scopedEntries
        let cMap = vm.clientsById
        let tMap = vm.tasksById
        let currency = vm.currencyCode
        let unit = bucketUnit

        // 1. Disambiguated display names
        let displayNames: [String: String]
        switch groupBy {
        case .clients:
            var map: [String: String] = [:]
            for entry in scoped {
                map[entry.clientId] = cMap[entry.clientId]?.name ?? "Client"
            }
            displayNames = map
        case .tasks:
            var rawNames: [String: (taskName: String, clientName: String)] = [:]
            var nameCounts: [String: Int] = [:]
            for entry in scoped {
                if rawNames[entry.taskId] == nil {
                    let tName = tMap[entry.taskId]?.name ?? "Task"
                    let cName = cMap[entry.clientId]?.name ?? "Client"
                    rawNames[entry.taskId] = (tName, cName)
                    nameCounts[tName, default: 0] += 1
                }
            }
            var map: [String: String] = [:]
            for (tid, info) in rawNames {
                if (nameCounts[info.taskName] ?? 0) > 1 {
                    map[tid] = "\(info.taskName) (\(info.clientName))"
                } else {
                    map[tid] = info.taskName
                }
            }
            displayNames = map
        }

        // 2. Single pass over scoped entries to build allSeries, chartBuckets, and jumpDays
        var seriesTotals: [String: (name: String, colorHex: String, hours: Double, dollars: Double)] = [:]
        var bucketMap: [String: (date: Date, seriesId: String, name: String, colorHex: String, hours: Double, dollars: Double)] = [:]
        var firstJumpDay: [Date: Date] = [:]

        for entry in scoped {
            let client = cMap[entry.clientId]
            let task = tMap[entry.taskId]
            let raw = entry.rawDurationSeconds(at: vm.now)
            let billSec = entry.isActive
                ? raw
                : BillingCalculator.billableSeconds(rawSeconds: raw, roundingMinutes: BillingCalculator.effectiveRoundingMinutes(entry: entry, client: client))
            let amt = BillingCalculator.amount(entry: entry, task: task, client: client, at: vm.now, currencyCode: currency)

            let sId = (groupBy == .clients) ? entry.clientId : entry.taskId
            let sName = displayNames[sId] ?? (groupBy == .clients ? (client?.name ?? "Client") : (task?.name ?? "Task"))
            let sColor = client?.colorHex ?? "#00B4D8"

            if var existing = seriesTotals[sId] {
                existing.hours += billSec / 3600.0
                existing.dollars += amt
                seriesTotals[sId] = existing
            } else {
                seriesTotals[sId] = (sName, sColor, billSec / 3600.0, amt)
            }

            if !hiddenSeriesIds.contains(sId) {
                let bDate = bucketStart(for: entry.startTime)
                if firstJumpDay[bDate] == nil {
                    firstJumpDay[bDate] = cal.startOfDay(for: entry.startTime)
                }
                let key = "\(Int(bDate.timeIntervalSince1970))-\(sId)"
                if var existing = bucketMap[key] {
                    existing.hours += billSec / 3600.0
                    existing.dollars += amt
                    bucketMap[key] = existing
                } else {
                    bucketMap[key] = (bDate, sId, sName, sColor, billSec / 3600.0, amt)
                }
            }
        }

        let allSeriesList = seriesTotals
            .map {
                AnalyticsSeries(
                    id: $0.key,
                    name: $0.value.name,
                    colorHex: $0.value.colorHex,
                    hours: $0.value.hours,
                    dollars: BillingCalculator.roundCurrencyAmount($0.value.dollars, currencyCode: currency)
                )
            }
            .sorted {
                (metric == .earnings ? $0.dollars : $0.hours) > (metric == .earnings ? $1.dollars : $1.hours)
            }

        let visibleSeriesList = allSeriesList.filter { !hiddenSeriesIds.contains($0.id) }

        let chartBucketsList = bucketMap
            .sorted { $0.value.date < $1.value.date || ($0.value.date == $1.value.date && $0.value.seriesId < $1.value.seriesId) }
            .map { key, v in
                AnalyticsBucket(
                    id: key,
                    date: v.date,
                    seriesId: v.seriesId,
                    seriesName: v.name,
                    colorHex: v.colorHex,
                    hours: v.hours,
                    dollars: BillingCalculator.roundCurrencyAmount(v.dollars, currencyCode: currency)
                )
            }

        let bucketsByDateMap = Dictionary(grouping: chartBucketsList, by: \.date)

        // 3. X-axis domain
        let domain: ClosedRange<Date>
        if period.scope == .allTime {
            let dates = chartBucketsList.map(\.date)
            let minD = dates.min() ?? cal.startOfDay(for: vm.now)
            let maxD = dates.max() ?? cal.startOfDay(for: vm.now)
            let paddedEnd = cal.date(byAdding: .month, value: 1, to: maxD) ?? maxD.addingTimeInterval(30 * 86400)
            domain = minD...max(minD.addingTimeInterval(86400), paddedEnd)
        } else {
            let range = period.dateInterval
            domain = range.start...max(range.start.addingTimeInterval(3600), range.end)
        }

        // 4. Y-axis scale
        let rawMax: Double
        if chartType == .line {
            rawMax = chartBucketsList.map { metric == .earnings ? $0.dollars : $0.hours }.max() ?? 0
        } else {
            var totalsByDate: [Date: Double] = [:]
            for bucket in chartBucketsList {
                let v = (metric == .earnings) ? bucket.dollars : bucket.hours
                totalsByDate[bucket.date, default: 0] += v
            }
            rawMax = totalsByDate.values.max() ?? 0
        }

        func niceStep(for maxVal: Double, targetTicks: Double = 5.0) -> Double {
            guard maxVal > 0, maxVal.isFinite else { return 1 }
            let rough = maxVal / targetTicks
            let exponent = floor(log10(rough))
            let magnitude = pow(10.0, exponent)
            let fraction = rough / magnitude
            let niceFraction: Double
            if fraction <= 1.0 { niceFraction = 1.0 }
            else if fraction <= 2.0 { niceFraction = 2.0 }
            else if fraction <= 2.5 { niceFraction = 2.5 }
            else if fraction <= 5.0 { niceFraction = 5.0 }
            else { niceFraction = 10.0 }
            return niceFraction * magnitude
        }

        let yScale: (ceiling: Double, stride: Double)
        if metric == .earnings {
            let targetMax = max(rawMax * 1.12, 200.0)
            let step = max(50.0, niceStep(for: targetMax, targetTicks: 5.0))
            let ceiling = max(step * 4, ceil(targetMax / step) * step)
            yScale = (ceiling, step)
        } else {
            let targetMax = max(rawMax * 1.15, 2.0)
            let step = max(1.0, niceStep(for: targetMax, targetTicks: 5.0))
            let ceiling = max(step * 2, ceil(targetMax / step) * step)
            yScale = (ceiling, step)
        }

        // 5. X-axis ticks & slot count (DST-safe calendar components)
        let start = bucketStart(for: domain.lowerBound)
        let end = domain.upperBound
        var allUnits: [Date] = []
        var cursor = start
        var safety = 0
        while cursor < end && safety < 400 {
            allUnits.append(cursor)
            guard let next = cal.date(byAdding: unit, value: 1, to: cursor), next > cursor else { break }
            cursor = next
            safety += 1
        }
        let ticks: [Date]
        if allUnits.isEmpty {
            ticks = [start]
        } else {
            switch period.scope {
            case .week, .year:
                ticks = allUnits
            case .month:
                let filtered = allUnits.filter { date in
                    let day = cal.component(.day, from: date)
                    return day == 1 || day % 5 == 0
                }
                ticks = filtered.isEmpty ? allUnits : filtered
            case .allTime, .custom:
                let maxTicks = 8
                if allUnits.count <= maxTicks {
                    ticks = allUnits
                } else {
                    let strideStep = Int(ceil(Double(allUnits.count) / Double(maxTicks)))
                    var sampled: [Date] = []
                    for idx in stride(from: 0, to: allUnits.count, by: max(1, strideStep)) {
                        sampled.append(allUnits[idx])
                    }
                    ticks = sampled
                }
            }
        }

        let slotCount: Int
        switch unit {
        case .month:
            slotCount = max(1, cal.dateComponents([.month], from: start, to: end).month ?? 1)
        default:
            slotCount = max(1, cal.dateComponents([.day], from: start, to: end).day ?? 1)
        }

        let totalHours = visibleSeriesList.reduce(0.0) { $0 + $1.hours }
        let totalDollars = BillingCalculator.roundCurrencyAmount(
            visibleSeriesList.reduce(0.0) { $0 + $1.dollars },
            currencyCode: currency
        )

        return AnalyticsDerivedData(
            allSeries: allSeriesList,
            visibleSeries: visibleSeriesList,
            chartBuckets: chartBucketsList,
            bucketsByDate: bucketsByDateMap,
            firstJumpDayByBucketDate: firstJumpDay,
            xDomain: domain,
            yAxisScale: yScale,
            xAxisTickDates: ticks,
            bucketSlotCount: slotCount,
            visibleTotalHours: totalHours,
            visibleTotalDollars: totalDollars
        )
    }

    private func refreshDerivedCache(for key: AnalyticsDerivedKey) {
        guard cachedDerivedKey != key else { return }
        cachedDerived = computeDerivedData()
        cachedDerivedKey = key
    }

    private func bucketMidpoint(for bucketDate: Date) -> Date {
        let cal = Calendar.current
        if let interval = cal.dateInterval(of: bucketUnit, for: bucketDate) {
            return interval.start.addingTimeInterval(interval.duration / 2.0)
        }
        return bucketDate
    }

    private static let hoverDayFormatter: DateFormatter = {
        let df = DateFormatter()
        df.timeZone = .autoupdatingCurrent
        df.dateFormat = "EEE, MMM d"
        return df
    }()

    private struct HoverBreakdownRow: Identifiable {
        let id: String
        let name: String
        let colorHex: String
        let amount: String
        let duration: String
    }

    private struct HoverSummary {
        let dateLabel: String
        let totalAmount: String
        let totalDuration: String
        let rows: [HoverBreakdownRow]
        let jumpDay: Date
    }

    private func hoveredBucketDate(in data: AnalyticsDerivedData) -> Date? {
        guard let hDate = hoveredDate else { return nil }
        let target = bucketStart(for: hDate)
        return data.bucketsByDate[target] != nil ? target : nil
    }

    private func hoverSummary(in data: AnalyticsDerivedData) -> HoverSummary? {
        guard let target = hoveredBucketDate(in: data),
              let matching = data.bucketsByDate[target],
              !matching.isEmpty else { return nil }

        let dateLabel = (bucketUnit == .month)
            ? Self.monthYearFormatter.string(from: target)
            : Self.hoverDayFormatter.string(from: target)

        let totalDollars = BillingCalculator.roundCurrencyAmount(
            matching.reduce(0.0) { $0 + $1.dollars },
            currencyCode: vm.currencyCode
        )
        let totalHours = matching.reduce(0.0) { $0 + $1.hours }

        let breakdownRows = matching
            .sorted { (metric == .earnings ? $0.dollars : $0.hours) > (metric == .earnings ? $1.dollars : $1.hours) }
            .map { b in
                HoverBreakdownRow(
                    id: b.id,
                    name: b.seriesName,
                    colorHex: b.colorHex,
                    amount: vm.formatCurrency(b.dollars),
                    duration: WHFormatting.shortHours(b.hours)
                )
            }

        let jumpDay: Date
        if bucketUnit == .day {
            jumpDay = target
        } else {
            jumpDay = data.firstJumpDayByBucketDate[target] ?? target
        }

        return HoverSummary(
            dateLabel: dateLabel,
            totalAmount: vm.formatCurrency(totalDollars),
            totalDuration: WHFormatting.shortHours(totalHours),
            rows: breakdownRows,
            jumpDay: jumpDay
        )
    }

    private struct ChartMorphTrigger: Equatable {
        let metric: AnalyticsMetric
        let chartType: AnalyticsChartType
        let groupBy: AnalyticsGroupBy
        let periodLabel: String
        let periodStart: Date
        let periodEnd: Date
        let hiddenSeriesIds: Set<String>
        let filterClientId: String?
        let filterAutoOnly: Bool
    }

    private var chartMorphTrigger: ChartMorphTrigger {
        let interval = period.dateInterval
        return ChartMorphTrigger(
            metric: metric,
            chartType: chartType,
            groupBy: groupBy,
            periodLabel: period.displayLabel,
            periodStart: interval.start,
            periodEnd: interval.end,
            hiddenSeriesIds: hiddenSeriesIds,
            filterClientId: filterClientId,
            filterAutoOnly: filterAutoOnly
        )
    }

    private var chartMorphAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86)
    }

    private var hoverFadeAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.14)
    }

    private var emptyStateAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.18)
    }

    private func jumpToHoveredDay(in data: AnalyticsDerivedData) {
        guard let summary = hoverSummary(in: data) else { return }
        vm.scrollToDayTarget = summary.jumpDay
        vm.selectedTab = .timeLog
    }

    var body: some View {
        let accent = activeTheme.accentColor(for: scheme)
        let t = HVTheme(scheme: scheme, accent: accent)
        let dKey = currentDerivedKey
        let data = (cachedDerivedKey == dKey ? cachedDerived : nil) ?? computeDerivedData()

        GeometryReader { rootGeo in
            let canvasWidth = rootGeo.size.width
            let wideProgress: CGFloat = canvasWidth > 1100 ? min(1.0, (canvasWidth - 1100) / 500) : 0
            let extraHorizontalInset: CGFloat = round(wideProgress * 22)
            let extraTopInset: CGFloat = round(wideProgress * 6)

            VStack(spacing: 0) {
                // Full-Canvas Chart Area
                ZStack {
                    if data.allSeries.isEmpty {
                        VStack(spacing: 10) {
                            HVEmptyStateIcon(.chartBar)
                            Text("No data in \(period.displayLabel)")
                                .font(.system(size: 16, weight: .semibold))
                            Text(hasFilter ? "No entries match your active filters." : "Track time or switch periods to view analytics.")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                            if hasFilter {
                                HVButton(title: "Clear Filters", style: .neutral) {
                                    filterClientId = nil
                                    filterAutoOnly = false
                                }
                                .padding(.top, 2)
                            } else {
                                HVButton(title: "Jump to \(period.jumpToCurrentLabel)", style: .neutral) {
                                    if period.scope == .allTime || period.scope == .custom {
                                        period.scope = .month
                                    }
                                    period.anchorDate = Date()
                                }
                                .padding(.top, 2)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                    } else {
                        chartCanvas(theme: t, data: data, canvasWidth: canvasWidth, extraHorizontalInset: extraHorizontalInset)
                            .padding(.top, 10 + extraTopInset)
                            .padding(.leading, 10 + extraHorizontalInset)
                            .padding(.trailing, 14 + extraHorizontalInset)
                            .padding(.bottom, 2)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .animation(hoverFadeAnimation, value: hoveredBucketDate(in: data))
                            .animation(chartMorphAnimation, value: chartMorphTrigger)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(emptyStateAnimation, value: data.allSeries.isEmpty)

                // Bottom Interactive Legend / Totals Strip
                if !data.allSeries.isEmpty {
                    legendStrip(theme: t, data: data, extraHorizontalInset: extraHorizontalInset)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .onAppear {
                isCompactToolbar = rootGeo.size.width < 560
                refreshDerivedCache(for: dKey)
            }
            .onChange(of: dKey) { _, newKey in
                refreshDerivedCache(for: newKey)
            }
            .onChange(of: rootGeo.size.width) { _, newWidth in
                let compact = newWidth < 560
                if compact != isCompactToolbar {
                    isCompactToolbar = compact
                }
            }
        }
        .onChange(of: chartMorphTrigger) { _, _ in
            hoveredDate = nil
            hoverLocation = nil
        }
        .onDisappear {
            hoveredDate = nil
            hoverLocation = nil
        }
        .animation(emptyStateAnimation, value: data.allSeries.isEmpty)
        .background(t.canvasBg)
        .navigationTitle("")
        .toolbar {
            // [ ⏱ | $ ] Metric toggle
            ToolbarItem(placement: .navigation) {
                Picker("Metric", selection: $metric) {
                    PhosphorIcon.menuImage(.clock, size: 14.5, strokeWidth: 1.85)
                        .help("Duration")
                        .tag(AnalyticsMetric.duration)
                    PhosphorIcon.menuImage(.currencyDollar, size: 14.5, strokeWidth: 1.85)
                        .help("Earnings")
                        .tag(AnalyticsMetric.earnings)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: isCompactToolbar ? 64 : 72)
            }

            // [ 📊⌄ | 🏷⌄ ] Chart Type & Group By menus (merges cleanly into one menu below 560px detail width)
            ToolbarItemGroup(placement: .navigation) {
                if isCompactToolbar {
                    Menu {
                        Section("Chart Type") {
                            ForEach(AnalyticsChartType.allCases) { type in
                                Toggle(
                                    isOn: Binding(
                                        get: { chartType == type },
                                        set: { _ in chartType = type }
                                    )
                                ) {
                                    Label {
                                        Text(type.rawValue)
                                    } icon: {
                                        PhosphorIcon.menuImage(type.phosphorIcon)
                                    }
                                }
                            }
                        }
                        Section("Group By") {
                            ForEach(AnalyticsGroupBy.allCases) { mode in
                                Toggle(
                                    isOn: Binding(
                                        get: { groupBy == mode },
                                        set: { _ in
                                            groupBy = mode
                                            hiddenSeriesIds.removeAll()
                                        }
                                    )
                                ) {
                                    Label {
                                        Text(mode.rawValue)
                                    } icon: {
                                        PhosphorIcon.menuImage(mode.phosphorIcon)
                                    }
                                }
                            }
                        }
                    } label: {
                        PhosphorIcon.menuImage(chartType.phosphorIcon, size: 14.5, strokeWidth: 1.85)
                    }
                    .help("Chart: \(chartType.rawValue) · Group By: \(groupBy.rawValue)")
                } else {
                    Menu {
                        ForEach(AnalyticsChartType.allCases) { type in
                            Toggle(
                                isOn: Binding(
                                    get: { chartType == type },
                                    set: { _ in chartType = type }
                                )
                            ) {
                                Label {
                                    Text(type.rawValue)
                                } icon: {
                                    PhosphorIcon.menuImage(type.phosphorIcon)
                                }
                            }
                        }
                    } label: {
                        PhosphorIcon.menuImage(chartType.phosphorIcon, size: 14.5, strokeWidth: 1.85)
                    }
                    .help("Chart Type: \(chartType.rawValue)")

                    Menu {
                        ForEach(AnalyticsGroupBy.allCases) { mode in
                            Toggle(
                                isOn: Binding(
                                    get: { groupBy == mode },
                                    set: { _ in
                                        groupBy = mode
                                        hiddenSeriesIds.removeAll()
                                    }
                                )
                            ) {
                                Label {
                                    Text(mode.rawValue)
                                } icon: {
                                    PhosphorIcon.menuImage(mode.phosphorIcon)
                                }
                            }
                        }
                    } label: {
                        PhosphorIcon.menuImage(groupBy.phosphorIcon, size: 14.5, strokeWidth: 1.85)
                    }
                    .help("Group By: \(groupBy.rawValue)")
                }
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
                        tint: hasFilter ? accent : Color.primary
                    )
                }
                .help("Filter Analytics")
                .popover(isPresented: $showFilterPopover, arrowEdge: .bottom) {
                    AnalyticsFilterPopover(
                        filterClientId: $filterClientId,
                        filterAutoOnly: $filterAutoOnly,
                        accent: accent
                    )
                    .environmentObject(vm)
                    .hvThemedPopoverBackground()
                }
            }

            ToolbarSpacer(.fixed)
        }
    }

    private func barMarkMetrics(slotCount: Int, canvasWidth: CGFloat, extraHorizontalInset: CGFloat) -> (dimension: MarkDimension, pixelWidth: CGFloat) {
        let baseRatio: CGFloat = period.scope == .week ? 0.46 : 0.62
        let estimatedPlotWidth = max(200, canvasWidth - (24 + extraHorizontalInset * 2) - 56)
        let slotWidth = estimatedPlotWidth / CGFloat(max(1, slotCount))
        let ratioPixelWidth = slotWidth * baseRatio

        let maxBarWidth: CGFloat
        switch period.scope {
        case .week:
            maxBarWidth = 56
        case .month:
            maxBarWidth = 28
        case .year:
            maxBarWidth = 48
        case .allTime, .custom:
            maxBarWidth = bucketUnit == .month ? 48 : 34
        }

        if ratioPixelWidth > maxBarWidth {
            return (.fixed(maxBarWidth), maxBarWidth)
        }
        return (.ratio(baseRatio), ratioPixelWidth)
    }

    @ViewBuilder
    private func chartCanvas(theme t: HVTheme, data: AnalyticsDerivedData, canvasWidth: CGFloat, extraHorizontalInset: CGFloat) -> some View {
        let domain = data.allSeries.map(\.name)
        let colors = data.allSeries.map { Color(hex: $0.colorHex) }
        let barGradients = data.allSeries.map { Color.clientChartBarGradient(hex: $0.colorHex) }
        let barMetrics = barMarkMetrics(slotCount: data.bucketSlotCount, canvasWidth: canvasWidth, extraHorizontalInset: extraHorizontalInset)
        let pieMaxDiameter: CGFloat = canvasWidth > 1280 ? 440 : 380
        let activeHoveredBucketDate = hoveredBucketDate(in: data)

        ZStack {
            if data.visibleSeries.isEmpty {
                VStack(spacing: 8) {
                    PhosphorIcon(.eyeSlash, size: 28, strokeWidth: 1.65, fillOpacity: 0.20)
                        .foregroundStyle(.secondary)
                    Text("All series hidden")
                        .font(.system(size: 15.5, weight: .semibold))
                    Text("Click a pill below to show it on the chart.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                    HVButton(title: "Show All", style: .neutral) {
                        hiddenSeriesIds.removeAll()
                    }
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            } else {
                switch chartType {
                case .bar:
                    Chart {
                        ForEach(data.chartBuckets) { bucket in
                            BarMark(
                                x: .value("Date", bucket.date, unit: bucketUnit),
                                y: .value(metric.rawValue, metric == .earnings ? bucket.dollars : bucket.hours),
                                width: barMetrics.dimension
                            )
                            .foregroundStyle(by: .value(groupBy.rawValue, bucket.seriesName))
                            .cornerRadius(period.scope == .week ? 5 : 3)
                            .opacity(activeHoveredBucketDate == nil || bucket.date == activeHoveredBucketDate ? 1.0 : 0.38)
                        }

                        if let target = activeHoveredBucketDate {
                            RuleMark(x: .value("Hovered", target, unit: bucketUnit))
                                .foregroundStyle(Color.primary.opacity(0.22))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        }
                    }
                    .chartForegroundStyleScale(domain: domain, range: barGradients)
                    .chartLegend(.hidden)
                    .chartXScale(domain: data.xDomain)
                    .chartYScale(domain: 0...data.yAxisScale.ceiling)
                    .chartXAxis { xAxisMarks(ticks: data.xAxisTickDates) }
                    .chartYAxis { yAxisMarks(scale: data.yAxisScale) }
                    .chartPlotStyle { plot in
                        plot
                            .overlay(alignment: .leading) {
                                Rectangle()
                                    .fill(Color.primary.opacity(t.isLight ? 0.18 : 0.22))
                                    .frame(width: 0.75)
                            }
                            .overlay(alignment: .bottom) {
                                Rectangle()
                                    .fill(Color.primary.opacity(t.isLight ? 0.18 : 0.22))
                                    .frame(height: 0.75)
                            }
                    }
                    .chartOverlay { proxy in
                        chartHoverOverlay(proxy: proxy, data: data, barPixelWidth: barMetrics.pixelWidth)
                    }
                    .animation(chartMorphAnimation, value: chartMorphTrigger)
                    .animation(hoverFadeAnimation, value: activeHoveredBucketDate)
                    .transition(.opacity)

                case .line:
                    Chart {
                        ForEach(data.chartBuckets) { bucket in
                            if data.visibleSeries.count == 1 {
                                let singleColor = Color(hex: bucket.colorHex)
                                AreaMark(
                                    x: .value("Date", bucket.date, unit: bucketUnit),
                                    y: .value(metric.rawValue, metric == .earnings ? bucket.dollars : bucket.hours)
                                )
                                .interpolationMethod(.monotone)
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: [singleColor.opacity(0.18), singleColor.opacity(0.0)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                            }

                            LineMark(
                                x: .value("Date", bucket.date, unit: bucketUnit),
                                y: .value(metric.rawValue, metric == .earnings ? bucket.dollars : bucket.hours)
                            )
                            .foregroundStyle(by: .value(groupBy.rawValue, bucket.seriesName))
                            .interpolationMethod(.monotone)
                            .lineStyle(StrokeStyle(lineWidth: 2.2))

                            if bucket.date == activeHoveredBucketDate || data.chartBuckets.count <= 12 {
                                PointMark(
                                    x: .value("Date", bucket.date, unit: bucketUnit),
                                    y: .value(metric.rawValue, metric == .earnings ? bucket.dollars : bucket.hours)
                                )
                                .foregroundStyle(by: .value(groupBy.rawValue, bucket.seriesName))
                                .symbolSize(bucket.date == activeHoveredBucketDate ? 44 : 32)
                            }
                        }

                        if let target = activeHoveredBucketDate {
                            RuleMark(x: .value("Hovered", target, unit: bucketUnit))
                                .foregroundStyle(Color.primary.opacity(0.22))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        }
                    }
                    .chartForegroundStyleScale(domain: domain, range: colors)
                    .chartLegend(.hidden)
                    .chartXScale(domain: data.xDomain)
                    .chartYScale(domain: 0...data.yAxisScale.ceiling)
                    .chartXAxis { xAxisMarks(ticks: data.xAxisTickDates) }
                    .chartYAxis { yAxisMarks(scale: data.yAxisScale) }
                    .chartPlotStyle { plot in
                        plot
                            .overlay(alignment: .leading) {
                                Rectangle()
                                    .fill(Color.primary.opacity(t.isLight ? 0.18 : 0.22))
                                    .frame(width: 0.75)
                            }
                            .overlay(alignment: .bottom) {
                                Rectangle()
                                    .fill(Color.primary.opacity(t.isLight ? 0.18 : 0.22))
                                    .frame(height: 0.75)
                            }
                    }
                    .chartOverlay { proxy in
                        chartHoverOverlay(proxy: proxy, data: data, barPixelWidth: barMetrics.pixelWidth)
                    }
                    .animation(chartMorphAnimation, value: chartMorphTrigger)
                    .animation(hoverFadeAnimation, value: activeHoveredBucketDate)
                    .transition(.opacity)

                case .pie:
                    ZStack {
                        Chart(data.visibleSeries) { item in
                            SectorMark(
                                angle: .value(metric.rawValue, metric == .earnings ? item.dollars : item.hours),
                                innerRadius: .ratio(0.56),
                                angularInset: 2
                            )
                            .foregroundStyle(Color(hex: item.colorHex))
                            .cornerRadius(4)
                        }
                        .chartLegend(.hidden)
                        .frame(maxWidth: pieMaxDiameter, maxHeight: pieMaxDiameter)
                        .animation(chartMorphAnimation, value: chartMorphTrigger)

                        VStack(spacing: 4) {
                            Text(metric == .earnings ? vm.formatCurrency(data.visibleTotalDollars) : WHFormatting.shortHours(data.visibleTotalHours))
                                .font(.system(size: 23.5, weight: .semibold))
                                .monospacedDigit()
                                .contentTransition(reduceMotion ? .identity : .numericText())
                                .animation(chartMorphAnimation, value: data.visibleTotalDollars)
                                .animation(chartMorphAnimation, value: data.visibleTotalHours)
                                .animation(chartMorphAnimation, value: metric)
                            Text(period.displayLabel)
                                .font(.system(size: 13.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
                }
            }
        }
        .animation(emptyStateAnimation, value: data.visibleSeries.isEmpty)
    }

    private func chartHoverOverlay(proxy: ChartProxy, data: AnalyticsDerivedData, barPixelWidth: CGFloat = 0) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let plotFrame = proxy.plotFrame else {
                                hoveredDate = nil
                                hoverLocation = nil
                                return
                            }
                            let plotRect = geo[plotFrame]
                            guard plotRect.contains(location) else {
                                hoveredDate = nil
                                hoverLocation = nil
                                return
                            }
                            let xPos = location.x - plotRect.origin.x
                            if let date: Date = proxy.value(atX: xPos) {
                                hoveredDate = date
                                hoverLocation = location
                            } else {
                                hoveredDate = nil
                                hoverLocation = nil
                            }
                        case .ended:
                            hoveredDate = nil
                            hoverLocation = nil
                        }
                    }
                    .onTapGesture {
                        jumpToHoveredDay(in: data)
                    }

                if let target = hoveredBucketDate(in: data),
                   let summary = hoverSummary(in: data),
                   let plotFrame = proxy.plotFrame {
                    let plotRect = geo[plotFrame]
                    let midpoint = bucketMidpoint(for: target)
                    let scrubberX: CGFloat = {
                        if let relX = proxy.position(forX: midpoint) {
                            return plotRect.minX + relX
                        }
                        return hoverLocation?.x ?? plotRect.midX
                    }()

                    let isCompactCard = plotRect.width < 520
                    let cardWidth: CGFloat = isCompactCard ? 204 : 240
                    let cardHeight = max(84, calloutSize.height)
                    let cursorLocation = hoverLocation ?? CGPoint(
                        x: scrubberX,
                        y: plotRect.minY + plotRect.height * 0.3
                    )
                    let barHalfWidth: CGFloat = chartType == .bar ? barPixelWidth * 0.5 : 0
                    let origin = Self.resolvedHoverCalloutOrigin(
                        plotRect: plotRect,
                        chartBounds: geo.size,
                        cursorLocation: cursorLocation,
                        scrubberX: scrubberX,
                        barHalfWidth: barHalfWidth,
                        cardSize: CGSize(width: cardWidth, height: cardHeight)
                    )

                    hoverCallout(summary: summary, cardWidth: cardWidth, isCompact: isCompactCard)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
                            if newSize.width > 10 && newSize.height > 10 {
                                calloutSize = newSize
                            }
                        }
                        .offset(x: origin.x, y: origin.y)
                        .allowsHitTesting(false)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .scale(scale: 0.97, anchor: .center))
                        )
                }
            }
        }
    }

    /// Computes a non-overlapping top-left origin for the hover callout relative to both
    /// the mouse cursor and the hovered bar center.
    private static func resolvedHoverCalloutOrigin(
        plotRect: CGRect,
        chartBounds: CGSize,
        cursorLocation: CGPoint,
        scrubberX: CGFloat,
        barHalfWidth: CGFloat,
        cardSize: CGSize
    ) -> CGPoint {
        let hMargin: CGFloat = 8
        let vMargin: CGFloat = 8
        let cursorGap: CGFloat = 16
        let barGap: CGFloat = max(cursorGap, barHalfWidth + 10)

        let chartRightLimit = chartBounds.width - hMargin
        let rightX = max(cursorLocation.x + cursorGap, scrubberX + barGap)
        let leftX = min(cursorLocation.x - cursorGap, scrubberX - barGap) - cardSize.width

        let minCenterY = plotRect.minY + vMargin
        let maxCenterY = max(minCenterY, plotRect.maxY - cardSize.height - vMargin)
        let centeredY = min(max(cursorLocation.y - cardSize.height * 0.5, minCenterY), maxCenterY)

        // 1. Prefer placing cleanly to the RIGHT of cursor & bar
        if rightX + cardSize.width <= chartRightLimit {
            return CGPoint(x: rightX, y: centeredY)
        }

        // 2. Otherwise place cleanly to the LEFT of cursor & bar
        if leftX >= hMargin {
            return CGPoint(x: leftX, y: centeredY)
        }

        // 3. Ultra-narrow fallback: flip cleanly ABOVE or BELOW the cursor so it never covers the pointer
        let minFallbackX = hMargin
        let maxFallbackX = max(minFallbackX, chartBounds.width - cardSize.width - hMargin)
        let fallbackX = min(max(cursorLocation.x - cardSize.width * 0.5, minFallbackX), maxFallbackX)

        let minFallbackY = vMargin
        let maxFallbackY = max(minFallbackY, chartBounds.height - cardSize.height - vMargin)
        let aboveY = cursorLocation.y - cardSize.height - 18
        let belowY = cursorLocation.y + 22

        if aboveY >= minFallbackY {
            return CGPoint(x: fallbackX, y: aboveY)
        }
        if belowY <= maxFallbackY {
            return CGPoint(x: fallbackX, y: belowY)
        }

        let spaceAbove = cursorLocation.y - minFallbackY
        let spaceBelow = (chartBounds.height - vMargin) - cursorLocation.y
        let fallbackY = spaceAbove >= spaceBelow ? minFallbackY : maxFallbackY
        return CGPoint(x: fallbackX, y: fallbackY)
    }

    private func hoverCallout(summary: HoverSummary, cardWidth: CGFloat, isCompact: Bool) -> some View {
        let calloutTint: Color? = activeTheme.isGradient
            ? activeTheme.accentColor(for: scheme).opacity(scheme == .dark ? 0.09 : 0.06)
            : nil
        let maxVisibleRows = 5
        let visibleRows = Array(summary.rows.prefix(maxVisibleRows))
        let overflowCount = max(0, summary.rows.count - maxVisibleRows)

        return VStack(alignment: .leading, spacing: isCompact ? 5 : 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(summary.dateLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(metric == .earnings ? summary.totalAmount : summary.totalDuration)
                        .font(.system(size: isCompact ? 15.5 : 16.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .contentTransition(reduceMotion ? .identity : .numericText())

                    Text(metric == .earnings ? summary.totalDuration : summary.totalAmount)
                        .font(.system(size: 12.5, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .contentTransition(reduceMotion ? .identity : .numericText())
                }
                .animation(hoverFadeAnimation, value: summary.dateLabel)
            }

            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(height: 0.5)

            VStack(alignment: .leading, spacing: isCompact ? 3.5 : 4) {
                ForEach(visibleRows) { row in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color(hex: row.colorHex))
                            .frame(width: 7, height: 7)
                        Text(row.name)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 6)
                        Text(metric == .earnings ? row.amount : row.duration)
                            .font(.system(size: 13, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                if overflowCount > 0 {
                    Text("+\(overflowCount) more")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 1)
                }
            }

            HStack(spacing: 3) {
                Text("Click to view in Time log")
                PhosphorIcon(.arrowUpRight, size: 10.5, strokeWidth: 1.9)
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.tertiary)
            .padding(.top, 1)
        }
        .padding(.horizontal, isCompact ? 11 : 12)
        .padding(.vertical, isCompact ? 11 : 9)
        .frame(width: cardWidth, alignment: .leading)
        .hvGlassSurface(cornerRadius: 12, tint: calloutTint)
        .allowsHitTesting(false)
    }

    @AxisContentBuilder
    private func xAxisMarks(ticks: [Date]) -> some AxisContent {
        let verticalGridColor = Color.primary.opacity(scheme == .light ? 0.07 : 0.09)
        switch period.scope {
        case .week:
            AxisMarks(values: ticks) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(verticalGridColor)
                AxisValueLabel(format: .dateTime.weekday(.abbreviated).day(), centered: true)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        case .month:
            AxisMarks(values: ticks) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(verticalGridColor)
                if let date = value.as(Date.self) {
                    let day = Calendar.current.component(.day, from: date)
                    AxisValueLabel(centered: true) {
                        Text("\(day)")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                }
            }
        case .year:
            AxisMarks(values: ticks) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(verticalGridColor)
                AxisValueLabel(format: .dateTime.month(.abbreviated), centered: true)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        case .allTime:
            AxisMarks(values: ticks) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(verticalGridColor)
                AxisValueLabel(format: .dateTime.month(.abbreviated).year(.twoDigits), centered: true)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        case .custom:
            AxisMarks(values: ticks) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(verticalGridColor)
                AxisValueLabel(format: bucketUnit == .day ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).year(.twoDigits), centered: true)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    @AxisContentBuilder
    private func yAxisMarks(scale: (ceiling: Double, stride: Double)) -> some AxisContent {
        AxisMarks(position: .leading, values: .stride(by: scale.stride)) { value in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.75))
                .foregroundStyle(Color.primary.opacity(scheme == .light ? 0.12 : 0.14))
            AxisValueLabel {
                if let num = value.as(Double.self), num > 0 {
                    if metric == .earnings {
                        Text(vm.formatWholeCurrency(num))
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else {
                        Text(num == floor(num) ? "\(Int(num)) h" : String(format: "%.1f h", num))
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func legendStrip(theme t: HVTheme, data: AnalyticsDerivedData, extraHorizontalInset: CGFloat) -> some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(data.allSeries) { item in
                        let isHidden = hiddenSeriesIds.contains(item.id)
                        let tint = Color(hex: item.colorHex)
                        let valueText = metric == .earnings
                            ? vm.formatCurrency(item.dollars)
                            : WHFormatting.shortHours(item.hours)

                        AnalyticsLegendPill(
                            name: item.name,
                            valueText: valueText,
                            tint: tint,
                            isHidden: isHidden,
                            isLight: t.isLight,
                            hairline: t.hairline,
                            metric: metric
                        ) {
                            if isHidden {
                                hiddenSeriesIds.remove(item.id)
                            } else {
                                hiddenSeriesIds.insert(item.id)
                            }
                        }
                    }
                }
                .padding(.leading, 12 + extraHorizontalInset)
                .padding(.trailing, 8)
                .padding(.top, 4)
                .padding(.bottom, 8)
            }

            HStack(spacing: 10) {
                Rectangle()
                    .fill(t.hairline)
                    .frame(width: 0.5, height: 16)

                HStack(spacing: 5) {
                    Text("Total")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(metric == .earnings ? vm.formatCurrency(data.visibleTotalDollars) : WHFormatting.shortHours(data.visibleTotalHours))
                        .font(.system(size: 14, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(chartMorphAnimation, value: data.visibleTotalDollars)
                        .animation(chartMorphAnimation, value: data.visibleTotalHours)
                        .animation(chartMorphAnimation, value: metric)
                }
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.trailing, 14 + extraHorizontalInset)
            .padding(.top, 4)
            .padding(.bottom, 8)
        }
    }
}

private struct AnalyticsLegendPillButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 0.96 : 1.0))
            .animation(
                reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.78),
                value: configuration.isPressed
            )
    }
}

private struct AnalyticsLegendPill: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let name: String
    let valueText: String
    let tint: Color
    let isHidden: Bool
    let isLight: Bool
    let hairline: Color
    let metric: AnalyticsMetric
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let activeFillOpacity = isLight ? (isHovered ? 0.15 : 0.10) : (isHovered ? 0.22 : 0.16)
        let activeBorderOpacity = isLight ? (isHovered ? 0.36 : 0.24) : (isHovered ? 0.42 : 0.30)

        Button(action: action) {
            HStack(spacing: 6) {
                ZStack {
                    Circle()
                        .strokeBorder(tint, lineWidth: 1.5)
                        .frame(width: 8, height: 8)
                    Circle()
                        .fill(tint)
                        .frame(width: 8, height: 8)
                        .scaleEffect(isHidden ? (reduceMotion ? 0.0 : 0.2) : 1.0)
                        .opacity(isHidden ? 0.0 : 1.0)
                }
                HStack(spacing: 5) {
                    Text(name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isHidden ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                        .lineLimit(1)
                    Text(valueText)
                        .font(.system(size: 13, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(isHidden ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86), value: metric)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(
                        isHidden
                            ? (isHovered ? Color.primary.opacity(isLight ? 0.04 : 0.06) : Color.clear)
                            : tint.opacity(activeFillOpacity)
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isHidden
                            ? (isHovered ? Color.primary.opacity(0.20) : hairline)
                            : tint.opacity(activeBorderOpacity),
                        lineWidth: 0.75
                    )
            )
            .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.84), value: isHidden)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
        }
        .buttonStyle(AnalyticsLegendPillButtonStyle(reduceMotion: reduceMotion))
        .onHover { isHovered = $0 }
    }
}

private struct AnalyticsFilterPopover: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Binding var filterClientId: String?
    @Binding var filterAutoOnly: Bool
    let accent: Color

    private var hasFilter: Bool {
        filterClientId != nil || filterAutoOnly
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
        let t = HVTheme(scheme: scheme, accent: accent)

        VStack(alignment: .leading, spacing: 10) {
            HVFilterPopoverHeader(showReset: hasFilter, accent: accent) {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                    filterClientId = nil
                    filterAutoOnly = false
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

            Rectangle()
                .fill(t.hairline)
                .frame(height: max(0.5, 1 / scale))
                .padding(.vertical, 2)

            HStack(spacing: 8) {
                PhosphorIcon(.lightning, size: 13, strokeWidth: 1.8, fillOpacity: filterAutoOnly ? 0.32 : 0.18)
                    .foregroundStyle(filterAutoOnly ? accent : .secondary)
                    .frame(width: 14, alignment: .center)
                Text("Auto-tracked only")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                Toggle("", isOn: $filterAutoOnly)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel("Auto-tracked only")
            }
            .padding(.horizontal, 4)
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
                isSelected: filterClientId == nil,
                accent: accent
            ) {
                filterClientId = nil
            }

            ForEach(displayedClients) { client in
                let label = client.isArchived ? "\(client.name) (Archived)" : client.name
                HVFilterOptionRow(
                    title: label,
                    colorHex: client.colorHex,
                    isSelected: filterClientId == client.id,
                    accent: accent
                ) {
                    filterClientId = client.id
                }
            }
        }
    }
}
