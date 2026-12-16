#!/usr/bin/env swift
import Foundation
import AppKit
import CoreGraphics

// Generates a crisp macOS .iconset (Concept B: Obsidian Liquid Glass), compiles AppIcon.icns using iconutil,
// and generates 6 bespoke 1024x1024 (512x512@2x) theme-matched Concept B PNG variants into ThemeIcons/.
guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate-icon.swift <output-icns-path> [output-theme-icons-dir]\n", stderr)
    exit(1)
}

let outputICNS = URL(fileURLWithPath: CommandLine.arguments[1])
let outputThemeIconsDir: URL = CommandLine.arguments.count >= 3
    ? URL(fileURLWithPath: CommandLine.arguments[2])
    : outputICNS.deletingLastPathComponent().appendingPathComponent("ThemeIcons")
let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("HourhandIcon-\(UUID().uuidString)")
let iconsetDir = tempDir.appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

struct IconPalette {
    let bgTop: UInt32
    let bgMid: UInt32
    let bgEdge: UInt32
    let bezelFill: UInt32
    let bezelFillAlpha: CGFloat
    let bezelStroke: UInt32
    let bezelStrokeAlpha: CGFloat
    let arcStart: UInt32
    let arcEnd: UInt32
    let batonColor: UInt32
    let hourHand: UInt32
    let minuteHand: UInt32
    let hubOuter: UInt32
    let hubPin: UInt32
    let rimColor: UInt32
    let rimAlpha: CGFloat

    /// Default Obsidian Concept B palette for AppIcon.icns
    static let defaultObsidian = IconPalette(
        bgTop: 0x2c2f38,
        bgMid: 0x181a20,
        bgEdge: 0x0b0c10,
        bezelFill: 0xffffff,
        bezelFillAlpha: 0.03,
        bezelStroke: 0xffffff,
        bezelStrokeAlpha: 0.14,
        arcStart: 0x38bdf8,
        arcEnd: 0x22d3ee,
        batonColor: 0xffffff,
        hourHand: 0xffffff,
        minuteHand: 0x22d3ee,
        hubOuter: 0x38bdf8,
        hubPin: 0x0f172a,
        rimColor: 0xffffff,
        rimAlpha: 0.24
    )

