import SwiftUI

/// How large the user dragged the panel, kept apart for Capture and Find.
@MainActor
final class KnotPanelSize: ObservableObject {
    /// The part of the panel that takes the height when an edge is dragged.
    enum Region: String, CaseIterable {
        case input, draft, find

        /// The height before any drag; 0 leaves Capture's text boxes as tall as their text.
        var standard: CGFloat { self == .find ? 400 : 0 }
        var minimum: CGFloat { self == .find ? 240 : 0 }

        /// Room the rest of the panel needs on the screen.
        var reserve: CGFloat {
            switch self {
            case .input: return 160
            case .draft: return 320
            case .find: return 170
            }
        }
    }

    static let defaultCaptureWidth: CGFloat = 440
    static let defaultFindWidth: CGFloat = 680
    nonisolated static let defaultMaxHeight: CGFloat = 760

    /// Visible size of the panel's screen. It limits the sizes read here, never the saved ones.
    var screen = NSSize(width: 100_000, height: 100_000) {
        willSet {
            if newValue != screen { objectWillChange.send() }
        }
    }

    private struct Drag {
        let isFind: Bool
        let panel: NSSize
        let region: Region?
        let regionHeight: CGFloat
    }

    private let defaults: UserDefaults?
    private var drag: Drag?
    /// Dragged sizes by defaults key; a size back at its standard has no entry.
    @Published private var dragged: [String: CGFloat] = [:]

    /// - Parameter defaults: nil neither reads nor saves, for the gallery and tests.
    init(defaults: UserDefaults?) {
        self.defaults = defaults
        for key in [false, true].map(Self.widthKey) + Region.allCases.map(Self.heightKey) {
            if let value = defaults?.object(forKey: key) as? Double, value.isFinite, value > 0 {
                dragged[key] = value
            }
        }
    }

    func width(isFind: Bool) -> CGFloat {
        fitting(dragged[Self.widthKey(isFind: isFind)] ?? 0, isFind: isFind)
    }

    func height(of region: Region) -> CGFloat {
        fitting(dragged[Self.heightKey(of: region)] ?? region.standard, in: region)
    }

    /// Tallest the panel and its content get.
    var maxHeight: CGFloat {
        max(Self.defaultMaxHeight, screen.height)
    }

    // MARK: - Dragging

    /// - Parameter region: nil when nothing in the panel can change its height.
    func beginDrag(isFind: Bool, panel: NSSize, region: Region?, regionHeight: CGFloat) {
        drag = Drag(isFind: isFind, panel: panel, region: region, regionHeight: regionHeight)
    }

    func drag(to size: NSSize) {
        guard let drag else { return }
        let width = fitting(size.width, isFind: drag.isFind)
        set(width, standard: Self.defaultWidth(isFind: drag.isFind), for: Self.widthKey(isFind: drag.isFind))
        if let region = drag.region {
            let height = fitting(drag.regionHeight + size.height - drag.panel.height, in: region)
            set(height, standard: region.standard, for: Self.heightKey(of: region))
        }
    }

    /// Saves the sizes. A text box taller than the user dragged it holds more text than fits,
    /// so it goes back to following its text.
    func endDrag(regionHeight: CGFloat?) {
        guard let drag else { return }
        self.drag = nil
        var keys = [Self.widthKey(isFind: drag.isFind)]
        if let region = drag.region {
            keys.append(Self.heightKey(of: region))
            if region != .find, let regionHeight, regionHeight > height(of: region) + 0.5 {
                set(region.standard, standard: region.standard, for: Self.heightKey(of: region))
            }
        }
        for key in keys {
            if let value = dragged[key] {
                defaults?.set(Double(value), forKey: key)
            } else {
                defaults?.removeObject(forKey: key)
            }
        }
    }

    // MARK: - Helpers

    private func set(_ value: CGFloat, standard: CGFloat, for key: String) {
        let new = value == standard ? nil : value
        if dragged[key] != new { dragged[key] = new }
    }

    private func fitting(_ width: CGFloat, isFind: Bool) -> CGFloat {
        let minimum = Self.defaultWidth(isFind: isFind)
        return min(max(width, minimum), max(screen.width, minimum))
    }

    private func fitting(_ height: CGFloat, in region: Region) -> CGFloat {
        min(max(height, region.minimum), max(screen.height - region.reserve, region.minimum))
    }

    private static func defaultWidth(isFind: Bool) -> CGFloat {
        isFind ? defaultFindWidth : defaultCaptureWidth
    }

    private static func widthKey(isFind: Bool) -> String {
        "KnotPanelWidth.\(isFind ? "find" : "capture")"
    }

    private static func heightKey(of region: Region) -> String {
        "KnotPanelHeight.\(region.rawValue)"
    }
}

/// Marks the part of the panel whose height an edge drag changes; `AppDelegate` finds it in the view tree.
struct KnotResizableRegion: NSViewRepresentable {
    let region: KnotPanelSize.Region

    final class Marker: NSView {
        var region: KnotPanelSize.Region?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Marker {
        Marker()
    }

    func updateNSView(_ marker: Marker, context: Context) {
        marker.region = region
    }

    /// The region on screen inside `view` and its current height.
    static func find(in view: NSView) -> (region: KnotPanelSize.Region, height: CGFloat)? {
        if let marker = view as? Marker, let region = marker.region {
            return (region, marker.frame.height)
        }
        return view.subviews.lazy.compactMap { find(in: $0) }.first
    }
}

extension NSView {
    /// Lays out SwiftUI content with the changes made just now. Before macOS 26 a change marks its view
    /// only on the next turn of the run loop, so `layoutSubtreeIfNeeded()` alone would still use the old values.
    func layOutPendingChanges() {
        needsLayout = true
        layoutSubtreeIfNeeded()
    }
}
