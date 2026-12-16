import SwiftUI
import AppKit
import HourhandCore

// MARK: - Hex Color Helper

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: UInt64
        switch cleaned.count {
        case 6:
            (r, g, b) = ((int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        case 3:
            (r, g, b) = (((int >> 8) & 0xF) * 17, ((int >> 4) & 0xF) * 17, (int & 0xF) * 17)
        default:
            (r, g, b) = (0, 122, 255)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0,
            opacity: 1.0
        )
    }

    /// Subtle luminous highlight tint for Apple Health / Screen Time style gradients
    static func clientRGB(hex: String) -> (r: Double, g: Double, b: Double) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: UInt64
        switch cleaned.count {
        case 6:
            (r, g, b) = ((int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        case 3:
            (r, g, b) = (((int >> 8) & 0xF) * 17, ((int >> 4) & 0xF) * 17, (int & 0xF) * 17)
        default:
            (r, g, b) = (0, 122, 255)
        }
        return (Double(r) / 255.0, Double(g) / 255.0, Double(b) / 255.0)
    }

    static func clientAccentBarGradient(hex: String) -> LinearGradient {
        let base = Color(hex: hex)
        let top = base.mix(with: .white, by: 0.16, in: .perceptual)

        let (r, g, b) = clientRGB(hex: hex)
        let nsColor = NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
        var h: CGFloat = 0
        var s: CGFloat = 0
        var br: CGFloat = 0
        var a: CGFloat = 0
        nsColor.getHue(&h, saturation: &s, brightness: &br, alpha: &a)

        let targetCoolHue: CGFloat = 0.62
        let rawDiff = targetCoolHue - h
        let wrappedDiff = rawDiff > 0.5 ? rawDiff - 1.0 : (rawDiff < -0.5 ? rawDiff + 1.0 : rawDiff)
        let shiftedHue = h + wrappedDiff * 0.06
        let coolerHue = shiftedHue < 0 ? shiftedHue + 1.0 : (shiftedHue >= 1.0 ? shiftedHue - 1.0 : shiftedHue)

        let bottom = Color(
            hue: Double(coolerHue),
            saturation: Double(min(1.0, s * 1.06)),
            brightness: Double(max(0.0, br * 0.86))
        )
        return LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
    }

    static func clientChartBarGradient(hex: String) -> LinearGradient {
        let (r, g, b) = clientRGB(hex: hex)
        let top = Color(.sRGB, red: min(1, r + (1 - r) * 0.20), green: min(1, g + (1 - g) * 0.20), blue: min(1, b + (1 - b) * 0.20), opacity: 1.0)
        let bottom = Color(.sRGB, red: r * 0.84, green: g * 0.84, blue: b * 0.84, opacity: 1.0)
        return LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
    }

    static func activeRowWashGradient(hex: String, isLight: Bool) -> LinearGradient {
        let base = Color(hex: hex)
        let neutralBacking = isLight ? Color.white : Color(hex: "#16171C")
        let leadColor = base.mix(with: neutralBacking, by: isLight ? 0.18 : 0.12, in: .perceptual)
            .opacity(isLight ? 0.14 : 0.20)
        let midColor = base.mix(with: neutralBacking, by: isLight ? 0.45 : 0.35, in: .perceptual)
            .opacity(isLight ? 0.08 : 0.10)
        let tailColor = neutralBacking.opacity(isLight ? 0.06 : 0.08)
        return LinearGradient(
            stops: [
                .init(color: leadColor, location: 0.0),
                .init(color: midColor, location: 0.48),
                .init(color: tailColor, location: 1.0)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

enum ClientColorPalette {
    static let presets: [(name: String, hex: String)] = [
        ("Ocean Cyan", "#00B4D8"),
        ("Cobalt", "#5C6BC0"),
        ("Sage", "#34C759"),
        ("Warm Amber", "#E5A93C"),
        ("Coral", "#FF6B6B"),
        ("Indigo", "#6366F1"),
        ("Rose", "#EC4899"),
        ("Slate", "#8E8E93")
    ]
}

// MARK: - Currency & Rate Parsing Helpers

@MainActor
enum AppCurrency {
    static func symbol(for code: String) -> String {
        HourhandFormatting.currencySymbol(for: code)
    }

    static func symbolImage(for code: String) -> String {
        switch code.uppercased() {
        case "EUR": return "eurosign.circle"
        case "GBP": return "sterlingsign.circle"
        case "JPY": return "yensign.circle"
        default: return "dollarsign.circle"
        }
    }

    static func format(_ amount: Double, code: String) -> String {
        HourhandFormatting.formatCurrency(amount, currencyCode: code)
    }

    static func formatWhole(_ amount: Double, code: String) -> String {
        HourhandFormatting.formatWholeCurrency(amount, currencyCode: code)
    }

    static func formatRate(_ rate: Double, code: String) -> String {
        HourhandFormatting.formatRate(rate, currencyCode: code)
    }

    static func formatShortRate(_ rate: Double, code: String) -> String {
        HourhandFormatting.formatShortRate(rate, currencyCode: code)
    }

    /// Parses a user-entered rate string (supports US and European decimal/thousands conventions).
    /// Returns nil if invalid, non-finite, or negative.
    static func parseRate(_ input: String) -> Double? {
        HourhandFormatting.parseRate(input)
    }
}

// MARK: - Duration Formatting

enum WHFormatting {
    /// Human-readable duration: "1 h 45 min", "30 min", "1 h", "<1 min", "0 min"
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0 min" }
        let clamped = min(Double(Int.max / 2), max(0, seconds))
        if clamped > 0 && clamped < 60 {
            return "<1 min"
        }
        let totalMinutes = Int(round(clamped / 60.0))
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        if h > 0 && m > 0 { return "\(h) h \(m) min" }
        if h > 0 { return "\(h) h" }
        return "\(m) min"
    }

    /// Compact hours label for chart axes and legends: "1 h 30 m", "4 h", "45 m", "<1 m", "0 m"
    static func shortHours(_ hours: Double) -> String {
        guard hours.isFinite else { return "0 m" }
        let clamped = min(Double(Int.max / 2) / 60.0, max(0, hours))
        let minutes = clamped * 60.0
        if minutes > 0 && minutes < 1.0 {
            return "<1 m"
        }
        let totalMinutes = Int(round(minutes))
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        if h > 0 && m > 0 { return "\(h) h \(m) m" }
        if h > 0 { return "\(h) h" }
        return "\(m) m"
    }
}

// MARK: - Native macOS 26 Theme Helpers

struct HVTheme {
    let scheme: ColorScheme
    var isTranslucent: Bool = false
    var accent: Color? = nil
    var isLight: Bool { scheme == .light }

    private var resolvedAccent: Color {
        if let accent { return accent }
        let raw = UserDefaults.standard.string(forKey: ThemeStorageKeys.selectedTheme) ?? AppTheme.aurora.rawValue
        return AppTheme.resolved(from: raw).accentColor(for: scheme)
    }

    /// Clear so ContentView's ThemeBackgroundView (MeshGradient or native System neutral) shines through every tab
    var canvasBg: Color { Color.clear }

    var text: Color { Color.primary }
    var text2: Color { Color.secondary }
    var text3: Color { Color.primary.opacity(isLight ? 0.54 : 0.55) }

    var cardBg: Color {
        if isTranslucent {
            return isLight
                ? Color.white.opacity(0.28)
                : Color.white.opacity(0.06)
        }
        return isLight
            ? Color.white.opacity(0.50)
            : Color.white.opacity(0.055)
    }
    var hairline: Color { Color.primary.opacity(isLight ? 0.10 : 0.095) }
    var border: Color { Color.primary.opacity(isLight ? 0.11 : 0.13) }
    var hover: Color { Color.primary.opacity(isLight ? 0.035 : 0.045) }
    var selected: Color { resolvedAccent.opacity(isLight ? 0.11 : 0.18) }
    var elev2: Color { Color.primary.opacity(isLight ? 0.05 : 0.07) }

    /// Active legend pill background (theme-adaptive accent tint)
    var legendPillActiveBg: Color {
        resolvedAccent.opacity(isLight ? 0.11 : 0.22)
    }

    var legendPillActiveBorder: Color {
        resolvedAccent.opacity(isLight ? 0.24 : 0.36)
    }

    var blue: Color { resolvedAccent }
    var green: Color { Color.green }
    var amber: Color { Color.orange }
    var rose: Color { Color.red }
}

// MARK: - Native Liquid Glass Modifiers (macOS 26+)

extension View {
    func hvGlassSurface(
        cornerRadius: CGFloat = 14,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return Group {
            if let tint {
                if interactive {
                    self.glassEffect(.regular.tint(tint).interactive(), in: shape)
                } else {
                    self.glassEffect(.regular.tint(tint), in: shape)
                }
            } else {
                if interactive {
                    self.glassEffect(.regular.interactive(), in: shape)
                } else {
                    self.glassEffect(.regular, in: shape)
                }
            }
        }
    }

    func hvElevatedCard(cornerRadius: CGFloat = 14) -> some View {
        modifier(HVElevatedCardModifier(cornerRadius: cornerRadius))
    }

    func hvGlassCapsule(
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        Group {
            if let tint {
                if interactive {
                    self.glassEffect(.regular.tint(tint).interactive(), in: .capsule)
                } else {
                    self.glassEffect(.regular.tint(tint), in: .capsule)
                }
            } else {
                if interactive {
                    self.glassEffect(.regular.interactive(), in: .capsule)
                } else {
                    self.glassEffect(.regular, in: .capsule)
                }
            }
        }
    }
}

private struct HVElevatedCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue
    @AppStorage(ThemeStorageKeys.translucentWindow) private var translucentWindow: Bool = false
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let activeTheme = AppTheme.resolved(from: selectedThemeRaw)
        let activeAccent = activeTheme.accentColor(for: scheme)
        let borderGradient = LinearGradient(
            stops: [
                .init(color: Color.white.opacity(scheme == .dark ? 0.22 : 0.65), location: 0.0),
                .init(color: Color.primary.opacity(scheme == .dark ? 0.08 : 0.14), location: 0.45),
                .init(color: Color.primary.opacity(scheme == .dark ? 0.04 : 0.08), location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )

        content
            .background {
                ZStack {
                    if translucentWindow {
                        shape.fill(.ultraThinMaterial)
                    }
                    shape.fill(
                        Color.white.opacity(
                            scheme == .light
                                ? (translucentWindow ? 0.30 : 0.50)
                                : (translucentWindow ? 0.05 : 0.06)
                        )
                    )
                    if activeTheme.isGradient {
                        shape.fill(activeAccent.opacity(scheme == .dark ? 0.045 : 0.025))
                    }
                }
            }
            .overlay(
                shape.strokeBorder(borderGradient, lineWidth: 0.5)
            )
    }
}

// MARK: - Native macOS 26 Liquid Glass UI Primitives

enum HVButtonStyle {
    case neutral
    case accent
    case danger
}

struct HVButton: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.controlActiveState) private var controlActiveState
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue
    let title: String
    var icon: PhosphorIconName? = nil
    var style: HVButtonStyle = .neutral
    var fullWidth: Bool = false
    var isDisabled: Bool = false
    var shortcut: KeyboardShortcut? = nil
    let action: () -> Void

    var body: some View {
        let activeTheme = AppTheme.resolved(from: selectedThemeRaw)
        let activeAccent = activeTheme.accentColor(for: scheme)
        Group {
            switch style {
            case .neutral:
                buttonLabel
                    .buttonStyle(.glass)
            case .accent:
                buttonLabel
                    .foregroundStyle(
                        isDisabled
                            ? Color.primary.opacity(0.45)
                            : activeTheme.prominentForeground(for: scheme, controlActiveState: controlActiveState)
                    )
                    .buttonStyle(.glassProminent)
                    .tint(activeAccent)
            case .danger:
                buttonLabel
                    .buttonStyle(.glass)
                    .tint(.red)
            }
        }
        .disabled(isDisabled)
    }

    @ViewBuilder
    private var buttonLabel: some View {
        if let shortcut {
            rawButton
                .keyboardShortcut(shortcut)
        } else {
            rawButton
        }
    }

    private var rawButton: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    PhosphorIcon(icon, size: 13.5, strokeWidth: 1.8)
                }
                Text(title)
                    .font(.system(size: 14, weight: .medium))
            }
            .frame(maxWidth: fullWidth ? .infinity : nil)
        }
    }
}

