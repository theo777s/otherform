import AppKit
import CoreGraphics
import Foundation

// Renders a 2x Retina vertical (380x560 pt -> 760x1120 px) DMG installer background
// Aesthetic: Warm archival cotton paper (#F6F3EC) fading into a lush stippled
// vermilion-orange (#FF4A00) gradient, Otherform vector mark at top,
// vertical layout (app at top, Applications below) with minimalist orange downward arrow.

guard CommandLine.arguments.count >= 3 else {
    fputs("Usage: render_dmg_bg.swift OUTPUT_PNG WORDMARK_SVG\n", stderr)
    exit(1)
}
let outURL = URL(fileURLWithPath: CommandLine.arguments[1])
let wordmarkURL = URL(fileURLWithPath: CommandLine.arguments[2])

let W: CGFloat = 380
let H: CGFloat = 560
let scale: CGFloat = 2
let pxW = Int(W * scale)
let pxH = Int(H * scale)

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: pxW,
    pixelsHigh: pxH,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!
rep.size = NSSize(width: W, height: H)

NSGraphicsContext.saveGraphicsState()
let gctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = gctx
gctx.imageInterpolation = .high
let cg = gctx.cgContext
cg.setAllowsAntialiasing(true)
cg.setShouldSmoothFonts(true)

func rgb(_ hex: Int, _ a: CGFloat = 1.0) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
        green: CGFloat((hex >> 8) & 0xFF) / 255.0,
        blue: CGFloat(hex & 0xFF) / 255.0,
        alpha: a
    )
}

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
let orange = rgb(0xFF4A00)

// 1. Soft vertical base gradient: archival cotton paper (#F6F3EC) -> warm peach tint -> rich vermilion orange glow at bottom
let baseColors = [
    rgb(0xF6F3EC, 1.0).cgColor,
    rgb(0xF7F1E7, 1.0).cgColor,
    rgb(0xFBE4D2, 1.0).cgColor,
    rgb(0xFF9F6E, 1.0).cgColor,
    rgb(0xFF5A14, 1.0).cgColor
] as CFArray
if let grad = CGGradient(colorsSpace: srgb, colors: baseColors, locations: [0.0, 0.34, 0.62, 0.84, 1.0]) {
    cg.drawLinearGradient(
        grad,
        start: CGPoint(x: W / 2, y: H),
        end: CGPoint(x: W / 2, y: 0),
        options: []
    )
}

// Subtle warm radial glow rising from bottom center
let glowColors = [rgb(0xFF4A00, 0.42).cgColor, rgb(0xFF4A00, 0.0).cgColor] as CFArray
if let glow = CGGradient(colorsSpace: srgb, colors: glowColors, locations: [0.0, 1.0]) {
    cg.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: W * 0.5, y: -20),
        startRadius: 20,
        endCenter: CGPoint(x: W * 0.5, y: 40),
        endRadius: W * 0.95,
        options: []
    )
}

// 2. Stochastic Risograph Stippled Orange Fade Gradient
// Deterministic PRNG for crisp, organic stipple texture that intensifies toward the bottom
var seed: UInt64 = 0x0F7E_2026_ABCD_9876
func nextUnit() -> CGFloat {
    seed = seed &* 6364136223846793005 &+ 1442695040888963407
    return CGFloat((seed >> 33) & 0x7FFF_FFFF) / CGFloat(0x7FFF_FFFF)
}

cg.saveGState()
// Layer A: Vermilion orange stipple dots fading organically upward from bottom into cotton paper
for _ in 0..<26000 {
    let x = nextUnit() * W
    // Bias y toward bottom (y=0 in AppKit coords) using power curve for natural gradient density
    let t = pow(nextUnit(), 1.65)
    let y = t * H
    let progressFromTop = 1.0 - (y / H) // 0 at top, 1 at bottom
    // Rejection probability creates airy fade into cotton paper
    if nextUnit() > (0.06 + pow(progressFromTop, 1.4) * 0.94) { continue }
    let r: CGFloat = 0.45 + nextUnit() * 0.75
    let alpha: CGFloat = 0.06 + progressFromTop * 0.34
    cg.setFillColor(rgb(0xFF4A00, alpha).cgColor)
    cg.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
}

// Layer B: Delicate warm cream highlight stipples in the lower orange zone for tactile print depth
for _ in 0..<9000 {
    let x = nextUnit() * W
    let y = pow(nextUnit(), 1.8) * (H * 0.62)
    let depth = 1.0 - (y / (H * 0.62))
    let r: CGFloat = 0.4 + nextUnit() * 0.65
    let alpha: CGFloat = 0.05 + depth * 0.22
    cg.setFillColor(rgb(0xFFF6EC, alpha).cgColor)
    cg.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
}

// Layer C: Ultra-fine paper grain across the entire canvas
for _ in 0..<6000 {
    let x = nextUnit() * W
    let y = nextUnit() * H
    let dark = nextUnit() > 0.5
    cg.setFillColor(dark ? rgb(0x1A1816, 0.024).cgColor : rgb(0xFFFFFF, 0.04).cgColor)
    cg.fill(CGRect(x: x, y: y, width: 0.9, height: 0.9))
}
cg.restoreGState()

// 3. Top Branding: Otherform vector wordmark centered cleanly near the top
if let wordmark = NSImage(contentsOf: wordmarkURL) {
    let nat = wordmark.size
    let aspect = (nat.width > 0 && nat.height > 0) ? (nat.width / nat.height) : (172.0 / 113.0)
    let drawW: CGFloat = 112
    let drawH = drawW / aspect
    let drawRect = NSRect(x: (W - drawW) / 2.0, y: H - 30 - drawH, width: drawW, height: drawH)
    wordmark.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 0.95)
}

// 4. Vertical icon centers:
// Finder coordinates (top-down): Otherform.app at (190, 195), Applications at (190, 425)
// AppKit coordinates (bottom-up): y_appkit = H - y_finder
let topIconY: CGFloat = H - 195
let botIconY: CGFloat = H - 425

// 5. Minimalist cascade of 5 vermilion-orange downward arrowheads (no stem)
let cx: CGFloat = W / 2.0
let chevCount = 5
let chevSpacing: CGFloat = 13.0
let totalSpan = CGFloat(chevCount - 1) * chevSpacing
let midY = (topIconY + botIconY) / 2.0
let startY = midY + totalSpan / 2.0

for i in 0..<chevCount {
    let tipY = startY - CGFloat(i) * chevSpacing - 4.0
    let alpha: CGFloat = 0.30 + (CGFloat(i) / CGFloat(chevCount - 1)) * 0.70
    let chev = NSBezierPath()
    chev.move(to: NSPoint(x: cx - 7.5, y: tipY + 6.5))
    chev.line(to: NSPoint(x: cx, y: tipY))
    chev.line(to: NSPoint(x: cx + 7.5, y: tipY + 6.5))
    chev.lineWidth = 2.1
    chev.lineCapStyle = .round
    chev.lineJoinStyle = .round
    orange.withAlphaComponent(alpha).setStroke()
    chev.stroke()
}

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try png.write(to: outURL)
print("Rendered vertical DMG background: \(outURL.path)")
