import SwiftUI

// MARK: - Persistence Keys

enum ThemeStorageKeys {
    static let selectedTheme = "hourhand.selectedTheme"
    static let animateBackground = "hourhand.animateBackground"
    static let appearanceMode = "hourhand.appearanceMode"
    static let translucentWindow = "translucentWindow"
    static let matchAppIconToTheme = "hourhand.matchAppIconToTheme"
}

@MainActor
enum AppIconManager {
    static func apply(theme: AppTheme, matchTheme: Bool) {
        guard matchTheme else {
            NSApplication.shared.applicationIconImage = nil
            NSApp.dockTile.display()
            return
        }
        if let url = Bundle.main.url(forResource: theme.rawValue, withExtension: "png", subdirectory: "ThemeIcons"),
           let image = NSImage(contentsOf: url) {
            NSApplication.shared.applicationIconImage = image
        } else {
            NSApplication.shared.applicationIconImage = nil
        }
        NSApp.dockTile.display()
    }

    static func applyFromDefaults() {
        let defaults = UserDefaults.standard
        let themeRaw = defaults.string(forKey: ThemeStorageKeys.selectedTheme) ?? AppTheme.aurora.rawValue
        let matchTheme: Bool = (defaults.object(forKey: ThemeStorageKeys.matchAppIconToTheme) as? Bool) ?? true
        apply(theme: AppTheme.resolved(from: themeRaw), matchTheme: matchTheme)
    }
}

enum AppAppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    static func resolved(from rawValue: String) -> AppAppearanceMode {
        AppAppearanceMode(rawValue: rawValue) ?? .system
    }
}

// MARK: - Curated Apple-Grade App Themes

enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    case aurora
    case ocean
    case dusk
    case forest
    case warmSand
    case system

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .aurora: return "Aurora"
        case .ocean: return "Ocean"
        case .dusk: return "Dusk"
        case .forest: return "Forest"
        case .warmSand: return "Warm Sand"
        case .system: return "System"
        }
    }

    var isGradient: Bool {
        self != .system
    }

    static func resolved(from rawValue: String) -> AppTheme {
        if rawValue == "transparent" {
            return .system
        }
        return AppTheme(rawValue: rawValue) ?? .aurora
    }

    /// Theme-coordinated accent color for `.tint(...)`, sidebar icons, switches, and primary controls.
    func accentColor(for scheme: ColorScheme) -> Color {
        switch (self, scheme) {
        case (.aurora, .dark):   return Color(hex: "#38BDF8")
        case (.aurora, _):       return Color(hex: "#0284C7")
        case (.ocean, .dark):    return Color(hex: "#3B82F6")
        case (.ocean, _):        return Color(hex: "#2563EB")
        case (.dusk, .dark):     return Color(hex: "#F472B6")
        case (.dusk, _):         return Color(hex: "#DB2777")
        case (.forest, .dark):   return Color(hex: "#34D399")
        case (.forest, _):       return Color(hex: "#059669")
        case (.warmSand, .dark): return Color(hex: "#F59E0B")
        case (.warmSand, _):     return Color(hex: "#B45309")
        case (.system, .dark):   return Color(hex: "#F5F5F7")
        case (.system, _):       return Color(hex: "#16171B")
        }
    }

    /// Adaptive high-contrast foreground for text/icons placed over a prominent accent fill.
    /// When the window is inactive, macOS dims prominent button fills to neutral gray, so
    /// fall back to legible adaptive `Color.primary.opacity(0.82)` instead of dark-on-dark ink.
    func prominentForeground(
        for scheme: ColorScheme,
        controlActiveState: ControlActiveState = .key
    ) -> Color {
        if controlActiveState == .inactive {
            return Color.primary.opacity(0.82)
        }
        switch (self, scheme) {
        case (.aurora, .dark), (.forest, .dark), (.dusk, .dark), (.warmSand, .dark):
            return Color(hex: "#08121A")
        case (.system, .dark):
            return Color(hex: "#111215")
        case (.system, _):
            return Color.white
        default:
            return Color.white
        }
    }

    /// Whisper-light ~5% theme tint over the translucent behind-window sidebar so desktop wallpaper
    /// shines through like native macOS Liquid Glass while harmonizing with the MeshGradient detail pane.
    func sidebarTint(for scheme: ColorScheme) -> Color {
        switch (self, scheme) {
        case (.aurora, .dark):   return Color(hex: "#38BDF8").opacity(0.055)
        case (.aurora, _):       return Color(hex: "#38BDF8").opacity(0.05)
        case (.ocean, .dark):    return Color(hex: "#3B82F6").opacity(0.055)
        case (.ocean, _):        return Color(hex: "#3B82F6").opacity(0.05)
        case (.dusk, .dark):     return Color(hex: "#F472B6").opacity(0.055)
        case (.dusk, _):         return Color(hex: "#F472B6").opacity(0.05)
        case (.forest, .dark):   return Color(hex: "#34D399").opacity(0.055)
        case (.forest, _):       return Color(hex: "#34D399").opacity(0.05)
        case (.warmSand, .dark): return Color(hex: "#F59E0B").opacity(0.055)
        case (.warmSand, _):     return Color(hex: "#F59E0B").opacity(0.05)
        case (.system, _): return .clear
        }
    }

    /// 3×3 row-major MeshGradient color grid, strictly analogous and perceptually calibrated
    /// for museum-grade silk depth in Dark and Light appearances (deep velvet base + 2–3 harmonious tones).
    func meshColors(for scheme: ColorScheme) -> [Color] {
        switch (self, scheme) {
        // MARK: Aurora (Default) — Velvet midnight indigo + serene sapphire & glacier teal
        case (.aurora, .dark):
            return [
                Color(hex: "#080C18"), Color(hex: "#0D253F"), Color(hex: "#143A52"),
                Color(hex: "#0B172B"), Color(hex: "#15465E"), Color(hex: "#1B355C"),
                Color(hex: "#070A14"), Color(hex: "#0C1B30"), Color(hex: "#10162C")
            ]
        case (.aurora, _):
            return [
                Color(hex: "#EBF4FC"), Color(hex: "#DDF0F6"), Color(hex: "#E2EBFB"),
                Color(hex: "#F2F7FC"), Color(hex: "#E3F2F7"), Color(hex: "#E9EEFB"),
                Color(hex: "#F6F9FC"), Color(hex: "#EBF3F9"), Color(hex: "#EFF2FA")
            ]

        // MARK: Ocean — Abyssal marine navy + deep pelagic cerulean & soft coastal aqua
        case (.ocean, .dark):
            return [
                Color(hex: "#060D1A"), Color(hex: "#0B294A"), Color(hex: "#0E425C"),
                Color(hex: "#081930"), Color(hex: "#113F63"), Color(hex: "#14526E"),
                Color(hex: "#050B14"), Color(hex: "#091E36"), Color(hex: "#0A243B")
            ]
        case (.ocean, _):
            return [
                Color(hex: "#E4F4F7"), Color(hex: "#DFF0FA"), Color(hex: "#DCF2F5"),
                Color(hex: "#EEF7FB"), Color(hex: "#E3F2FA"), Color(hex: "#E2F4F4"),
                Color(hex: "#F4F9FC"), Color(hex: "#E9F3F9"), Color(hex: "#EDF6FA")
            ]

        // MARK: Dusk — Velvet plum-obsidian + twilight aubergine & soft rose-amethyst
        case (.dusk, .dark):
            return [
                Color(hex: "#120C1E"), Color(hex: "#2C1842"), Color(hex: "#451F4A"),
                Color(hex: "#1B112B"), Color(hex: "#3F204F"), Color(hex: "#59294B"),
                Color(hex: "#0E0A16"), Color(hex: "#221430"), Color(hex: "#321933")
            ]
        case (.dusk, _):
            return [
                Color(hex: "#F9EDF2"), Color(hex: "#F5E1EC"), Color(hex: "#EFE3F7"),
                Color(hex: "#FAF2F5"), Color(hex: "#F7E6F0"), Color(hex: "#F5E7F4"),
                Color(hex: "#F9F4F6"), Color(hex: "#F4EAF0"), Color(hex: "#F2ECF7")
            ]

        // MARK: Forest — Velvet pine-obsidian + deep cedar-emerald & soft sunlit moss
        case (.forest, .dark):
            return [
                Color(hex: "#08120E"), Color(hex: "#0E3328"), Color(hex: "#184537"),
                Color(hex: "#0B1E18"), Color(hex: "#164636"), Color(hex: "#224E3B"),
                Color(hex: "#070F0C"), Color(hex: "#0E241C"), Color(hex: "#122B22")
            ]
        case (.forest, _):
            return [
                Color(hex: "#E5F4EC"), Color(hex: "#EAF5EA"), Color(hex: "#E2F2EC"),
                Color(hex: "#F1F8F3"), Color(hex: "#E7F4EC"), Color(hex: "#E6F3EE"),
                Color(hex: "#F6FAF7"), Color(hex: "#ECF5EF"), Color(hex: "#EEF7F2")
            ]

        // MARK: Warm Sand — Espresso velvet + burnished bronze & soft champagne amber
        case (.warmSand, .dark):
            return [
                Color(hex: "#140F0B"), Color(hex: "#2F2116"), Color(hex: "#4A3320"),
                Color(hex: "#1E1610"), Color(hex: "#452F1E"), Color(hex: "#573824"),
                Color(hex: "#100C09"), Color(hex: "#261B13"), Color(hex: "#332318")
            ]
        case (.warmSand, _):
            return [
                Color(hex: "#F8EEDF"), Color(hex: "#FAF2E3"), Color(hex: "#F5E6D6"),
                Color(hex: "#FBF6ED"), Color(hex: "#F8EFE0"), Color(hex: "#F7EBDD"),
                Color(hex: "#FAF6F0"), Color(hex: "#F5ECE0"), Color(hex: "#F8F2E8")
            ]

        // MARK: System — Refined obsidian-slate / silver-pearl neutral
        case (.system, .dark):
            return Array(repeating: Color(hex: "#18191D"), count: 9)
        case (.system, _):
            return Array(repeating: Color(hex: "#F5F6F8"), count: 9)
        }
    }

    /// Harmonious luminous tone for the single soft drifting radial light bloom layered above the mesh.
    func bloomColor(for scheme: ColorScheme) -> Color {
        switch (self, scheme) {
        case (.aurora, .dark):   return Color(hex: "#38BDF8")
        case (.aurora, _):       return Color(hex: "#7DD3FC")
        case (.ocean, .dark):    return Color(hex: "#38B2D8")
        case (.ocean, _):        return Color(hex: "#67E8F9")
        case (.dusk, .dark):     return Color(hex: "#E879A9")
        case (.dusk, _):         return Color(hex: "#F9A8D4")
        case (.forest, .dark):   return Color(hex: "#34D399")
        case (.forest, _):       return Color(hex: "#6EE7B7")
        case (.warmSand, .dark): return Color(hex: "#F5B971")
        case (.warmSand, _):     return Color(hex: "#FCD39D")
        case (.system, _):       return .clear
        }
    }

    /// Slightly more saturated analogous 3×3 colors for compact circular Settings swatches so each theme reads clearly at small sizes.
    func swatchColors(for scheme: ColorScheme) -> [Color] {
        switch (self, scheme) {
        case (.aurora, .dark):
            return [
                Color(hex: "#0A1020"), Color(hex: "#123457"), Color(hex: "#1C5070"),
                Color(hex: "#0E203B"), Color(hex: "#1E5F80"), Color(hex: "#25487A"),
                Color(hex: "#080D1A"), Color(hex: "#102642"), Color(hex: "#151E3B")
            ]
        case (.aurora, _):
            return [
                Color(hex: "#D2E8FA"), Color(hex: "#BCE5F0"), Color(hex: "#C7DBF8"),
                Color(hex: "#E2EFFA"), Color(hex: "#C8E8F2"), Color(hex: "#D3DFF9"),
                Color(hex: "#ECF4FA"), Color(hex: "#D4E6F4"), Color(hex: "#DCE4F7")
            ]
        case (.ocean, .dark):
            return [
                Color(hex: "#081224"), Color(hex: "#103966"), Color(hex: "#14597A"),
                Color(hex: "#0B2445"), Color(hex: "#175685"), Color(hex: "#1B6D91"),
                Color(hex: "#060F1C"), Color(hex: "#0D2A4A"), Color(hex: "#0F3352")
            ]
        case (.ocean, _):
            return [
                Color(hex: "#C4EAF0"), Color(hex: "#BCE2F8"), Color(hex: "#B8E8EE"),
                Color(hex: "#DAEFF9"), Color(hex: "#C6E6F8"), Color(hex: "#C4ECEC"),
                Color(hex: "#E8F5FA"), Color(hex: "#D0E8F5"), Color(hex: "#DAEFF8")
            ]
        case (.dusk, .dark):
            return [
                Color(hex: "#181029"), Color(hex: "#3D225C"), Color(hex: "#5E2B66"),
                Color(hex: "#25173B"), Color(hex: "#572C6E"), Color(hex: "#783766"),
                Color(hex: "#130D1F"), Color(hex: "#301C45"), Color(hex: "#452347")
            ]
        case (.dusk, _):
            return [
                Color(hex: "#F4D5E2"), Color(hex: "#EEBFD8"), Color(hex: "#E0C6F2"),
                Color(hex: "#F6E0EA"), Color(hex: "#F0CBE0"), Color(hex: "#ECD0EC"),
                Color(hex: "#F4E8EE"), Color(hex: "#EBD5E3"), Color(hex: "#E7DAF2")
            ]
        case (.forest, .dark):
            return [
                Color(hex: "#0A1A14"), Color(hex: "#144738"), Color(hex: "#215E4B"),
                Color(hex: "#0F2B22"), Color(hex: "#1E5E49"), Color(hex: "#2F6B51"),
                Color(hex: "#091510"), Color(hex: "#133328"), Color(hex: "#193B2F")
            ]
        case (.forest, _):
            return [
                Color(hex: "#C6EAD7"), Color(hex: "#D2ECD4"), Color(hex: "#BFE7D8"),
                Color(hex: "#DFF2E5"), Color(hex: "#CBEBD9"), Color(hex: "#CAE9DE"),
                Color(hex: "#EBF6EE"), Color(hex: "#D6ECE0"), Color(hex: "#DCEFE6")
            ]
        case (.warmSand, .dark):
            return [
                Color(hex: "#1C150F"), Color(hex: "#422E1F"), Color(hex: "#66462C"),
                Color(hex: "#2B1F16"), Color(hex: "#5E4029"), Color(hex: "#754C31"),
                Color(hex: "#17110D"), Color(hex: "#36261B"), Color(hex: "#473122")
            ]
        case (.warmSand, _):
            return [
                Color(hex: "#F2DCBE"), Color(hex: "#F6E5C6"), Color(hex: "#ECCFB2"),
                Color(hex: "#F6EBDA"), Color(hex: "#F3DFC2"), Color(hex: "#F0D8BF"),
                Color(hex: "#F4ECE0"), Color(hex: "#ECDCC6"), Color(hex: "#F2E6D4")
            ]
        case (.system, .dark):
            return Array(repeating: Color(hex: "#18191D"), count: 9)
        case (.system, _):
            return Array(repeating: Color(hex: "#F5F6F8"), count: 9)
        }
    }
    /// Harmonious opaque window backing color for Full Screen so AppKit never exposes a black strip
    /// behind the auto-hiding menu bar or split-view edges.
    func fullScreenWindowBackingColor(for scheme: ColorScheme) -> NSColor {
        switch (self, scheme) {
        case (.aurora, .dark):   return NSColor(Color(hex: "#080C18"))
        case (.aurora, _):       return NSColor(Color(hex: "#EBF4FC"))
        case (.ocean, .dark):    return NSColor(Color(hex: "#060D1A"))
        case (.ocean, _):        return NSColor(Color(hex: "#E4F4F7"))
        case (.dusk, .dark):     return NSColor(Color(hex: "#120C1E"))
        case (.dusk, _):         return NSColor(Color(hex: "#F9EDF2"))
        case (.forest, .dark):   return NSColor(Color(hex: "#08120E"))
        case (.forest, _):       return NSColor(Color(hex: "#E5F4EC"))
        case (.warmSand, .dark): return NSColor(Color(hex: "#140F0B"))
        case (.warmSand, _):     return NSColor(Color(hex: "#F8EEDF"))
        case (.system, .dark):   return NSColor(Color(hex: "#16171C"))
        case (.system, _):       return NSColor(Color(hex: "#F5F6F8"))
        }
    }

    /// Two harmonious signature colors for the translucent theme-tinted popover & sheet backdrop wash.
    func popoverTintColors(for scheme: ColorScheme) -> (Color, Color) {
        switch (self, scheme) {
        case (.aurora, .dark):   return (Color(hex: "#15465E"), Color(hex: "#38BDF8"))
        case (.aurora, _):       return (Color(hex: "#7DD3FC"), Color(hex: "#93C5FD"))
        case (.ocean, .dark):    return (Color(hex: "#0E4D72"), Color(hex: "#38B2D8"))
        case (.ocean, _):        return (Color(hex: "#67E8F9"), Color(hex: "#60A5FA"))
        case (.dusk, .dark):     return (Color(hex: "#451F4A"), Color(hex: "#F472B6"))
        case (.dusk, _):         return (Color(hex: "#F9A8D4"), Color(hex: "#D8B4FE"))
        case (.forest, .dark):   return (Color(hex: "#164636"), Color(hex: "#34D399"))
        case (.forest, _):       return (Color(hex: "#6EE7B7"), Color(hex: "#86EFAC"))
        case (.warmSand, .dark): return (Color(hex: "#573824"), Color(hex: "#F59E0B"))
        case (.warmSand, _):     return (Color(hex: "#FCD39D"), Color(hex: "#FDE68A"))
        case (.system, _):       return (.clear, .clear)
        }
    }
}