/// Subtle pill tag: accent-tinted for "Auto" entries, muted neutral for status tags like "Archived"
struct HVAutoTag: View {
    @Environment(\.colorScheme) private var scheme
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue
    var text: String = "Auto"

    private var isAutoAccent: Bool {
        text.caseInsensitiveCompare("Auto") == .orderedSame
    }

    var body: some View {
        let activeAccent = AppTheme.resolved(from: selectedThemeRaw).accentColor(for: scheme)
        let t = HVTheme(scheme: scheme, accent: activeAccent)
        let fill: Color = isAutoAccent
            ? activeAccent.opacity(t.isLight ? 0.11 : 0.16)
            : t.elev2
        let stroke: Color = isAutoAccent
            ? activeAccent.opacity(t.isLight ? 0.24 : 0.30)
            : t.hairline

        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isAutoAccent ? activeAccent : .secondary)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 1.5)
            .background(fill, in: Capsule())
            .overlay(Capsule().strokeBorder(stroke, lineWidth: 0.5))
    }
}

/// Crisp circular translucent badge with centered Phosphor Duotone icon for empty states.
struct HVEmptyStateIcon: View {
    @Environment(\.colorScheme) private var scheme
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue
    let icon: PhosphorIconName

    init(_ icon: PhosphorIconName) {
        self.icon = icon
    }

