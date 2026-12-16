import AppKit
import SwiftUI

// MARK: - Phosphor Duotone Icon Catalog

/// Gallery-grade Phosphor Duotone 256x256 vector icon set tailored for Hourhand.
///
/// Every enclosed icon renders two crisp layers that inherit ambient `.foregroundStyle` and macOS vibrancy:
/// 1. A subtle duotone interior geometric fill (`fillOpacity`, default `0.22`) that glows softly over frosted glass.
/// 2. An optically weighted rounded stroke (`1.80pt` at 15–16pt sidebar size, `1.85pt` at 13–14pt toolbar size)
///    for ultra-high legibility across Dark, Light, and Translucent themes.
enum PhosphorIconName: String, CaseIterable, Hashable, Sendable {
    // Sidebar
    case clock
    case listChecks
    case tag
    case briefcase
    case export
    case share
    case chartBar
    case gearSix

    // Timer & Actions
    case plus
    case minus
    case play
    case pause
    case stop
    case funnel
    case copy
    case check
    case trash
    case pencilSimple
    case arrowCounterClockwise
    case magnifyingGlass
    case x
    case arrowUpRight
    case dotsSixVertical

    // Navigation & Chevrons
    case caretLeft
    case caretRight
    case caretDown
    case caretUp
    case caretUpDown
    case sidebarSimple

    // Charts & Metadata
    case chartLineUp
    case chartBarHorizontal
    case chartPie
    case currencyDollar
    case calendar
    case lightning
    case archive
    case folder
    case shieldCheck
    case sun
    case moon
    case monitor
    case sparkles

    // Additional Hourhand UI icons
    case timer
    case downloadSimple
    case slidersHorizontal
    case eyeSlash
    case cloudArrowUp
    case checkSquare
    case list
    case circle

    /// Whether this icon supports a solid-silhouette `filled: true` variant (e.g. Apple-native timer controls).
    var supportsSolidFill: Bool {
        switch self {
        case .play, .pause, .stop, .circle, .lightning, .moon, .sparkles:
            return true
        default:
            return false
        }
    }

    /// Whether the duotone interior fill uses even-odd winding (e.g. gear center hole, tag punch-out).
    var usesEvenOddDuotoneFill: Bool {
        switch self {
        case .gearSix, .tag:
            return true
        default:
            return false
        }
    }

    /// Renders a resolution-independent macOS `NSImage` for native `Menu` items, `NSMenuItem`, or `MenuBarExtra`.
    /// When `tint` is `nil`, the returned image is a template image (`isTemplate = true`) whose alpha channel
    /// preserves the duotone fill/stroke contrast automatically in Light, Dark, and highlighted menu states.
    func nsImage(
        size: CGFloat = 15,
        strokeWidth: CGFloat = 1.8,
        fillOpacity: Double = 0.22,
        filled: Bool = false,
        tint: NSColor? = nil
    ) -> NSImage {
        PhosphorIcon.nsImage(
            self,
            size: size,
            strokeWidth: strokeWidth,
            fillOpacity: fillOpacity,
            filled: filled,
            tint: tint
        )
    }
}

// MARK: - SwiftUI View & Shapes

/// Renders a two-layer Phosphor Duotone vector icon scaled cleanly from its 256x256 grid to any size,
/// inheriting ambient `.foregroundStyle`, tint, and macOS Liquid Glass vibrancy automatically.
struct PhosphorIcon: View {
    let name: PhosphorIconName
    let size: CGFloat
    let strokeWidth: CGFloat
    let fillOpacity: Double
    let filled: Bool

    init(
        _ name: PhosphorIconName,
        size: CGFloat = 15,
        strokeWidth: CGFloat = 1.8,
        fillOpacity: Double = 0.22,
        filled: Bool = false
    ) {
        self.name = name
        self.size = size
        self.strokeWidth = strokeWidth
        self.fillOpacity = fillOpacity
        self.filled = filled
    }

    /// Optically tuned stroke width in points for razor-sharp legibility over Dark, Light, and frosted glass:
    /// - <=1.45pt at <=10.5pt compact carets/indicators
    /// - ~1.55pt at 11–12.5pt compact controls
    /// - ~1.78pt at 13–14.5pt toolbar sizes
    /// - ~1.80pt at 15–17pt sidebar sizes
    /// - smoothly scaled upward above 17pt for display and empty-state icons
    static func opticalStrokeWidth(for size: CGFloat, baseStrokeWidth: CGFloat) -> CGFloat {
        guard size > 0 else { return baseStrokeWidth }
        // Normalize standard caller defaults (1.78–1.86) to 1.8 so callers passing 1.85 don't double-scale.
        let normalizedBase = (baseStrokeWidth >= 1.78 && baseStrokeWidth <= 1.86) ? 1.8 : baseStrokeWidth
        let ratio = normalizedBase / 1.8
        let opticalBase: CGFloat
        if size <= 10.5 {
            opticalBase = 1.35
        } else if size <= 12.5 {
            opticalBase = 1.55
        } else if size <= 14.5 {
            opticalBase = 1.78
        } else if size <= 17.0 {
            opticalBase = 1.80
        } else {
            opticalBase = 1.80 * pow(size / 16.0, 0.35)
        }
        let scaled = opticalBase * ratio
        if size <= 10.5 {
            return min(scaled, 1.45)
        }
        return scaled
    }

