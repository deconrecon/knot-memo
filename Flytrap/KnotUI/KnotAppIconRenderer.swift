import AppKit

/// Draws the Knot app icon (paper squircle + vermilion "结语" mark) for the developer gallery.
/// The gallery writes an `.iconset` folder that `iconutil -c icns` turns into `packaging/Knot.icns`.
@MainActor
enum KnotAppIconRenderer {
    private static let paper = NSColor(knotHex: 0xFAF9F5)
    private static let edge = NSColor(knotHex: 0xE6E2DA)
    private static let vermilion = NSColor(knotHex: 0xC2452D)

    /// (file name, pixel size) pairs required by `iconutil`.
    static let iconsetEntries: [(String, Int)] = [
        ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
    ]

    static func writeIconset(to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, pixels) in iconsetEntries {
            if let data = pngData(pixels: pixels) {
                try? data.write(to: directory.appendingPathComponent(name))
            }
        }
    }

    static func pngData(pixels: Int) -> Data? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        rep.size = NSSize(width: pixels, height: pixels)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        draw(in: CGFloat(pixels))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    /// macOS icon grid: on a 1024 canvas the body is 824×824 with a ~185 corner radius.
    private static func draw(in side: CGFloat) {
        let unit = side / 1024
        let body = NSRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
        let shape = NSBezierPath(roundedRect: body, xRadius: 185 * unit, yRadius: 185 * unit)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
        shadow.shadowOffset = NSSize(width: 0, height: -10 * unit)
        shadow.shadowBlurRadius = 24 * unit
        shadow.set()
        paper.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()

        if side >= 64 {
            edge.setStroke()
            shape.lineWidth = max(1, 2 * unit)
            shape.stroke()
        }

        // Small sizes use the simplified mark so the cords stay legible.
        let variant: KnotMark.Variant = side <= 32 ? .menuBar : .full
        let markSide = 600 * unit
        let mark = KnotMark.image(variant: variant, size: markSide, isTemplate: false, tintColor: vermilion)
        let markRect = NSRect(
            x: body.midX - markSide / 2,
            y: body.midY - markSide / 2 + 8 * unit,
            width: markSide,
            height: markSide
        )
        mark.draw(in: markRect)
    }
}
