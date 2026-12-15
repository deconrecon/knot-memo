import AppKit
import Combine
import Foundation
import KnotCore

/// Coordinates Knot's "Find" mode: in-memory snapshot caching, debounced background search,
/// category filtering, list selection, preview lookup, and keyboard actions.
@MainActor
final class KnotFindController: ObservableObject {
    nonisolated static let maxSearchResults = 50
    nonisolated static let recentResultsLimit = 8
    static let searchDebounceNanoseconds: UInt64 = 120_000_000

    @Published private(set) var isActive: Bool = false
    @Published var query: String = "" {
        didSet {
            guard !isApplyingDebugState, oldValue != query else { return }
            clearPendingDelete(clearHintToast: true)
            if isActive {
                scheduleSearch(debounced: true, preserveSelectionPath: false)
            }
        }
    }
    @Published var selectedCategory: String? = nil {
        didSet {
            guard !isApplyingDebugState, oldValue != selectedCategory else { return }
            clearPendingDelete(clearHintToast: true)
            if isActive {
                scheduleSearch(debounced: false, preserveSelectionPath: false)
            }
        }
    }
    @Published private(set) var results: [MemorySearchResult] = []
    @Published var selectedIndex: Int = 0 {
        didSet {
            guard !isApplyingDebugState, oldValue != selectedIndex else { return }
            clearPendingDelete(clearHintToast: true)
        }
    }
    @Published private(set) var pendingDeletePath: String? = nil
    @Published private(set) var snapshot: [StoredMemoryEntry] = []
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var hasLoadedSnapshot: Bool = false

    @Published private(set) var toastMessage: String? = nil
    @Published private(set) var toastIsError: Bool = false

    @Published private(set) var searchFocusSignal: Int = 0
    private(set) var shouldSelectAllOnFocus: Bool = false

    let settingsStore: KnotSettingsStore

    /// Called after leaving Find mode; Bool indicates whether composing cursor should move to the end.
    var onDidLeave: ((Bool) -> Void)?
    /// Called when the user triggers "Save query as new memory" from an empty search result.
    var onCreateNoteFromQuery: ((String) -> Void)?

    private var snapshotByRelativePath: [String: StoredMemoryEntry] = [:]
    private var loadTask: Task<Void, Never>?
    private var loadGeneration: Int = 0
    private var searchTask: Task<Void, Never>?
    private var searchGeneration: Int = 0
    private var toastTimer: Timer?
    private var pendingDeleteTimer: Timer?
    private var isDeleting: Bool = false
    private var preferredIndexAfterReload: Int? = nil
    private var rootDirectoryObserver: AnyCancellable?
    private var isApplyingDebugState: Bool = false

    init(settingsStore: KnotSettingsStore = .shared, observeSettings: Bool = true) {
        self.settingsStore = settingsStore
        if observeSettings {
            rootDirectoryObserver = settingsStore.$config
                .map(\.rootDirectoryPath)
                .removeDuplicates()
                .dropFirst()
                .sink { [weak self] _ in
                    self?.reloadSnapshot()
                }
        }
    }

    // MARK: - Derived State

    var isRootDirectoryConfigured: Bool {
        settingsStore.config.isRootDirectoryConfigured
    }

    var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasQuery: Bool {
        !trimmedQuery.isEmpty
    }

    var queryTerms: [String] {
        MemorySearch.tokenize(query)
    }

    var selectedResult: MemorySearchResult? {
        guard results.indices.contains(selectedIndex) else { return nil }
        return results[selectedIndex]
    }

    /// Resolves the full note for the preview pane directly from the in-memory snapshot (no disk read).
    var selectedEntry: StoredMemoryEntry? {
        guard let result = selectedResult else { return nil }
        return snapshotByRelativePath[result.relativePath]
    }

    var selectedFileURL: URL? {
        guard let result = selectedResult,
              let rootURL = settingsStore.rootDirectoryURL else {
            return nil
        }
        return rootURL.appendingPathComponent(result.relativePath, isDirectory: false)
    }

    var canCreateNoteFromEmptySearch: Bool {
        isRootDirectoryConfigured && hasQuery && !isLoading && results.isEmpty
    }

    // MARK: - Lifecycle Actions

    func enter() {
        if let selectedCategory, !settingsStore.taxonomy.categoryNames.contains(selectedCategory) {
            self.selectedCategory = nil
        }
        clearPendingDelete()
        clearToast()
        isActive = true
        requestSearchFocus(selectAll: true)
        if !snapshot.isEmpty && results.isEmpty {
            scheduleSearch(debounced: false, preserveSelectionPath: true)
        }
        reloadSnapshot()
    }

    func leave() {
        guard isActive else { return }
        searchTask?.cancel()
        searchTask = nil
        clearPendingDelete()
        clearToast()
        isActive = false
        onDidLeave?(false)
    }

