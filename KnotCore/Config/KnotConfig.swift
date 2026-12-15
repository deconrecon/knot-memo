import Foundation

public enum HotkeyPreset: String, Codable, CaseIterable, Sendable, Equatable {
    case controlOptionK = "ctrl+opt+k"
    case commandShiftK = "cmd+shift+k"
    case optionSpace = "opt+space"
    case controlSpace = "ctrl+space"
}

/// Panel and settings window appearance.
public enum AppAppearance: String, Codable, CaseIterable, Sendable, Equatable {
    case system
    case light
    case dark
}

/// Pure data configuration for Knot. Secrets (API keys) are stored separately in KeychainStore.
public struct KnotConfig: Codable, Equatable, Sendable {
    public static let minTimeoutSeconds = 30
    public static let maxTimeoutSeconds = 300
    public static let defaultTimeoutSeconds = 120

    public static let minGrillRounds = 0
    public static let maxGrillRoundsLimit = 3
    public static let defaultMaxGrillRounds = 2

    public var rootDirectoryPath: String
    public var baseURL: String
    public var modelName: String
    public var disableThinking: Bool
    public var timeoutSeconds: Int
    public var maxGrillRounds: Int
    public var primaryHotkey: HotkeyPreset
    public var transcriptionLanguage: String
    public var interfaceLanguage: AppLanguage
    public var launchAtLogin: Bool
    public var enableLegacyAgentMode: Bool
    public var appearance: AppAppearance

    public init(
        rootDirectoryPath: String = "",
        baseURL: String = "",
        modelName: String = "",
        disableThinking: Bool = true,
        timeoutSeconds: Int = KnotConfig.defaultTimeoutSeconds,
        maxGrillRounds: Int = KnotConfig.defaultMaxGrillRounds,
        primaryHotkey: HotkeyPreset = .controlOptionK,
        transcriptionLanguage: String = "zh-CN",
        interfaceLanguage: AppLanguage = .system,
        launchAtLogin: Bool = false,
        enableLegacyAgentMode: Bool = false,
        appearance: AppAppearance = .system
    ) {
        self.rootDirectoryPath = rootDirectoryPath
        self.baseURL = baseURL
        self.modelName = modelName
        self.disableThinking = disableThinking
        self.timeoutSeconds = timeoutSeconds
        self.maxGrillRounds = maxGrillRounds
        self.primaryHotkey = primaryHotkey
        self.transcriptionLanguage = transcriptionLanguage
        self.interfaceLanguage = interfaceLanguage
        self.launchAtLogin = launchAtLogin
        self.enableLegacyAgentMode = enableLegacyAgentMode
        self.appearance = appearance
    }

    private enum CodingKeys: String, CodingKey {
        case rootDirectoryPath, baseURL, modelName, disableThinking, timeoutSeconds, maxGrillRounds
        case primaryHotkey, transcriptionLanguage, interfaceLanguage, launchAtLogin, enableLegacyAgentMode
        case appearance
    }

    /// Tolerant decoding: a key that is missing (saved by an older version) or holds a value this
    /// version doesn't understand falls back to its default instead of failing, so adding a setting
    /// never wipes the user's saved root folder, endpoint and model.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = KnotConfig()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        self.init(
            rootDirectoryPath: value(.rootDirectoryPath, defaults.rootDirectoryPath),
            baseURL: value(.baseURL, defaults.baseURL),
            modelName: value(.modelName, defaults.modelName),
            disableThinking: value(.disableThinking, defaults.disableThinking),
            timeoutSeconds: value(.timeoutSeconds, defaults.timeoutSeconds),
            maxGrillRounds: value(.maxGrillRounds, defaults.maxGrillRounds),
            primaryHotkey: value(.primaryHotkey, defaults.primaryHotkey),
            transcriptionLanguage: value(.transcriptionLanguage, defaults.transcriptionLanguage),
            interfaceLanguage: value(.interfaceLanguage, defaults.interfaceLanguage),
            launchAtLogin: value(.launchAtLogin, defaults.launchAtLogin),
            enableLegacyAgentMode: value(.enableLegacyAgentMode, defaults.enableLegacyAgentMode),
            appearance: value(.appearance, defaults.appearance)
        )
    }

    public var clampedTimeoutSeconds: Int {
        min(max(timeoutSeconds, Self.minTimeoutSeconds), Self.maxTimeoutSeconds)
    }

    public var clampedMaxGrillRounds: Int {
        min(max(maxGrillRounds, Self.minGrillRounds), Self.maxGrillRoundsLimit)
    }

    public var isConfiguredForLLM: Bool {
        !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var isRootDirectoryConfigured: Bool {
        !rootDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Updates `baseURL`.
    public mutating func updateBaseURL(_ newBaseURL: String) {
        baseURL = newBaseURL
    }

    /// Resolves `{baseURL}/chat/completions`, tolerating trailing slashes or a full endpoint URL.
    public var chatCompletionsURL: URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasSuffix("/chat/completions") {
            return URL(string: trimmed)
        }
        return URL(string: trimmed + "/chat/completions")
    }

    /// Resolves `{baseURL}/models`, tolerating trailing slashes or a full `/chat/completions` URL.
    public var modelsURL: URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed.hasSuffix("/chat/completions") {
            trimmed = String(trimmed.dropLast("/chat/completions".count))
            while trimmed.hasSuffix("/") {
                trimmed.removeLast()
            }
        }
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed + "/models")
    }
}
