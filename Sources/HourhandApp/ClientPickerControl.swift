import SwiftUI
import AppKit
import HourhandCore

// MARK: - Client Dot NSImage Cache (Retina-crisp for Native macOS Menus)

/// Generates and caches crisp, anti-aliased Retina `NSImage` colored dots for native macOS `Menu` items.
/// Uses `isTemplate = false` so client colors remain vivid inside `NSMenu` dropdowns without dismissing
/// parent popovers (such as `EntryEditorPopover`).
@MainActor
enum ClientDotImage {
    private static var colorCache: [String: NSImage] = [:]
    private static var neutralCache: [Int: NSImage] = [:]

    /// Returns a cached, anti-aliased Retina colored circle (`9x9pt` by default) with a subtle radial shine
    /// and `0.5pt` inner highlight ring.
    static func dot(hex: String, size: CGFloat = 9) -> NSImage {
        let normalizedHex = hex
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            .uppercased()
        let sizeKey = Int((size * 10).rounded())
        let cacheKey = "\(normalizedHex)@\(sizeKey)"
        if let cached = colorCache[cacheKey] {
            return cached
        }

        let (r, g, b) = Color.clientRGB(hex: hex)
        let baseColor = NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
        let shineColor = NSColor(
            srgbRed: min(1.0, r + (1.0 - r) * 0.36),
            green: min(1.0, g + (1.0 - g) * 0.36),
            blue: min(1.0, b + (1.0 - b) * 0.36),
            alpha: 1.0
        )

        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { bounds in
            guard let context = NSGraphicsContext.current else { return false }
            context.shouldAntialias = true
            context.imageInterpolation = .high

            let dotRect = bounds.insetBy(dx: 0.25, dy: 0.25)
            let circlePath = NSBezierPath(ovalIn: dotRect)

            // Vivid base fill
            baseColor.setFill()
            circlePath.fill()

            // Subtle upper-left radial specular shine
            NSGraphicsContext.saveGraphicsState()
            circlePath.addClip()
            if let gradient = NSGradient(
                starting: shineColor.withAlphaComponent(0.68),
                ending: baseColor.withAlphaComponent(0.0)
            ) {
                let shineCenter = NSPoint(
                    x: dotRect.midX - dotRect.width * 0.18,
                    y: dotRect.midY + dotRect.height * 0.20
                )
                gradient.draw(
                    fromCenter: shineCenter,
                    radius: 0,
                    toCenter: NSPoint(x: dotRect.midX, y: dotRect.midY),
                    radius: dotRect.width * 0.58,
                    options: []
                )
            }
            NSGraphicsContext.restoreGraphicsState()

            // Subtle 0.5pt inner highlight ring
            let innerRingRect = dotRect.insetBy(dx: 0.5, dy: 0.5)
            let innerRing = NSBezierPath(ovalIn: innerRingRect)
            innerRing.lineWidth = 0.5
            NSColor.white.withAlphaComponent(0.34).setStroke()
            innerRing.stroke()

            // Faint edge definition so light hues stay crisp against both light and dark menus
            let edgeRing = NSBezierPath(ovalIn: dotRect.insetBy(dx: 0.25, dy: 0.25))
            edgeRing.lineWidth = 0.5
            NSColor.black.withAlphaComponent(0.11).setStroke()
            edgeRing.stroke()

            return true
        }

        image.isTemplate = false
        colorCache[cacheKey] = image
        return image
    }

    /// Returns a cached neutral template ring for "All Clients" menu items that adapts automatically
    /// to menu appearance and hover highlight.
    static func allClientsDot(size: CGFloat = 9) -> NSImage {
        let sizeKey = Int((size * 10).rounded())
        if let cached = neutralCache[sizeKey] {
            return cached
        }

        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { bounds in
            guard let context = NSGraphicsContext.current else { return false }
            context.shouldAntialias = true
            context.imageInterpolation = .high

            let ringRect = bounds.insetBy(dx: 1.0, dy: 1.0)
            let ringPath = NSBezierPath(ovalIn: ringRect)
            ringPath.lineWidth = 1.15
            NSColor.labelColor.withAlphaComponent(0.72).setStroke()
            ringPath.stroke()

            return true
        }

        image.isTemplate = true
        neutralCache[sizeKey] = image
        return image
    }
}

// MARK: - Client Menu Label Formatting