    var body: some View {
        let shouldSolidFill = filled && name.supportsSolidFill
        let resolvedStroke = Self.opticalStrokeWidth(for: size, baseStrokeWidth: strokeWidth)
        let strokeInset: CGFloat = shouldSolidFill ? 0 : resolvedStroke * 0.5

        ZStack {
            if shouldSolidFill {
                PhosphorLayerShape(name: name, layer: .solidOverride, inset: 0)
                    .fill()
            } else {
                if fillOpacity > 0 {
                    PhosphorLayerShape(name: name, layer: .duotoneFill, inset: strokeInset)
                        .fill(style: FillStyle(eoFill: name.usesEvenOddDuotoneFill))
                        .opacity(fillOpacity)
                }

                PhosphorLayerShape(name: name, layer: .solidAccent, inset: strokeInset)
                    .fill()

                PhosphorLayerShape(name: name, layer: .stroke, inset: strokeInset)
                    .stroke(
                        style: StrokeStyle(
                            lineWidth: resolvedStroke,
                            lineCap: .round,
                            lineJoin: .round
                        )
                    )
            }
        }
        .frame(width: size, height: size)
    }

    /// Renders a resolution-independent `NSImage` for native macOS `Menu` items, `NSMenuItem`, or `MenuBarExtra`.
    /// When `tint` is `nil`, the image is configured as a template image (`isTemplate = true`), preserving
    /// both the duotone interior tint and crisp foreground stroke via alpha modulation.
    static func nsImage(
        _ name: PhosphorIconName,
        size: CGFloat = 15,
        strokeWidth: CGFloat = 1.8,
        fillOpacity: Double = 0.22,
        filled: Bool = false,
        tint: NSColor? = nil
    ) -> NSImage {
        let clampedSize = max(1, size)
        let shouldSolidFill = filled && name.supportsSolidFill
        let resolvedStroke = opticalStrokeWidth(for: clampedSize, baseStrokeWidth: strokeWidth)
        let strokeInset: CGFloat = shouldSolidFill ? 0 : resolvedStroke * 0.5
        let geometry = PhosphorPathCache.geometry(for: name)

        let image = NSImage(
            size: NSSize(width: clampedSize, height: clampedSize),
            flipped: true
        ) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }

            let available = max(1, min(bounds.width, bounds.height) - strokeInset * 2.0)
            let scale = available / 256.0
            let dx = bounds.minX + (bounds.width - 256.0 * scale) * 0.5
            let dy = bounds.minY + (bounds.height - 256.0 * scale) * 0.5

            var transform = CGAffineTransform(translationX: dx, y: dy)
                .scaledBy(x: scale, y: scale)

            // Use dynamic `NSColor.labelColor` (alpha 1.0) paired with `isTemplate = true`:
            // - When AppKit/SwiftUI honors template rendering, the alpha channel drives tinting identically.
            // - When SwiftUI's macOS 26 `Menu` bridge rasterizes without template tinting, `labelColor`
            //   still resolves to crisp white in Dark Mode and crisp black in Light Mode.
            let baseColor = tint ?? NSColor.labelColor
            let cgColor = baseColor.cgColor

            context.saveGState()
            context.setAllowsAntialiasing(true)
            context.setShouldAntialias(true)

            if shouldSolidFill, let solidPath = geometry.solidOverridePath ?? geometry.duotoneFillPath,
               let scaled = solidPath.copy(using: &transform) {
                context.addPath(scaled)
                context.setFillColor(cgColor)
                context.fillPath()
            } else {
                if fillOpacity > 0, let fillPath = geometry.duotoneFillPath,
                   let scaledFill = fillPath.copy(using: &transform) {
                    context.addPath(scaledFill)
                    context.setFillColor(baseColor.withAlphaComponent(CGFloat(fillOpacity)).cgColor)
                    if name.usesEvenOddDuotoneFill {
                        context.fillPath(using: .evenOdd)
                    } else {
                        context.fillPath()
                    }
                }

                if let accentPath = geometry.solidAccentPath,
                   let scaledAccent = accentPath.copy(using: &transform) {
                    context.addPath(scaledAccent)
                    context.setFillColor(cgColor)
                    context.fillPath()
                }

                if let strokePath = geometry.strokePath,
                   let scaledStroke = strokePath.copy(using: &transform) {
                    context.addPath(scaledStroke)
                    context.setStrokeColor(cgColor)
                    context.setLineWidth(resolvedStroke)
                    context.setLineCap(.round)
                    context.setLineJoin(.round)
                    context.strokePath()
                }
            }

            context.restoreGState()
            return true
        }

        image.isTemplate = (tint == nil)
        return image
    }

    /// Convenience SwiftUI `Image` backed by a template `NSImage` for use inside native macOS `Menu` items
    /// and macOS 26 toolbar `Menu` labels.
    static func menuImage(
        _ name: PhosphorIconName,
        size: CGFloat = 14,
        strokeWidth: CGFloat = 1.8,
        fillOpacity: Double = 0.22,
        filled: Bool = false,
        tint: NSColor? = nil
    ) -> Image {
        Image(
            nsImage: nsImage(
                name,
                size: size,
                strokeWidth: strokeWidth,
                fillOpacity: fillOpacity,
                filled: filled,
                tint: tint
            )
        )
        .renderingMode(tint == nil ? .template : .original)
    }

    /// Crisp template `Image` tuned for macOS 26 Liquid Glass toolbar `Menu` labels.
    static func toolbarImage(
        _ name: PhosphorIconName,
        size: CGFloat = 14.5,
        strokeWidth: CGFloat = 1.8,
        fillOpacity: Double = 0.24,
        filled: Bool = false,
        tint: NSColor? = nil
    ) -> Image {
        menuImage(
            name,
            size: size,
            strokeWidth: strokeWidth,
            fillOpacity: fillOpacity,
            filled: filled,
            tint: tint
        )
    }
}

private enum PhosphorRenderLayer {
    case duotoneFill
    case solidAccent
    case stroke
    case solidOverride
}