    var body: some View {
        let activeTheme = AppTheme.resolved(from: selectedThemeRaw)
        let accent = activeTheme.accentColor(for: scheme)
        let t = HVTheme(scheme: scheme, accent: accent)

        ZStack {
            Circle()
                .fill(.ultraThinMaterial)
                .frame(width: 48, height: 48)
            if activeTheme.isGradient {
                Circle()
                    .fill(accent.opacity(scheme == .dark ? 0.14 : 0.09))
                    .frame(width: 48, height: 48)
            }
            Circle()
                .strokeBorder(
                    activeTheme.isGradient
                        ? accent.opacity(scheme == .dark ? 0.24 : 0.20)
                        : t.hairline,
                    lineWidth: 0.75
                )
                .frame(width: 48, height: 48)
            PhosphorIcon(icon, size: 22, strokeWidth: 1.7, fillOpacity: 0.24)
                .foregroundStyle(activeTheme.isGradient ? accent.opacity(0.88) : Color.secondary)
        }
    }
}

// MARK: - Period Navigator Model & Shared Toolbar Pill (Analytics & Export)

enum PeriodScope: String, CaseIterable, Identifiable {
    case week = "Week"
    case month = "Month"
    case year = "Year"
    case allTime = "All time"
    case custom = "Custom"