@MainActor
enum ClientMenuFormatting {
    /// Formats a compact rate suffix such as "$150/hr" or "$150.50/hr". Returns `nil` when rate <= 0.
    static func rateSuffix(for rate: Double, currencyCode: String? = nil) -> String? {
        guard rate > 0 else { return nil }
        let code = currencyCode ?? HourhandFormatting.activeCurrencyCode
        let symbol = AppCurrency.symbol(for: code)
        if rate.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(symbol)\(Int(rate))/hr"
        }
        return String(format: "%@%.2f/hr", symbol, rate)
    }

    /// Formats a client menu item title such as "Acme Corp — $150/hr".
    static func menuTitle(
        for client: Client,
        currencyCode: String? = nil,
        showRate: Bool = true
    ) -> String {
        let baseName = client.isArchived ? "\(client.name) (Archived)" : client.name
        guard showRate, let suffix = rateSuffix(for: client.defaultHourlyRate, currencyCode: currencyCode) else {
            return baseName
        }
        return "\(baseName) — \(suffix)"
    }
}

// MARK: - SwiftUI Client Color Dot

/// Crisp 8x8 client color circle with subtle radial shine and inner highlight ring for trigger pills.
struct ClientColorDot: View {
    let hex: String?
    var size: CGFloat = 8

    var body: some View {
        if let hex {
            let base = Color(hex: hex)
            Circle()
                .fill(base)
                .overlay(
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color.white.opacity(0.42),
                                    Color.white.opacity(0.0)
                                ],
                                center: UnitPoint(x: 0.30, y: 0.26),
                                startRadius: 0,
                                endRadius: size * 0.65
                            )
                        )
                )
                .overlay(
                    Circle()
                        .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.5)
                        .padding(0.25)
                )
                .overlay(
                    Circle()
                        .strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5)
                )
                .frame(width: size, height: size)
        } else {
            Circle()
                .fill(Color.secondary.opacity(0.14))
                .overlay(
                    Circle()
                        .strokeBorder(Color.secondary.opacity(0.55), lineWidth: 1.1)
                )
                .frame(width: size, height: size)
        }
    }
}

// MARK: - Reusable Client Menu Items (Toolbar Filters & Quick-Start Context Menus)

/// Reusable native macOS `Menu` / `contextMenu` items listing clients with vivid colored dots,
/// optional hourly rate suffixes, and native macOS checkmarks (`✓`) for active/selected items.
struct ClientFilterMenuItems: View {
    private enum Mode {
        case selection(
            selectedId: Binding<String?>,
            nilLabel: String?,
            onSelect: ((Client?) -> Void)?
        )
        case action(
            activeClientIds: Set<String>,
            onSelect: (Client) -> Void
        )
    }

    let clients: [Client]
    let currencyCode: String?
    let showRates: Bool
    private let mode: Mode

    /// Selection/filter mode with optional "All Clients" (`nil`) choice.
    init(
        clients: [Client],
        selection: Binding<String?>,
        allLabel: String? = "All Clients",
        currencyCode: String? = nil,
        showRates: Bool = true,
        onSelect: ((Client?) -> Void)? = nil
    ) {
        self.clients = clients
        self.currencyCode = currencyCode
        self.showRates = showRates
        self.mode = .selection(selectedId: selection, nilLabel: allLabel, onSelect: onSelect)
    }

    /// Non-optional selection mode for single-client pickers.
    init(
        clients: [Client],
        selection: Binding<String>,
        currencyCode: String? = nil,
        showRates: Bool = true,
        onSelect: ((Client) -> Void)? = nil
    ) {
        let optionalBinding = Binding<String?>(
            get: { selection.wrappedValue.isEmpty ? nil : selection.wrappedValue },
            set: { newValue in
                if let newValue {
                    selection.wrappedValue = newValue
                }
            }
        )
        self.clients = clients
        self.currencyCode = currencyCode
        self.showRates = showRates
        self.mode = .selection(
            selectedId: optionalBinding,
            nilLabel: nil,
            onSelect: onSelect.map { callback in { client in if let client { callback(client) } } }
        )
    }

    /// Action mode for right-click Play menus and quick-start menus.
    /// Pass `activeClientIds` to show native macOS checkmarks next to currently running clients.
    init(
        clients: [Client],
        activeClientIds: Set<String> = [],
        currencyCode: String? = nil,
        showRates: Bool = true,
        onSelect: @escaping (Client) -> Void
    ) {
        self.clients = clients
        self.currencyCode = currencyCode
        self.showRates = showRates
        self.mode = .action(activeClientIds: activeClientIds, onSelect: onSelect)
    }

