import Combine
import Foundation
import KnotCore
import ServiceManagement

/// Manages persistent Knot settings in UserDefaults, API key in Keychain,
/// resolved UI language, and category taxonomy synced with `.knot/taxonomy.json`.
@MainActor
final class KnotSettingsStore: ObservableObject {
    static let shared = KnotSettingsStore()
    static let followInterfaceDictationCode = ""

    private static let configStorageKey = "knot.config.v1"

    private let defaults: UserDefaults
    private let keychain: KeychainStoring

    @Published var config: KnotConfig {
        didSet {
            guard !isBootstrapping else { return }
            persistConfig()
            let newResolved = ResolvedLanguage.resolve(config.interfaceLanguage)
            if newResolved != resolvedLanguage {
                resolvedLanguage = newResolved
                onLanguageChanged?(newResolved)
                if !config.isRootDirectoryConfigured {
                    taxonomy = Taxonomy.defaultTaxonomy(for: newResolved)
                }
            }
            if oldValue.primaryHotkey != config.primaryHotkey
                || oldValue.enableLegacyAgentMode != config.enableLegacyAgentMode
                || oldValue.enableDictation != config.enableDictation
            {
                onHotkeySettingsChanged?()
            }
            if oldValue.launchAtLogin != config.launchAtLogin {
                applyLaunchAtLogin(config.launchAtLogin)
            }
            if oldValue.rootDirectoryPath != config.rootDirectoryPath {
                reloadTaxonomy()
                onRootDirectoryChanged?()
            }
        }
    }

    @Published private(set) var apiKey: String
    @Published private(set) var resolvedLanguage: ResolvedLanguage
    @Published private(set) var taxonomy: Taxonomy

    var onHotkeySettingsChanged: (() -> Void)?
    var onLanguageChanged: ((ResolvedLanguage) -> Void)?
    var onRootDirectoryChanged: (() -> Void)?

    private var isBootstrapping = true

    init(
        defaults: UserDefaults = .standard,
        keychain: KeychainStoring = KeychainStore()
    ) {
        self.defaults = defaults
        self.keychain = keychain

        let loadedConfig: KnotConfig
        if let data = defaults.data(forKey: Self.configStorageKey),
           let decoded = try? JSONDecoder().decode(KnotConfig.self, from: data)
        {
            loadedConfig = decoded
        } else {
            // Default dictation language follows the interface language.
            loadedConfig = KnotConfig(transcriptionLanguage: Self.followInterfaceDictationCode)
        }

        let resolved = ResolvedLanguage.resolve(loadedConfig.interfaceLanguage)
        self.config = loadedConfig
        self.resolvedLanguage = resolved
        self.apiKey = (try? keychain.load(account: KeychainStore.apiKeyAccount)) ?? ""
        self.taxonomy = Taxonomy.defaultTaxonomy(for: resolved)
        self.isBootstrapping = false

        reloadTaxonomy()
    }

    // MARK: - Localization Helpers

    func t(_ key: L10n) -> String {
        key.text(resolvedLanguage)
    }

    func tf(_ key: L10n, _ args: CVarArg...) -> String {
        let template = key.text(resolvedLanguage)
        return String(
            format: template,
            locale: Locale(identifier: resolvedLanguage.localeIdentifier),
            arguments: args
        )
    }

    // MARK: - Derived Configuration

    var rootDirectoryURL: URL? {
        // KNOT-HOOK (debug): KNOT_DEBUG_ROOT points this process at another library without touching saved settings
        if let debugRoot = ProcessInfo.processInfo.environment["KNOT_DEBUG_ROOT"], !debugRoot.isEmpty {
            return URL(fileURLWithPath: (debugRoot as NSString).expandingTildeInPath, isDirectory: true)
        }
        let trimmed = config.rootDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    var needsInitialSetup: Bool {
        !config.isRootDirectoryConfigured
            || config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var effectiveTranscriptionLocaleIdentifier: String {
        let raw = config.transcriptionLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw == "zh-CN" || raw == "en-US" {
            return raw
        }
        return resolvedLanguage == .en ? "en-US" : "zh-CN"
    }

    // MARK: - Mutations

    func updateBaseURL(_ newBaseURL: String) {
        var updated = config
        updated.updateBaseURL(newBaseURL)
        config = updated
    }

    func updateRootDirectory(_ path: String) {
        var updated = config
        updated.rootDirectoryPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        config = updated
    }

    func saveAPIKey(_ newKey: String) {
        let trimmed = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        apiKey = trimmed
        if trimmed.isEmpty {
            try? keychain.delete(account: KeychainStore.apiKeyAccount)
        } else {
            try? keychain.save(secret: trimmed, account: KeychainStore.apiKeyAccount)
        }
    }

    func clearAPIKey() {
        saveAPIKey("")
    }

    // MARK: - Taxonomy Management

    func reloadTaxonomy() {
        guard let rootURL = rootDirectoryURL else {
            taxonomy = Taxonomy.defaultTaxonomy(for: resolvedLanguage)
            return
        }
        let store = TaxonomyStore(rootDirectory: rootURL)
        if let loaded = try? store.loadOrCreate(defaultLanguage: resolvedLanguage) {
            taxonomy = loaded
        } else {
            taxonomy = Taxonomy.defaultTaxonomy(for: resolvedLanguage)
        }
    }

    func addCategory(name: String, description: String) throws {
        var updated = taxonomy
        try updated.addCategory(name: name, description: description)
        try persistTaxonomy(updated)
        taxonomy = updated
    }

    func removeCategory(name: String) throws {
        var updated = taxonomy
        try updated.removeCategory(name: name)
        try persistTaxonomy(updated)
        taxonomy = updated
    }

    func updateCategoryDescription(name: String, description: String) throws {
        var updated = taxonomy
        try updated.updateDescription(for: name, description: description)
        try persistTaxonomy(updated)
        taxonomy = updated
    }

    func createCategoryIfNeeded(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if taxonomy.contains(name: trimmed) {
            return
        }
        try? addCategory(name: trimmed, description: "")
    }

    private func persistTaxonomy(_ updated: Taxonomy) throws {
        guard let rootURL = rootDirectoryURL else { return }
        let store = TaxonomyStore(rootDirectory: rootURL)
        try store.save(updated)
    }

    // MARK: - Persistence & System Integration

    private func persistConfig() {
        if let data = try? JSONEncoder().encode(config) {
            defaults.set(data, forKey: Self.configStorageKey)
        }
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        if enabled {
            try? SMAppService.mainApp.register()
        } else {
            try? SMAppService.mainApp.unregister()
        }
    }
}