    /// 6 bespoke Concept B Liquid Glass variants matching each AppTheme rawValue
    static let themeVariants: [(name: String, palette: IconPalette)] = [
        // Obsidian/Silver Monochrome Concept B
        ("system", IconPalette(
            bgTop: 0x2c2f38,
            bgMid: 0x181a20,
            bgEdge: 0x0b0c10,
            bezelFill: 0xffffff,
            bezelFillAlpha: 0.035,
            bezelStroke: 0xffffff,
            bezelStrokeAlpha: 0.16,
            arcStart: 0xf4f5f7,
            arcEnd: 0xb8beca,
            batonColor: 0xffffff,
            hourHand: 0xffffff,
            minuteHand: 0xd4d8e1,
            hubOuter: 0xe5e7eb,
            hubPin: 0x111318,
            rimColor: 0xf4f5f7,
            rimAlpha: 0.26
        )),
        // Deep Midnight Indigo glass + bioluminescent teal/cyan arc & hands
        ("aurora", IconPalette(
            bgTop: 0x1b5178,
            bgMid: 0x0f2d52,
            bgEdge: 0x081326,
            bezelFill: 0x38bdf8,
            bezelFillAlpha: 0.055,
            bezelStroke: 0x7dd3fc,
            bezelStrokeAlpha: 0.22,
            arcStart: 0x38bdf8,
            arcEnd: 0x2dd4bf,
            batonColor: 0xf0f9ff,
            hourHand: 0xf8fafc,
            minuteHand: 0x22d3ee,
            hubOuter: 0x38bdf8,
            hubPin: 0x081324,
            rimColor: 0x7dd3fc,
            rimAlpha: 0.34
        )),
        // Abyssal Marine Navy glass + sunlit cerulean/sapphire arc & hands
        ("ocean", IconPalette(
            bgTop: 0x17528c,
            bgMid: 0x0d305c,
            bgEdge: 0x061429,
            bezelFill: 0x60a5fa,
            bezelFillAlpha: 0.055,
            bezelStroke: 0x93c5fd,
            bezelStrokeAlpha: 0.22,
            arcStart: 0x3b82f6,
            arcEnd: 0x38bdf8,
            batonColor: 0xeff6ff,
            hourHand: 0xf8fafc,
            minuteHand: 0x60a5fa,
            hubOuter: 0x3b82f6,
            hubPin: 0x07152a,
            rimColor: 0x93c5fd,
            rimAlpha: 0.34
        )),
        // Velvet Plum-Obsidian glass + twilight rose/coral arc & hands
        ("dusk", IconPalette(
            bgTop: 0x5c2766,
            bgMid: 0x35184a,
            bgEdge: 0x170d26,
            bezelFill: 0xf472b6,
            bezelFillAlpha: 0.055,
            bezelStroke: 0xf9a8d4,
            bezelStrokeAlpha: 0.22,
            arcStart: 0xf472b6,
            arcEnd: 0xfb7185,
            batonColor: 0xfdf2f8,
            hourHand: 0xfff5f9,
            minuteHand: 0xfb7185,
            hubOuter: 0xf472b6,
            hubPin: 0x1a0c24,
            rimColor: 0xf9a8d4,
            rimAlpha: 0.34
        )),
        // Rich Emerald-Pine glass + luminous emerald-jade arc & hands
        ("forest", IconPalette(
            bgTop: 0x1c6b4d,
            bgMid: 0x0f3d2b,
            bgEdge: 0x071b13,
            bezelFill: 0x34d399,
            bezelFillAlpha: 0.06,
            bezelStroke: 0x6ee7b7,
            bezelStrokeAlpha: 0.24,
            arcStart: 0x10b981,
            arcEnd: 0x4ade80,
            batonColor: 0xecfdf5,
            hourHand: 0xf4fdf9,
            minuteHand: 0x4ade80,
            hubOuter: 0x10b981,
            hubPin: 0x071a13,
            rimColor: 0x6ee7b7,
            rimAlpha: 0.36
        )),
        // Rich Espresso-Obsidian glass + burnished champagne gold/amber arc & hands
        ("warmSand", IconPalette(
            bgTop: 0x634125,
            bgMid: 0x3a2515,
            bgEdge: 0x1a110a,
            bezelFill: 0xf59e0b,
            bezelFillAlpha: 0.055,
            bezelStroke: 0xfcd39d,
            bezelStrokeAlpha: 0.22,
            arcStart: 0xf59e0b,
            arcEnd: 0xfbbf24,
            batonColor: 0xfffbeb,
            hourHand: 0xfffdf5,
            minuteHand: 0xfbbf24,
            hubOuter: 0xf59e0b,
            hubPin: 0x1c120a,
            rimColor: 0xfcd39d,
            rimAlpha: 0.34
        ))
    ]
}

func cgColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r, g, b, alpha])!
}

/// Standard Apple macOS HIG continuous squircle (G2-continuous superellipse-matched cubic Beziers)
/// on a canonical 1024×1024 canvas: 824×824 centered at (512, 512) with 100px transparent inset on all 4 sides
/// and continuous corner radius 185.4px (~22.5% of 824px).
let iconCanvasSize: CGFloat = 1024.0
let iconSquircleRect = CGRect(x: 100.0, y: 100.0, width: 824.0, height: 824.0)
let iconCornerRadius: CGFloat = 185.4

