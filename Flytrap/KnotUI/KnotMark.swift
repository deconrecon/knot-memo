import AppKit
import SwiftUI

/// Vector "结语" (Knot Mark) rendered in a 24×24 top-left-origin coordinate space.
enum KnotMark {
    enum Variant {
        /// Simplified mark for 16–20pt (menu bar icon and panel footer logo).
        case menuBar
        /// Detailed mark for sizes larger than 20pt.
        case full
    }

    /// Renders the Knot mark as a resolution-independent vector `NSImage`.
    static func image(
        variant: Variant,
        size: CGFloat,
        isTemplate: Bool = true,
        tintColor: NSColor? = nil,
        showPendingDot: Bool = false,
        accessibilityDescription: String? = nil
    ) -> NSImage {
        let targetSize = NSSize(width: size, height: size)
        let img = NSImage(size: targetSize, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else {
                return false
            }

            let drawColor: NSColor = isTemplate ? .black : (tintColor ?? .labelColor)
            drawColor.setStroke()
            drawColor.setFill()

            ctx.saveGState()
            ctx.scaleBy(x: rect.width / 24.0, y: rect.height / 24.0)

            drawBubbleAndTail()
            switch variant {
            case .menuBar:
                drawMenuBarInterior()
            case .full:
                drawFullInterior()
            }

            ctx.restoreGState()

            if showPendingDot {
                // 5pt solid dot at the top-right corner when drawn at 18×18pt.
                let dotDiameter = 5.0 * (min(rect.width, rect.height) / 18.0)
                let dotRect = NSRect(
                    x: rect.maxX - dotDiameter,
                    y: rect.minY,
                    width: dotDiameter,
                    height: dotDiameter
                )
                // Knock out a ring around the dot so it reads as a badge, not part of the bubble outline.
                let gap = 1.3 * (min(rect.width, rect.height) / 18.0)
                ctx.saveGState()
                ctx.setBlendMode(.clear)
                NSBezierPath(ovalIn: dotRect.insetBy(dx: -gap, dy: -gap)).fill()
                ctx.restoreGState()
                drawColor.setFill()
                NSBezierPath(ovalIn: dotRect).fill()
            }

            return true
        }
        img.isTemplate = isTemplate
        img.accessibilityDescription = accessibilityDescription
        return img
    }

    /// Convenience builder for the 18×18pt macOS menu bar template icon.
    static func menuBarImage(
        pending: Bool,
        accessibilityDescription: String? = nil
    ) -> NSImage {
        image(
            variant: .menuBar,
            size: 18,
            isTemplate: true,
            showPendingDot: pending,
            accessibilityDescription: accessibilityDescription
        )
    }

    // MARK: - 24×24 Vector Geometry (y-down)

    private static func configuredStrokePath() -> NSBezierPath {
        let path = NSBezierPath()
        path.lineWidth = 1.8
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        return path
    }