// MARK: - Window Full-Screen Environment & Lifecycle Tracker

private struct IsWindowFullScreenKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var isWindowFullScreen: Bool {
        get { self[IsWindowFullScreenKey.self] }
        set { self[IsWindowFullScreenKey.self] = newValue }
    }
}

@MainActor
final class WindowFullScreenTracker: ObservableObject {
    @Published private(set) var isFullScreen: Bool = false

    func setFullScreen(_ value: Bool) {
        guard isFullScreen != value else { return }
        isFullScreen = value
    }
}

struct WindowFullScreenObserver: NSViewRepresentable {
    let tracker: WindowFullScreenTracker

    func makeNSView(context: Context) -> ObserverView {
        ObserverView(tracker: tracker)
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.tracker = tracker
        nsView.syncWindowAttachmentIfNeeded()
    }

    final class ObserverView: NSView {
        weak var tracker: WindowFullScreenTracker?
        private weak var observedWindow: NSWindow?

        init(tracker: WindowFullScreenTracker) {
            self.tracker = tracker
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attachToCurrentWindow()
        }

        func syncWindowAttachmentIfNeeded() {
            if observedWindow !== window {
                attachToCurrentWindow()
            }
        }

        private func attachToCurrentWindow() {
            let center = NotificationCenter.default
            if let previous = observedWindow {
                center.removeObserver(self, name: NSWindow.willEnterFullScreenNotification, object: previous)
                center.removeObserver(self, name: NSWindow.didEnterFullScreenNotification, object: previous)
                center.removeObserver(self, name: NSWindow.willExitFullScreenNotification, object: previous)
                center.removeObserver(self, name: NSWindow.didExitFullScreenNotification, object: previous)
            }
            observedWindow = window
            guard let window else { return }

            let initial = window.styleMask.contains(.fullScreen)
            DispatchQueue.main.async { [weak self] in
                self?.tracker?.setFullScreen(initial)
            }

            center.addObserver(self, selector: #selector(handleWillEnterFullScreen), name: NSWindow.willEnterFullScreenNotification, object: window)
            center.addObserver(self, selector: #selector(handleDidEnterFullScreen), name: NSWindow.didEnterFullScreenNotification, object: window)
            center.addObserver(self, selector: #selector(handleWillExitFullScreen), name: NSWindow.willExitFullScreenNotification, object: window)
            center.addObserver(self, selector: #selector(handleDidExitFullScreen), name: NSWindow.didExitFullScreenNotification, object: window)
        }

        @objc private func handleWillEnterFullScreen(_ notification: Notification) {
            tracker?.setFullScreen(true)
        }

        @objc private func handleDidEnterFullScreen(_ notification: Notification) {
            let isFS = observedWindow?.styleMask.contains(.fullScreen) ?? true
            tracker?.setFullScreen(isFS)
        }

        @objc private func handleWillExitFullScreen(_ notification: Notification) {
            tracker?.setFullScreen(false)
        }

        @objc private func handleDidExitFullScreen(_ notification: Notification) {
            let isFS = observedWindow?.styleMask.contains(.fullScreen) ?? false
            tracker?.setFullScreen(isFS)
        }
    }
}

// MARK: - Window Translucency Configurator

struct WindowTranslucencyConfigurator: NSViewRepresentable {
    var isFullScreen: Bool = false
    var fullScreenBackingColor: NSColor = .windowBackgroundColor

    func makeNSView(context: Context) -> TranslucencyTrackingView {
        TranslucencyTrackingView()
    }

    func updateNSView(_ nsView: TranslucencyTrackingView, context: Context) {
        nsView.isFullScreen = isFullScreen
        nsView.fullScreenBackingColor = fullScreenBackingColor
        nsView.applyWindowTranslucency()
    }

    final class TranslucencyTrackingView: NSView {
        var isFullScreen: Bool = false
        var fullScreenBackingColor: NSColor = .windowBackgroundColor

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyWindowTranslucency()
        }

        func applyWindowTranslucency() {
            guard let window else { return }
            if window.isOpaque {
                window.isOpaque = false
            }
            let targetColor: NSColor = isFullScreen ? fullScreenBackingColor : .clear
            if window.backgroundColor != targetColor {
                window.backgroundColor = targetColor
            }
        }
    }
}

// MARK: - Behind-Window Translucent Glass Backdrop

private struct BehindWindowGlassView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var state: NSVisualEffectView.State = .followsWindowActiveState

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = state
        view.autoresizingMask = [.width, .height]
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = .behindWindow
        nsView.state = state
    }
}

// MARK: - Translucent Theme-Tinted Popover & Sheet Backdrop

/// Shared soft translucent fill for text inputs, pickers, and steppers inside popovers so controls
/// never render as pitch-black boxes over translucent glass.
func hvPopoverFieldFill(
    scheme: ColorScheme,
    isFocused: Bool = false,
    isHovered: Bool = false
) -> Color {
    if scheme == .light {
        if isFocused { return Color.white.opacity(0.68) }
        if isHovered { return Color.white.opacity(0.58) }
        return Color.white.opacity(0.50)
    } else {
        if isFocused { return Color.white.opacity(0.115) }
        if isHovered { return Color.white.opacity(0.09) }
        return Color.white.opacity(0.07)
    }
}

private struct ThemedPopoverBackgroundModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue

    func body(content: Content) -> some View {
        let activeTheme = AppTheme.resolved(from: selectedThemeRaw)
        let activeAccent = activeTheme.accentColor(for: scheme)
        let (tintStart, tintEnd) = activeTheme.popoverTintColors(for: scheme)
        let isLight = scheme == .light

        content
            .tint(activeAccent)
            .presentationBackground {
                ZStack {
                    // Real behind-window frosted glass so the active canvas/rows softly show through
                    BehindWindowGlassView(material: .popover, state: .active)

                    // Subtle active-theme signature gradient wash (clean neutral glass for System)
                    if activeTheme.isGradient {
                        LinearGradient(
                            colors: [
                                tintStart.opacity(isLight ? 0.13 : 0.19),
                                tintEnd.opacity(isLight ? 0.10 : 0.14)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    }

                    // Gentle luminous lift so dark popovers never collapse to pitch-black
                    LinearGradient(
                        colors: isLight
                            ? [Color.white.opacity(0.24), Color.white.opacity(0.12)]
                            : [Color.white.opacity(0.055), Color.white.opacity(0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
    }
}

extension View {
    /// Applies Hourhand's translucent frosted glass + active-theme tint wash to any `.popover` or `.sheet`.
    func hvThemedPopoverBackground() -> some View {
        modifier(ThemedPopoverBackgroundModifier())
    }
}

/// Adaptive sidebar/window glass backdrop:
/// - In windowed Translucent Window mode OR windowed System theme: renders ultra-transparent
///   behind-window vibrancy so desktop wallpaper shines through.
/// - In macOS Full Screen (where behind-window vibrancy has no desktop wallpaper and blurs pitch-black):
///   smoothly transitions to the full-opacity theme canvas (full MeshGradient for colored themes,
///   or a refined obsidian/alabaster surface for System) with zero black void.
/// - In opaque gradient themes (Aurora, Ocean, Dusk, Forest, Warm Sand): seamlessly carries the
///   active full-window MeshGradient theme across the sidebar with a subtle tonal depth shift.
struct WindowGlassBackdrop: View {
    var material: NSVisualEffectView.Material = .hudWindow
    var state: NSVisualEffectView.State = .followsWindowActiveState

    @Environment(\.isWindowFullScreen) private var isWindowFullScreen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue
    @AppStorage(ThemeStorageKeys.animateBackground) private var animateBackground: Bool = true
    @AppStorage(ThemeStorageKeys.translucentWindow) private var translucentWindow: Bool = false

    var body: some View {
        let activeTheme = AppTheme.resolved(from: selectedThemeRaw)
        let useBehindWindowGlass = !isWindowFullScreen && (translucentWindow || !activeTheme.isGradient)

        ZStack {
            if useBehindWindowGlass {
                BehindWindowGlassView(material: material, state: state)
                    .transition(.opacity)
            } else {
                ThemeBackgroundView(
                    theme: activeTheme,
                    animateBackground: animateBackground,
                    translucentWindow: false,
                    isSidebar: true
                )
                .transition(.opacity)
            }
        }
        .ignoresSafeArea(.all)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: useBehindWindowGlass)
    }
}

// MARK: - Procedural 128×128 Monochrome Noise Dither Tile

private enum NoiseDitherTile {
    static let image: Image = {
        let size = 128
        var bytes = [UInt8](repeating: 0, count: size * size)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        for i in 0..<bytes.count {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            bytes[i] = UInt8(truncatingIfNeeded: state)
        }
        let colorSpace = CGColorSpaceCreateDeviceGray()
        if let provider = CGDataProvider(data: Data(bytes) as CFData),
           let cgImage = CGImage(
               width: size,
               height: size,
               bitsPerComponent: 8,
               bitsPerPixel: 8,
               bytesPerRow: size,
               space: colorSpace,
               bitmapInfo: CGBitmapInfo(rawValue: 0),
               provider: provider,
               decode: nil,
               shouldInterpolate: false,
               intent: .defaultIntent
           ) {
            return Image(decorative: cgImage, scale: 1.0)
        }
        return Image(nsImage: NSImage(size: NSSize(width: 1, height: 1)))
    }()
}

// MARK: - Full-Window MeshGradient Background View

struct ThemeBackgroundView: View {
    let theme: AppTheme
    let animateBackground: Bool
    var translucentWindow: Bool = false
    var isSidebar: Bool = false

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isWindowFullScreen) private var isWindowFullScreen

    private var effectiveTranslucent: Bool {
        translucentWindow && !isWindowFullScreen
    }

    private var useStaticRestPose: Bool {
        effectiveTranslucent || !animateBackground || reduceMotion
    }

    private var shouldAnimate: Bool {
        !effectiveTranslucent
            && theme.isGradient
            && animateBackground
            && !reduceMotion
            && controlActiveState != .inactive
            && scenePhase != .background
    }

    /// Builds a left-edge continuation 3×3 palette for the sidebar whose right border
    /// (indices 2, 5, 8) matches the detail canvas's left border (indices 0, 3, 6) seamlessly.
    private static func sidebarMeshColors(from palette: [Color]) -> [Color] {
        guard palette.count >= 9 else { return palette }
        let c0 = palette[0], c1 = palette[1]
        let c3 = palette[3], c4 = palette[4]
        let c6 = palette[6], c7 = palette[7]

        return [
            c0, c0.mix(with: c1, by: 0.18, in: .perceptual), c0,
            c3, c3.mix(with: c4, by: 0.18, in: .perceptual), c3,
            c6, c6.mix(with: c7, by: 0.18, in: .perceptual), c6
        ]
    }

    var body: some View {
        let baseNeutral = scheme == .light ? Color(hex: "#F5F6F8") : Color(hex: "#18191D")
        let palette = theme.meshColors(for: scheme)
        let resolvedMeshColors = isSidebar ? Self.sidebarMeshColors(from: palette) : palette

        ZStack {
            if effectiveTranslucent {
                BehindWindowGlassView(material: .hudWindow, state: .followsWindowActiveState)
                    .transition(.opacity)
            } else if !theme.isGradient {
                // Refined obsidian (dark) / alabaster (light) surface for System theme
                // — prevents any black void in Full Screen while maintaining native calm.
                LinearGradient(
                    colors: scheme == .dark
                        ? [Color(hex: "#1A1B20"), Color(hex: "#141519")]
                        : [Color(hex: "#F8F8FA"), Color(hex: "#F1F2F6")],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .transition(.opacity)

                if isSidebar {
                    (scheme == .dark ? Color.black.opacity(0.14) : Color.black.opacity(0.035))
                        .transition(.opacity)
                }
            } else {
                baseNeutral
                    .transition(.opacity)
            }

            if theme.isGradient {
                AnimatedMeshLayer(
                    colors: resolvedMeshColors,
                    bloomColor: theme.bloomColor(for: scheme),
                    bloomOpacity: scheme == .dark ? 0.16 : 0.18,
                    shouldAnimate: shouldAnimate,
                    useStaticRestPose: useStaticRestPose,
                    isSidebar: isSidebar
                )
                .opacity(effectiveTranslucent ? (scheme == .dark ? 0.32 : 0.28) : 1.0)
                .transition(.opacity)

                // Ultra-fine tiled 128×128 monochrome film-grain dither to eliminate 8-bit banding
                NoiseDitherTile.image
                    .resizable(resizingMode: .tile)
                    .opacity(effectiveTranslucent ? 0.008 : 0.015)
                    .blendMode(.overlay)
                    .transition(.opacity)
            }

            // Calibrated legibility scrims & radial atmospheric vignette:
            // whisper-light (~4–6%) in translucent/transparent mode so desktop wallpaper visibly shines through
            // like the sidebar; sculptural depth in normal mode while keeping center text razor-sharp.
            if effectiveTranslucent {
                LinearGradient(
                    colors: scheme == .dark
                        ? [Color(hex: "#0A0B10").opacity(0.04), Color(hex: "#0A0B10").opacity(0.06)]
                        : [Color.white.opacity(0.04), Color.white.opacity(0.06)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .transition(.opacity)
            } else if theme.isGradient {
                LinearGradient(
                    colors: scheme == .dark
                        ? [Color(hex: "#080A10").opacity(0.08), Color(hex: "#080A10").opacity(0.16)]
                        : [Color.white.opacity(0.16), Color.white.opacity(0.26)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .transition(.opacity)

                if isSidebar {
                    // Subtle 4–6% tonal depth shift so the sidebar feels gently recessed yet seamlessly unified
                    (scheme == .dark ? Color.black.opacity(0.055) : Color.black.opacity(0.04))
                        .transition(.opacity)
                } else {
                    RadialGradient(
                        stops: [
                            .init(color: .clear, location: 0.45),
                            .init(
                                color: scheme == .dark
                                    ? Color(hex: "#05070D").opacity(0.14)
                                    : Color(hex: "#0F172A").opacity(0.04),
                                location: 1.0
                            )
                        ],
                        center: UnitPoint(x: 0.42, y: 0.5),
                        startRadius: 60,
                        endRadius: 720
                    )
                    .transition(.opacity)
                }
            }
        }
        .ignoresSafeArea(.all)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: theme)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: scheme)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: effectiveTranslucent)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Isolated GPU-Accelerated Animated Mesh Leaf

private struct AnimatedMeshLayer: View {
    let colors: [Color]
    let bloomColor: Color
    let bloomOpacity: Double
    let shouldAnimate: Bool
    let useStaticRestPose: Bool
    var isSidebar: Bool = false

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)

            if shouldAnimate {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: false)) { timeline in
                    meshContent(at: timeline.date.timeIntervalSinceReferenceDate, width: w, height: h)
                }
            } else {
                meshContent(at: 0, width: w, height: h)
            }
        }
    }

    @ViewBuilder
    private func meshContent(at t: TimeInterval, width w: CGFloat, height h: CGFloat) -> some View {
        // Crisp 240×160 GPU texture upscaled via CoreAnimation keeps animation effortless
        // while preserving silky perceptual gradients with zero banding.
        let texW: CGFloat = 240
        let texH: CGFloat = 160
        let resolvedT = useStaticRestPose ? 0 : t
        let bloomDiameter = max(w, h) * 0.92
        let bloomPos = Self.bloomPosition(at: resolvedT, size: CGSize(width: w, height: h))

        ZStack(alignment: .topLeading) {
            MeshGradient(
                width: 3,
                height: 3,
                points: isSidebar ? Self.sidebarPoints3x3(at: resolvedT) : Self.silkyPoints3x3(at: resolvedT),
                colors: colors,
                smoothsColors: true,
                colorSpace: .perceptual
            )
            .frame(width: texW, height: texH)
            .drawingGroup(opaque: true)
            .scaleEffect(x: w / texW, y: h / texH, anchor: .topLeading)
            .frame(width: w, height: h, alignment: .topLeading)

            if !isSidebar {
                // Single soft, wide radial light bloom with smooth Gaussian-like multi-stop falloff
                // (avoids expensive per-frame 120px GPU blur passes while preserving calm silk luminance).
                Circle()
                    .fill(
                        RadialGradient(
                            stops: [
                                .init(color: bloomColor.opacity(0.90), location: 0.0),
                                .init(color: bloomColor.opacity(0.66), location: 0.22),
                                .init(color: bloomColor.opacity(0.38), location: 0.45),
                                .init(color: bloomColor.opacity(0.16), location: 0.68),
                                .init(color: bloomColor.opacity(0.04), location: 0.86),
                                .init(color: .clear, location: 1.0)
                            ],
                            center: .center,
                            startRadius: 0,
                            endRadius: bloomDiameter * 0.5
                        )
                    )
                    .frame(width: bloomDiameter, height: bloomDiameter)
                    .opacity(bloomOpacity)
                    .position(bloomPos)
            }
        }
        .frame(width: w, height: h, alignment: .topLeading)
        .clipped()
    }

    /// Strictly non-folding 3×3 control points on a serene ~10.5s cycle.
    /// - Center point (index 4) glides in a gentle elliptical orbit (rx = 0.14, ry = 0.12) around (0.5, 0.5).
    /// - Edge midpoints (1, 3, 5, 7) glide ±0.085–0.09 along their respective edges, guaranteeing
    ///   every patch stays convex and silky without ever pinching, creasing, or twisting.
    private static func silkyPoints3x3(at t: TimeInterval) -> [SIMD2<Float>] {
        let omega = (2.0 * Double.pi) / 10.5 // ~10.5s serene orbit

        let centerX = Float(0.50 + 0.14 * cos(omega * t))
        let centerY = Float(0.50 + 0.12 * sin(omega * t + 0.35))

        let topMidX    = Float(0.50 + 0.09 * sin(omega * t * 0.87 + 0.4))
        let bottomMidX = Float(0.50 + 0.09 * cos(omega * t * 0.93 + 1.8))
        let leftMidY   = Float(0.50 + 0.085 * cos(omega * t * 0.83 + 1.1))
        let rightMidY  = Float(0.50 + 0.085 * sin(omega * t * 0.91 + 2.5))

        return [
            SIMD2(0.0, 0.0), SIMD2(topMidX, 0.0), SIMD2(1.0, 0.0),
            SIMD2(0.0, leftMidY), SIMD2(centerX, centerY), SIMD2(1.0, rightMidY),
            SIMD2(0.0, 1.0), SIMD2(bottomMidX, 1.0), SIMD2(1.0, 1.0)
        ]
    }

    /// Seam-locked 3×3 control points for the sidebar whose right-edge midpoint (`rightMidY`)
    /// tracks the detail canvas's `leftMidY` identically in lockstep.
    private static func sidebarPoints3x3(at t: TimeInterval) -> [SIMD2<Float>] {
        let omega = (2.0 * Double.pi) / 10.5

        let seamY      = Float(0.50 + 0.085 * cos(omega * t * 0.83 + 1.1))
        let leftMidY   = Float(0.50 + 0.075 * sin(omega * t * 0.79 + 0.6))
        let centerX    = Float(0.50 + 0.10 * cos(omega * t + 0.2))
        let centerY    = Float(0.50 + 0.10 * sin(omega * t + 0.35))
        let topMidX    = Float(0.50 + 0.08 * sin(omega * t * 0.87 + 0.9))
        let bottomMidX = Float(0.50 + 0.08 * cos(omega * t * 0.93 + 2.1))

        return [
            SIMD2(0.0, 0.0), SIMD2(topMidX, 0.0), SIMD2(1.0, 0.0),
            SIMD2(0.0, leftMidY), SIMD2(centerX, centerY), SIMD2(1.0, seamY),
            SIMD2(0.0, 1.0), SIMD2(bottomMidX, 1.0), SIMD2(1.0, 1.0)
        ]
    }

    /// Slow, gentle drift for the single atmospheric light bloom across the top/corner (~13.5s cycle).
    private static func bloomPosition(at t: TimeInterval, size: CGSize) -> CGPoint {
        let omega = (2.0 * Double.pi) / 13.5
        let xFraction = 0.62 + 0.22 * cos(omega * t + 0.4)
        let yFraction = 0.18 + 0.10 * sin(omega * t * 0.85 + 1.1)
        return CGPoint(x: size.width * xFraction, y: size.height * yFraction)
    }
}