    var id: String { rawValue }
}

struct PeriodNavigator: Equatable {
    var scope: PeriodScope = .month
    var anchorDate: Date = Date()
    var customStart: Date = Calendar.current.date(byAdding: .day, value: -14, to: Date()) ?? Date()
    var customEnd: Date = Date()

    var canStep: Bool {
        scope == .week || scope == .month || scope == .year
    }

    var jumpToCurrentLabel: String {
        switch scope {
        case .week: return "This Week"
        case .month: return "Current Month"
        case .year: return "This Year"
        case .allTime, .custom: return "Current Month"
        }
    }

    var dateInterval: (start: Date, end: Date) {
        let cal = Calendar.current
        switch scope {
        case .week:
            let start = cal.dateInterval(of: .weekOfYear, for: anchorDate)?.start ?? cal.startOfDay(for: anchorDate)
            let end = cal.date(byAdding: .day, value: 7, to: start) ?? start.addingTimeInterval(7 * 86400)
            return (start, end)
        case .month:
            let start = cal.dateInterval(of: .month, for: anchorDate)?.start ?? cal.startOfDay(for: anchorDate)
            let end = cal.date(byAdding: .month, value: 1, to: start) ?? start.addingTimeInterval(30 * 86400)
            return (start, end)
        case .year:
            let start = cal.dateInterval(of: .year, for: anchorDate)?.start ?? cal.startOfDay(for: anchorDate)
            let end = cal.date(byAdding: .year, value: 1, to: start) ?? start.addingTimeInterval(365 * 86400)
            return (start, end)
        case .allTime:
            return (Date.distantPast, Date.distantFuture)
        case .custom:
            let lo = cal.startOfDay(for: min(customStart, customEnd))
            let hiStart = cal.startOfDay(for: max(customStart, customEnd))
            let hiEnd = cal.date(byAdding: .day, value: 1, to: hiStart) ?? hiStart.addingTimeInterval(86400)
            return (lo, hiEnd)
        }
    }

    private static let shortMonthDay: DateFormatter = {
        let df = DateFormatter()
        df.timeZone = .autoupdatingCurrent
        df.dateFormat = "MMM d"
        return df
    }()