func makeSquirclePath(in rect: CGRect = iconSquircleRect, cornerRadius: CGFloat = iconCornerRadius) -> CGPath {
    let minX = rect.minX
    let maxX = rect.maxX
    let minY = rect.minY
    let maxY = rect.maxY
    let r = min(cornerRadius, min(rect.width, rect.height) / 3.06)

    // Apple CALayerCornerCurve.continuous cubic Bezier coefficients
    let p0 = 1.528665 * r
    let c1 = 1.088493 * r
    let c2 = 0.868407 * r
    let k1 = 0.631494 * r
    let k2 = 0.074911 * r
    let m1 = 0.372824 * r
    let m2 = 0.169060 * r

    let p = CGMutablePath()
    p.move(to: CGPoint(x: maxX - p0, y: minY))

    // Top-right corner
    p.addCurve(to: CGPoint(x: maxX - k1, y: minY + k2),
               control1: CGPoint(x: maxX - c1, y: minY),
               control2: CGPoint(x: maxX - c2, y: minY))
    p.addCurve(to: CGPoint(x: maxX - k2, y: minY + k1),
               control1: CGPoint(x: maxX - m1, y: minY + m2),
               control2: CGPoint(x: maxX - m2, y: minY + m1))
    p.addCurve(to: CGPoint(x: maxX, y: minY + p0),
               control1: CGPoint(x: maxX, y: minY + c2),
               control2: CGPoint(x: maxX, y: minY + c1))

    // Right edge -> Bottom-right corner
    p.addLine(to: CGPoint(x: maxX, y: maxY - p0))
    p.addCurve(to: CGPoint(x: maxX - k2, y: maxY - k1),
               control1: CGPoint(x: maxX, y: maxY - c1),
               control2: CGPoint(x: maxX, y: maxY - c2))
    p.addCurve(to: CGPoint(x: maxX - k1, y: maxY - k2),
               control1: CGPoint(x: maxX - m2, y: maxY - m1),
               control2: CGPoint(x: maxX - m1, y: maxY - m2))
    p.addCurve(to: CGPoint(x: maxX - p0, y: maxY),
               control1: CGPoint(x: maxX - c2, y: maxY),
               control2: CGPoint(x: maxX - c1, y: maxY))

    // Bottom edge -> Bottom-left corner
    p.addLine(to: CGPoint(x: minX + p0, y: maxY))
    p.addCurve(to: CGPoint(x: minX + k1, y: maxY - k2),
               control1: CGPoint(x: minX + c1, y: maxY),
               control2: CGPoint(x: minX + c2, y: maxY))
    p.addCurve(to: CGPoint(x: minX + k2, y: maxY - k1),
               control1: CGPoint(x: minX + m1, y: maxY - m2),
               control2: CGPoint(x: minX + m2, y: maxY - m1))
    p.addCurve(to: CGPoint(x: minX, y: maxY - p0),
               control1: CGPoint(x: minX, y: maxY - c2),
               control2: CGPoint(x: minX, y: maxY - c1))

    // Left edge -> Top-left corner
    p.addLine(to: CGPoint(x: minX, y: minY + p0))
    p.addCurve(to: CGPoint(x: minX + k2, y: minY + k1),
               control1: CGPoint(x: minX, y: minY + c1),
               control2: CGPoint(x: minX, y: minY + c2))
    p.addCurve(to: CGPoint(x: minX + k1, y: minY + k2),
               control1: CGPoint(x: minX + m2, y: minY + m1),
               control2: CGPoint(x: minX + m1, y: minY + m2))
    p.addCurve(to: CGPoint(x: minX + p0, y: minY),
               control1: CGPoint(x: minX + c2, y: minY),
               control2: CGPoint(x: minX + c1, y: minY))

    p.closeSubpath()
    return p
}

