import AppKit
import Combine
import Foundation
import KnotCore

/// Coordinates Knot's "Find" mode: in-memory snapshot caching, debounced background search,
/// category and To-Do filtering, inline task toggling, Markdown editing, list selection,
/// preview lookup, and keyboard actions.
@MainActor
final class KnotFindController: ObservableObject {
    nonisolated static let maxSearchResults = 50
    nonisolated static let recentResultsLimit = 8
    static let searchDebounceNanoseconds: UInt64 = 120_000_000

    // KNOT-HOOK: Find inline editing state persisted on the controller across panel hide/show
    struct EditState: Equatable {
        let relativePath: String
        let originalTitle: String
        let originalBody: String
        var title: String
        var body: String
        var summaryOverride: String? = nil

        var hasChanges: Bool {
            title != originalTitle || body != originalBody || summaryOverride != nil
        }
    }

    // KNOT-HOOK: Find supplement state persisted on the controller across panel hide/show
    struct SupplementState: Equatable {
        let relativePath: String
        let originalTitle: String
        let originalBody: String
        let originalStatus: MemoryStatus
        var input: String
        var isWorking: Bool = false

        var hasInput: Bool {
            !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    // KNOT-HOOK: outcome reported to KNOT_DEBUG_SUPPLEMENT_FLOW
    enum SupplementDebugOutcome {
        case merged(String)
        case failed(String)
    }

    // KNOT-HOOK: summary of open checkboxes for a memory row in To-Do view
    struct TodoSummary: Equatable {
        let openCount: Int
        let earliestDue: String?
    }

    @Published private(set) var isActive: Bool = false
    @Published var query: String = "" {
        didSet {
            guard !isApplyingDebugState, oldValue != query else { return }
            cancelPendingDelete()
            if isActive {
                scheduleSearch(debounced: true, preserveSelectionPath: false)
            }
        }
    }
    @Published var selectedCategory: String? = nil {
        didSet {
            guard !isApplyingDebugState, !isMutatingFilter, oldValue != selectedCategory else { return }
            if showsTodosOnly || showsImportantOnly {
                isMutatingFilter = true
                showsTodosOnly = false
                showsImportantOnly = false
                isMutatingFilter = false
            }
            cancelPendingDelete()
            if isActive {
                scheduleSearch(debounced: false, preserveSelectionPath: false)
            }
        }
    }
    // KNOT-HOOK: To-Do filter mutually exclusive with category and important selection
    @Published var showsTodosOnly: Bool = false {
        didSet {
            guard !isApplyingDebugState, !isMutatingFilter, oldValue != showsTodosOnly else { return }
            if showsTodosOnly && (selectedCategory != nil || showsImportantOnly) {
                isMutatingFilter = true
                selectedCategory = nil
                showsImportantOnly = false
                isMutatingFilter = false
            }
            cancelPendingDelete()
            if isActive {
                scheduleSearch(debounced: false, preserveSelectionPath: false)
            }
        }
    }
    // KNOT-HOOK: Important filter mutually exclusive with category and To-Do selection
    @Published var showsImportantOnly: Bool = false {
        didSet {
            guard !isApplyingDebugState, !isMutatingFilter, oldValue != showsImportantOnly else { return }
            if showsImportantOnly && (selectedCategory != nil || showsTodosOnly) {
                isMutatingFilter = true
                selectedCategory = nil
                showsTodosOnly = false
                isMutatingFilter = false
            }
            cancelPendingDelete()
            if isActive {
                scheduleSearch(debounced: false, preserveSelectionPath: false)
            }
        }
    }
    @Published private(set) var results: [MemorySearchResult] = []
    @Published var selectedIndex: Int = 0 {
        didSet {
            guard !isApplyingDebugState, oldValue != selectedIndex else { return }
            cancelPendingDelete()
        }
    }
    @Published private(set) var pendingDeletePath: String? = nil
    @Published var editState: EditState? = nil // KNOT-HOOK
    @Published var supplementState: SupplementState? = nil // KNOT-HOOK
    @Published private(set) var snapshot: [StoredMemoryEntry] = []
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var hasLoadedSnapshot: Bool = false

    @Published private(set) var toastMessage: String? = nil
    @Published private(set) var toastIsError: Bool = false

    @Published private(set) var searchFocusSignal: Int = 0
    @Published private(set) var editFocusSignal: Int = 0 // KNOT-HOOK
    @Published private(set) var supplementFocusSignal: Int = 0 // KNOT-HOOK
    private(set) var shouldSelectAllOnFocus: Bool = false

    let settingsStore: KnotSettingsStore
    private let llmClient: OpenAICompatibleClient

    /// Called after leaving Find mode; Bool indicates whether composing cursor should move to the end.
    var onDidLeave: ((Bool) -> Void)?
    /// KNOT-HOOK: called after exiting inline editing or supplement mode so the panel can clear its shared undo manager
    var onDidEndEditing: (() -> Void)?
    /// Called when the user triggers "Save query as new memory" from an empty search result.
    var onCreateNoteFromQuery: ((String) -> Void)?
    /// KNOT-HOOK: called after manually archiving a memory from Find so cleanup banner can offer Undo
    var onDidArchive: ((ArchiveRunResult) -> Void)?
    /// KNOT-HOOK: optional debug hook invoked when an AI supplement request completes or fails
    var onDebugSupplementAIOutcome: ((SupplementDebugOutcome) -> Void)?

    private var snapshotByRelativePath: [String: StoredMemoryEntry] = [:]
    private var loadTask: Task<Void, Never>?
    private var loadGeneration: Int = 0
    private var searchTask: Task<Void, Never>?
    private var searchGeneration: Int = 0
    private var supplementTask: Task<Void, Never>?
    private var supplementRequestID: Int = 0
    private var toastTimer: Timer?
    private var pendingDiscardEditConfirmation: Bool = false
    private var pendingDiscardEditTimer: Timer?
    private var pendingDiscardSupplementConfirmation: Bool = false
    private var pendingDiscardSupplementTimer: Timer?
    private var isDeleting: Bool = false
    private var isArchiving: Bool = false
    private var isSavingEdit: Bool = false
    private var isAppendingSupplement: Bool = false
    private var togglingPaths: Set<String> = []
    private var updatingImportancePaths: Set<String> = []
    private var preferredIndexAfterReload: Int? = nil
    private var preferredSelectionPathAfterReload: String? = nil
    private var rootDirectoryObserver: AnyCancellable?
    private var isApplyingDebugState: Bool = false
    private var isMutatingFilter: Bool = false
    private var debugTodayString: String? = nil

    init(
        settingsStore: KnotSettingsStore = .shared,
        llmClient: OpenAICompatibleClient = OpenAICompatibleClient(),
        observeSettings: Bool = true
    ) {
        self.settingsStore = settingsStore
        self.llmClient = llmClient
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

    var isEditing: Bool {
        editState != nil
    }

    var isSupplementing: Bool {
        supplementState != nil
    }

    /// True while editing or supplementing a memory (blocks navigation, filtering, deletion, task toggling, and leaving Find).
    var isBusyWithNote: Bool {
        isEditing || isSupplementing
    }

    /// Relative path of the memory currently being edited or supplemented, excluded from scheduled cleanup.
    var busyRelativePath: String? {
        editState?.relativePath ?? supplementState?.relativePath
    }

    var hasUnsavedEdits: Bool {
        editState?.hasChanges ?? false
    }

    var effectiveTodayString: String {
        debugTodayString ?? MemoryTasks.formatDate(Date())
    }

    /// Computes calendar days from `effectiveTodayString` until `expires` (`yyyy-MM-dd`).
    func remainingDaysUntilExpiry(for expires: String?) -> Int? {
        guard let rawExpires = expires,
              let canonicalExpires = MemoryImportancePolicy.canonicalDateString(rawExpires),
              let canonicalToday = MemoryImportancePolicy.canonicalDateString(effectiveTodayString) else {
            return nil
        }
        return Self.calendarDayDifference(from: canonicalToday, to: canonicalExpires)
    }

    private static let canonicalDateFormatter: DateFormatter = {
        var calendar = Calendar(identifier: .gregorian)
        let utc = TimeZone(secondsFromGMT: 0) ?? .current
        calendar.timeZone = utc
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = utc
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter
    }()

    private static func calendarDayDifference(from startDay: String, to endDay: String) -> Int? {
        guard let startDate = canonicalDateFormatter.date(from: startDay),
              let endDate = canonicalDateFormatter.date(from: endDay) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar.dateComponents([.day], from: startDate, to: endDate).day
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

    func entry(for relativePath: String) -> StoredMemoryEntry? {
        snapshotByRelativePath[relativePath]
    }

    var pendingDeleteTitle: String? {
        guard let path = pendingDeletePath else { return nil }
        if let entry = snapshotByRelativePath[path] {
            return entry.note.title
        }
        return results.first(where: { $0.relativePath == path })?.title
    }

    func todoSummary(for relativePath: String) -> TodoSummary? {
        guard let entry = snapshotByRelativePath[relativePath] else { return nil }
        let tasks = MemoryTasks.parse(body: entry.note.body)
        let openTasks = tasks.filter { !$0.isDone }
        let earliestDue = openTasks.compactMap(\.due).min()
        return TodoSummary(openCount: openTasks.count, earliestDue: earliestDue)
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
            isMutatingFilter = true
            self.selectedCategory = nil
            isMutatingFilter = false
        }
        cancelPendingDelete()
        clearToast()
        isActive = true
        if isEditing {
            requestEditFocus()
        } else if isSupplementing {
            requestSupplementFocus()
        } else {
            requestSearchFocus(selectAll: true)
            if !snapshot.isEmpty && results.isEmpty {
                scheduleSearch(debounced: false, preserveSelectionPath: true)
            }
            reloadSnapshot()
        }
    }

    func leave() {
        guard isActive, !isBusyWithNote else { return }
        searchTask?.cancel()
        searchTask = nil
        cancelPendingDelete()
        clearToast()
        isActive = false
        onDidLeave?(false)
    }

    func requestSearchFocus(selectAll: Bool) {
        shouldSelectAllOnFocus = selectAll
        searchFocusSignal &+= 1
    }

    func requestEditFocus() {
        editFocusSignal &+= 1
    }

    func requestSupplementFocus() {
        supplementFocusSignal &+= 1
    }

    func ensureSnapshotLoadedIfNeeded() {
        if !hasLoadedSnapshot && !isLoading {
            reloadSnapshot()
        }
    }

    /// KNOT-HOOK: re-read the library when the panel comes back in Find mode, so memories written
    /// meanwhile by other tools (knot-mcp, Obsidian) show up. Skipped while editing or supplementing;
    /// the selection is kept by path.
    func refreshSnapshotFromDisk() {
        guard !isBusyWithNote else {
            ensureSnapshotLoadedIfNeeded()
            return
        }
        reloadSnapshot()
    }

    // MARK: - Selection & Filtering

    func selectCategory(_ category: String?) {
        guard !isBusyWithNote else { return }
        let needsUpdate = (selectedCategory != category) || showsTodosOnly || showsImportantOnly
        guard needsUpdate else { return }
        isMutatingFilter = true
        showsTodosOnly = false
        showsImportantOnly = false
        selectedCategory = category
        isMutatingFilter = false
        cancelPendingDelete()
        if isActive {
            scheduleSearch(debounced: false, preserveSelectionPath: false)
        }
    }

    // KNOT-HOOK: enable To-Do filter and clear category and important filters
    func selectTodos() {
        guard !isBusyWithNote, !showsTodosOnly else { return }
        isMutatingFilter = true
        selectedCategory = nil
        showsImportantOnly = false
        showsTodosOnly = true
        isMutatingFilter = false
        cancelPendingDelete()
        if isActive {
            scheduleSearch(debounced: false, preserveSelectionPath: false)
        }
    }

    // KNOT-HOOK: enable Important filter and clear category and To-Do filters
    func selectImportant() {
        guard !isBusyWithNote, !showsImportantOnly else { return }
        isMutatingFilter = true
        selectedCategory = nil
        showsTodosOnly = false
        showsImportantOnly = true
        isMutatingFilter = false
        cancelPendingDelete()
        if isActive {
            scheduleSearch(debounced: false, preserveSelectionPath: false)
        }
    }

    func select(index: Int) {
        guard !isBusyWithNote, results.indices.contains(index) else { return }
        selectedIndex = index
    }

    func moveSelection(delta: Int) {
        guard !isBusyWithNote, !results.isEmpty else { return }
        let next = min(max(selectedIndex + delta, 0), results.count - 1)
        selectedIndex = next
    }

    // MARK: - Item Actions

    func openSelected() {
        guard let url = selectedFileURL else { return }
        NSWorkspace.shared.open(url)
    }

    func revealInFinder(relativePath: String) {
        guard !isBusyWithNote else { return }
        guard let rootURL = settingsStore.rootDirectoryURL else {
            showToast(settingsStore.t(.errorMissingRootDirectory), isError: true)
            return
        }
        let fileURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            showToast(settingsStore.t(.findFileNotFound), isError: true)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }

    func archive(relativePath: String) {
        guard !isBusyWithNote, !isArchiving else { return }
        guard let rootURL = settingsStore.rootDirectoryURL else {
            showToast(settingsStore.t(.errorMissingRootDirectory), isError: true)
            return
        }

        let originalIndex = results.firstIndex(where: { $0.relativePath == relativePath }) ?? selectedIndex
        let taxonomySnapshot = settingsStore.taxonomy
        let languageSnapshot = settingsStore.resolvedLanguage
        cancelPendingDelete()
        isArchiving = true

        Task { [weak self] in
            let outcome: Result<ArchiveRunResult, Error> = await Task.detached(priority: .userInitiated) {
                let store = MemoryStore(rootDirectory: rootURL)
                return Result {
                    try store.archiveMemoriesAndRebuildIndex(
                        relativePaths: [relativePath],
                        taxonomy: taxonomySnapshot,
                        language: languageSnapshot,
                        reason: .manual
                    )
                }
            }.value

            guard let self else { return }
            self.isArchiving = false

            switch outcome {
            case .success(let run):
                if !run.items.isEmpty {
                    self.onDidArchive?(run)
                    self.preferredIndexAfterReload = originalIndex
                    self.reloadSnapshot()
                }
                if let indexError = run.indexError {
                    self.showToast(
                        self.settingsStore.tf(.settingsIndexRebuildFailed, indexError.localizedDescription),
                        isError: true
                    )
                } else if let firstFailure = run.failures.first {
                    self.showToast(
                        self.settingsStore.tf(.findArchiveFailed, firstFailure.reason),
                        isError: true
                    )
                }

            case .failure(let error):
                self.showToast(
                    self.settingsStore.tf(.findArchiveFailed, error.localizedDescription),
                    isError: true
                )
            }
        }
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

    // KNOT-HOOK: update one memory's importance level in place without losing selection
    func setImportance(_ importance: MemoryImportance, for relativePath: String) {
        guard !isBusyWithNote, !updatingImportancePaths.contains(relativePath) else { return }
        guard let entry = snapshotByRelativePath[relativePath] else { return }
        guard let rootURL = settingsStore.rootDirectoryURL else {
            showToast(settingsStore.t(.errorMissingRootDirectory), isError: true)
            return
        }

        let taxonomySnapshot = settingsStore.taxonomy
        let languageSnapshot = settingsStore.resolvedLanguage
        let retentionDays = settingsStore.config.clampedTemporaryRetentionDays
        updatingImportancePaths.insert(relativePath)

        Task { [weak self] in
            let outcome: Result<UpdateMemoryResult, Error> = await Task.detached(priority: .userInitiated) {
                let store = MemoryStore(rootDirectory: rootURL)
                return Result {
                    try store.setImportanceAndRebuildIndex(
                        relativePath: relativePath,
                        importance: importance,
                        retentionDays: retentionDays,
                        taxonomy: taxonomySnapshot,
                        language: languageSnapshot
                    )
                }
            }.value

            guard let self else { return }
            self.updatingImportancePaths.remove(relativePath)

            switch outcome {
            case .success(let updateResult):
                let updatedEntry = StoredMemoryEntry(
                    relativePath: entry.relativePath,
                    categoryFolder: entry.categoryFolder,
                    note: updateResult.note
                )
                if let idx = self.snapshot.firstIndex(where: { $0.relativePath == relativePath }) {
                    self.snapshot[idx] = updatedEntry
                }
                self.snapshotByRelativePath[relativePath] = updatedEntry
                if let resultIdx = self.results.firstIndex(where: { $0.relativePath == relativePath }) {
                    let old = self.results[resultIdx]
                    self.results[resultIdx] = MemorySearchResult(
                        relativePath: old.relativePath,
                        title: old.title,
                        category: old.category,
                        tags: old.tags,
                        summary: old.summary,
                        created: old.created,
                        snippet: old.snippet,
                        score: old.score,
                        importance: updateResult.note.importance,
                        expires: updateResult.note.expires
                    )
                }
                if updateResult.indexError != nil {
                    self.showToast(self.settingsStore.t(.findEditSavedIndexFailedToast), isError: true)
                } else {
                    let message: String
                    switch updateResult.note.importance {
                    case .high:
                        message = self.settingsStore.t(.findImportanceSetHighToast)
                    case .normal:
                        message = self.settingsStore.t(.findImportanceSetNormalToast)
                    case .low:
                        let expiresText = updateResult.note.expires
                            ?? MemoryImportancePolicy.expiresString(from: Date(), retentionDays: retentionDays)
                        message = self.settingsStore.tf(.findImportanceSetLowToast, expiresText)
                    }
                    self.showToast(message, isError: false)
                }

            case .failure(let error):
                self.showToast(
                    self.settingsStore.tf(.errorSaveFailed, error.localizedDescription),
                    isError: true
                )
            }
        }
    }

    // KNOT-HOOK: toggle one checkbox in preview and replace the snapshot entry in place without re-searching
    func toggleTask(_ task: MemoryTask, in relativePath: String) {
        guard !isBusyWithNote, !togglingPaths.contains(relativePath) else { return }
        guard let entry = snapshotByRelativePath[relativePath] else { return }
        guard let rootURL = settingsStore.rootDirectoryURL else {
            showToast(settingsStore.t(.errorMissingRootDirectory), isError: true)
            return
        }

        let taxonomySnapshot = settingsStore.taxonomy
        let languageSnapshot = settingsStore.resolvedLanguage
        let retentionDays = settingsStore.config.clampedTemporaryRetentionDays
        let targetDone = !task.isDone
        togglingPaths.insert(relativePath)

        Task { [weak self] in
            let outcome: Result<UpdateMemoryResult, Error> = await Task.detached(priority: .userInitiated) {
                let store = MemoryStore(rootDirectory: rootURL)
                return Result {
                    try store.toggleTaskAndRebuildIndex(
                        relativePath: relativePath,
                        taskIndex: task.index,
                        expectedText: task.text,
                        done: targetDone,
                        retentionDays: retentionDays,
                        taxonomy: taxonomySnapshot,
                        language: languageSnapshot
                    )
                }
            }.value

            guard let self else { return }
            self.togglingPaths.remove(relativePath)

            switch outcome {
            case .success(let updateResult):
                let updatedEntry = StoredMemoryEntry(
                    relativePath: entry.relativePath,
                    categoryFolder: entry.categoryFolder,
                    note: updateResult.note
                )
                if let idx = self.snapshot.firstIndex(where: { $0.relativePath == relativePath }) {
                    self.snapshot[idx] = updatedEntry
                }
                self.snapshotByRelativePath[relativePath] = updatedEntry
                if let resultIdx = self.results.firstIndex(where: { $0.relativePath == relativePath }) {
                    let old = self.results[resultIdx]
                    self.results[resultIdx] = MemorySearchResult(
                        relativePath: old.relativePath,
                        title: old.title,
                        category: old.category,
                        tags: old.tags,
                        summary: old.summary,
                        created: old.created,
                        snippet: old.snippet,
                        score: old.score,
                        importance: updateResult.note.importance,
                        expires: updateResult.note.expires
                    )
                }
                if updateResult.indexError != nil {
                    self.showToast(self.settingsStore.t(.findEditSavedIndexFailedToast), isError: true)
                }

            case .failure(let error):
                if (error as? MemoryTaskError) == .taskChanged
                    || (error as? MemoryUpdateError) == .changedOnDisk {
                    self.showToast(self.settingsStore.t(.findChangedOnDiskReloaded), isError: true)
                    self.reloadSnapshot()
                } else {
                    self.showToast(
                        self.settingsStore.tf(.errorSaveFailed, error.localizedDescription),
                        isError: true
                    )
                }
            }
        }
    }

    // MARK: - Inline Editing (KNOT-HOOK)

    func beginEditingSelected() {
        guard !isBusyWithNote, let entry = selectedEntry else { return }
        cancelPendingDelete()
        clearPendingDiscardEditConfirmation(clearHintToast: false)
        clearToast()
        editState = EditState(
            relativePath: entry.relativePath,
            originalTitle: entry.note.title,
            originalBody: entry.note.body,
            title: entry.note.title,
            body: entry.note.body
        )
        requestEditFocus()
    }

    func updateEditTitle(_ newTitle: String) {
        guard var current = editState, current.title != newTitle else { return }
        current.title = newTitle
        editState = current
        clearPendingDiscardEditConfirmation(clearHintToast: true)
    }

    func updateEditBody(_ newBody: String) {
        guard var current = editState, current.body != newBody else { return }
        current.body = newBody
        editState = current
        clearPendingDiscardEditConfirmation(clearHintToast: true)
    }

    func handleEditEscape() {
        guard let state = editState else { return }
        if !state.hasChanges || pendingDiscardEditConfirmation {
            cancelEditing()
            return
        }
        pendingDiscardEditConfirmation = true
        showToast(settingsStore.t(.findEditDiscardConfirmHint), isError: false, duration: 3.0)
        pendingDiscardEditTimer?.invalidate()
        pendingDiscardEditTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.clearPendingDiscardEditConfirmation(clearHintToast: true)
            }
        }
    }

    func cancelEditing() {
        clearPendingDiscardEditConfirmation(clearHintToast: true)
        editState = nil
        onDidEndEditing?() // KNOT-HOOK
        requestSearchFocus(selectAll: false)
    }

    func saveEditing() {
        guard !isSavingEdit, let state = editState else { return }
        guard let rootURL = settingsStore.rootDirectoryURL else {
            showToast(settingsStore.t(.errorMissingRootDirectory), isError: true)
            return
        }

        clearPendingDiscardEditConfirmation(clearHintToast: true)
        let taxonomySnapshot = settingsStore.taxonomy
        let languageSnapshot = settingsStore.resolvedLanguage
        let retentionDays = settingsStore.config.clampedTemporaryRetentionDays
        isSavingEdit = true

        Task { [weak self] in
            let outcome: Result<UpdateMemoryResult, Error> = await Task.detached(priority: .userInitiated) {
                let store = MemoryStore(rootDirectory: rootURL)
                return Result {
                    try store.updateMemoryAndRebuildIndex(
                        relativePath: state.relativePath,
                        expectedBody: state.originalBody,
                        newTitle: state.title,
                        newBody: state.body,
                        newSummary: state.summaryOverride,
                        extendTemporaryExpiry: true,
                        retentionDays: retentionDays,
                        taxonomy: taxonomySnapshot,
                        language: languageSnapshot
                    )
                }
            }.value

            guard let self else { return }
            self.isSavingEdit = false

            switch outcome {
            case .success(let updateResult):
                self.editState = nil
                self.onDidEndEditing?() // KNOT-HOOK
                self.preferredSelectionPathAfterReload = state.relativePath
                if updateResult.indexError != nil {
                    self.showToast(self.settingsStore.t(.findEditSavedIndexFailedToast), isError: true)
                } else {
                    self.showToast(self.settingsStore.t(.findEditSavedToast), isError: false)
                }
                self.reloadSnapshot()
                self.requestSearchFocus(selectAll: false)

            case .failure(let error):
                if (error as? MemoryUpdateError) == .changedOnDisk {
                    self.showToast(self.settingsStore.t(.findEditChangedOnDiskError), isError: true)
                } else {
                    self.showToast(
                        self.settingsStore.tf(.errorSaveFailed, error.localizedDescription),
                        isError: true
                    )
                }
            }
        }
    }

    private func clearPendingDiscardEditConfirmation(clearHintToast: Bool) {
        pendingDiscardEditTimer?.invalidate()
        pendingDiscardEditTimer = nil
        let hadPending = pendingDiscardEditConfirmation
        pendingDiscardEditConfirmation = false
        if clearHintToast && hadPending && toastMessage == settingsStore.t(.findEditDiscardConfirmHint) {
            clearToast()
        }
    }

    // MARK: - Supplement Memory (KNOT-HOOK)

    func beginSupplementSelected() {
        guard !isBusyWithNote, let entry = selectedEntry else { return }
        cancelPendingDelete()
        clearPendingDiscardSupplementConfirmation(clearHintToast: false)
        clearToast()
        supplementState = SupplementState(
            relativePath: entry.relativePath,
            originalTitle: entry.note.title,
            originalBody: entry.note.body,
            originalStatus: entry.note.status,
            input: "",
            isWorking: false
        )
        requestSupplementFocus()
    }

    func updateSupplementInput(_ newInput: String) {
        guard var current = supplementState, !current.isWorking, current.input != newInput else { return }
        current.input = newInput
        supplementState = current
        clearPendingDiscardSupplementConfirmation(clearHintToast: true)
    }

    func handleSupplementEscape() {
        guard var state = supplementState else { return }
        if state.isWorking {
            supplementRequestID &+= 1
            supplementTask?.cancel()
            supplementTask = nil
            state.isWorking = false
            supplementState = state
            clearPendingDiscardSupplementConfirmation(clearHintToast: true)
            requestSupplementFocus()
            return
        }
        if !state.hasInput || pendingDiscardSupplementConfirmation {
            cancelSupplement()
            return
        }
        pendingDiscardSupplementConfirmation = true
        showToast(settingsStore.t(.findSupplementDiscardConfirmHint), isError: false, duration: 3.0)
        pendingDiscardSupplementTimer?.invalidate()
        pendingDiscardSupplementTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.clearPendingDiscardSupplementConfirmation(clearHintToast: true)
            }
        }
    }

