import AppKit
import CoreGraphics

// Renders a macOS-proportioned iconset (with standard ~9.5% macOS Dock inset & soft shadow)
// from either a directory of Icon Composer PNG exports (e.g. otherform-iOS-Default-1024@1x.png)
// or a single PNG/SVG artwork file.
guard CommandLine.arguments.count >= 3 else {
    fputs("Usage: Icon.swift OUT_ICONSET_DIR SOURCE_PNG_OR_SVG\n", stderr)
    exit(1)
}
let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
let sourceURL = URL(fileURLWithPath: CommandLine.arguments[2])
guard let img = NSImage(contentsOf: sourceURL) else {
    fatalError("Could not decode icon artwork at \(sourceURL.path)")
}
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

for (name, size) in [
    ("16x16", 16), ("16x16@2x", 32),
    ("32x32", 32), ("32x32@2x", 64),
    ("128x128", 128), ("128x128@2x", 256),
    ("256x256", 256), ("256x256@2x", 512),
    ("512x512", 512), ("512x512@2x", 1024)
] {
    let s = CGFloat(size)
    let bitmap = NSBitmapImageRep(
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
    )!
    NSGraphicsContext.saveGraphicsState()
    let gctx = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = gctx
    gctx.imageInterpolation = .high
    let cg = gctx.cgContext
    cg.setAllowsAntialiasing(true)

    // Apply standard macOS Dock squircle inset (~9.5%) so the Icon Composer squircle matches system icons
    let inset = s * 0.095
    let drawRect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    cg.saveGState()
    cg.setShadow(
        offset: CGSize(width: 0, height: -s * 0.012),
        blur: s * 0.024,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.24)
    )
    img.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
    cg.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!
        .write(to: outDir.appendingPathComponent("icon_" + name + ".png"))
}