    func requestSearchFocus(selectAll: Bool) {
        shouldSelectAllOnFocus = selectAll
        searchFocusSignal &+= 1
    }

    func ensureSnapshotLoadedIfNeeded() {
        if !hasLoadedSnapshot && !isLoading {
            reloadSnapshot()
        }
    }

    // MARK: - Selection & Filtering

    func selectCategory(_ category: String?) {
        if selectedCategory != category {
            selectedCategory = category
        }
    }

    func select(index: Int) {
        guard results.indices.contains(index) else { return }
        selectedIndex = index
    }

    func moveSelection(delta: Int) {
        guard !results.isEmpty else { return }
        let next = min(max(selectedIndex + delta, 0), results.count - 1)
        selectedIndex = next
    }

    // MARK: - Item Actions

    func openSelected() {
        guard let url = selectedFileURL else { return }
        NSWorkspace.shared.open(url)
    }

    func copySelectedBody() {
        guard let entry = selectedEntry else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(entry.note.body, forType: .string)
        showToast(settingsStore.t(.findCopiedBody), isError: false)
    }

    func copySelectedPath() {
        guard let url = selectedFileURL else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.path, forType: .string)
        showToast(settingsStore.t(.findCopiedPath), isError: false)
    }

    func requestDeleteSelected() {
        guard !isDeleting, let result = selectedResult else { return }
        let targetPath = result.relativePath
        if pendingDeletePath == targetPath {
            let deletedIndex = selectedIndex
            clearPendingDelete(clearHintToast: false)
            performDelete(relativePath: targetPath, originalIndex: deletedIndex)
        } else {
            clearPendingDelete(clearHintToast: false)
            pendingDeletePath = targetPath
            showToast(settingsStore.t(.findDeleteConfirmHint), isError: false, duration: 4.0)
            pendingDeleteTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.clearPendingDelete(clearHintToast: true)
                }
            }
        }
    }

    private func performDelete(relativePath: String, originalIndex: Int) {
        guard let rootURL = settingsStore.rootDirectoryURL else {
            showToast(settingsStore.t(.errorMissingRootDirectory), isError: true)
            return
        }

        let taxonomySnapshot = settingsStore.taxonomy
        let languageSnapshot = settingsStore.resolvedLanguage
        isDeleting = true

        Task { [weak self] in
            let outcome: Result<TrashMemoryResult, Error> = await Task.detached(priority: .userInitiated) {
                let store = MemoryStore(rootDirectory: rootURL)
                return Result {
                    try store.trashMemoryAndRebuildIndex(
                        relativePath: relativePath,
                        taxonomy: taxonomySnapshot,
                        language: languageSnapshot
                    )
                }
            }.value

            guard let self else { return }
            self.isDeleting = false

            switch outcome {
            case .success(let trashResult):
                if trashResult.indexError != nil {
                    self.showToast(self.settingsStore.t(.findDeletedIndexFailedToast), isError: true)
                } else {
                    self.showToast(self.settingsStore.t(.findDeletedToast), isError: false)
                }
                self.preferredIndexAfterReload = originalIndex
                self.reloadSnapshot()
            case .failure(let error):
                self.showToast(
                    self.settingsStore.tf(.findDeleteFailed, error.localizedDescription),
                    isError: true
                )
            }
        }
    }

    private func clearPendingDelete(clearHintToast: Bool = false) {
        pendingDeleteTimer?.invalidate()
        pendingDeleteTimer = nil
        let hadPending = pendingDeletePath != nil
        pendingDeletePath = nil
        if clearHintToast && hadPending && toastMessage == settingsStore.t(.findDeleteConfirmHint) {
            clearToast()
        }
    }

    func createNoteFromQuery() {
        let term = trimmedQuery
        guard !term.isEmpty else { return }
        searchTask?.cancel()
        searchTask = nil
        clearPendingDelete()
        clearToast()
        isActive = false
        onCreateNoteFromQuery?(term)
        onDidLeave?(true)
    }

    // MARK: - Snapshot Loading & Background Search

    func reloadSnapshot() {
        loadTask?.cancel()
        loadGeneration &+= 1
        let generation = loadGeneration

        guard let rootURL = settingsStore.rootDirectoryURL else {
            snapshot = []
            snapshotByRelativePath = [:]
            results = []
            selectedIndex = 0
            preferredIndexAfterReload = nil
            isLoading = false
            hasLoadedSnapshot = true
            return
        }

        isLoading = true
        loadTask = Task { [weak self] in
            let outcome: Result<[StoredMemoryEntry], Error> = await Task.detached(priority: .userInitiated) {
                let store = MemoryStore(rootDirectory: rootURL)
                return Result { try store.loadAllMemories() }
            }.value

            guard !Task.isCancelled else { return }
            guard let self, self.loadGeneration == generation else { return }

            self.isLoading = false
            self.hasLoadedSnapshot = true

            switch outcome {
            case .success(let entries):
                self.snapshot = entries
                var lookup: [String: StoredMemoryEntry] = [:]
                lookup.reserveCapacity(entries.count)
                for entry in entries {
                    lookup[entry.relativePath] = entry
                }
                self.snapshotByRelativePath = lookup
                let fallbackIndex = self.preferredIndexAfterReload
                self.preferredIndexAfterReload = nil
                if self.isActive {
                    self.scheduleSearch(
                        debounced: false,
                        preserveSelectionPath: true,
                        fallbackSelectedIndex: fallbackIndex
                    )
                }
            case .failure(let error):
                self.preferredIndexAfterReload = nil
                self.showToast(
                    self.settingsStore.tf(.findLoadFailed, error.localizedDescription),
                    isError: true
                )
            }
        }
    }

    private func scheduleSearch(
        debounced: Bool,
        preserveSelectionPath: Bool,
        fallbackSelectedIndex: Int? = nil
    ) {
        searchTask?.cancel()
        searchGeneration &+= 1
        let generation = searchGeneration
        if !preserveSelectionPath {
            preferredIndexAfterReload = nil
        }

        guard isRootDirectoryConfigured else {
            results = []
            selectedIndex = 0
            return
        }

        let snapshotCopy = snapshot
        let currentQuery = trimmedQuery
        let currentCategory = selectedCategory
        let previousSelectedPath = preserveSelectionPath ? selectedResult?.relativePath : nil

        searchTask = Task { [weak self] in
            if debounced {
                try? await Task.sleep(nanoseconds: Self.searchDebounceNanoseconds)
                guard !Task.isCancelled else { return }
            }

            let computed: [MemorySearchResult] = await Task.detached(priority: .userInitiated) {
                if currentQuery.isEmpty {
                    return MemorySearch.recent(
                        limit: KnotFindController.recentResultsLimit,
                        category: currentCategory,
                        in: snapshotCopy
                    )
                }
                let queryObj = MemorySearchQuery(
                    text: currentQuery,
                    limit: KnotFindController.maxSearchResults,
                    category: currentCategory
                )
                return MemorySearch.search(queryObj, in: snapshotCopy)
            }.value

            guard !Task.isCancelled else { return }
            guard let self, self.searchGeneration == generation else { return }

            self.results = computed
            if let prevPath = previousSelectedPath,
               let matchingIdx = computed.firstIndex(where: { $0.relativePath == prevPath }) {
                self.selectedIndex = matchingIdx
            } else if let fallback = fallbackSelectedIndex, !computed.isEmpty {
                self.selectedIndex = min(max(fallback, 0), computed.count - 1)
            } else {
                self.selectedIndex = 0
            }
            if let pending = self.pendingDeletePath,
               pending != self.selectedResult?.relativePath {
                self.clearPendingDelete(clearHintToast: true)
            }
        }
    }

    // MARK: - Toast Management

    func clearToast() {
        toastTimer?.invalidate()
        toastTimer = nil
        toastMessage = nil
        toastIsError = false
    }

    private func showToast(_ message: String, isError: Bool, duration: TimeInterval? = nil) {
        toastMessage = message
        toastIsError = isError
        toastTimer?.invalidate()
        let timeout = duration ?? (isError ? 5.0 : 2.2)
        toastTimer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.clearToast()
            }
        }
    }

    // MARK: - Debug Gallery Support

    /// Synchronously sets Find state for deterministic offscreen gallery captures without async tasks.
    func applyDebugGalleryState(
        isActive: Bool,
        query: String = "",
        selectedCategory: String? = nil,
        snapshot: [StoredMemoryEntry] = [],
        results: [MemorySearchResult] = [],
        selectedIndex: Int = 0,
        toastMessage: String? = nil,
        toastIsError: Bool = false
    ) {
        isApplyingDebugState = true
        defer { isApplyingDebugState = false }

        loadTask?.cancel()
        loadTask = nil
        searchTask?.cancel()
        searchTask = nil
        toastTimer?.invalidate()
        toastTimer = nil
        pendingDeleteTimer?.invalidate()
        pendingDeleteTimer = nil
        pendingDeletePath = nil
        preferredIndexAfterReload = nil
        isDeleting = false

        self.isActive = isActive
        self.query = query
        self.selectedCategory = selectedCategory
        self.snapshot = snapshot
        var lookup: [String: StoredMemoryEntry] = [:]
        lookup.reserveCapacity(snapshot.count)
        for entry in snapshot {
            lookup[entry.relativePath] = entry
        }
        self.snapshotByRelativePath = lookup
        self.results = results
        self.selectedIndex = results.indices.contains(selectedIndex) ? selectedIndex : 0
        self.isLoading = false
        self.hasLoadedSnapshot = true
        self.toastMessage = toastMessage
        self.toastIsError = toastIsError
    }
}