    private static let shortMonthDayYear: DateFormatter = {
        let df = DateFormatter()
        df.timeZone = .autoupdatingCurrent
        df.dateFormat = "MMM d, yyyy"
        return df
    }()

    private static let shortMonthYear: DateFormatter = {
        let df = DateFormatter()
        df.timeZone = .autoupdatingCurrent
        df.dateFormat = "MMM yyyy"
        return df
    }()

    private static let fullMonthYear: DateFormatter = {
        let df = DateFormatter()
        df.timeZone = .autoupdatingCurrent
        df.dateFormat = "MMMM yyyy"
        return df
    }()

    private static let dayOnly: DateFormatter = {
        let df = DateFormatter()
        df.timeZone = .autoupdatingCurrent
        df.dateFormat = "d"
        return df
    }()

    private static let yearOnly: DateFormatter = {
        let df = DateFormatter()
        df.timeZone = .autoupdatingCurrent
        df.dateFormat = "yyyy"
        return df
    }()

    var displayLabel: String {
        let cal = Calendar.current
        switch scope {
        case .week:
            let range = dateInterval
            let lastDay = cal.date(byAdding: .day, value: -1, to: range.end) ?? range.end
            return "\(Self.shortMonthDay.string(from: range.start)) – \(Self.shortMonthDayYear.string(from: lastDay))"
        case .month:
            return Self.fullMonthYear.string(from: anchorDate)
        case .year:
            return Self.yearOnly.string(from: anchorDate)
        case .allTime:
            return "All time"
        case .custom:
            let lo = min(customStart, customEnd)
            let hi = max(customStart, customEnd)
            return "\(Self.shortMonthDay.string(from: lo)) – \(Self.shortMonthDayYear.string(from: hi))"
        }
    }

    /// Compact label for the toolbar date navigator pill so it never overflows at 680px window width.
    var compactLabel: String {
        let cal = Calendar.current
        switch scope {
        case .week:
            let range = dateInterval
            let lastDay = cal.date(byAdding: .day, value: -1, to: range.end) ?? range.end
            if cal.isDate(range.start, equalTo: lastDay, toGranularity: .month) {
                return "\(Self.shortMonthDay.string(from: range.start))–\(Self.dayOnly.string(from: lastDay))"
            }
            return "\(Self.shortMonthDay.string(from: range.start))–\(Self.shortMonthDay.string(from: lastDay))"
        case .month:
            return Self.shortMonthYear.string(from: anchorDate)
        case .year:
            return Self.yearOnly.string(from: anchorDate)
        case .allTime:
            return "All time"
        case .custom:
            let lo = min(customStart, customEnd)
            let hi = max(customStart, customEnd)
            if cal.isDate(lo, equalTo: hi, toGranularity: .month) {
                return "\(Self.shortMonthDay.string(from: lo))–\(Self.dayOnly.string(from: hi))"
            }
            return "\(Self.shortMonthDay.string(from: lo))–\(Self.shortMonthDay.string(from: hi))"
        }
    }

    mutating func step(_ direction: Int) {
        let cal = Calendar.current
        switch scope {
        case .week:
            anchorDate = cal.date(byAdding: .weekOfYear, value: direction, to: anchorDate) ?? anchorDate
        case .month:
            anchorDate = cal.date(byAdding: .month, value: direction, to: anchorDate) ?? anchorDate
        case .year:
            anchorDate = cal.date(byAdding: .year, value: direction, to: anchorDate) ?? anchorDate
        case .allTime, .custom:
            break
        }
    }
}

/// Shared unified Liquid Glass date selector pill: [ ‹ | Dec 2026 ⌄ | › ]
struct WHPeriodNavigatorControl: View {
    @Binding var period: PeriodNavigator
    @Environment(\.colorScheme) private var scheme
    @State private var showCustomPopover = false
    @State private var hoverPrev = false
    @State private var hoverNext = false

