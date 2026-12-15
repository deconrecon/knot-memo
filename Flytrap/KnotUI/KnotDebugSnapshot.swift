import AppKit

/// Developer aid for checking the UI without screen-recording permission.
/// When the environment variable `KNOT_DEBUG_SNAPSHOT_DIR` is set, writes a PNG of each visible
/// window of this app plus a text file listing their frames. Does nothing otherwise.
enum KnotDebugSnapshot {
    static var directory: URL? {
        guard let path = ProcessInfo.processInfo.environment["KNOT_DEBUG_SNAPSHOT_DIR"],
              !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    @MainActor
    static func captureVisibleWindows(label: String) {
        guard let dir = directory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var lines: [String] = []
        for window in NSApp.windows where window.isVisible {
            let name = "\(label)-\(window.windowNumber)"
            lines.append(
                "\(name) \(type(of: window)) frame=\(NSStringFromRect(window.frame)) "
                    + "alpha=\(window.alphaValue) key=\(window.isKeyWindow) level=\(window.level.rawValue)"
            )
            guard let view = window.contentView?.superview ?? window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: dir.appendingPathComponent("\(name).png"))
            }
        }
        let report = lines.joined(separator: "\n") + "\n"
        try? report.write(to: dir.appendingPathComponent("\(label)-windows.txt"), atomically: true, encoding: .utf8)
    }
}
