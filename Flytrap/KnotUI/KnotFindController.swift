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
            if isActive {
                scheduleSearch(debounced: true, preserveSelectionPath: false)
            }
        }
    }
    @Published var selectedCategory: String? = nil {
        didSet {
            guard !isApplyingDebugState, oldValue != selectedCategory else { return }
            if isActive {
                scheduleSearch(debounced: false, preserveSelectionPath: false)
            }
        }
    }
    @Published private(set) var results: [MemorySearchResult] = []
    @Published var selectedIndex: Int = 0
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

    func createNoteFromQuery() {
        let term = trimmedQuery
        guard !term.isEmpty else { return }
        searchTask?.cancel()
        searchTask = nil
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
                if self.isActive {
                    self.scheduleSearch(debounced: false, preserveSelectionPath: true)
                }
            case .failure(let error):
                self.showToast(
                    self.settingsStore.tf(.findLoadFailed, error.localizedDescription),
                    isError: true
                )
            }
        }
    }

    private func scheduleSearch(debounced: Bool, preserveSelectionPath: Bool) {
        searchTask?.cancel()
        searchGeneration &+= 1
        let generation = searchGeneration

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
            } else {
                self.selectedIndex = 0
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

    private func showToast(_ message: String, isError: Bool) {
        toastMessage = message
        toastIsError = isError
        toastTimer?.invalidate()
        let duration: TimeInterval = isError ? 5.0 : 2.2
        toastTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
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