    @ViewBuilder
    var body: some View {
        let activeList = clients.filter { !$0.isArchived }
        let archivedList = clients.filter { $0.isArchived }

        switch mode {
        case .selection(let selectedId, let nilLabel, let onSelect):
            if let nilLabel {
                Toggle(
                    isOn: Binding(
                        get: { selectedId.wrappedValue == nil },
                        set: { _ in
                            if selectedId.wrappedValue != nil {
                                selectedId.wrappedValue = nil
                                onSelect?(nil)
                            }
                        }
                    )
                ) {
                    Label {
                        Text(nilLabel)
                    } icon: {
                        Image(nsImage: ClientDotImage.allClientsDot())
                            .renderingMode(.template)
                    }
                }

                if !clients.isEmpty {
                    Divider()
                }
            }

            ForEach(activeList) { client in
                selectionItem(for: client, selectedId: selectedId, onSelect: onSelect)
            }

            if !activeList.isEmpty && !archivedList.isEmpty {
                Divider()
            }

            ForEach(archivedList) { client in
                selectionItem(for: client, selectedId: selectedId, onSelect: onSelect)
            }

        case .action(let activeClientIds, let onSelect):
            ForEach(activeList) { client in
                actionItem(for: client, activeClientIds: activeClientIds, onSelect: onSelect)
            }

            if !activeList.isEmpty && !archivedList.isEmpty {
                Divider()
            }

            ForEach(archivedList) { client in
                actionItem(for: client, activeClientIds: activeClientIds, onSelect: onSelect)
            }
        }
    }

    @ViewBuilder
    private func selectionItem(
        for client: Client,
        selectedId: Binding<String?>,
        onSelect: ((Client?) -> Void)?
    ) -> some View {
        Toggle(
            isOn: Binding(
                get: { selectedId.wrappedValue == client.id },
                set: { _ in
                    if selectedId.wrappedValue != client.id {
                        selectedId.wrappedValue = client.id
                        onSelect?(client)
                    }
                }
            )
        ) {
            Label {
                Text(
                    ClientMenuFormatting.menuTitle(
                        for: client,
                        currencyCode: currencyCode,
                        showRate: showRates
                    )
                )
            } icon: {
                Image(nsImage: ClientDotImage.dot(hex: client.colorHex))
            }
        }
    }

    @ViewBuilder
    private func actionItem(
        for client: Client,
        activeClientIds: Set<String>,
        onSelect: @escaping (Client) -> Void
    ) -> some View {
        let title = ClientMenuFormatting.menuTitle(
            for: client,
            currencyCode: currencyCode,
            showRate: showRates
        )
        if activeClientIds.isEmpty {
            Button {
                onSelect(client)
            } label: {
                Label {
                    Text(title)
                } icon: {
                    Image(nsImage: ClientDotImage.dot(hex: client.colorHex))
                }
            }
        } else {
            Toggle(
                isOn: Binding(
                    get: { activeClientIds.contains(client.id) },
                    set: { _ in onSelect(client) }
                )
            ) {
                Label {
                    Text(title)
                } icon: {
                    Image(nsImage: ClientDotImage.dot(hex: client.colorHex))
                }
            }
        }
    }
}

// MARK: - Client Picker Control