/// Unified Apple HIG icon renderer used for BOTH AppIcon.icns AND all 6 ThemeIcons/*.png variants.
/// Renders on a canonical 1024×1024 canvas with an exact 824×824 centered continuous squircle (100px inset),
/// subtle macOS Dock drop shadow, and identical Concept B dial geometry.
func renderIcon(theme palette: IconPalette = .defaultObsidian, size: Int, pointSize: Int? = nil) -> Data? {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    let colorSpace = CGColorSpaceCreateDeviceRGB()

    // Canonical 1024×1024 top-left coordinate space (scaled to output pixel size)
    let scale = s / iconCanvasSize
    ctx.translateBy(x: 0, y: s)
    ctx.scaleBy(x: scale, y: -scale)

    let cx: CGFloat = iconCanvasSize / 2.0  // 512.0
    let cy: CGFloat = iconCanvasSize / 2.0  // 512.0
    // Proportional factor mapping original 480-unit dial body into Apple HIG 824-unit squircle body
    let bodyScale: CGFloat = iconSquircleRect.width / 480.0

    let squircle = makeSquirclePath()

    // 0. Crisp, subtle macOS Dock drop shadow underneath the 824×824 squircle
    //    (in flipped Y context, CGContext shadow dy is in device space: negative = downward visually)
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -12.0 * scale),
        blur: 24.0 * scale,
        color: cgColor(0x000000, alpha: 0.30)
    )
    ctx.addPath(squircle)
    ctx.setFillColor(cgColor(palette.bgEdge, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip all interior layers strictly to the 824×824 continuous squircle
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // 1. Deep Liquid Glass radial gradient dial (top-center -> mid -> edge)
    let bgColors = [
        cgColor(palette.bgTop),
        cgColor(palette.bgMid),
        cgColor(palette.bgEdge)
    ] as CFArray
    if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.60, 1.0]) {
        let gradCenter = CGPoint(x: cx, y: cy - 128.0 * bodyScale)
        ctx.drawRadialGradient(
            bgGrad,
            startCenter: gradCenter,
            startRadius: 0,
            endCenter: gradCenter,
            endRadius: 399.36 * bodyScale,
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }

    // 2. Subtle Liquid Glass inner bezel ring
    let bezelRadius = 222.0 * bodyScale
    let bezelRect = CGRect(
        x: cx - bezelRadius,
        y: cy - bezelRadius,
        width: bezelRadius * 2.0,
        height: bezelRadius * 2.0
    )
    ctx.setFillColor(cgColor(palette.bezelFill, alpha: palette.bezelFillAlpha))
    ctx.fillEllipse(in: bezelRect)
    ctx.setStrokeColor(cgColor(palette.bezelStroke, alpha: palette.bezelStrokeAlpha))
    ctx.setLineWidth(3.0 * bodyScale)
    ctx.strokeEllipse(in: bezelRect)

    // 3. Active luminous elapsed sweep arc (12 o'clock to 2 o'clock)
    ctx.saveGState()
    let arcRadius = 214.0 * bodyScale
    let arcPath = CGMutablePath()
    // In flipped coordinates (Y down): -pi/2 is 12 o'clock, -pi/6 is 2 o'clock
    arcPath.addArc(
        center: CGPoint(x: cx, y: cy),
        radius: arcRadius,
        startAngle: -.pi / 2.0,
        endAngle: -.pi / 6.0,
        clockwise: false
    )
    let strokedArc = arcPath.copy(
        strokingWithWidth: 10.0 * bodyScale,
        lineCap: .round,
        lineJoin: .round,
        miterLimit: 10
    )
    ctx.addPath(strokedArc)
    ctx.clip()
    ctx.setAlpha(0.85)
    let arcColors = [cgColor(palette.arcStart), cgColor(palette.arcEnd)] as CFArray
    if let arcGrad = CGGradient(colorsSpace: colorSpace, colors: arcColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            arcGrad,
            start: CGPoint(x: cx, y: cy - arcRadius),
            end: CGPoint(x: cx + cos(-.pi / 6.0) * arcRadius, y: cy + sin(-.pi / 6.0) * arcRadius),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }
    ctx.restoreGState()

    // 4. Crisp 12-hour batons pushed out to the bezel edge
    for i in 0..<12 {
        let ang = (CGFloat(i) * 30.0 - 90.0) * .pi / 180.0
        let isQuad = (i % 3 == 0)
        let rOut: CGFloat = 216.0 * bodyScale
        let rIn: CGFloat = (isQuad ? 172.0 : 186.0) * bodyScale
        let w: CGFloat = (isQuad ? 14.0 : 8.0) * bodyScale
        let op: CGFloat = isQuad ? 0.96 : 0.45

        let p1 = CGPoint(x: cx + cos(ang) * rIn, y: cy + sin(ang) * rIn)
        let p2 = CGPoint(x: cx + cos(ang) * rOut, y: cy + sin(ang) * rOut)
        ctx.setStrokeColor(cgColor(palette.batonColor, alpha: op))
        ctx.setLineWidth(w)
        ctx.setLineCap(.round)
        ctx.move(to: p1)
        ctx.addLine(to: p2)
        ctx.strokePath()
    }

    // 5. Dimensional hands + hub with soft drop shadow
    ctx.saveGState()
    // Note: in flipped Y context, shadow offset dy is in device space (negative = downward visually)
    ctx.setShadow(
        offset: CGSize(width: 0, height: -8.0 * bodyScale * scale),
        blur: 16.0 * bodyScale * scale,
        color: cgColor(0x000000, alpha: 0.50)
    )
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)

    // Hour hand (~10 o'clock): bold luminous white
    ctx.setStrokeColor(cgColor(palette.hourHand))
    ctx.setLineWidth(26.0 * bodyScale)
    ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: cx, y: cy))
    ctx.addLine(to: CGPoint(x: cx - 100.0 * bodyScale, y: cy - 60.0 * bodyScale))
    ctx.strokePath()

    // Minute hand (~2 o'clock): theme-harmonized luminous accent
    ctx.setStrokeColor(cgColor(palette.minuteHand))
    ctx.setLineWidth(18.0 * bodyScale)
    ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: cx, y: cy))
    ctx.addLine(to: CGPoint(x: cx + 138.0 * bodyScale, y: cy - 82.0 * bodyScale))
    ctx.strokePath()

    // Center hub + dark center pin
    let hubOuterR = 24.0 * bodyScale
    let hubPinR = 10.0 * bodyScale
    ctx.setFillColor(cgColor(palette.hubOuter))
    ctx.fillEllipse(in: CGRect(x: cx - hubOuterR, y: cy - hubOuterR, width: hubOuterR * 2.0, height: hubOuterR * 2.0))
    ctx.setFillColor(cgColor(palette.hubPin))
    ctx.fillEllipse(in: CGRect(x: cx - hubPinR, y: cy - hubPinR, width: hubPinR * 2.0, height: hubPinR * 2.0))

    ctx.endTransparencyLayer()
    ctx.restoreGState()

    // 6. Specular glass rim cleanly inset along the 824×824 squircle edge (no outward bleed beyond 824×824)
    ctx.addPath(squircle)
    ctx.setStrokeColor(cgColor(palette.rimColor, alpha: palette.rimAlpha))
    ctx.setLineWidth(6.0 * bodyScale)
    ctx.strokePath()

    ctx.restoreGState() // unclip squircle

    NSGraphicsContext.restoreGraphicsState()

    // Set logical point size AFTER drawing so @2x 1024px PNGs carry 144 DPI (512×512 pt) metadata,
    // matching AppIcon.icns with zero size jump in NSApplication.shared.applicationIconImage.
    if let pt = pointSize {
        rep.size = NSSize(width: pt, height: pt)
    }
    return rep.representation(using: .png, properties: [:])
}