private struct PhosphorLayerShape: Shape {
    let name: PhosphorIconName
    let layer: PhosphorRenderLayer
    let inset: CGFloat

    func path(in rect: CGRect) -> Path {
        guard rect.width > 0, rect.height > 0 else { return Path() }
        let geometry = PhosphorPathCache.geometry(for: name)

        let sourcePath: CGPath?
        switch layer {
        case .duotoneFill:
            sourcePath = geometry.duotoneFillPath
        case .solidAccent:
            sourcePath = geometry.solidAccentPath
        case .stroke:
            sourcePath = geometry.strokePath
        case .solidOverride:
            sourcePath = geometry.solidOverridePath ?? geometry.duotoneFillPath
        }

        guard let sourcePath else { return Path() }

        let available = max(1, min(rect.width, rect.height) - inset * 2.0)
        let scale = available / 256.0
        let dx = rect.minX + (rect.width - 256.0 * scale) * 0.5
        let dy = rect.minY + (rect.height - 256.0 * scale) * 0.5

        var transform = CGAffineTransform(translationX: dx, y: dy)
            .scaledBy(x: scale, y: scale)

        guard let scaled = sourcePath.copy(using: &transform) else {
            return Path()
        }
        return Path(scaled)
    }
}

// MARK: - Path Cache & Authentic 256x256 Phosphor Duotone Geometry

private struct PhosphorIconGeometry {
    let duotoneFillPath: CGPath?
    let solidAccentPath: CGPath?
    let strokePath: CGPath?
    let solidOverridePath: CGPath?
}

private enum PhosphorPathCache {
    private static let lock = NSLock()
    private static var storage: [PhosphorIconName: PhosphorIconGeometry] = [:]

    static func geometry(for name: PhosphorIconName) -> PhosphorIconGeometry {
        lock.lock()
        if let cached = storage[name] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let built = buildGeometry(for: name)

        lock.lock()
        storage[name] = built
        lock.unlock()
        return built
    }

