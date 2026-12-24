import Foundation

/// Version and links shown in "About".
public enum AppInfo {
    public static let repositoryURL = URL(string: "https://github.com/deconrecon/knot-memo")!
    public static let releasesURL = URL(string: "https://github.com/deconrecon/knot-memo/releases")!

    /// "0.4.1 (6)" from an Info.plist dictionary; nil when it has no version (a bare debug binary).
    public static func versionText(info: [String: Any]?) -> String? {
        guard let info,
              let rawShort = info["CFBundleShortVersionString"] as? String else {
            return nil
        }
        let short = rawShort.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !short.isEmpty else {
            return nil
        }
        let build = (info["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let build, !build.isEmpty {
            return "\(short) (\(build))"
        }
        return short
    }
}
