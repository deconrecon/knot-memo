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

    nonisolated private static let debugRootDirectoryURL: URL? = {
        guard let debugRoot = ProcessInfo.processInfo.environment["KNOT_DEBUG_ROOT"],
              !debugRoot.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: (debugRoot as NSString).expandingTildeInPath, isDirectory: true)
    }()

    nonisolated static let appSupportDirectoryURL: URL = {
        if let debugRoot = debugRootDirectoryURL {
            return debugRoot.appendingPathComponent(".knot-debug-support", isDirectory: true)
        }
        return URL(
            fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Knot",
            isDirectory: true
        )
    }()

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
                if !config.isRootDirectoryConfigured || isLibraryMissing {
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
    @Published private(set) var isLibraryMissing: Bool = false

    var onHotkeySettingsChanged: (() -> Void)?
    var onLanguageChanged: ((ResolvedLanguage) -> Void)?
    var onRootDirectoryChanged: (() -> Void)?

    private struct TaxonomyFileSignature: Equatable {
        let filePath: String
        let modificationDate: Date?
        let fileSize: Int?
    }

    private var isBootstrapping = true
    private var lastTaxonomySignature: TaxonomyFileSignature? = nil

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
        resolvedRootDirectoryURL(for: config.rootDirectoryPath)
    }

    /// Resolves a configured path string into a library URL, honoring `KNOT_DEBUG_ROOT` if set.
    func resolvedRootDirectoryURL(for path: String) -> URL? {
        // KNOT-HOOK (debug): KNOT_DEBUG_ROOT points this process at another library without touching saved settings
        if let debugRootURL = Self.debugRootDirectoryURL {
            return debugRootURL
        }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    /// Re-checks whether the configured memory root folder currently exists on disk and caches the result.
    @discardableResult
    func refreshLibraryStatus() -> Bool {
        guard let rootURL = rootDirectoryURL else {
            if isLibraryMissing {
                isLibraryMissing = false
            }
            return false
        }
        let missing = !MemoryStore(rootDirectory: rootURL).libraryExists
        if isLibraryMissing != missing {
            isLibraryMissing = missing
        }
        return missing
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

    func saveAPIKey(_ newKey: String) throws {
        let trimmed = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        apiKey = trimmed
        if trimmed.isEmpty {
            try keychain.delete(account: KeychainStore.apiKeyAccount)
        } else {
            try keychain.save(secret: trimmed, account: KeychainStore.apiKeyAccount)
        }
    }

    func clearAPIKey() throws {
        try saveAPIKey("")
    }

    // MARK: - Taxonomy Management

    func reloadTaxonomy() {
        guard let rootURL = rootDirectoryURL else {
            if isLibraryMissing {
                isLibraryMissing = false
            }
            lastTaxonomySignature = nil
            taxonomy = Taxonomy.defaultTaxonomy(for: resolvedLanguage)
            return
        }
        guard !refreshLibraryStatus() else {
            lastTaxonomySignature = nil
            taxonomy = Taxonomy.defaultTaxonomy(for: resolvedLanguage)
            return
        }
        let store = TaxonomyStore(rootDirectory: rootURL)
        if let loaded = try? store.loadOrCreate(defaultLanguage: resolvedLanguage) {
            taxonomy = loaded
            lastTaxonomySignature = readTaxonomyFileSignature(for: rootURL)
        } else {
            lastTaxonomySignature = nil
            taxonomy = Taxonomy.defaultTaxonomy(for: resolvedLanguage)
        }
    }

    /// Re-reads `.knot/taxonomy.json` only when its modification date or file size changed on disk.
    /// Keeps the current in-memory taxonomy if reading or decoding fails.
    func reloadTaxonomyIfChanged() {
        guard let rootURL = rootDirectoryURL else {
            if isLibraryMissing {
                isLibraryMissing = false
            }
            lastTaxonomySignature = nil
            return
        }
        guard !refreshLibraryStatus() else {
            lastTaxonomySignature = nil
            return
        }
        let currentSignature = readTaxonomyFileSignature(for: rootURL)
        guard currentSignature != lastTaxonomySignature else {
            return
        }
        guard let currentSignature else {
            lastTaxonomySignature = nil
            return
        }
        let fileURL = TaxonomyStore(rootDirectory: rootURL).taxonomyFileURL
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(Taxonomy.self, from: data),
              !decoded.categories.isEmpty else {
            return
        }
        taxonomy = decoded
        lastTaxonomySignature = currentSignature
    }

    private func readTaxonomyFileSignature(for rootURL: URL) -> TaxonomyFileSignature? {
        let fileURL = TaxonomyStore(rootDirectory: rootURL).taxonomyFileURL
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        let values = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return TaxonomyFileSignature(
            filePath: fileURL.path,
            modificationDate: values?.contentModificationDate,
            fileSize: values?.fileSize
        )
    }

    func addCategory(name: String, description: String) throws {
        try mutateTaxonomy { taxonomy in
            try taxonomy.addCategory(name: name, description: description)
        }
    }

    func removeCategory(name: String) throws {
        try mutateTaxonomy { taxonomy in
            try taxonomy.removeCategory(name: name)
        }
    }

    func updateCategoryDescription(name: String, description: String) throws {
        try mutateTaxonomy { taxonomy in
            try taxonomy.updateDescription(for: name, description: description)
        }
    }

    func createCategoryIfNeeded(name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if taxonomy.contains(name: trimmed) {
            return
        }
        do {
            try addCategory(name: trimmed, description: "")
        } catch TaxonomyError.duplicateCategory {
            reloadTaxonomy()
        }
    }

    private func mutateTaxonomy(_ mutate: (inout Taxonomy) throws -> Void) throws {
        if let rootURL = rootDirectoryURL {
            let store = TaxonomyStore(rootDirectory: rootURL)
            let saved = try store.update(defaultLanguage: resolvedLanguage) { taxonomy in
                try mutate(&taxonomy)
            }
            taxonomy = saved
            lastTaxonomySignature = readTaxonomyFileSignature(for: rootURL)
        } else {
            var updated = taxonomy
            try mutate(&updated)
            taxonomy = updated
            lastTaxonomySignature = nil
        }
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
