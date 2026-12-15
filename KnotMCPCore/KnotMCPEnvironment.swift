import Foundation
import KnotCore

public struct KnotMCPCLIArguments: Equatable, Sendable {
    public let rootPath: String?

    public init(rootPath: String? = nil) {
        self.rootPath = rootPath
    }

    /// Parses command-line arguments (typically `CommandLine.arguments`), supporting `--root <path>` and `--root=<path>`.
    public static func parse(_ arguments: [String]) -> KnotMCPCLIArguments {
        var rootPath: String?
        var idx = 1
        while idx < arguments.count {
            let arg = arguments[idx]
            if arg == "--root" {
                if idx + 1 < arguments.count {
                    let candidate = arguments[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !candidate.isEmpty {
                        rootPath = candidate
                    }
                    idx += 2
                    continue
                }
            } else if arg.hasPrefix("--root=") {
                let candidate = String(arg.dropFirst("--root=".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty {
                    rootPath = candidate
                }
            }
            idx += 1
        }
        return KnotMCPCLIArguments(rootPath: rootPath)
    }
}

/// Resolves the Knot memory root directory and App settings (`KnotConfig`) for the MCP server.
/// Never reads the macOS Keychain.
public struct KnotMCPEnvironment: Sendable {
    public static let appDefaultsSuiteName = "app.knotmemo.knot"
    public static let configStorageKey = "knot.config.v1"
    public static let rootEnvVarName = "KNOT_ROOT"

    public let cliRootPath: String?
    public let environmentRootPath: String?
    private let appConfigLoader: @Sendable () -> KnotConfig?

    public init(
        cliRootPath: String? = nil,
        environmentRootPath: String? = ProcessInfo.processInfo.environment[KnotMCPEnvironment.rootEnvVarName],
        appConfigLoader: @escaping @Sendable () -> KnotConfig? = KnotMCPEnvironment.defaultAppConfigLoader
    ) {
        self.cliRootPath = cliRootPath
        self.environmentRootPath = environmentRootPath
        self.appConfigLoader = appConfigLoader
    }

    public static func defaultAppConfigLoader() -> KnotConfig? {
        // Inside Knot.app/Contents/MacOS the main bundle *is* the app, and macOS refuses a
        // suite named after one's own bundle id (it reads nothing), so use the standard domain there.
        let defaults: UserDefaults? = Bundle.main.bundleIdentifier == appDefaultsSuiteName
            ? .standard
            : UserDefaults(suiteName: appDefaultsSuiteName)
        guard let defaults,
              let data = defaults.data(forKey: configStorageKey) else {
            return nil
        }
        return try? JSONDecoder().decode(KnotConfig.self, from: data)
    }

    /// Loads the current App configuration (if available).
    public func loadAppConfig() -> KnotConfig? {
        appConfigLoader()
    }

    /// Resolves the memory root directory in priority order:
    /// 1. CLI `--root <path>`
    /// 2. Environment variable `KNOT_ROOT`
    /// 3. App preferences (`UserDefaults(suiteName: "app.knotmemo.knot")` -> `knot.config.v1` -> `rootDirectoryPath`)
    public func resolveRootDirectoryURL() -> URL? {
        if let cli = normalizedDirectoryURL(from: cliRootPath) {
            return cli
        }
        if let env = normalizedDirectoryURL(from: environmentRootPath) {
            return env
        }
        if let config = appConfigLoader(),
           let configured = normalizedDirectoryURL(from: config.rootDirectoryPath) {
            return configured
        }
        return nil
    }

    public func resolveLanguage() -> ResolvedLanguage {
        let preference = appConfigLoader()?.interfaceLanguage ?? .system
        return ResolvedLanguage.resolve(preference)
    }

    private func normalizedDirectoryURL(from rawPath: String?) -> URL? {
        guard let rawPath else { return nil }
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }
}