/// Reusable, native macOS client selector pill backed by a native `Menu` so it works cleanly inside
/// already-open popovers (like `EntryEditorPopover`) without dismissing them.
struct ClientPickerControl: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeStorageKeys.selectedTheme) private var selectedThemeRaw: String = AppTheme.aurora.rawValue
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    let clients: [Client]
    @Binding private var selection: String?
    let nilLabel: String?
    let currencyCode: String?
    let showRates: Bool
    let placeholder: String
    let fullWidth: Bool
    let onSelect: ((Client?) -> Void)?

    // MARK: - String ID Initializers (Primary Hourhand Model)

    /// Single-client selector bound to a non-optional `Client.id` (`String`).
    init(
        clients: [Client],
        selection: Binding<String>,
        currencyCode: String? = nil,
        showRates: Bool = true,
        placeholder: String = "Select Client",
        fullWidth: Bool = true,
        onSelect: ((Client) -> Void)? = nil
    ) {
        self.clients = clients
        self._selection = Binding<String?>(
            get: { selection.wrappedValue.isEmpty ? nil : selection.wrappedValue },
            set: { newValue in
                if let newValue {
                    selection.wrappedValue = newValue
                }
            }
        )
        self.nilLabel = nil
        self.currencyCode = currencyCode
        self.showRates = showRates
        self.placeholder = placeholder
        self.fullWidth = fullWidth
        self.onSelect = onSelect.map { callback in { client in if let client { callback(client) } } }
    }

    /// Optional-client selector bound to `String?` with an optional "All Clients" (`nil`) choice.
    init(
        clients: [Client],
        selection: Binding<String?>,
        nilLabel: String? = "All Clients",
        currencyCode: String? = nil,
        showRates: Bool = true,
        placeholder: String = "Select Client",
        fullWidth: Bool = true,
        onSelect: ((Client?) -> Void)? = nil
    ) {
        self.clients = clients
        self._selection = selection
        self.nilLabel = nilLabel
        self.currencyCode = currencyCode
        self.showRates = showRates
        self.placeholder = placeholder
        self.fullWidth = fullWidth
        self.onSelect = onSelect
    }

    // MARK: - UUID Convenience Initializers

    /// Single-client selector bound to a non-optional `UUID` (matched against `Client.id`).
    init(
        clients: [Client],
        selection: Binding<UUID>,
        currencyCode: String? = nil,
        showRates: Bool = true,
        placeholder: String = "Select Client",
        fullWidth: Bool = true,
        onSelect: ((Client) -> Void)? = nil
    ) {
        self.clients = clients
        self._selection = Binding<String?>(
            get: {
                let target = selection.wrappedValue.uuidString
                return clients.first(where: { $0.id.caseInsensitiveCompare(target) == .orderedSame })?.id ?? target
            },
            set: { newValue in
                if let newValue, let parsed = UUID(uuidString: newValue) {
                    selection.wrappedValue = parsed
                }
            }
        )
        self.nilLabel = nil
        self.currencyCode = currencyCode
        self.showRates = showRates
        self.placeholder = placeholder
        self.fullWidth = fullWidth
        self.onSelect = onSelect.map { callback in { client in if let client { callback(client) } } }
    }

    /// Optional-client selector bound to `UUID?` with an optional "All Clients" (`nil`) choice.
    init(
        clients: [Client],
        selection: Binding<UUID?>,
        nilLabel: String? = "All Clients",
        currencyCode: String? = nil,
        showRates: Bool = true,
        placeholder: String = "Select Client",
        fullWidth: Bool = true,
        onSelect: ((Client?) -> Void)? = nil
    ) {
        self.clients = clients
        self._selection = Binding<String?>(
            get: {
                guard let target = selection.wrappedValue?.uuidString else { return nil }
                return clients.first(where: { $0.id.caseInsensitiveCompare(target) == .orderedSame })?.id ?? target
            },
            set: { newValue in
                if let newValue {
                    selection.wrappedValue = UUID(uuidString: newValue)
                } else {
                    selection.wrappedValue = nil
                }
            }
        )
        self.nilLabel = nilLabel
        self.currencyCode = currencyCode
        self.showRates = showRates
        self.placeholder = placeholder
        self.fullWidth = fullWidth
        self.onSelect = onSelect
    }

    // MARK: - Derived State

    private var selectedClient: Client? {
        guard let selection else { return nil }
        return clients.first(where: { $0.id == selection })
    }

    private var displayTitle: String {
        if let selectedClient {
            return selectedClient.isArchived ? "\(selectedClient.name) (Archived)" : selectedClient.name
        }
        if selection == nil, let nilLabel {
            return nilLabel
        }
        return placeholder
    }

    private var isDisabled: Bool {
        clients.isEmpty && nilLabel == nil
    }

    // MARK: - Body

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let activeAccent = AppTheme.resolved(from: selectedThemeRaw).accentColor(for: scheme)
        let borderOpacity: Double = scheme == .dark
            ? (isHovered ? 0.24 : 0.14)
            : (isHovered ? 0.18 : 0.10)

        Menu {
            ClientFilterMenuItems(
                clients: clients,
                selection: $selection,
                allLabel: nilLabel,
                currencyCode: currencyCode,
                showRates: showRates,
                onSelect: onSelect
            )
        } label: {
            HStack(spacing: 7) {
                ClientColorDot(hex: selectedClient?.colorHex, size: 8)

                Text(displayTitle)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if fullWidth {
                    Spacer(minLength: 6)
                }

                PhosphorIcon(.caretUpDown, size: 11, strokeWidth: 1.85)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .frame(maxWidth: fullWidth ? .infinity : nil, alignment: .leading)
            .background(
                shape.fill(hvPopoverFieldFill(scheme: scheme, isFocused: isFocused, isHovered: isHovered))
            )
            .overlay(
                shape.strokeBorder(
                    isFocused ? activeAccent.opacity(0.85) : Color.primary.opacity(borderOpacity),
                    lineWidth: isFocused ? 1.5 : 1
                )
            )
            .contentShape(shape)
        }
        .frame(maxWidth: fullWidth ? .infinity : nil, alignment: .leading)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .focused($isFocused)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.5 : 1.0)
        .onHover { hovering in
            isHovered = hovering
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: isHovered)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: isFocused)
        .accessibilityLabel(displayTitle)
    }
}