    func cancelSupplement() {
        supplementRequestID &+= 1
        supplementTask?.cancel()
        supplementTask = nil
        clearPendingDiscardSupplementConfirmation(clearHintToast: true)
        supplementState = nil
        onDidEndEditing?() // KNOT-HOOK
        requestSearchFocus(selectAll: false)
    }

    func submitSupplementToAI() {
        guard !isAppendingSupplement, var state = supplementState, !state.isWorking else { return }
        guard state.hasInput else {
            let msg = settingsStore.t(.errorEmptyInput)
            showToast(msg, isError: true)
            onDebugSupplementAIOutcome?(.failed(msg))
            return
        }
        if settingsStore.config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let msg = settingsStore.t(.errorMissingBaseURL)
            showToast(msg, isError: true)
            onDebugSupplementAIOutcome?(.failed(msg))
            return
        }
        if settingsStore.config.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let msg = settingsStore.t(.errorMissingModelName)
            showToast(msg, isError: true)
            onDebugSupplementAIOutcome?(.failed(msg))
            return
        }

        clearPendingDiscardSupplementConfirmation(clearHintToast: true)
        clearToast()
        state.isWorking = true
        supplementState = state

        supplementRequestID &+= 1
        let requestID = supplementRequestID
        supplementTask?.cancel()

        let configSnapshot = settingsStore.config
        let apiKeySnapshot = settingsStore.apiKey
        let languageSnapshot = settingsStore.resolvedLanguage
        let client = llmClient
        let now = Date()
        let timeZone = TimeZone.current
        let originalTitle = state.originalTitle
        let mainBody = MemorySupplement.split(body: state.originalBody).main
        let supplementText = state.input

        // Intentionally detached from view lifecycle so hiding the panel keeps the request running.
        supplementTask = Task { [weak self] in
            do {
                let result = try await client.completeSupplement(
                    title: originalTitle,
                    currentMainBody: mainBody,
                    supplement: supplementText,
                    currentDate: now,
                    timeZone: timeZone,
                    config: configSnapshot,
                    apiKey: apiKeySnapshot.isEmpty ? nil : apiKeySnapshot
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self,
                          self.supplementRequestID == requestID,
                          let current = self.supplementState else {
                        return
                    }
                    self.supplementTask = nil
                    let mergedBody = MemorySupplement.mergeAI(
                        originalBody: current.originalBody,
                        aiMainBody: result.body,
                        supplement: current.input,
                        date: now,
                        timeZone: timeZone,
                        language: languageSnapshot,
                        originalStatus: current.originalStatus
                    )
                    let trimmedSummary = result.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                    let summaryOverride: String? = trimmedSummary.isEmpty ? nil : trimmedSummary

                    self.supplementState = nil
                    self.onDidEndEditing?() // KNOT-HOOK
                    self.editState = EditState(
                        relativePath: current.relativePath,
                        originalTitle: current.originalTitle,
                        originalBody: current.originalBody,
                        title: current.originalTitle,
                        body: mergedBody,
                        summaryOverride: summaryOverride
                    )
                    self.showToast(
                        self.settingsStore.t(.findSupplementMergedToast),
                        isError: false,
                        duration: 4.0
                    )
                    self.requestEditFocus()
                    self.onDebugSupplementAIOutcome?(.merged(mergedBody))
                }
            } catch is CancellationError {
                return
            } catch let error as LLMError where error == .cancelled {
                return
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.supplementRequestID == requestID else { return }
                    self.supplementTask = nil
                    if var current = self.supplementState {
                        current.isWorking = false
                        self.supplementState = current
                    }
                    let message = self.supplementErrorMessage(for: error)
                    self.showToast(message, isError: true)
                    self.requestSupplementFocus()
                    self.onDebugSupplementAIOutcome?(.failed(message))
                }
            }
        }
    }

    func appendSupplementVerbatim() {
        guard !isAppendingSupplement, let state = supplementState, !state.isWorking else { return }
        guard state.hasInput else {
            showToast(settingsStore.t(.errorEmptyInput), isError: true)
            return
        }
        guard let rootURL = settingsStore.rootDirectoryURL else {
            showToast(settingsStore.t(.errorMissingRootDirectory), isError: true)
            return
        }

        clearPendingDiscardSupplementConfirmation(clearHintToast: true)
        let taxonomySnapshot = settingsStore.taxonomy
        let languageSnapshot = settingsStore.resolvedLanguage
        let retentionDays = settingsStore.config.clampedTemporaryRetentionDays
        let appendedBody = MemorySupplement.appendVerbatim(
            originalBody: state.originalBody,
            supplement: state.input,
            date: Date(),
            timeZone: .current,
            language: languageSnapshot
        )
        isAppendingSupplement = true

        Task { [weak self] in
            let outcome: Result<UpdateMemoryResult, Error> = await Task.detached(priority: .userInitiated) {
                let store = MemoryStore(rootDirectory: rootURL)
                return Result {
                    try store.updateMemoryAndRebuildIndex(
                        relativePath: state.relativePath,
                        expectedBody: state.originalBody,
                        newTitle: state.originalTitle,
                        newBody: appendedBody,
                        extendTemporaryExpiry: true,
                        retentionDays: retentionDays,
                        taxonomy: taxonomySnapshot,
                        language: languageSnapshot
                    )
                }
            }.value

            guard let self else { return }
            self.isAppendingSupplement = false

            switch outcome {
            case .success(let updateResult):
                self.supplementState = nil
                self.onDidEndEditing?() // KNOT-HOOK
                self.preferredSelectionPathAfterReload = state.relativePath
                if updateResult.indexError != nil {
                    self.showToast(self.settingsStore.t(.findSupplementAppendedIndexFailedToast), isError: true)
                } else {
                    self.showToast(self.settingsStore.t(.findSupplementAppendedToast), isError: false)
                }
                self.reloadSnapshot()
                self.requestSearchFocus(selectAll: false)

            case .failure(let error):
                if (error as? MemoryUpdateError) == .changedOnDisk {
                    self.showToast(self.settingsStore.t(.findEditChangedOnDiskError), isError: true)
                } else {
                    self.showToast(
                        self.settingsStore.tf(.errorSaveFailed, error.localizedDescription),
                        isError: true
                    )
                }
            }
        }
    }

    private func supplementErrorMessage(for error: Error) -> String {
        if let llmError = error as? LLMError {
            switch llmError {
            case .timeout:
                return settingsStore.t(.errorNetworkTimeout)
            case .httpError(let statusCode, _):
                return settingsStore.tf(.errorHTTPStatus, statusCode)
            case .invalidJSON, .emptyResponse:
                return settingsStore.t(.errorInvalidModelResponse)
            case .invalidBaseURL:
                return settingsStore.t(.errorMissingBaseURL)
            case .missingModel:
                return settingsStore.t(.errorMissingModelName)
            case .networkError, .emptyModelList, .cancelled:
                return settingsStore.t(.errorModelUnavailable)
            }
        }
        return settingsStore.t(.errorModelUnavailable)
    }

    private func clearPendingDiscardSupplementConfirmation(clearHintToast: Bool) {
        pendingDiscardSupplementTimer?.invalidate()
        pendingDiscardSupplementTimer = nil
        let hadPending = pendingDiscardSupplementConfirmation
        pendingDiscardSupplementConfirmation = false
        if clearHintToast && hadPending && toastMessage == settingsStore.t(.findSupplementDiscardConfirmHint) {
            clearToast()
        }
    }

    // MARK: - Deletion via Context Menu & Footer Confirmation (KNOT-HOOK)

    func beginDeleteConfirmation(for relativePath: String) {
        guard !isDeleting, !isBusyWithNote else { return }
        pendingDeletePath = relativePath
    }

    func cancelPendingDelete() {
        pendingDeletePath = nil
    }

    func confirmPendingDelete() {
        guard !isDeleting, let targetPath = pendingDeletePath else { return }
        let deletedIndex = results.firstIndex(where: { $0.relativePath == targetPath }) ?? selectedIndex
        pendingDeletePath = nil
        performDelete(relativePath: targetPath, originalIndex: deletedIndex)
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

    func createNoteFromQuery() {
        let term = trimmedQuery
        guard !term.isEmpty else { return }
        searchTask?.cancel()
        searchTask = nil
        cancelPendingDelete()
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
            preferredSelectionPathAfterReload = nil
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
                let preferredPath = self.preferredSelectionPathAfterReload
                self.preferredIndexAfterReload = nil
                self.preferredSelectionPathAfterReload = nil
                if self.isActive {
                    self.scheduleSearch(
                        debounced: false,
                        preserveSelectionPath: true,
                        preferredSelectionPath: preferredPath,
                        fallbackSelectedIndex: fallbackIndex
                    )
                }
            case .failure(let error):
                self.preferredIndexAfterReload = nil
                self.preferredSelectionPathAfterReload = nil
                self.showToast(
                    self.settingsStore.tf(.findLoadFailed, error.localizedDescription),
                    isError: true
                )
            }
        }
    }

    /// Computes To-Do results over `entries`, filtering to notes with at least one open task,
    /// sorted by earliest open due date ascending (overdue first), then no-due notes by `updated` descending.
    nonisolated static func todoResults(
        query: String,
        in entries: [StoredMemoryEntry],
        limit: Int = KnotFindController.maxSearchResults
    ) -> [MemorySearchResult] {
        guard limit > 0, !entries.isEmpty else { return [] }

        var byPath: [String: StoredMemoryEntry] = [:]
        byPath.reserveCapacity(entries.count)
        for entry in entries {
            byPath[entry.relativePath] = entry
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates: [MemorySearchResult]
        if trimmed.isEmpty {
            candidates = MemorySearch.recent(
                limit: entries.count,
                category: nil,
                in: entries
            )
        } else {
            let queryObj = MemorySearchQuery(
                text: trimmed,
                limit: entries.count,
                category: nil
            )
            candidates = MemorySearch.search(queryObj, in: entries)
        }

        var todoItems: [(result: MemorySearchResult, earliestDue: String?, updated: Date)] = []
        todoItems.reserveCapacity(candidates.count)

        for result in candidates {
            guard let entry = byPath[result.relativePath] else { continue }
            let openTasks = MemoryTasks.parse(body: entry.note.body).filter { !$0.isDone }
            guard !openTasks.isEmpty else { continue }
            let earliestDue = openTasks.compactMap(\.due).min()
            todoItems.append((result: result, earliestDue: earliestDue, updated: entry.note.updated))
        }

        todoItems.sort { lhs, rhs in
            switch (lhs.earliestDue, rhs.earliestDue) {
            case let (lDue?, rDue?):
                if lDue != rDue {
                    return lDue < rDue
                }
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                break
            }
            if lhs.updated != rhs.updated {
                return lhs.updated > rhs.updated
            }
            return lhs.result.relativePath < rhs.result.relativePath
        }

        let mapped = todoItems.map(\.result)
        if mapped.count > limit {
            return Array(mapped.prefix(limit))
        }
        return mapped
    }

    private func scheduleSearch(
        debounced: Bool,
        preserveSelectionPath: Bool,
        preferredSelectionPath: String? = nil,
        fallbackSelectedIndex: Int? = nil
    ) {
        searchTask?.cancel()
        searchGeneration &+= 1
        let generation = searchGeneration
        if !preserveSelectionPath {
            preferredIndexAfterReload = nil
            preferredSelectionPathAfterReload = nil
        }

        guard isRootDirectoryConfigured else {
            results = []
            selectedIndex = 0
            return
        }

        let snapshotCopy = snapshot
        let currentQuery = trimmedQuery
        let currentCategory = selectedCategory
        let todosOnly = showsTodosOnly
        let importantOnly = showsImportantOnly
        let targetSelectedPath = preferredSelectionPath ?? (preserveSelectionPath ? selectedResult?.relativePath : nil)

        searchTask = Task { [weak self] in
            if debounced {
                try? await Task.sleep(nanoseconds: Self.searchDebounceNanoseconds)
                guard !Task.isCancelled else { return }
            }

            let computed: [MemorySearchResult] = await Task.detached(priority: .userInitiated) {
                if todosOnly {
                    return KnotFindController.todoResults(
                        query: currentQuery,
                        in: snapshotCopy,
                        limit: KnotFindController.maxSearchResults
                    )
                }
                if importantOnly {
                    if currentQuery.isEmpty {
                        return MemorySearch.recent(
                            limit: KnotFindController.maxSearchResults,
                            category: nil,
                            importance: .high,
                            in: snapshotCopy
                        )
                    }
                    let queryObj = MemorySearchQuery(
                        text: currentQuery,
                        limit: KnotFindController.maxSearchResults,
                        category: nil,
                        importance: .high
                    )
                    return MemorySearch.search(queryObj, in: snapshotCopy)
                }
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
            if let prevPath = targetSelectedPath,
               let matchingIdx = computed.firstIndex(where: { $0.relativePath == prevPath }) {
                self.selectedIndex = matchingIdx
            } else if let fallback = fallbackSelectedIndex, !computed.isEmpty {
                self.selectedIndex = min(max(fallback, 0), computed.count - 1)
            } else {
                self.selectedIndex = 0
            }
            if let pending = self.pendingDeletePath,
               pending != self.selectedResult?.relativePath {
                self.cancelPendingDelete()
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

    func showToast(_ message: String, isError: Bool, duration: TimeInterval? = nil) {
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
        showsTodosOnly: Bool = false,
        showsImportantOnly: Bool = false,
        debugTodayString: String? = nil,
        snapshot: [StoredMemoryEntry] = [],
        results: [MemorySearchResult] = [],
        selectedIndex: Int = 0,
        editState: EditState? = nil,
        supplementState: SupplementState? = nil,
        pendingDeletePath: String? = nil,
        toastMessage: String? = nil,
        toastIsError: Bool = false
    ) {
        isApplyingDebugState = true
        defer { isApplyingDebugState = false }

        loadTask?.cancel()
        loadTask = nil
        searchTask?.cancel()
        searchTask = nil
        supplementTask?.cancel()
        supplementTask = nil
        toastTimer?.invalidate()
        toastTimer = nil
        pendingDiscardEditTimer?.invalidate()
        pendingDiscardEditTimer = nil
        pendingDiscardEditConfirmation = false
        pendingDiscardSupplementTimer?.invalidate()
        pendingDiscardSupplementTimer = nil
        pendingDiscardSupplementConfirmation = false
        preferredIndexAfterReload = nil
        preferredSelectionPathAfterReload = nil
        isDeleting = false
        isArchiving = false
        isSavingEdit = false
        isAppendingSupplement = false
        togglingPaths.removeAll()
        updatingImportancePaths.removeAll()

        self.isActive = isActive
        self.query = query
        self.selectedCategory = selectedCategory
        self.showsTodosOnly = showsTodosOnly
        self.showsImportantOnly = showsImportantOnly
        self.debugTodayString = debugTodayString
        self.snapshot = snapshot
        var lookup: [String: StoredMemoryEntry] = [:]
        lookup.reserveCapacity(snapshot.count)
        for entry in snapshot {
            lookup[entry.relativePath] = entry
        }
        self.snapshotByRelativePath = lookup
        self.results = results
        self.selectedIndex = results.indices.contains(selectedIndex) ? selectedIndex : 0
        self.editState = editState
        self.supplementState = supplementState
        self.pendingDeletePath = pendingDeletePath
        self.isLoading = false
        self.hasLoadedSnapshot = true
        self.toastMessage = toastMessage
        self.toastIsError = toastIsError
    }
}