    private static func buildGeometry(for name: PhosphorIconName) -> PhosphorIconGeometry {
        let fill = PhosphorPathBuilder()
        let accent = PhosphorPathBuilder()
        let stroke = PhosphorPathBuilder()
        let solid = PhosphorPathBuilder()

        switch name {
        // MARK: Sidebar
        case .clock:
            fill.circle(cx: 128, cy: 128, r: 96)
            stroke.circle(cx: 128, cy: 128, r: 96)
            stroke.polyline([(128, 72), (128, 128), (184, 128)])

        case .listChecks:
            fill.rect(x: 36, y: 42, width: 54, height: 44, rx: 10)
            fill.rect(x: 36, y: 106, width: 54, height: 44, rx: 10)
            fill.rect(x: 36, y: 170, width: 54, height: 44, rx: 10)
            stroke.line(x1: 128, y1: 128, x2: 216, y2: 128)
            stroke.line(x1: 128, y1: 64, x2: 216, y2: 64)
            stroke.line(x1: 128, y1: 192, x2: 216, y2: 192)
            stroke.polyline([(40, 64), (56, 80), (88, 48)])
            stroke.polyline([(40, 128), (56, 144), (88, 112)])
            stroke.polyline([(40, 192), (56, 208), (88, 176)])

        case .tag:
            let tagOutline = "M42.34,138.34A8,8,0,0,1,40,132.69V40h92.69a8,8,0,0,1,5.65,2.34l99.32,99.32a8,8,0,0,1,0,11.31L153,237.66a8,8,0,0,1-11.31,0Z"
            fill.svg(tagOutline)
            fill.circle(cx: 84, cy: 84, r: 12)
            accent.circle(cx: 84, cy: 84, r: 12)
            stroke.svg(tagOutline)

        case .briefcase:
            fill.svg("M128,144a191.14,191.14,0,0,1-96-25.68V200a8,8,0,0,0,8,8H216a8,8,0,0,0,8-8V118.31A191.08,191.08,0,0,1,128,144Z")
            stroke.rect(x: 32, y: 64, width: 192, height: 144, rx: 8)
            stroke.svg("M168,64V48a16,16,0,0,0-16-16H104A16,16,0,0,0,88,48V64")
            stroke.svg("M224,118.31A191.09,191.09,0,0,1,128,144a191.14,191.14,0,0,1-96-25.68")
            stroke.line(x1: 112, y1: 112, x2: 144, y2: 112)

        case .export:
            fill.rect(x: 48, y: 104, width: 160, height: 112, rx: 8)
            stroke.svg("M176,104h24a8,8,0,0,1,8,8v96a8,8,0,0,1-8,8H56a8,8,0,0,1-8-8V112a8,8,0,0,1,8-8H80")
            stroke.polyline([(88, 64), (128, 24), (168, 64)])
            stroke.line(x1: 128, y1: 24, x2: 128, y2: 136)

        case .share:
            fill.rect(x: 32, y: 88, width: 160, height: 128, rx: 8)
            stroke.polyline([(176, 152), (224, 104), (176, 56)])
            stroke.svg("M192,216H40a8,8,0,0,1-8-8V88")
            stroke.svg("M72,176a96,96,0,0,1,93-72h59")

        case .chartBar:
            fill.rect(x: 156, y: 40, width: 56, height: 168)
            stroke.polyline([(44, 208), (44, 136), (100, 136)])
            stroke.line(x1: 228, y1: 208, x2: 28, y2: 208)
            stroke.polyline([(100, 208), (100, 88), (156, 88)])
            stroke.polyline([(156, 208), (156, 40), (212, 40), (212, 208)])

        case .gearSix:
            let gearOuter = "M207.86,123.18l16.78-21a99.14,99.14,0,0,0-10.07-24.29l-26.7-3a81,81,0,0,0-6.81-6.81l-3-26.71a99.43,99.43,0,0,0-24.3-10l-21,16.77a81.59,81.59,0,0,0-9.64,0l-21-16.78A99.14,99.14,0,0,0,77.91,41.43l-3,26.7a81,81,0,0,0-6.81,6.81l-26.71,3a99.43,99.43,0,0,0-10,24.3l16.77,21a81.59,81.59,0,0,0,0,9.64l-16.78,21a99.14,99.14,0,0,0,10.07,24.29l26.7,3a81,81,0,0,0,6.81,6.81l3,26.71a99.43,99.43,0,0,0,24.3,10l21-16.77a81.59,81.59,0,0,0,9.64,0l21,16.78a99.14,99.14,0,0,0,24.29-10.07l3-26.7a81,81,0,0,0,6.81-6.81l26.71-3a99.43,99.43,0,0,0,10-24.3l-16.77-21A81.59,81.59,0,0,0,207.86,123.18Z"
            fill.svg(gearOuter)
            fill.circle(cx: 128, cy: 128, r: 40)
            stroke.svg(gearOuter)
            stroke.circle(cx: 128, cy: 128, r: 40)

        // MARK: Timer & Actions
        case .plus:
            stroke.line(x1: 40, y1: 128, x2: 216, y2: 128)
            stroke.line(x1: 128, y1: 40, x2: 128, y2: 216)

        case .minus:
            stroke.line(x1: 40, y1: 128, x2: 216, y2: 128)

        case .play:
            let playPath = "M232.4,114.49,88.32,26.35a16,16,0,0,0-16.2-.3A15.86,15.86,0,0,0,64,39.87V216.13A15.94,15.94,0,0,0,80,232a16.07,16.07,0,0,0,8.36-2.35L232.4,141.51a15.81,15.81,0,0,0,0-27Z"
            fill.svg(playPath)
            stroke.svg(playPath)
            solid.svg(playPath)

        case .pause:
            fill.rect(x: 152, y: 40, width: 56, height: 176, rx: 8)
            fill.rect(x: 48, y: 40, width: 56, height: 176, rx: 8)
            stroke.rect(x: 152, y: 40, width: 56, height: 176, rx: 8)
            stroke.rect(x: 48, y: 40, width: 56, height: 176, rx: 8)
            solid.rect(x: 148, y: 36, width: 60, height: 184, rx: 14)
            solid.rect(x: 48, y: 36, width: 60, height: 184, rx: 14)

        case .stop:
            fill.rect(x: 48, y: 48, width: 160, height: 160, rx: 14)
            stroke.rect(x: 48, y: 48, width: 160, height: 160, rx: 14)
            solid.rect(x: 44, y: 44, width: 168, height: 168, rx: 22)

        case .funnel:
            let funnelPath = "M34.1,61.38A8,8,0,0,1,40,48H216a8,8,0,0,1,5.92,13.38L152,136v58.65a8,8,0,0,1-3.56,6.66l-32,21.33A8,8,0,0,1,104,216V136Z"
            fill.svg(funnelPath)
            stroke.svg(funnelPath)

        case .copy:
            fill.svg("M168,168h48V40H88V88h80Z")
            stroke.polyline([(168, 168), (216, 168), (216, 40), (88, 40), (88, 88)])
            stroke.rect(x: 40, y: 88, width: 128, height: 128)

        case .check:
            stroke.polyline([(40, 144), (96, 200), (224, 72)])

        case .trash:
            fill.svg("M200,56V208a8,8,0,0,1-8,8H64a8,8,0,0,1-8-8V56Z")
            stroke.line(x1: 216, y1: 56, x2: 40, y2: 56)
            stroke.line(x1: 104, y1: 104, x2: 104, y2: 168)
            stroke.line(x1: 152, y1: 104, x2: 152, y2: 168)
            stroke.svg("M200,56V208a8,8,0,0,1-8,8H64a8,8,0,0,1-8-8V56")
            stroke.svg("M168,56V40a16,16,0,0,0-16-16H104A16,16,0,0,0,88,40V56")

        case .pencilSimple:
            fill.svg("M192,120,136,64l29.66-29.66a8,8,0,0,1,11.31,0L221.66,79a8,8,0,0,1,0,11.31Z")
            stroke.svg("M92.69,216H48a8,8,0,0,1-8-8V163.31a8,8,0,0,1,2.34-5.65L165.66,34.34a8,8,0,0,1,11.31,0L221.66,79a8,8,0,0,1,0,11.31L98.34,213.66A8,8,0,0,1,92.69,216Z")
            stroke.line(x1: 136, y1: 64, x2: 192, y2: 120)

        case .arrowCounterClockwise:
            stroke.polyline([(72, 96), (24, 96), (24, 48)])
            stroke.svg("M65.81,190.19a88,88,0,1,0,0-124.38L24,96")

        case .magnifyingGlass:
            fill.circle(cx: 112, cy: 112, r: 80)
            stroke.circle(cx: 112, cy: 112, r: 80)
            stroke.line(x1: 168.57, y1: 168.57, x2: 224, y2: 224)

        case .x:
            stroke.line(x1: 200, y1: 56, x2: 56, y2: 200)
            stroke.line(x1: 200, y1: 200, x2: 56, y2: 56)

        case .arrowUpRight:
            stroke.line(x1: 64, y1: 192, x2: 192, y2: 64)
            stroke.polyline([(88, 64), (192, 64), (192, 168)])

        case .dotsSixVertical:
            accent.circle(cx: 92, cy: 60, r: 12)
            accent.circle(cx: 164, cy: 60, r: 12)
            accent.circle(cx: 92, cy: 128, r: 12)
            accent.circle(cx: 164, cy: 128, r: 12)
            accent.circle(cx: 92, cy: 196, r: 12)
            accent.circle(cx: 164, cy: 196, r: 12)

        // MARK: Navigation & Chevrons
        case .caretLeft:
            stroke.polyline([(160, 208), (80, 128), (160, 48)])

        case .caretRight:
            stroke.polyline([(96, 48), (176, 128), (96, 208)])

        case .caretDown:
            stroke.polyline([(208, 96), (128, 176), (48, 96)])

        case .caretUp:
            stroke.polyline([(48, 160), (128, 80), (208, 160)])

        case .caretUpDown:
            stroke.polyline([(80, 176), (128, 224), (176, 176)])
            stroke.polyline([(80, 80), (128, 32), (176, 80)])

        case .sidebarSimple:
            fill.svg("M40,48H88V208H40a8,8,0,0,1-8-8V56A8,8,0,0,1,40,48Z")
            stroke.rect(x: 32, y: 48, width: 192, height: 160, rx: 8)
            stroke.line(x1: 88, y1: 48, x2: 88, y2: 208)

        // MARK: Charts & Metadata
        case .chartLineUp:
            fill.svg("M208,64L128,144L96,112L32,176L32,208L208,208Z")
            stroke.polyline([(224, 208), (32, 208), (32, 48)])
            stroke.polyline([(208, 64), (128, 144), (96, 112), (32, 176)])
            stroke.polyline([(208, 104), (208, 64), (168, 64)])

        case .chartBarHorizontal:
            fill.rect(x: 40, y: 104, width: 176, height: 48)
            stroke.line(x1: 40, y1: 216, x2: 40, y2: 40)
            stroke.polyline([(40, 56), (168, 56), (168, 104)])
            stroke.rect(x: 40, y: 104, width: 176, height: 48)
            stroke.polyline([(136, 152), (136, 200), (40, 200)])

        case .chartPie:
            fill.svg("M128,128V32a96,96,0,0,1,83.14,48Z")
            stroke.circle(cx: 128, cy: 128, r: 96)
            stroke.line(x1: 128, y1: 128, x2: 128, y2: 32)
            stroke.line(x1: 211.14, y1: 80, x2: 44.86, y2: 176)

        case .currencyDollar:
            stroke.line(x1: 128, y1: 24, x2: 128, y2: 232)
            stroke.svg("M184,88a40,40,0,0,0-40-40H112a40,40,0,0,0,0,80h40a40,40,0,0,1,0,80H104a40,40,0,0,1-40-40")

        case .calendar:
            fill.svg("M48,40H208a8,8,0,0,1,8,8V88H40V48A8,8,0,0,1,48,40Z")
            stroke.rect(x: 40, y: 40, width: 176, height: 176, rx: 8)
            stroke.line(x1: 176, y1: 24, x2: 176, y2: 56)
            stroke.line(x1: 80, y1: 24, x2: 80, y2: 56)
            stroke.line(x1: 40, y1: 88, x2: 216, y2: 88)

        case .lightning:
            let boltPath = "M160,16,144,96l64,24L96,240l16-80L48,136Z"
            fill.svg(boltPath)
            stroke.svg(boltPath)
            solid.svg(boltPath)

        case .archive:
            fill.svg("M216,96v96a8,8,0,0,1-8,8H48a8,8,0,0,1-8-8V96Z")
            stroke.rect(x: 24, y: 56, width: 208, height: 40, rx: 8)
            stroke.svg("M216,96v96a8,8,0,0,1-8,8H48a8,8,0,0,1-8-8V96")
            stroke.line(x1: 104, y1: 136, x2: 152, y2: 136)

        case .folder:
            fill.svg("M216.89,208H39.38A7.4,7.4,0,0,1,32,200.62V80H216a8,8,0,0,1,8,8V200.89A7.11,7.11,0,0,1,216.89,208Z")
            stroke.svg("M216.89,208H39.38A7.4,7.4,0,0,1,32,200.62V80H216a8,8,0,0,1,8,8V200.89A7.11,7.11,0,0,1,216.89,208Z")
            stroke.svg("M32,80V56a8,8,0,0,1,8-8H92.69a8,8,0,0,1,5.65,2.34L128,80")

        case .shieldCheck:
            let shield = "M216,112V56a8,8,0,0,0-8-8H48a8,8,0,0,0-8,8v56c0,96,88,120,88,120S216,208,216,112Z"
            fill.svg(shield)
            stroke.svg(shield)
            stroke.polyline([(88, 136), (112, 160), (168, 104)])

        case .sun:
            fill.circle(cx: 128, cy: 128, r: 60)
            stroke.circle(cx: 128, cy: 128, r: 60)
            stroke.line(x1: 128, y1: 36, x2: 128, y2: 16)
            stroke.line(x1: 128, y1: 220, x2: 128, y2: 240)
            stroke.line(x1: 36, y1: 128, x2: 16, y2: 128)
            stroke.line(x1: 220, y1: 128, x2: 240, y2: 128)
            stroke.line(x1: 62.95, y1: 62.95, x2: 48.8, y2: 48.8)
            stroke.line(x1: 193.05, y1: 193.05, x2: 207.2, y2: 207.2)
            stroke.line(x1: 62.95, y1: 193.05, x2: 48.8, y2: 207.2)
            stroke.line(x1: 193.05, y1: 62.95, x2: 207.2, y2: 48.8)

        case .moon:
            let crescent = "M108.11,28.11A96.09,96.09,0,0,0,227.89,147.89,96,96,0,1,1,108.11,28.11Z"
            fill.svg(crescent)
            stroke.svg(crescent)
            solid.svg(crescent)

        case .monitor:
            fill.rect(x: 32, y: 48, width: 192, height: 144, rx: 16)
            stroke.rect(x: 32, y: 48, width: 192, height: 144, rx: 16)
            stroke.line(x1: 160, y1: 224, x2: 96, y2: 224)

        case .sparkles:
            let star = "M84.27,171.73l-55.09-20.3a7.92,7.92,0,0,1,0-14.86l55.09-20.3,20.3-55.09a7.92,7.92,0,0,1,14.86,0l20.3,55.09,55.09,20.3a7.92,7.92,0,0,1,0,14.86l-55.09,20.3-20.3,55.09a7.92,7.92,0,0,1-14.86,0Z"
            fill.svg(star)
            stroke.svg(star)
            stroke.line(x1: 176, y1: 16, x2: 176, y2: 64)
            stroke.line(x1: 152, y1: 40, x2: 200, y2: 40)
            stroke.line(x1: 224, y1: 72, x2: 224, y2: 104)
            stroke.line(x1: 208, y1: 88, x2: 240, y2: 88)
            solid.svg(star)

        // MARK: Additional Hourhand UI icons
        case .timer:
            fill.circle(cx: 128, cy: 136, r: 88)
            stroke.circle(cx: 128, cy: 136, r: 88)
            stroke.line(x1: 128, y1: 136, x2: 168, y2: 96)
            stroke.line(x1: 104, y1: 16, x2: 152, y2: 16)

        case .downloadSimple:
            stroke.line(x1: 128, y1: 32, x2: 128, y2: 152)
            stroke.polyline([(80, 104), (128, 152), (176, 104)])
            stroke.svg("M216,152v56a8,8,0,0,1-8,8H48a8,8,0,0,1-8-8V152")

        case .slidersHorizontal:
            fill.circle(cx: 104, cy: 84, r: 20)
            fill.circle(cx: 168, cy: 172, r: 20)
            stroke.line(x1: 148, y1: 172, x2: 40, y2: 172)
            stroke.line(x1: 216, y1: 172, x2: 188, y2: 172)
            stroke.circle(cx: 168, cy: 172, r: 20)
            stroke.line(x1: 84, y1: 84, x2: 40, y2: 84)
            stroke.line(x1: 216, y1: 84, x2: 124, y2: 84)
            stroke.circle(cx: 104, cy: 84, r: 20)

        case .eyeSlash:
            fill.circle(cx: 128, cy: 128, r: 36)
            stroke.line(x1: 48, y1: 40, x2: 208, y2: 216)
            stroke.svg("M154.91,157.6a40,40,0,0,1-53.82-59.2")
            stroke.svg("M135.53,88.71a40,40,0,0,1,32.3,35.53")
            stroke.svg("M208.61,169.1C230.41,149.58,240,128,240,128S208,56,128,56a126,126,0,0,0-20.68,1.68")
            stroke.svg("M74,68.6C33.23,89.24,16,128,16,128s32,72,112,72a118.05,118.05,0,0,0,54-12.6")

        case .cloudArrowUp:
            fill.svg("M160,48A80,80,0,0,0,85.9,98.18,56,56,0,1,0,72,208h88a80,80,0,0,0,0-160Z")
            stroke.svg("M96,208H72A56,56,0,1,1,85.92,97.74")
            stroke.svg("M80,128a80,80,0,1,1,144,48")
            stroke.polyline([(118.06, 161.94), (152, 128), (185.94, 161.94)])
            stroke.line(x1: 152, y1: 208, x2: 152, y2: 128)

        case .checkSquare:
            fill.rect(x: 40, y: 40, width: 176, height: 176, rx: 12)
            stroke.rect(x: 40, y: 40, width: 176, height: 176, rx: 12)
            stroke.polyline([(88, 136), (112, 160), (168, 104)])

        case .list:
            stroke.line(x1: 40, y1: 128, x2: 216, y2: 128)
            stroke.line(x1: 40, y1: 64, x2: 216, y2: 64)
            stroke.line(x1: 40, y1: 192, x2: 216, y2: 192)

        case .circle:
            fill.circle(cx: 128, cy: 128, r: 96)
            stroke.circle(cx: 128, cy: 128, r: 96)
            solid.circle(cx: 128, cy: 128, r: 96)
        }

        return PhosphorIconGeometry(
            duotoneFillPath: fill.nonEmptyCopy(),
            solidAccentPath: accent.nonEmptyCopy(),
            strokePath: stroke.nonEmptyCopy(),
            solidOverridePath: solid.nonEmptyCopy()
        )
    }
}

