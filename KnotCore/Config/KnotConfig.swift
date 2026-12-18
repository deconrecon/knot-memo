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

/// Visual theme for the capture panel.
public enum AppTheme: String, Codable, CaseIterable, Sendable, Equatable {
    case paper
    case ruler
    case clear
}

/// Controls model reasoning / thinking depth.
public enum ThinkingMode: String, Codable, CaseIterable, Sendable, Equatable {
    case off
    case auto
    case low
    case medium
    case high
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
    public var thinkingMode: ThinkingMode
    public var timeoutSeconds: Int
    public var maxGrillRounds: Int
    public var primaryHotkey: HotkeyPreset
    public var transcriptionLanguage: String
    public var interfaceLanguage: AppLanguage
    public var launchAtLogin: Bool
    public var enableLegacyAgentMode: Bool
    public var appearance: AppAppearance
    public var theme: AppTheme
    /// Voice input (microphone button and ⌃⇧Space). Off by default: the button is easy to hit by accident.
    public var enableDictation: Bool
    /// Retention days for temporary (`low`) memories before they are eligible for archiving.
    public var temporaryRetentionDays: Int
    /// Whether Knot automatically archives expired temporary memories.
    public var autoArchiveTemporary: Bool
    /// Whether AI organization is allowed to suggest `low` (temporary) importance.
    public var allowAITemporary: Bool

    /// Backwards-compatible read-only view of `thinkingMode == .off`.
    public var disableThinking: Bool {
        thinkingMode == .off
    }

    public init(
        rootDirectoryPath: String = "",
        baseURL: String = "",
        modelName: String = "",
        thinkingMode: ThinkingMode = .off,
        timeoutSeconds: Int = KnotConfig.defaultTimeoutSeconds,
        maxGrillRounds: Int = KnotConfig.defaultMaxGrillRounds,
        primaryHotkey: HotkeyPreset = .controlOptionK,
        transcriptionLanguage: String = "zh-CN",
        interfaceLanguage: AppLanguage = .system,
        launchAtLogin: Bool = false,
        enableLegacyAgentMode: Bool = false,
        appearance: AppAppearance = .system,
        theme: AppTheme = .paper,
        enableDictation: Bool = false,
        temporaryRetentionDays: Int = MemoryImportancePolicy.defaultRetentionDays,
        autoArchiveTemporary: Bool = true,
        allowAITemporary: Bool = true
    ) {
        self.rootDirectoryPath = rootDirectoryPath
        self.baseURL = baseURL
        self.modelName = modelName
        self.thinkingMode = thinkingMode
        self.timeoutSeconds = timeoutSeconds
        self.maxGrillRounds = maxGrillRounds
        self.primaryHotkey = primaryHotkey
        self.transcriptionLanguage = transcriptionLanguage
        self.interfaceLanguage = interfaceLanguage
        self.launchAtLogin = launchAtLogin
        self.enableLegacyAgentMode = enableLegacyAgentMode
        self.appearance = appearance
        self.theme = theme
        self.enableDictation = enableDictation
        self.temporaryRetentionDays = temporaryRetentionDays
        self.autoArchiveTemporary = autoArchiveTemporary
        self.allowAITemporary = allowAITemporary
    }

    private enum CodingKeys: String, CodingKey {
        case rootDirectoryPath, baseURL, modelName, thinkingMode, disableThinking, timeoutSeconds, maxGrillRounds
        case primaryHotkey, transcriptionLanguage, interfaceLanguage, launchAtLogin, enableLegacyAgentMode
        case appearance, theme, enableDictation
        case temporaryRetentionDays, autoArchiveTemporary, allowAITemporary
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

        let resolvedThinkingMode: ThinkingMode
        if container.contains(.thinkingMode) {
            resolvedThinkingMode = (try? container.decodeIfPresent(ThinkingMode.self, forKey: .thinkingMode)) ?? .off
        } else if let legacyDisable = try? container.decodeIfPresent(Bool.self, forKey: .disableThinking) {
            resolvedThinkingMode = legacyDisable ? .off : .auto
        } else {
            resolvedThinkingMode = .off
        }

        self.init(
            rootDirectoryPath: value(.rootDirectoryPath, defaults.rootDirectoryPath),
            baseURL: value(.baseURL, defaults.baseURL),
            modelName: value(.modelName, defaults.modelName),
            thinkingMode: resolvedThinkingMode,
            timeoutSeconds: value(.timeoutSeconds, defaults.timeoutSeconds),
            maxGrillRounds: value(.maxGrillRounds, defaults.maxGrillRounds),
            primaryHotkey: value(.primaryHotkey, defaults.primaryHotkey),
            transcriptionLanguage: value(.transcriptionLanguage, defaults.transcriptionLanguage),
            interfaceLanguage: value(.interfaceLanguage, defaults.interfaceLanguage),
            launchAtLogin: value(.launchAtLogin, defaults.launchAtLogin),
            enableLegacyAgentMode: value(.enableLegacyAgentMode, defaults.enableLegacyAgentMode),
            appearance: value(.appearance, defaults.appearance),
            theme: value(.theme, defaults.theme),
            enableDictation: value(.enableDictation, defaults.enableDictation),
            temporaryRetentionDays: value(.temporaryRetentionDays, defaults.temporaryRetentionDays),
            autoArchiveTemporary: value(.autoArchiveTemporary, defaults.autoArchiveTemporary),
            allowAITemporary: value(.allowAITemporary, defaults.allowAITemporary)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(rootDirectoryPath, forKey: .rootDirectoryPath)
        try container.encode(baseURL, forKey: .baseURL)
        try container.encode(modelName, forKey: .modelName)
        try container.encode(thinkingMode, forKey: .thinkingMode)
        try container.encode(timeoutSeconds, forKey: .timeoutSeconds)
        try container.encode(maxGrillRounds, forKey: .maxGrillRounds)
        try container.encode(primaryHotkey, forKey: .primaryHotkey)
        try container.encode(transcriptionLanguage, forKey: .transcriptionLanguage)
        try container.encode(interfaceLanguage, forKey: .interfaceLanguage)
        try container.encode(launchAtLogin, forKey: .launchAtLogin)
        try container.encode(enableLegacyAgentMode, forKey: .enableLegacyAgentMode)
        try container.encode(appearance, forKey: .appearance)
        try container.encode(theme, forKey: .theme)
        try container.encode(enableDictation, forKey: .enableDictation)
        try container.encode(temporaryRetentionDays, forKey: .temporaryRetentionDays)
        try container.encode(autoArchiveTemporary, forKey: .autoArchiveTemporary)
        try container.encode(allowAITemporary, forKey: .allowAITemporary)
    }

    public var clampedTimeoutSeconds: Int {
        min(max(timeoutSeconds, Self.minTimeoutSeconds), Self.maxTimeoutSeconds)
    }

    public var clampedMaxGrillRounds: Int {
        min(max(maxGrillRounds, Self.minGrillRounds), Self.maxGrillRoundsLimit)
    }

    public var clampedTemporaryRetentionDays: Int {
        MemoryImportancePolicy.clampRetentionDays(temporaryRetentionDays)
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