let sizes: [(filename: String, pixels: Int, points: Int)] = [
    ("icon_16x16.png", 16, 16),
    ("icon_16x16@2x.png", 32, 16),
    ("icon_32x32.png", 32, 32),
    ("icon_32x32@2x.png", 64, 32),
    ("icon_128x128.png", 128, 128),
    ("icon_128x128@2x.png", 256, 128),
    ("icon_256x256.png", 256, 256),
    ("icon_256x256@2x.png", 512, 256),
    ("icon_512x512.png", 512, 512),
    ("icon_512x512@2x.png", 1024, 512)
]

for item in sizes {
    guard let png = renderIcon(theme: .defaultObsidian, size: item.pixels, pointSize: item.points) else {
        fputs("Failed to render iconset image: \(item.filename)\n", stderr)
        exit(1)
    }
    try png.write(to: iconsetDir.appendingPathComponent(item.filename))
}

try FileManager.default.createDirectory(at: outputICNS.deletingLastPathComponent(), withIntermediateDirectories: true)

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir.path, "-o", outputICNS.path]
try proc.run()
proc.waitUntilExit()

try? FileManager.default.removeItem(at: tempDir)
if proc.terminationStatus != 0 {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(proc.terminationStatus)
}
print("Generated \(outputICNS.path)")

// Generate 6 bespoke 1024x1024 (512x512@2x) themed Concept B PNG variants via the exact same renderIcon pipeline
try FileManager.default.createDirectory(at: outputThemeIconsDir, withIntermediateDirectories: true)
for variant in IconPalette.themeVariants {
    guard let png = renderIcon(theme: variant.palette, size: 1024, pointSize: 512) else {
        fputs("Failed to render theme icon: \(variant.name)\n", stderr)
        exit(1)
    }
    let outURL = outputThemeIconsDir.appendingPathComponent("\(variant.name).png")
    try png.write(to: outURL)
    print("Generated \(outURL.path)")
}