// MARK: - Spec-Compliant SVG 256x256 Path Builder

private final class PhosphorPathBuilder {
    private let path = CGMutablePath()

    func nonEmptyCopy() -> CGPath? {
        guard !path.isEmpty else { return nil }
        return path.copy()
    }

    func circle(cx: CGFloat, cy: CGFloat, r: CGFloat) {
        path.addEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
    }

    func rect(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, rx: CGFloat = 0, ry: CGFloat? = nil) {
        let rect = CGRect(x: x, y: y, width: width, height: height)
        let cornerX = min(rx, width * 0.5)
        let cornerY = min(ry ?? rx, height * 0.5)
        if cornerX > 0 || cornerY > 0 {
            path.addRoundedRect(in: rect, cornerWidth: cornerX, cornerHeight: cornerY)
        } else {
            path.addRect(rect)
        }
    }

    func line(x1: CGFloat, y1: CGFloat, x2: CGFloat, y2: CGFloat) {
        path.move(to: CGPoint(x: x1, y: y1))
        path.addLine(to: CGPoint(x: x2, y: y2))
    }

    func polyline(_ points: [(CGFloat, CGFloat)], closed: Bool = false) {
        guard let first = points.first else { return }
        path.move(to: CGPoint(x: first.0, y: first.1))
        for point in points.dropFirst() {
            path.addLine(to: CGPoint(x: point.0, y: point.1))
        }
        if closed {
            path.closeSubpath()
        }
    }

