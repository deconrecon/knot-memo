import AppKit
import Combine
import Foundation
import KnotCore

/// Coordinates Knot's "Find" mode: in-memory snapshot caching, debounced background search,
/// category and To-Do filtering, inline task toggling, Markdown editing, list selection,
/// preview lookup, and keyboard actions.
@MainActor
final class KnotFindController: ObservableObject, KnotAttachmentTarget {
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
        var isSaving: Bool = false
        var rootURL: URL? = nil
        /// KNOT-HOOK: the body came from an AI supplement, so the kept version is labelled as such
        var isFromSupplement: Bool = false
        /// Files that came with the supplement; those the edited memory no longer links to are deleted.
        var attachments: [AttachmentRef] = []

        var hasChanges: Bool {
            title != originalTitle || body != originalBody || summaryOverride != nil
        }
    }

    // KNOT-HOOK: Find supplement state persisted on the controller across panel hide/show
    struct SupplementState: Equatable {
        /// Lets a file that finished copying find out whether its supplement is still open.
        let id = UUID()
        let relativePath: String
        let originalTitle: String
        let originalBody: String
        let originalStatus: MemoryStatus
        var input: String
        var attachments: [AttachmentRef] = []
        var isWorking: Bool = false
        var rootURL: URL? = nil

        var hasInput: Bool {
            !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
        }
    }

    // KNOT-HOOK: earlier versions of one memory, shown in place of its preview
    struct HistoryState: Equatable, Sendable {
        let relativePath: String
        let rootURL: URL
        let note: MemoryNote
        /// Newest first, never empty.
        let versions: [MemoryHistoryVersion]
        var selectedIndex: Int
        /// nil while the selected version is being read.
        var diff: MemoryHistoryDiff?
        var isRestoring: Bool = false
    }

    // KNOT-HOOK: outcome reported to KNOT_DEBUG_SUPPLEMENT_FLOW
    enum SupplementDebugOutcome {
        case merged(String)
        case failed(String)
    }

    // KNOT-HOOK: summary of open checkboxes for a memory row in To-Do view
    struct TodoSummary: Equatable, Sendable {
        let openCount: Int
        let earliestDue: String?
    }

    private enum PendingNoteEntryAction: Equatable {
        case edit(relativePath: String)
        case supplement(relativePath: String)
        case history(relativePath: String)

        var relativePath: String {
            switch self {
            case .edit(let path), .supplement(let path), .history(let path):
                return path
            }
        }
    }

    @Published private(set) var isActive: Bool = false
    @Published var query: String = "" {
        didSet {
            guard !isApplyingDebugState, oldValue != query else { return }
            pendingReturnActionGeneration = nil
            cancelPendingEntryAction()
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
            pendingReturnActionGeneration = nil
            cancelPendingEntryAction()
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
            pendingReturnActionGeneration = nil
            cancelPendingEntryAction()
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
            pendingReturnActionGeneration = nil
            cancelPendingEntryAction()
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
            let currentPath = selectedResult?.relativePath
            if let pending = pendingPostMutationAction,
               pending.relativePath != currentPath {
                pendingPostMutationAction = nil
            }
            if let targetPath = entryLoadTargetPath, targetPath != currentPath {
                cancelEntryLoadTask()
            }
            cancelPendingDelete()
            closeHistoryIfSelectionMoved()
        }
    }
    @Published private(set) var pendingDeletePath: String? = nil
    @Published var editState: EditState? = nil // KNOT-HOOK
    @Published var supplementState: SupplementState? = nil // KNOT-HOOK
    @Published private(set) var historyState: HistoryState? = nil // KNOT-HOOK
    @Published private(set) var historyDates: [String: Date] = [:] // KNOT-HOOK
    @Published private(set) var snapshot: [StoredMemoryEntry] = []
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var hasLoadedSnapshot: Bool = false

    @Published private(set) var toastMessage: String? = nil
    @Published private(set) var toastIsError: Bool = false
    @Published private(set) var showOpenSettingsHint: Bool = false

    @Published private(set) var searchFocusSignal: Int = 0
    @Published private(set) var editFocusSignal: Int = 0 // KNOT-HOOK
    @Published private(set) var supplementFocusSignal: Int = 0 // KNOT-HOOK
    private(set) var shouldSelectAllOnFocus: Bool = false

    // KNOT-HOOK: selectable text of the right column
    private(set) weak var readingTextView: KnotReadingTextView?
    @Published private(set) var hasReadingSelection = false
    /// Shown in the footer until the selection changes; a toast would push the selected text down.
    @Published private(set) var hasCopiedReadingSelection = false
    /// Replaced by tests, which must not write the system clipboard.
    var pasteboard: NSPasteboard = .general

    let settingsStore: KnotSettingsStore
    private let llmClient: OpenAICompatibleClient

    /// Called after leaving Find mode; Bool indicates whether composing cursor should move to the end.
    var onDidLeave: ((Bool) -> Void)?
    /// KNOT-HOOK: called after exiting inline editing or supplement mode so the panel can clear its shared undo manager
    var onDidEndEditing: (() -> Void)?
    /// Called when the user triggers "Save query as new memory" from an empty search result.
    var onCreateNoteFromQuery: ((String) -> Void)?
    /// KNOT-HOOK: called after manually archiving a memory from Find so cleanup banner can offer Undo
    var onDidArchive: ((ArchiveRunResult, URL) -> Void)?
    /// KNOT-HOOK: optional debug hook invoked when an AI supplement request completes or fails
    var onDebugSupplementAIOutcome: ((SupplementDebugOutcome) -> Void)?

    private var snapshotByRelativePath: [String: StoredMemoryEntry] = [:]
    private var todoSummariesByPath: [String: TodoSummary] = [:]
    private var loadTask: Task<Void, Never>?
    private var loadGeneration: Int = 0
    private var lastSnapshotLoadedAt: Date? = nil
    private var searchTask: Task<Void, Never>?
    private var searchGeneration: Int = 0
    private var isSearchPending: Bool = false
    private var isSearchDebouncing: Bool = false
    private var pendingReturnActionGeneration: Int? = nil
    private var entryLoadTask: Task<Void, Never>?
    private var entryLoadGeneration: Int = 0
    private var entryLoadTargetPath: String? = nil
    private var supplementTask: Task<Void, Never>?
    private var supplementRequestID: Int = 0
    private enum SupplementSubmit { case ai, verbatim }
    private var pendingAttachmentTaskCount: Int = 0
    /// Submit that waits for files still being copied.
    private var deferredSupplementSubmit: SupplementSubmit? = nil
    private var historyTask: Task<Void, Never>?
    private var historyGeneration: Int = 0
    private var toastTimer: Timer?
    private var pendingDiscardEditConfirmation: Bool = false
    private var pendingDiscardEditTimer: Timer?
    private var pendingDiscardSupplementConfirmation: Bool = false
    private var pendingDiscardSupplementTimer: Timer?
    private var isDeleting: Bool = false
    private var isArchiving: Bool = false
    private var isSavingEdit: Bool = false
    private var isAppendingSupplement: Bool = false
    private var mutatingPaths: Set<String> = []
    private var pendingPostMutationAction: PendingNoteEntryAction? = nil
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
                // `@Published` emits before the new value is stored; hop once so the new library is read.
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.handleRootDirectoryChanged()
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

    var canAcceptAttachments: Bool {
        guard let state = supplementState else { return false }
        return !state.isWorking && !isAppendingSupplement
    }

    /// True while editing or supplementing a memory (blocks navigation, filtering, deletion, task toggling, and leaving Find).
    var isBusyWithNote: Bool {
        isEditing || isSupplementing
    }

    /// Relative path of the memory being edited, supplemented or viewed in history, excluded from scheduled cleanup.
    var busyRelativePath: String? {
        editState?.relativePath ?? supplementState?.relativePath ?? historyState?.relativePath
    }

    var hasUnsavedEdits: Bool {
        editState?.hasChanges ?? false
    }

    /// True while an inline edit or verbatim supplement save is actively writing to disk.
    var isSaving: Bool {
        isSavingEdit || isAppendingSupplement
    }

    /// True while any Find disk write (edit save, verbatim supplement, delete, archive, task toggle, importance) is in flight.
    var isWritingToDisk: Bool {
        isSaving || isDeleting || isArchiving || !mutatingPaths.isEmpty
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
        todoSummariesByPath[relativePath]
    }

    nonisolated private static func makeTodoSummary(for body: String) -> TodoSummary {
        let tasks = MemoryTasks.parse(body: body)
        let openTasks = tasks.filter { !$0.isDone }
        let earliestDue = openTasks.compactMap(\.due).min()
        return TodoSummary(openCount: openTasks.count, earliestDue: earliestDue)
    }

    func lastChangedDate(for relativePath: String) -> Date? {
        historyDates[relativePath]
    }

    /// `今天 14:05`, `12-20 09:31`, or with the year when it is not this one.
    func historyTimeString(_ date: Date) -> String {
        let stamp = Self.historyTimeFormatter.string(from: date) // yyyy-MM-dd HH:mm
        let today = effectiveTodayString
        if stamp.hasPrefix(today) {
            return settingsStore.tf(.findHistoryToday, String(stamp.suffix(5)))
        }
        return stamp.prefix(4) == today.prefix(4) ? String(stamp.dropFirst(5)) : stamp
    }

    private static let historyTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    var selectedFileURL: URL? {
        guard let result = selectedResult,
              let rootURL = settingsStore.rootDirectoryURL else {
            return nil
        }
        return rootURL.appendingPathComponent(result.relativePath, isDirectory: false)
    }

    var canCreateNoteFromEmptySearch: Bool {
        isRootDirectoryConfigured && !settingsStore.isLibraryMissing && hasQuery && !isLoading && results.isEmpty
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
        pendingReturnActionGeneration = nil
        cancelPendingEntryAction()
        searchTask?.cancel()
        searchTask = nil
        isSearchPending = false
        isSearchDebouncing = false
        cancelPendingDelete()
        clearToast()
        isActive = false
        onDidLeave?(false)
    }

    private func handleRootDirectoryChanged() {
        loadTask?.cancel()
        loadTask = nil
        searchTask?.cancel()
        searchTask = nil
        isSearchPending = false
        isSearchDebouncing = false
        pendingReturnActionGeneration = nil
        cancelPendingEntryAction()
        cancelPendingDelete()
        snapshot = []
        snapshotByRelativePath = [:]
        todoSummariesByPath = [:]
        historyDates = [:]
        results = []
        selectedIndex = 0
        preferredIndexAfterReload = nil
        preferredSelectionPathAfterReload = nil
        lastSnapshotLoadedAt = nil
        // Keep active editState / supplementState intact (bound to their original library rootURL).
        reloadSnapshot()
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
    /// meanwhile by other tools (knot-mcp, Obsidian) show up. Skipped while editing or supplementing,
    /// while already loading, or within 1 second of the previous completed load; the selection is kept by path.
    func refreshSnapshotFromDisk() {
        guard !isBusyWithNote else {
            ensureSnapshotLoadedIfNeeded()
            return
        }
        if isLoading {
            return
        }
        if let lastLoaded = lastSnapshotLoadedAt, Date().timeIntervalSince(lastLoaded) < 1.0 {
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
        pendingReturnActionGeneration = nil
        cancelPendingEntryAction()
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
        pendingReturnActionGeneration = nil
        cancelPendingEntryAction()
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
        pendingReturnActionGeneration = nil
        cancelPendingEntryAction()
        cancelPendingDelete()
        if isActive {
            scheduleSearch(debounced: false, preserveSelectionPath: false)
        }
    }

    func select(index: Int) {
        guard !isBusyWithNote, results.indices.contains(index) else { return }
        selectedIndex = index
    }

    func select(relativePath: String) {
        guard !isBusyWithNote,
              let index = results.firstIndex(where: { $0.relativePath == relativePath }) else {
            return
        }
        selectedIndex = index
    }

    func moveSelection(delta: Int) {
        guard !isBusyWithNote, !results.isEmpty else { return }
        let next = min(max(selectedIndex + delta, 0), results.count - 1)
        selectedIndex = next
    }

    /// Handles Return in Find browse mode: if a debounced or in-flight search is pending,
    /// runs the current search immediately and opens the first hit or creates a note once it finishes.
    func handleReturnKey() {
        guard isActive, !isBusyWithNote else { return }
        if isSearchDebouncing {
            scheduleSearch(debounced: false, preserveSelectionPath: false)
            if isSearchPending {
                pendingReturnActionGeneration = searchGeneration
            } else {
                executeReturnAction()
            }
            return
        }
        if isSearchPending {
            pendingReturnActionGeneration = searchGeneration
            return
        }
        executeReturnAction()
    }

    private func executeReturnAction() {
        if canCreateNoteFromEmptySearch {
            createNoteFromQuery()
        } else {
            openSelected()
        }
    }

    // MARK: - Item Actions

    func openSelected() {
        guard let path = selectedResult?.relativePath else { return }
        open(relativePath: path)
    }

    func open(relativePath: String) {
        guard let rootURL = settingsStore.rootDirectoryURL else { return }
        select(relativePath: relativePath)
        let url = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        NSWorkspace.shared.open(url)
    }

    func revealInFinder(relativePath: String) {
        guard !isBusyWithNote else { return }
        guard let rootURL = settingsStore.rootDirectoryURL else {
            showToast(settingsStore.t(.errorMissingRootDirectory), isError: true)
            return
        }
        select(relativePath: relativePath)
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
        cancelPendingEntryAction()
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
                    self.onDidArchive?(run, rootURL)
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
        guard let path = selectedResult?.relativePath else { return }
        copyBody(relativePath: path)
    }

    func copyBody(relativePath: String) {
        guard let entry = snapshotByRelativePath[relativePath] else { return }
        select(relativePath: relativePath)
        pasteboard.clearContents()
        pasteboard.setString(entry.note.body, forType: .string)
        showToast(settingsStore.t(.findCopiedBody), isError: false)
    }

    // MARK: - Reading Selection (KNOT-HOOK)

    /// Called while SwiftUI creates the view, so the flag is published on the next turn.
    func attachReadingTextView(_ view: KnotReadingTextView) {
        readingTextView = view
        view.onSelectionChange = { [weak self, weak view] in
            guard let self, self.readingTextView === view else { return }
            self.refreshReadingSelection()
        }
        view.onCopy = { [weak self] in self?.copyReadingSelection() }
        DispatchQueue.main.async { [weak self] in self?.refreshReadingSelection() }
    }

    /// The replaced view may go away after its successor registered.
    func detachReadingTextView(_ view: KnotReadingTextView) {
        guard readingTextView === view else { return }
        readingTextView = nil
        DispatchQueue.main.async { [weak self] in self?.refreshReadingSelection() }
    }

    private func refreshReadingSelection() {
        let hasSelection = (readingTextView?.selectedRange().length ?? 0) > 0
        if hasReadingSelection != hasSelection {
            hasReadingSelection = hasSelection
        }
        if hasCopiedReadingSelection {
            hasCopiedReadingSelection = false
        }
    }

    /// The footer's label for ⌘C.
    var copyActionLabel: L10n {
        guard hasReadingSelection else { return .findActionCopyBody }
        return hasCopiedReadingSelection ? .findCopiedSelection : .findActionCopySelection
    }

    func copyReadingSelection() {
        guard let text = readingTextView?.selectedCopyText(), !text.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        hasCopiedReadingSelection = true
    }

    func copySelectedPath() {
        guard let path = selectedResult?.relativePath else { return }
        copyPath(relativePath: path)
    }

    func copyPath(relativePath: String) {
        guard let rootURL = settingsStore.rootDirectoryURL else { return }
        select(relativePath: relativePath)
        let url = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        pasteboard.clearContents()
        pasteboard.setString(url.path, forType: .string)
        showToast(settingsStore.t(.findCopiedPath), isError: false)
    }

    // KNOT-HOOK: unified in-place update of snapshot, todo summaries, and search result row from an updated entry
    private func applyUpdatedEntryToSnapshot(
        _ updatedEntry: StoredMemoryEntry,
        updateSearchResult: Bool = true
    ) {
        let relativePath = updatedEntry.relativePath
        if let idx = snapshot.firstIndex(where: { $0.relativePath == relativePath }) {
            snapshot[idx] = updatedEntry
        }
        snapshotByRelativePath[relativePath] = updatedEntry
        todoSummariesByPath[relativePath] = Self.makeTodoSummary(for: updatedEntry.note.body)
        if updateSearchResult,
           let resultIdx = results.firstIndex(where: { $0.relativePath == relativePath }) {
            let old = results[resultIdx]
            results[resultIdx] = MemorySearchResult(
                relativePath: old.relativePath,
                title: updatedEntry.note.title,
                category: updatedEntry.note.category,
                tags: updatedEntry.note.tags,
                summary: updatedEntry.note.summary,
                created: updatedEntry.note.created,
                snippet: old.snippet,
                score: old.score,
                importance: updatedEntry.note.importance,
                expires: updatedEntry.note.expires
            )
        }
    }

    // KNOT-HOOK: update one memory's importance level in place without losing selection
    func setImportance(_ importance: MemoryImportance, for relativePath: String) {
        guard !isBusyWithNote, !mutatingPaths.contains(relativePath) else { return }
        guard snapshotByRelativePath[relativePath] != nil else { return }
        guard let rootURL = settingsStore.rootDirectoryURL else {
            showToast(settingsStore.t(.errorMissingRootDirectory), isError: true)
            return
        }

        let taxonomySnapshot = settingsStore.taxonomy
        let languageSnapshot = settingsStore.resolvedLanguage
        let retentionDays = settingsStore.config.clampedTemporaryRetentionDays
        mutatingPaths.insert(relativePath)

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
            self.mutatingPaths.remove(relativePath)

            switch outcome {
            case .success(let updateResult):
                let isSameLibrary = self.settingsStore.rootDirectoryURL?.standardizedFileURL == rootURL.standardizedFileURL
                let removedFromImportantFilter = isSameLibrary
                    && self.showsImportantOnly
                    && updateResult.note.importance != .high

                if isSameLibrary {
                    self.applyUpdatedEntryToSnapshot(
                        updateResult.entry,
                        updateSearchResult: !removedFromImportantFilter
                    )
                    if removedFromImportantFilter {
                        if self.pendingPostMutationAction?.relativePath == relativePath {
                            self.pendingPostMutationAction = nil
                        }
                        let fallbackIdx = self.results.firstIndex(where: { $0.relativePath == relativePath }) ?? self.selectedIndex
                        self.scheduleSearch(
                            debounced: false,
                            preserveSelectionPath: true,
                            fallbackSelectedIndex: fallbackIdx
                        )
                    }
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

                if isSameLibrary && !removedFromImportantFilter {
                    self.consumePendingPostMutationAction(for: relativePath)
                }

            case .failure(let error):
                if self.pendingPostMutationAction?.relativePath == relativePath {
                    self.pendingPostMutationAction = nil
                }
                self.showToast(
                    self.settingsStore.tf(.errorSaveFailed, error.localizedDescription),
                    isError: true
                )
            }
        }
    }

    // KNOT-HOOK: toggle one checkbox in preview and replace the snapshot entry in place without re-searching
    func toggleTask(_ task: MemoryTask, in relativePath: String) {
        guard !isBusyWithNote, !mutatingPaths.contains(relativePath) else { return }
        guard snapshotByRelativePath[relativePath] != nil else { return }
        guard let rootURL = settingsStore.rootDirectoryURL else {
            showToast(settingsStore.t(.errorMissingRootDirectory), isError: true)
            return
        }

        let taxonomySnapshot = settingsStore.taxonomy
        let languageSnapshot = settingsStore.resolvedLanguage
        let retentionDays = settingsStore.config.clampedTemporaryRetentionDays
        let targetDone = !task.isDone
        mutatingPaths.insert(relativePath)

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
            self.mutatingPaths.remove(relativePath)

            switch outcome {
            case .success(let updateResult):
                let isSameLibrary = self.settingsStore.rootDirectoryURL?.standardizedFileURL == rootURL.standardizedFileURL
                if isSameLibrary {
                    self.applyUpdatedEntryToSnapshot(updateResult.entry)
                }
                if updateResult.indexError != nil {
                    self.showToast(self.settingsStore.t(.findEditSavedIndexFailedToast), isError: true)
                }
                if isSameLibrary {
                    self.consumePendingPostMutationAction(for: relativePath)
                }

            case .failure(let error):
                if self.pendingPostMutationAction?.relativePath == relativePath {
                    self.pendingPostMutationAction = nil
                }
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

    private func cancelEntryLoadTask() {
        entryLoadGeneration &+= 1
        entryLoadTask?.cancel()
        entryLoadTask = nil
        entryLoadTargetPath = nil
    }

    private func cancelPendingEntryAction() {
        pendingPostMutationAction = nil
        cancelEntryLoadTask()
        // Every caller moves away from the memory on screen, which also leaves its history.
        closeHistoryIfIdle()
    }

    private func consumePendingPostMutationAction(for relativePath: String) {
        guard let pending = pendingPostMutationAction,
              pending.relativePath == relativePath else {
            return
        }
        pendingPostMutationAction = nil
        guard isActive,
              !isBusyWithNote,
              selectedResult?.relativePath == relativePath else {
            return
        }
        beginNoteEntry(pending)
    }

    /// Unified entry path for inline editing and supplement: waits for any in-flight mutation
    /// on the same note, then reloads the latest note from disk before opening the editor.
    private func beginNoteEntry(_ action: PendingNoteEntryAction) {
        guard !isBusyWithNote else { return }
        let relativePath = action.relativePath
        guard snapshotByRelativePath[relativePath] != nil else { return }

        if mutatingPaths.contains(relativePath) {
            cancelEntryLoadTask()
            pendingPostMutationAction = action
            return
        }

        guard let rootURL = settingsStore.rootDirectoryURL else {
            showToast(settingsStore.t(.errorMissingRootDirectory), isError: true)
            return
        }

        pendingPostMutationAction = nil
        pendingReturnActionGeneration = nil
        cancelEntryLoadTask()
        if case .history = action {} else {
            closeHistoryIfIdle()
        }
        let generation = entryLoadGeneration
        entryLoadTargetPath = relativePath

        entryLoadTask = Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<(StoredMemoryEntry, HistoryState?), Error> in
                Result {
                    if case .history = action {
                        return try Self.readHistory(rootURL: rootURL, relativePath: relativePath)
                    }
                    return (try MemoryStore(rootDirectory: rootURL).loadMemory(relativePath: relativePath), nil)
                }
            }.value

            guard !Task.isCancelled else { return }
            guard let self, self.entryLoadGeneration == generation else { return }
            self.entryLoadTask = nil
            self.entryLoadTargetPath = nil

            guard self.isActive,
                  !self.isBusyWithNote,
                  self.settingsStore.rootDirectoryURL?.standardizedFileURL == rootURL.standardizedFileURL,
                  self.selectedResult?.relativePath == relativePath else {
                return
            }

            switch outcome {
            case .success(let (freshEntry, history)):
                self.applyUpdatedEntryToSnapshot(freshEntry)
                if case .history = action {
                    self.showHistory(history, for: relativePath)
                } else {
                    self.enterEditorOrSupplement(for: action, entry: freshEntry, rootURL: rootURL)
                }

            case .failure(let error):
                self.showToast(
                    self.settingsStore.tf(.findLoadFailed, error.localizedDescription),
                    isError: true
                )
                self.reloadSnapshot()
            }
        }
    }

    private func enterEditorOrSupplement(
        for action: PendingNoteEntryAction,
        entry: StoredMemoryEntry,
        rootURL: URL
    ) {
        cancelPendingDelete()
        clearToast()
        switch action {
        case .edit:
            clearPendingDiscardEditConfirmation(clearHintToast: false)
            editState = EditState(
                relativePath: entry.relativePath,
                originalTitle: entry.note.title,
                originalBody: entry.note.body,
                title: entry.note.title,
                body: entry.note.body,
                rootURL: rootURL
            )
            requestEditFocus()
        case .supplement:
            clearPendingDiscardSupplementConfirmation(clearHintToast: false)
            supplementState = SupplementState(
                relativePath: entry.relativePath,
                originalTitle: entry.note.title,
                originalBody: entry.note.body,
                originalStatus: entry.note.status,
                input: "",
                isWorking: false,
                rootURL: rootURL
            )
            requestSupplementFocus()
        case .history:
            break
        }
    }

    // MARK: - History (KNOT-HOOK)

    func beginHistorySelected() {
        guard let path = selectedResult?.relativePath else { return }
        beginHistory(relativePath: path)
    }

    func beginHistory(relativePath: String) {
        guard !isBusyWithNote, historyState?.isRestoring != true else { return }
        select(relativePath: relativePath)
        guard historyState?.relativePath != relativePath else { return }
        beginNoteEntry(.history(relativePath: relativePath))
    }

    func selectHistoryVersion(index: Int) {
        guard var state = historyState, !state.isRestoring,
              state.versions.indices.contains(index), index != state.selectedIndex else {
            return
        }
        state.selectedIndex = index
        state.diff = nil
        historyState = state
        reloadHistory()
    }

    func moveHistorySelection(delta: Int) {
        guard let state = historyState else { return }
        selectHistoryVersion(index: min(max(state.selectedIndex + delta, 0), state.versions.count - 1))
    }

    var canRestoreSelectedVersion: Bool {
        guard let state = historyState, !state.isRestoring, let diff = state.diff else { return false }
        return !diff.isEmpty || diff.onlyWhitespaceDiffers
    }

    func closeHistory() {
        guard historyState != nil, historyState?.isRestoring != true else { return }
        closeHistoryIfIdle()
        requestSearchFocus(selectAll: false)
    }

    func restoreSelectedVersion() {
        guard canRestoreSelectedVersion, var state = historyState,
              !mutatingPaths.contains(state.relativePath) else {
            return
        }

        let relativePath = state.relativePath
        let rootURL = state.rootURL
        let version = state.versions[state.selectedIndex]
        let taxonomySnapshot = settingsStore.taxonomy
        let currentRootSnapshot = settingsStore.rootDirectoryURL
        let languageSnapshot = settingsStore.resolvedLanguage
        let retentionDays = settingsStore.config.clampedTemporaryRetentionDays
        state.isRestoring = true
        historyState = state
        historyTask?.cancel()
        historyGeneration &+= 1
        mutatingPaths.insert(relativePath)

        Task { [weak self] in
            let outcome: Result<UpdateMemoryResult, Error> = await Task.detached(priority: .userInitiated) {
                let effectiveTaxonomy = Self.taxonomy(
                    for: rootURL, currentRoot: currentRootSnapshot, current: taxonomySnapshot
                )
                let store = MemoryStore(rootDirectory: rootURL)
                return Result {
                    try store.restoreHistoryVersionAndRebuildIndex(
                        version,
                        relativePath: relativePath,
                        retentionDays: retentionDays,
                        taxonomy: effectiveTaxonomy,
                        language: languageSnapshot
                    )
                }
            }.value

            guard let self else { return }
            self.mutatingPaths.remove(relativePath)
            let isSameLibrary = self.settingsStore.rootDirectoryURL?.standardizedFileURL == rootURL.standardizedFileURL

            switch outcome {
            case .success(let updateResult):
                if isSameLibrary {
                    // The preview must not show the old text while the library is re-read.
                    self.applyUpdatedEntryToSnapshot(updateResult.entry)
                }
                self.historyState = nil
                if !self.isBusyWithNote {
                    self.requestSearchFocus(selectAll: false)
                }
                if updateResult.indexError != nil {
                    self.showToast(self.settingsStore.t(.findHistoryRestoredIndexFailedToast), isError: true)
                } else {
                    self.showToast(self.settingsStore.t(.findHistoryRestoredToast), isError: false)
                }
                if isSameLibrary {
                    if self.selectedResult?.relativePath == relativePath {
                        self.preferredSelectionPathAfterReload = relativePath
                    }
                    self.reloadSnapshot()
                    self.consumePendingPostMutationAction(for: relativePath)
                }

            case .failure(let error):
                if self.pendingPostMutationAction?.relativePath == relativePath {
                    self.pendingPostMutationAction = nil
                }
                self.historyState?.isRestoring = false
                self.showToast(self.writeErrorMessage(for: error), isError: true)
                if isSameLibrary {
                    self.closeHistoryIfSelectionMoved()
                    self.reloadHistory() // a version that is gone must leave the list
                } else {
                    self.closeHistoryIfIdle()
                }
            }
        }
    }

    private func writeErrorMessage(for error: Error) -> String {
        if case .notFound(let path) = error as? MemoryTrashError,
           path.hasPrefix(MemoryStore.historyRelativeRoot) {
            return settingsStore.t(.findHistoryVersionMissing)
        }
        if case .historyNotSaved = error as? MemoryUpdateError {
            return settingsStore.t(.findHistoryNotSaved)
        }
        return settingsStore.tf(.errorSaveFailed, error.localizedDescription)
    }

    /// Reads the current file, its versions and what restoring one of them would change.
    /// `preferredFileName` falls back to the newest; no state when nothing was kept.
    nonisolated static func readHistory(
        rootURL: URL,
        relativePath: String,
        preferredFileName: String? = nil
    ) throws -> (StoredMemoryEntry, HistoryState?) {
        let store = MemoryStore(rootDirectory: rootURL)
        let entry = try store.loadMemory(relativePath: relativePath)
        let versions = store.historyVersions(noteID: entry.note.id, relativePath: relativePath)
        guard !versions.isEmpty else { return (entry, nil) }
        let index = versions.firstIndex { $0.fileName == preferredFileName } ?? 0
        let old = try store.loadHistoryVersion(versions[index], noteID: entry.note.id, relativePath: relativePath)
        return (entry, HistoryState(
            relativePath: relativePath,
            rootURL: rootURL,
            note: entry.note,
            versions: versions,
            selectedIndex: index,
            diff: MemoryHistoryDiff.make(current: entry.note, version: old)
        ))
    }

    private func showHistory(_ history: HistoryState?, for relativePath: String) {
        guard let history else {
            historyDates[relativePath] = nil
            return
        }
        cancelPendingDelete()
        clearToast()
        historyDates[relativePath] = history.versions.first?.date
        historyState = history
    }

    /// Re-reads the open history, keeping the selected version; only the latest request is applied.
    private func reloadHistory() {
        guard let state = historyState, !state.isRestoring else { return }
        let rootURL = state.rootURL
        let relativePath = state.relativePath
        let fileName = state.versions[state.selectedIndex].fileName
        historyTask?.cancel()
        historyGeneration &+= 1
        let generation = historyGeneration

        historyTask = Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) {
                Result {
                    try Self.readHistory(rootURL: rootURL, relativePath: relativePath, preferredFileName: fileName)
                }
            }.value

            guard !Task.isCancelled else { return }
            guard let self, self.historyGeneration == generation, self.historyState != nil else { return }

            switch outcome {
            case .success(let (_, fresh)):
                if fresh == nil {
                    self.historyDates[relativePath] = nil
                }
                self.historyState = fresh
            case .failure(let error):
                self.showToast(
                    self.settingsStore.tf(.findLoadFailed, error.localizedDescription),
                    isError: true
                )
            }
        }
    }

    /// A restore in progress keeps the history on screen until it finishes.
    private func closeHistoryIfIdle() {
        guard historyState?.isRestoring != true else { return }
        historyTask?.cancel()
        historyTask = nil
        historyGeneration &+= 1
        if historyState != nil {
            historyState = nil
        }
    }

    private func closeHistoryIfSelectionMoved() {
        guard let path = historyState?.relativePath, selectedResult?.relativePath != path else { return }
        closeHistoryIfIdle()
    }

    /// The category table of the library being written, which may no longer be the current one.
    nonisolated private static func taxonomy(for rootURL: URL, currentRoot: URL?, current: Taxonomy) -> Taxonomy {
        if currentRoot?.standardizedFileURL != rootURL.standardizedFileURL,
           let data = try? Data(contentsOf: TaxonomyStore(rootDirectory: rootURL).taxonomyFileURL),
           let diskTaxonomy = try? JSONDecoder().decode(Taxonomy.self, from: data),
           !diskTaxonomy.categories.isEmpty {
            return diskTaxonomy
        }
        return current
    }

    // MARK: - Inline Editing (KNOT-HOOK)

    func beginEditingSelected() {
        guard let path = selectedResult?.relativePath else { return }
        beginNoteEntry(.edit(relativePath: path))
    }

    func beginEditing(relativePath: String) {
        guard !isBusyWithNote else { return }
        select(relativePath: relativePath)
        beginNoteEntry(.edit(relativePath: relativePath))
    }

    func updateEditTitle(_ newTitle: String) {
        guard var current = editState, !current.isSaving, current.title != newTitle else { return }
        current.title = newTitle
        editState = current
        clearPendingDiscardEditConfirmation(clearHintToast: true)
    }

    func updateEditBody(_ newBody: String) {
        guard var current = editState, !current.isSaving, current.body != newBody else { return }
        current.body = newBody
        editState = current
        clearPendingDiscardEditConfirmation(clearHintToast: true)
    }

    func handleEditEscape() {
        guard let state = editState, !state.isSaving else { return }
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
        guard editState?.isSaving != true else { return }
        let orphaned = editState?.attachments ?? []
        let rootURL = editState?.rootURL ?? settingsStore.rootDirectoryURL
        clearPendingDiscardEditConfirmation(clearHintToast: true)
        editState = nil
        onDidEndEditing?() // KNOT-HOOK
        requestSearchFocus(selectAll: false)
        deleteUnreferencedAttachments(orphaned, in: rootURL)
    }

    func saveEditing() {
        guard !isSavingEdit, var state = editState, !state.isSaving else { return }
        guard let rootURL = state.rootURL ?? settingsStore.rootDirectoryURL else {
            showToast(settingsStore.t(.errorMissingRootDirectory), isError: true)
            return
        }

        clearPendingDiscardEditConfirmation(clearHintToast: true)
        let taxonomySnapshot = settingsStore.taxonomy
        let languageSnapshot = settingsStore.resolvedLanguage
        let retentionDays = settingsStore.config.clampedTemporaryRetentionDays
        let currentRootSnapshot = settingsStore.rootDirectoryURL
        let newTitleToSave: String? = (state.title == state.originalTitle) ? nil : state.title
        state.isSaving = true
        editState = state
        isSavingEdit = true

        Task { [weak self] in
            let outcome: Result<UpdateMemoryResult, Error> = await Task.detached(priority: .userInitiated) {
                let effectiveTaxonomy = Self.taxonomy(
                    for: rootURL, currentRoot: currentRootSnapshot, current: taxonomySnapshot
                )
                let store = MemoryStore(rootDirectory: rootURL)
                return Result {
                    let result = try store.updateMemoryAndRebuildIndex(
                        relativePath: state.relativePath,
                        expectedBody: state.originalBody,
                        newTitle: newTitleToSave,
                        newBody: state.body,
                        newSummary: state.summaryOverride,
                        extendTemporaryExpiry: true,
                        retentionDays: retentionDays,
                        taxonomy: effectiveTaxonomy,
                        language: languageSnapshot,
                        history: MemoryHistoryContext(action: state.isFromSupplement ? .supplement : .edit)
                    )
                    _ = try? store.deleteUnreferencedAttachments(state.attachments)
                    return result
                }
            }.value

            guard let self else { return }
            self.isSavingEdit = false

            switch outcome {
            case .success(let updateResult):
                let isSameLibrary = self.settingsStore.rootDirectoryURL?.standardizedFileURL == rootURL.standardizedFileURL
                if isSameLibrary {
                    self.applyUpdatedEntryToSnapshot(updateResult.entry)
                }
                if self.editState?.relativePath == state.relativePath {
                    self.editState = nil
                    self.onDidEndEditing?() // KNOT-HOOK
                    self.requestSearchFocus(selectAll: false)
                }
                if updateResult.indexError != nil {
                    self.showToast(self.settingsStore.t(.findEditSavedIndexFailedToast), isError: true)
                } else {
                    self.showToast(self.settingsStore.t(.findEditSavedToast), isError: false)
                }
                if isSameLibrary {
                    self.preferredSelectionPathAfterReload = state.relativePath
                    self.reloadSnapshot()
                }

            case .failure(let error):
                if var current = self.editState, current.relativePath == state.relativePath {
                    current.isSaving = false
                    self.editState = current
                }
                if (error as? MemoryUpdateError) == .changedOnDisk {
                    self.showToast(self.settingsStore.t(.findEditChangedOnDiskError), isError: true)
                } else {
                    self.showToast(self.writeErrorMessage(for: error), isError: true)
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
        guard let path = selectedResult?.relativePath else { return }
        beginNoteEntry(.supplement(relativePath: path))
    }

    func beginSupplement(relativePath: String) {
        guard !isBusyWithNote else { return }
        select(relativePath: relativePath)
        beginNoteEntry(.supplement(relativePath: relativePath))
    }

    func updateSupplementInput(_ newInput: String) {
        guard var current = supplementState, !current.isWorking, current.input != newInput else { return }
        current.input = newInput
        supplementState = current
        clearPendingDiscardSupplementConfirmation(clearHintToast: true)
    }

    func importAttachments(_ sources: [KnotAttachmentSource]) {
        guard canAcceptAttachments, let supplement = supplementState else { return }
        guard let rootURL = supplement.rootURL ?? settingsStore.rootDirectoryURL else {
            showToast(settingsStore.t(.errorMissingRootDirectory), isError: true)
            return
        }
        guard MemoryStore(rootDirectory: rootURL).libraryExists else {
            showToast(settingsStore.t(.errorLibraryMissing), isError: true, showSettingsAction: true)
            return
        }

        let (accepted, skippedFolders) = KnotAttachmentSource.excludingFolders(sources)
        if skippedFolders {
            showToast(settingsStore.t(.errorFolderAttachmentUnsupported), isError: true)
        }
        guard !accepted.isEmpty else { return }

        pendingAttachmentTaskCount += 1
        Task {
            let outcomes: [Result<AttachmentRef, Error>] = await Task.detached(priority: .userInitiated) {
                let store = MemoryStore(rootDirectory: rootURL)
                return accepted.map { source in Result { try source.importInto(store) } }
            }.value
            defer { finishAttachmentTask() }

            // Submitting waits for the copy, so the supplement is either untouched or gone.
            guard var current = supplementState, current.id == supplement.id else {
                deleteUnreferencedAttachments(outcomes.compactMap { try? $0.get() }, in: rootURL)
                return
            }
            for outcome in outcomes {
                switch outcome {
                case .success(let ref):
                    current.attachments.append(ref)
                case .failure(let error):
                    deferredSupplementSubmit = nil
                    showToast(settingsStore.tf(.errorAttachmentImportFailed, error.localizedDescription), isError: true)
                }
            }
            supplementState = current
            clearPendingDiscardSupplementConfirmation(clearHintToast: true)
        }
    }

    func removeSupplementAttachment(_ ref: AttachmentRef) {
        guard canAcceptAttachments, var current = supplementState else { return }
        current.attachments.removeAll { $0 == ref }
        supplementState = current
        clearPendingDiscardSupplementConfirmation(clearHintToast: true)
        deleteUnreferencedAttachments([ref], in: current.rootURL ?? settingsStore.rootDirectoryURL)
    }

    /// For "discard and quit": waits for the deletion, because the app ends right after.
    func discardUnsavedAttachments() {
        let attachments = supplementState?.attachments ?? editState?.attachments ?? []
        guard let rootURL = supplementState?.rootURL ?? editState?.rootURL ?? settingsStore.rootDirectoryURL else { return }
        _ = try? MemoryStore(rootDirectory: rootURL).deleteUnreferencedAttachments(attachments)
    }

    private func finishAttachmentTask() {
        pendingAttachmentTaskCount -= 1
        guard pendingAttachmentTaskCount == 0, let submit = deferredSupplementSubmit else { return }
        deferredSupplementSubmit = nil
        switch submit {
        case .ai: submitSupplementToAI()
        case .verbatim: appendSupplementVerbatim()
        }
    }

    private func deleteUnreferencedAttachments(_ attachments: [AttachmentRef], in rootURL: URL?) {
        guard !attachments.isEmpty, let rootURL else { return }
        Task.detached(priority: .userInitiated) {
            let store = MemoryStore(rootDirectory: rootURL)
            _ = try? store.deleteUnreferencedAttachments(attachments)
        }
    }

    func handleSupplementEscape() {
        guard !isAppendingSupplement, var state = supplementState else { return }
        deferredSupplementSubmit = nil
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
        guard !isAppendingSupplement else { return }
        let orphaned = supplementState?.attachments ?? []
        let rootURL = supplementState?.rootURL ?? settingsStore.rootDirectoryURL
        deferredSupplementSubmit = nil
        supplementRequestID &+= 1
        supplementTask?.cancel()
        supplementTask = nil
        clearPendingDiscardSupplementConfirmation(clearHintToast: true)
        supplementState = nil
        onDidEndEditing?() // KNOT-HOOK
        requestSearchFocus(selectAll: false)
        deleteUnreferencedAttachments(orphaned, in: rootURL)
    }

    func submitSupplementToAI() {
        guard !isAppendingSupplement, var state = supplementState, !state.isWorking else { return }
        if pendingAttachmentTaskCount > 0 {
            deferredSupplementSubmit = .ai
            showToast(settingsStore.t(.statusAttachmentsCopying), isError: false)
            return
        }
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
        let supplementText = MemorySupplement.text(state.input, attachments: state.attachments)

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
                        attachments: current.attachments,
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
                        summaryOverride: summaryOverride,
                        rootURL: current.rootURL,
                        isFromSupplement: true,
                        attachments: current.attachments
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
        guard !isAppendingSupplement, var state = supplementState, !state.isWorking else { return }
        if pendingAttachmentTaskCount > 0 {
            deferredSupplementSubmit = .verbatim
            showToast(settingsStore.t(.statusAttachmentsCopying), isError: false)
            return
        }
        guard state.hasInput else {
            showToast(settingsStore.t(.errorEmptyInput), isError: true)
            return
        }
        guard let rootURL = state.rootURL ?? settingsStore.rootDirectoryURL else {
            showToast(settingsStore.t(.errorMissingRootDirectory), isError: true)
            return
        }

        clearPendingDiscardSupplementConfirmation(clearHintToast: true)
        let taxonomySnapshot = settingsStore.taxonomy
        let languageSnapshot = settingsStore.resolvedLanguage
        let retentionDays = settingsStore.config.clampedTemporaryRetentionDays
        let currentRootSnapshot = settingsStore.rootDirectoryURL
        let appendedBody = MemorySupplement.appendVerbatim(
            originalBody: state.originalBody,
            supplement: state.input,
            attachments: state.attachments,
            date: Date(),
            timeZone: .current,
            language: languageSnapshot
        )
        state.isWorking = true
        supplementState = state
        isAppendingSupplement = true

        Task { [weak self] in
            let outcome: Result<UpdateMemoryResult, Error> = await Task.detached(priority: .userInitiated) {
                let effectiveTaxonomy = Self.taxonomy(
                    for: rootURL, currentRoot: currentRootSnapshot, current: taxonomySnapshot
                )
                let store = MemoryStore(rootDirectory: rootURL)
                return Result {
                    try store.updateMemoryAndRebuildIndex(
                        relativePath: state.relativePath,
                        expectedBody: state.originalBody,
                        newTitle: nil,
                        newBody: appendedBody,
                        extendTemporaryExpiry: true,
                        retentionDays: retentionDays,
                        taxonomy: effectiveTaxonomy,
                        language: languageSnapshot,
                        history: MemoryHistoryContext(action: .append)
                    )
                }
            }.value

            guard let self else { return }
            self.isAppendingSupplement = false

            switch outcome {
            case .success(let updateResult):
                let isSameLibrary = self.settingsStore.rootDirectoryURL?.standardizedFileURL == rootURL.standardizedFileURL
                if isSameLibrary {
                    self.applyUpdatedEntryToSnapshot(updateResult.entry)
                }
                if self.supplementState?.relativePath == state.relativePath {
                    self.supplementState = nil
                    self.onDidEndEditing?() // KNOT-HOOK
                    self.requestSearchFocus(selectAll: false)
                }
                if updateResult.indexError != nil {
                    self.showToast(self.settingsStore.t(.findSupplementAppendedIndexFailedToast), isError: true)
                } else {
                    self.showToast(self.settingsStore.t(.findSupplementAppendedToast), isError: false)
                }
                if isSameLibrary {
                    self.preferredSelectionPathAfterReload = state.relativePath
                    self.reloadSnapshot()
                }

            case .failure(let error):
                if var current = self.supplementState, current.relativePath == state.relativePath {
                    current.isWorking = false
                    self.supplementState = current
                }
                if (error as? MemoryUpdateError) == .changedOnDisk {
                    self.showToast(self.settingsStore.t(.findEditChangedOnDiskError), isError: true)
                } else {
                    self.showToast(self.writeErrorMessage(for: error), isError: true)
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
            case .outputTruncated:
                return settingsStore.t(.errorModelOutputTruncated)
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
        select(relativePath: relativePath)
        cancelPendingEntryAction()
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
        pendingReturnActionGeneration = nil
        cancelPendingEntryAction()
        searchTask?.cancel()
        searchTask = nil
        isSearchPending = false
        isSearchDebouncing = false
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

        settingsStore.reloadTaxonomyIfChanged()

        guard let rootURL = settingsStore.rootDirectoryURL else {
            snapshot = []
            snapshotByRelativePath = [:]
            todoSummariesByPath = [:]
            historyDates = [:]
            closeHistoryIfIdle()
            results = []
            selectedIndex = 0
            preferredIndexAfterReload = nil
            preferredSelectionPathAfterReload = nil
            isLoading = false
            hasLoadedSnapshot = true
            lastSnapshotLoadedAt = nil
            return
        }

        if settingsStore.refreshLibraryStatus() {
            snapshot = []
            snapshotByRelativePath = [:]
            todoSummariesByPath = [:]
            historyDates = [:]
            closeHistoryIfIdle()
            results = []
            selectedIndex = 0
            preferredIndexAfterReload = nil
            preferredSelectionPathAfterReload = nil
            isLoading = false
            hasLoadedSnapshot = true
            lastSnapshotLoadedAt = nil
            showToast(
                settingsStore.t(.errorLibraryMissing),
                isError: true,
                showSettingsAction: true
            )
            return
        }

        isLoading = true
        loadTask = Task { [weak self] in
            let outcome: Result<([StoredMemoryEntry], [String: Date]), Error> = await Task.detached(priority: .userInitiated) {
                let store = MemoryStore(rootDirectory: rootURL)
                return Result {
                    let entries = try store.loadAllMemories()
                    return (entries, store.latestHistoryDates(for: entries))
                }
            }.value

            guard !Task.isCancelled else { return }
            guard let self, self.loadGeneration == generation else { return }

            self.isLoading = false
            self.hasLoadedSnapshot = true
            self.lastSnapshotLoadedAt = Date()

            switch outcome {
            case .success(let (entries, dates)):
                self.historyDates = dates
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
                if self.historyState?.rootURL.standardizedFileURL == rootURL.standardizedFileURL {
                    self.reloadHistory()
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
        todoResultsWithSummaries(query: query, in: entries, limit: limit).results
    }

    nonisolated private static func todoResultsWithSummaries(
        query: String,
        in entries: [StoredMemoryEntry],
        limit: Int
    ) -> (results: [MemorySearchResult], summaries: [String: TodoSummary]) {
        guard limit > 0, !entries.isEmpty else { return ([], [:]) }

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

        var todoItems: [(result: MemorySearchResult, summary: TodoSummary, updated: Date)] = []
        todoItems.reserveCapacity(candidates.count)

        for result in candidates {
            guard let entry = byPath[result.relativePath] else { continue }
            let summary = makeTodoSummary(for: entry.note.body)
            guard summary.openCount > 0 else { continue }
            todoItems.append((result: result, summary: summary, updated: entry.note.updated))
        }

        todoItems.sort { lhs, rhs in
            switch (lhs.summary.earliestDue, rhs.summary.earliestDue) {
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

        let limitedItems = todoItems.count > limit ? Array(todoItems.prefix(limit)) : todoItems
        var summaries: [String: TodoSummary] = [:]
        summaries.reserveCapacity(limitedItems.count)
        var results: [MemorySearchResult] = []
        results.reserveCapacity(limitedItems.count)
        for item in limitedItems {
            results.append(item.result)
            summaries[item.result.relativePath] = item.summary
        }
        return (results, summaries)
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

        guard isRootDirectoryConfigured, !settingsStore.isLibraryMissing else {
            isSearchPending = false
            isSearchDebouncing = false
            pendingReturnActionGeneration = nil
            results = []
            todoSummariesByPath = [:]
            selectedIndex = 0
            return
        }

        let snapshotCopy = snapshot
        let currentQuery = trimmedQuery
        let currentCategory = selectedCategory
        let todosOnly = showsTodosOnly
        let importantOnly = showsImportantOnly
        let targetSelectedPath = preferredSelectionPath ?? (preserveSelectionPath ? selectedResult?.relativePath : nil)
        isSearchPending = true
        isSearchDebouncing = debounced

        searchTask = Task { [weak self] in
            if debounced {
                try? await Task.sleep(nanoseconds: Self.searchDebounceNanoseconds)
                guard !Task.isCancelled else { return }
                if let self, self.searchGeneration == generation {
                    self.isSearchDebouncing = false
                }
            }

            let computed = await Task.detached(priority: .userInitiated) { () -> (results: [MemorySearchResult], summaries: [String: TodoSummary]) in
                if todosOnly {
                    return KnotFindController.todoResultsWithSummaries(
                        query: currentQuery,
                        in: snapshotCopy,
                        limit: KnotFindController.maxSearchResults
                    )
                }

                let matched: [MemorySearchResult]
                if importantOnly {
                    if currentQuery.isEmpty {
                        matched = MemorySearch.recent(
                            limit: KnotFindController.maxSearchResults,
                            category: nil,
                            importance: .high,
                            in: snapshotCopy
                        )
                    } else {
                        let queryObj = MemorySearchQuery(
                            text: currentQuery,
                            limit: KnotFindController.maxSearchResults,
                            category: nil,
                            importance: .high
                        )
                        matched = MemorySearch.search(queryObj, in: snapshotCopy)
                    }
                } else if currentQuery.isEmpty {
                    let limit = (currentCategory == nil)
                        ? KnotFindController.recentResultsLimit
                        : KnotFindController.maxSearchResults
                    matched = MemorySearch.recent(
                        limit: limit,
                        category: currentCategory,
                        in: snapshotCopy
                    )
                } else {
                    let queryObj = MemorySearchQuery(
                        text: currentQuery,
                        limit: KnotFindController.maxSearchResults,
                        category: currentCategory
                    )
                    matched = MemorySearch.search(queryObj, in: snapshotCopy)
                }

                var byPath: [String: StoredMemoryEntry] = [:]
                byPath.reserveCapacity(snapshotCopy.count)
                for entry in snapshotCopy {
                    byPath[entry.relativePath] = entry
                }
                var summaries: [String: TodoSummary] = [:]
                summaries.reserveCapacity(matched.count)
                for item in matched {
                    if let entry = byPath[item.relativePath] {
                        summaries[item.relativePath] = KnotFindController.makeTodoSummary(for: entry.note.body)
                    }
                }
                return (results: matched, summaries: summaries)
            }.value

            guard !Task.isCancelled else { return }
            guard let self, self.searchGeneration == generation else { return }

            self.isSearchPending = false
            self.isSearchDebouncing = false
            self.results = computed.results
            self.todoSummariesByPath = computed.summaries
            if let prevPath = targetSelectedPath,
               let matchingIdx = computed.results.firstIndex(where: { $0.relativePath == prevPath }) {
                self.selectedIndex = matchingIdx
            } else if let fallback = fallbackSelectedIndex, !computed.results.isEmpty {
                self.selectedIndex = min(max(fallback, 0), computed.results.count - 1)
            } else {
                self.selectedIndex = 0
            }
            if let pending = self.pendingDeletePath,
               pending != self.selectedResult?.relativePath {
                self.cancelPendingDelete()
            }
            self.closeHistoryIfSelectionMoved()
            if self.pendingReturnActionGeneration == generation {
                self.pendingReturnActionGeneration = nil
                if self.isActive && !self.isBusyWithNote {
                    self.executeReturnAction()
                }
            }
        }
    }

    // MARK: - Toast Management

    func clearToast() {
        toastTimer?.invalidate()
        toastTimer = nil
        toastMessage = nil
        toastIsError = false
        showOpenSettingsHint = false
    }

    func showToast(
        _ message: String,
        isError: Bool,
        duration: TimeInterval? = nil,
        showSettingsAction: Bool = false
    ) {
        toastMessage = message
        toastIsError = isError
        showOpenSettingsHint = showSettingsAction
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
        historyDates: [String: Date] = [:],
        historyState: HistoryState? = nil,
        toastMessage: String? = nil,
        toastIsError: Bool = false
    ) {
        isApplyingDebugState = true
        defer { isApplyingDebugState = false }

        loadTask?.cancel()
        loadTask = nil
        searchTask?.cancel()
        searchTask = nil
        isSearchPending = false
        isSearchDebouncing = false
        pendingReturnActionGeneration = nil
        cancelPendingEntryAction()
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
        lastSnapshotLoadedAt = nil
        isDeleting = false
        isArchiving = false
        isSavingEdit = false
        isAppendingSupplement = false
        mutatingPaths.removeAll()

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
        var summaries: [String: TodoSummary] = [:]
        summaries.reserveCapacity(results.count)
        for item in results {
            if let entry = lookup[item.relativePath] {
                summaries[item.relativePath] = Self.makeTodoSummary(for: entry.note.body)
            }
        }
        self.todoSummariesByPath = summaries
        self.results = results
        self.selectedIndex = results.indices.contains(selectedIndex) ? selectedIndex : 0
        self.editState = editState
        self.supplementState = supplementState
        self.pendingDeletePath = pendingDeletePath
        self.historyDates = historyDates
        self.historyState = historyState
        self.isLoading = false
        self.hasLoadedSnapshot = true
        self.toastMessage = toastMessage
        self.toastIsError = toastIsError
        self.showOpenSettingsHint = false
    }
}