    var body: some View {
        let hoverFill = Color.primary.opacity(scheme == .dark ? 0.10 : 0.07)

        HStack(spacing: 0) {
            Button {
                period.step(-1)
            } label: {
                PhosphorIcon(.caretLeft, size: 12, strokeWidth: 1.8)
                    .frame(width: 22, height: 22)
                    .background(
                        Circle()
                            .fill(hoverPrev && period.canStep ? hoverFill : .clear)
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!period.canStep)
            .opacity(period.canStep ? 1.0 : 0.35)
            .onHover { hoverPrev = $0 }
            .help("Previous \(period.scope.rawValue)")

            Rectangle()
                .fill(Color.primary.opacity(0.14))
                .frame(width: 0.5, height: 13)

            Menu {
                ForEach([PeriodScope.week, .month, .year, .allTime]) { scope in
                    Button {
                        period.scope = scope
                    } label: {
                        HStack {
                            Text(scope.rawValue)
                            if period.scope == scope {
                                PhosphorIcon.menuImage(.check, size: 12, strokeWidth: 1.9)
                            }
                        }
                    }
                }

                Button {
                    period.scope = .custom
                    showCustomPopover = true
                } label: {
                    HStack {
                        Text("Custom…")
                        if period.scope == .custom {
                            PhosphorIcon.menuImage(.check, size: 12, strokeWidth: 1.9)
                        }
                    }
                }

                Divider()

                Button(period.jumpToCurrentLabel) {
                    if period.scope == .allTime || period.scope == .custom {
                        period.scope = .month
                    }
                    period.anchorDate = Date()
                }
            } label: {
                HStack(spacing: 4) {
                    Text(period.compactLabel)
                        .font(.system(size: 13.5, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                    PhosphorIcon.menuImage(.caretDown, size: 10, strokeWidth: 1.8)
                        .foregroundStyle(.secondary)
                }
                .fixedSize()
                .frame(minWidth: 78, minHeight: 22)
                .padding(.horizontal, 6)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .popover(isPresented: $showCustomPopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Custom Date Range")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)

                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                        GridRow {
                            Text("From:")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                                .gridColumnAlignment(.trailing)
                            DatePicker("", selection: $period.customStart, displayedComponents: .date)
                                .labelsHidden()
                                .datePickerStyle(.compact)
                                .gridColumnAlignment(.leading)
                        }
                        GridRow {
                            Text("To:")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                            DatePicker("", selection: $period.customEnd, displayedComponents: .date)
                                .labelsHidden()
                                .datePickerStyle(.compact)
                        }
                    }

                    HStack {
                        Spacer()
                        HVButton(title: "Done", style: .accent, shortcut: .defaultAction) {
                            if period.customEnd < period.customStart {
                                let tmp = period.customStart
                                period.customStart = period.customEnd
                                period.customEnd = tmp
                            }
                            showCustomPopover = false
                        }
                    }
                }
                .padding(14)
                .frame(width: 240)
                .hvThemedPopoverBackground()
            }

            Rectangle()
                .fill(Color.primary.opacity(0.14))
                .frame(width: 0.5, height: 13)

            Button {
                period.step(1)
            } label: {
                PhosphorIcon(.caretRight, size: 12, strokeWidth: 1.8)
                    .frame(width: 22, height: 22)
                    .background(
                        Circle()
                            .fill(hoverNext && period.canStep ? hoverFill : .clear)
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!period.canStep)
            .opacity(period.canStep ? 1.0 : 0.35)
            .onHover { hoverNext = $0 }
            .help("Next \(period.scope.rawValue)")
        }
        .padding(.horizontal, 2)
        .fixedSize()
    }
}

// MARK: - Shared 1-Click Direct-Select Filter Popover Primitives

/// Standard 248pt filter popover header: "Filter" title + conditional theme-accent "Reset" button.
struct HVFilterPopoverHeader: View {
    let title: String
    let showReset: Bool
    let accent: Color
    let onReset: () -> Void

    init(title: String = "Filter", showReset: Bool, accent: Color, onReset: @escaping () -> Void) {
        self.title = title
        self.showReset = showReset
        self.accent = accent
        self.onReset = onReset
    }

    var body: some View {
        HStack(alignment: .center) {
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            if showReset {
                Button("Reset", action: onReset)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(accent)
                    .buttonStyle(.plain)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 4)
    }
}

/// Sleek 1-click direct-select filter row with colored dot or Phosphor icon, smooth hover pill,
/// and right-aligned Phosphor checkmark in the active theme accent.
struct HVFilterOptionRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    var colorHex: String? = nil
    var icon: PhosphorIconName = .tag
    let isSelected: Bool
    let accent: Color
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let colorHex {
                    ClientColorDot(hex: colorHex, size: 8)
                        .frame(width: 14, alignment: .center)
                } else {
                    PhosphorIcon(icon, size: 12.5, strokeWidth: 1.8)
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
                        .foregroundStyle(accent)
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