    /// Parses an SVG `d` path string (M/m, L/l, H/h, V/v, C/c, S/s, Q/q, T/t, A/a, Z/z) into `path`.
    func svg(_ d: String) {
        var scanner = PhosphorSVGScanner(d)
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var lastCubicControl: CGPoint?
        var lastQuadControl: CGPoint?
        var activeCommand: Character?

        while !scanner.isAtEnd {
            scanner.skipSeparators()
            if scanner.isAtEnd { break }

            if let cmd = scanner.readCommand() {
                activeCommand = cmd
            } else if activeCommand == nil {
                break
            }

            guard let cmd = activeCommand else { break }

            switch cmd {
            case "M", "m":
                guard let x = scanner.readNumber(), let y = scanner.readNumber() else { return }
                let dest = (cmd == "m") ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.move(to: dest)
                current = dest
                subpathStart = dest
                lastCubicControl = nil
                lastQuadControl = nil
                activeCommand = (cmd == "m") ? "l" : "L"

            case "L", "l":
                guard let x = scanner.readNumber(), let y = scanner.readNumber() else { return }
                let dest = (cmd == "l") ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addLine(to: dest)
                current = dest
                lastCubicControl = nil
                lastQuadControl = nil

            case "H", "h":
                guard let x = scanner.readNumber() else { return }
                let dest = CGPoint(x: (cmd == "h") ? current.x + x : x, y: current.y)
                path.addLine(to: dest)
                current = dest
                lastCubicControl = nil
                lastQuadControl = nil

            case "V", "v":
                guard let y = scanner.readNumber() else { return }
                let dest = CGPoint(x: current.x, y: (cmd == "v") ? current.y + y : y)
                path.addLine(to: dest)
                current = dest
                lastCubicControl = nil
                lastQuadControl = nil

            case "C", "c":
                guard
                    let x1 = scanner.readNumber(), let y1 = scanner.readNumber(),
                    let x2 = scanner.readNumber(), let y2 = scanner.readNumber(),
                    let x = scanner.readNumber(), let y = scanner.readNumber()
                else { return }
                let rel = (cmd == "c")
                let c1 = rel ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let c2 = rel ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let dest = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: dest, control1: c1, control2: c2)
                current = dest
                lastCubicControl = c2
                lastQuadControl = nil

            case "S", "s":
                guard
                    let x2 = scanner.readNumber(), let y2 = scanner.readNumber(),
                    let x = scanner.readNumber(), let y = scanner.readNumber()
                else { return }
                let rel = (cmd == "s")
                let c1: CGPoint
                if let prev = lastCubicControl {
                    c1 = CGPoint(x: 2 * current.x - prev.x, y: 2 * current.y - prev.y)
                } else {
                    c1 = current
                }
                let c2 = rel ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let dest = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: dest, control1: c1, control2: c2)
                current = dest
                lastCubicControl = c2
                lastQuadControl = nil

            case "Q", "q":
                guard
                    let x1 = scanner.readNumber(), let y1 = scanner.readNumber(),
                    let x = scanner.readNumber(), let y = scanner.readNumber()
                else { return }
                let rel = (cmd == "q")
                let c1 = rel ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let dest = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addQuadCurve(to: dest, control: c1)
                current = dest
                lastQuadControl = c1
                lastCubicControl = nil

            case "T", "t":
                guard let x = scanner.readNumber(), let y = scanner.readNumber() else { return }
                let rel = (cmd == "t")
                let c1: CGPoint
                if let prev = lastQuadControl {
                    c1 = CGPoint(x: 2 * current.x - prev.x, y: 2 * current.y - prev.y)
                } else {
                    c1 = current
                }
                let dest = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addQuadCurve(to: dest, control: c1)
                current = dest
                lastQuadControl = c1
                lastCubicControl = nil

            case "A", "a":
                guard
                    let rx = scanner.readNumber(),
                    let ry = scanner.readNumber(),
                    let rotation = scanner.readNumber(),
                    let largeArc = scanner.readFlag(),
                    let sweep = scanner.readFlag(),
                    let x = scanner.readNumber(),
                    let y = scanner.readNumber()
                else { return }
                let dest = (cmd == "a")
                    ? CGPoint(x: current.x + x, y: current.y + y)
                    : CGPoint(x: x, y: y)
                addSVGArc(
                    from: current,
                    to: dest,
                    rx: Double(rx),
                    ry: Double(ry),
                    xAxisRotationDegrees: Double(rotation),
                    largeArc: largeArc,
                    sweep: sweep
                )
                current = dest
                lastCubicControl = nil
                lastQuadControl = nil

            case "Z", "z":
                path.closeSubpath()
                current = subpathStart
                lastCubicControl = nil
                lastQuadControl = nil
                activeCommand = nil

            default:
                return
            }
        }
    }

    /// W3C SVG 1.1 Appendix F.6.5 / F.6.6 elliptical arc to cubic Bezier conversion.
    private func addSVGArc(
        from p1: CGPoint,
        to p2: CGPoint,
        rx rxIn: Double,
        ry ryIn: Double,
        xAxisRotationDegrees: Double,
        largeArc: Bool,
        sweep: Bool
    ) {
        let x1 = Double(p1.x), y1 = Double(p1.y)
        let x2 = Double(p2.x), y2 = Double(p2.y)

        if abs(x1 - x2) < 1e-9 && abs(y1 - y2) < 1e-9 { return }

        var rx = abs(rxIn)
        var ry = abs(ryIn)
        if rx < 1e-9 || ry < 1e-9 {
            path.addLine(to: p2)
            return
        }

        let phi = xAxisRotationDegrees * .pi / 180.0
        let cosPhi = cos(phi)
        let sinPhi = sin(phi)

        let dx2 = (x1 - x2) * 0.5
        let dy2 = (y1 - y2) * 0.5
        let x1p = cosPhi * dx2 + sinPhi * dy2
        let y1p = -sinPhi * dx2 + cosPhi * dy2

        var rxSq = rx * rx
        var rySq = ry * ry
        let x1pSq = x1p * x1p
        let y1pSq = y1p * y1p

        let lambda = x1pSq / rxSq + y1pSq / rySq
        if lambda > 1.0 {
            let scale = sqrt(lambda)
            rx *= scale
            ry *= scale
            rxSq = rx * rx
            rySq = ry * ry
        }

        let numerator = max(0.0, rxSq * rySq - rxSq * y1pSq - rySq * x1pSq)
        let denominator = max(1e-12, rxSq * y1pSq + rySq * x1pSq)
        let sign = (largeArc == sweep) ? -1.0 : 1.0
        let coef = sign * sqrt(numerator / denominator)

        let cxp = coef * (rx * y1p / ry)
        let cyp = coef * -(ry * x1p / rx)

        let cx = cosPhi * cxp - sinPhi * cyp + (x1 + x2) * 0.5
        let cy = sinPhi * cxp + cosPhi * cyp + (y1 + y2) * 0.5

        func vectorAngle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
            let dot = ux * vx + uy * vy
            let len = max(1e-12, sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy)))
            let cosVal = max(-1.0, min(1.0, dot / len))
            let cross = ux * vy - uy * vx
            return (cross < 0 ? -1.0 : 1.0) * acos(cosVal)
        }

        let ux = (x1p - cxp) / rx
        let uy = (y1p - cyp) / ry
        let vx = (-x1p - cxp) / rx
        let vy = (-y1p - cyp) / ry

        let theta1 = vectorAngle(1.0, 0.0, ux, uy)
        var deltaTheta = vectorAngle(ux, uy, vx, vy)

        if !sweep && deltaTheta > 0 {
            deltaTheta -= 2.0 * .pi
        } else if sweep && deltaTheta < 0 {
            deltaTheta += 2.0 * .pi
        }

        let segments = max(1, Int(ceil(abs(deltaTheta) / (.pi * 0.5))))
        let step = deltaTheta / Double(segments)

        func mapPoint(_ px: Double, _ py: Double) -> CGPoint {
            let ex = cosPhi * (rx * px) - sinPhi * (ry * py) + cx
            let ey = sinPhi * (rx * px) + cosPhi * (ry * py) + cy
            return CGPoint(x: ex, y: ey)
        }

        var angle = theta1
        for _ in 0..<segments {
            let nextAngle = angle + step
            let alpha = (4.0 / 3.0) * tan(step * 0.25)

            let cos1 = cos(angle), sin1 = sin(angle)
            let cos2 = cos(nextAngle), sin2 = sin(nextAngle)

            let c1 = mapPoint(cos1 - alpha * sin1, sin1 + alpha * cos1)
            let c2 = mapPoint(cos2 + alpha * sin2, sin2 - alpha * cos2)
            let end = mapPoint(cos2, sin2)

            path.addCurve(to: end, control1: c1, control2: c2)
            angle = nextAngle
        }
    }
}