    private static func fillDot(cx: CGFloat, cy: CGFloat, radius: CGFloat) {
        let rect = NSRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2)
        NSBezierPath(ovalIn: rect).fill()
    }

    private static func drawBubbleAndTail() {
        // M8.4 18.2 H7.6 C5.6 18.2 3.8 16.4 3.8 14.4 V7.6 C3.8 5.6 5.6 3.8 7.6 3.8
        // H16.4 C18.4 3.8 20.2 5.6 20.2 7.6 V14.4 C20.2 16.4 18.4 18.2 16.4 18.2 H11.2
        let bubble = configuredStrokePath()
        bubble.move(to: NSPoint(x: 8.4, y: 18.2))
        bubble.line(to: NSPoint(x: 7.6, y: 18.2))
        bubble.curve(
            to: NSPoint(x: 3.8, y: 14.4),
            controlPoint1: NSPoint(x: 5.6, y: 18.2),
            controlPoint2: NSPoint(x: 3.8, y: 16.4)
        )
        bubble.line(to: NSPoint(x: 3.8, y: 7.6))
        bubble.curve(
            to: NSPoint(x: 7.6, y: 3.8),
            controlPoint1: NSPoint(x: 3.8, y: 5.6),
            controlPoint2: NSPoint(x: 5.6, y: 3.8)
        )
        bubble.line(to: NSPoint(x: 16.4, y: 3.8))
        bubble.curve(
            to: NSPoint(x: 20.2, y: 7.6),
            controlPoint1: NSPoint(x: 18.4, y: 3.8),
            controlPoint2: NSPoint(x: 20.2, y: 5.6)
        )
        bubble.line(to: NSPoint(x: 20.2, y: 14.4))
        bubble.curve(
            to: NSPoint(x: 16.4, y: 18.2),
            controlPoint1: NSPoint(x: 20.2, y: 16.4),
            controlPoint2: NSPoint(x: 18.4, y: 18.2)
        )
        bubble.line(to: NSPoint(x: 11.2, y: 18.2))
        bubble.stroke()

        // Tail: M8.4 18.2 C8.2 19.6 7.6 20.6 6.6 21.3
        let tail = configuredStrokePath()
        tail.move(to: NSPoint(x: 8.4, y: 18.2))
        tail.curve(
            to: NSPoint(x: 6.6, y: 21.3),
            controlPoint1: NSPoint(x: 8.2, y: 19.6),
            controlPoint2: NSPoint(x: 7.6, y: 20.6)
        )
        tail.stroke()
    }

    private static func drawMenuBarInterior() {
        // Vertical cords: M8.8 8 V12.4, M12 8 V10.6, M15.2 8 V13.4
        let cords = configuredStrokePath()
        cords.move(to: NSPoint(x: 8.8, y: 8.0))
        cords.line(to: NSPoint(x: 8.8, y: 12.4))
        cords.move(to: NSPoint(x: 12.0, y: 8.0))
        cords.line(to: NSPoint(x: 12.0, y: 10.6))
        cords.move(to: NSPoint(x: 15.2, y: 8.0))
        cords.line(to: NSPoint(x: 15.2, y: 13.4))
        cords.stroke()

        // Solid knot dots
        fillDot(cx: 6.2, cy: 21.5, radius: 1.5)
        fillDot(cx: 8.8, cy: 13.2, radius: 1.45)
        fillDot(cx: 12.0, cy: 11.4, radius: 1.45)
        fillDot(cx: 15.2, cy: 14.2, radius: 1.45)
    }

    private static func drawFullInterior() {
        // Horizontal bar: M7.6 7.9 H16.4
        // Vertical cords: M9 7.9 V14.4, M12 7.9 V12.6, M15 7.9 V14.8
        let cords = configuredStrokePath()
        cords.move(to: NSPoint(x: 7.6, y: 7.9))
        cords.line(to: NSPoint(x: 16.4, y: 7.9))
        cords.move(to: NSPoint(x: 9.0, y: 7.9))
        cords.line(to: NSPoint(x: 9.0, y: 14.4))
        cords.move(to: NSPoint(x: 12.0, y: 7.9))
        cords.line(to: NSPoint(x: 12.0, y: 12.6))
        cords.move(to: NSPoint(x: 15.0, y: 7.9))
        cords.line(to: NSPoint(x: 15.0, y: 14.8))
        cords.stroke()

        // Solid knot dots
        fillDot(cx: 9.0, cy: 11.2, radius: 1.3)
        fillDot(cx: 9.0, cy: 14.4, radius: 1.3)
        fillDot(cx: 12.0, cy: 10.4, radius: 1.3)
        fillDot(cx: 15.0, cy: 12.6, radius: 1.3)
        fillDot(cx: 6.2, cy: 21.5, radius: 1.5)
    }
}

/// SwiftUI view wrapping `KnotMark` rendered in template mode so it tints cleanly with theme colors.
struct KnotMarkView: View {
    var variant: KnotMark.Variant = .menuBar
    var size: CGFloat = 16
    var color: Color

    var body: some View {
        Image(nsImage: KnotMark.image(variant: variant, size: size, isTemplate: true))
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .foregroundColor(color)
    }
}