private struct PhosphorSVGScanner {
    private let chars: [Character]
    private var index: Int = 0

    init(_ string: String) {
        self.chars = Array(string)
    }

    var isAtEnd: Bool { index >= chars.count }

    mutating func skipSeparators() {
        while index < chars.count {
            let c = chars[index]
            if c == " " || c == "," || c == "\t" || c == "\n" || c == "\r" {
                index += 1
            } else {
                break
            }
        }
    }

    mutating func readCommand() -> Character? {
        skipSeparators()
        guard index < chars.count else { return nil }
        let c = chars[index]
        if c.isASCII && c.isLetter {
            index += 1
            return c
        }
        return nil
    }

    mutating func readFlag() -> Bool? {
        skipSeparators()
        guard index < chars.count else { return nil }
        let c = chars[index]
        if c == "0" {
            index += 1
            return false
        }
        if c == "1" {
            index += 1
            return true
        }
        return nil
    }

    mutating func readNumber() -> CGFloat? {
        skipSeparators()
        guard index < chars.count else { return nil }

        let start = index
        var hasDecimal = false
        var hasExponent = false
        var hasDigits = false

        if chars[index] == "+" || chars[index] == "-" {
            index += 1
        }

        while index < chars.count {
            let c = chars[index]
            if c >= "0" && c <= "9" {
                hasDigits = true
                index += 1
            } else if c == "." && !hasDecimal && !hasExponent {
                hasDecimal = true
                index += 1
            } else if (c == "e" || c == "E") && hasDigits && !hasExponent {
                hasExponent = true
                index += 1
                if index < chars.count && (chars[index] == "+" || chars[index] == "-") {
                    index += 1
                }
            } else {
                break
            }
        }

        guard hasDigits else {
            index = start
            return nil
        }

        let token = String(chars[start..<index])
        guard let value = Double(token) else { return nil }
        return CGFloat(value)
    }
}
