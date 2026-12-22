import AppKit
import Combine
import Foundation
import KnotCore

/// Coordinates Knot panel state transitions via `KnotFlowReducer` and executes side effects
/// (LLM requests, disk persistence, attachment cleanup, index rebuilding, and Finder reveal).
@MainActor
final class KnotFlowController: ObservableObject {
    @Published private(set) var state: KnotFlowState
    @Published var toastMessage: String?
    @Published var toastIsError: Bool = false
    @Published var lastSavedRelativePath: String?
    @Published var showOpenSettingsHint: Bool = false

    // UI coordination signals (do not affect reducer state or persistence)
    @Published var grillingFocusedIndex: Int = 0
    @Published var grillingAdvanceSignal: Int = 0
    @Published var previewCategoryMenuSignal: Int = 0
    @Published var previewAddTagSignal: Int = 0

    let settingsStore: KnotSettingsStore

    var onOpenSettings: (() -> Void)?
    var onSyncTextToAppState: ((String) -> Void)?
    var onMemorySaved: ((String) -> Void)?

    private let llmClient: OpenAICompatibleClient
    private let persistenceURL: URL
    private var activeLLMTask: Task<Void, Never>?
    private var activeLLMRequestID: Int?
    private var activeRebuildTask: Task<Result<Int, Error>, Never>?
    @Published private(set) var isRebuildingIndex: Bool = false
    private var toastTimer: Timer?
    private var persistTimer: Timer?
    private var hasPendingPersistence: Bool = false
    private var attachmentLibraryURL: URL?
    private var pendingAttachmentTaskCount: Int = 0
    private var deferredSubmitEvent: KnotFlowEvent?
    private var draftSessionGeneration: Int = 0
    private var isMigratingAttachments: Bool = false
    private var rootDirectoryObserver: AnyCancellable?

    private static let persistDebounceSeconds: TimeInterval = 0.4

    init(
        settingsStore: KnotSettingsStore = .shared,
        llmClient: OpenAICompatibleClient = OpenAICompatibleClient(),
        persistenceURL: URL? = nil
    ) {
        self.settingsStore = settingsStore
        self.llmClient = llmClient
        self.attachmentLibraryURL = settingsStore.rootDirectoryURL

        if let persistenceURL {
            let dir = persistenceURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.persistenceURL = persistenceURL
        } else {
            let defaultDir = KnotSettingsStore.appSupportDirectoryURL
            try? FileManager.default.createDirectory(at: defaultDir, withIntermediateDirectories: true)
            self.persistenceURL = defaultDir.appendingPathComponent("pending-knot.json", isDirectory: false)
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: self.persistenceURL.path) {
            if let data = try? Data(contentsOf: self.persistenceURL),
               let decoded = try? JSONDecoder().decode(KnotFlowState.self, from: data)
            {
                self.state = decoded.recoveredAfterRelaunch()
            } else {
                Self.preserveCorruptPersistenceFile(at: self.persistenceURL, fileManager: fm)
                self.state = .initial
            }
        } else {
            self.state = .initial
        }

        self.rootDirectoryObserver = settingsStore.$config
            .map(\.rootDirectoryPath)
            .removeDuplicates()
            .dropFirst()
            // `@Published` emits before the new value is stored; hop once so the new library is read.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.handleRootDirectoryChanged()
            }
    }

    var canAcceptAttachments: Bool {
        if case .composing = state {
            return true
        }
        return false
    }

    // MARK: - Event Dispatch

    private static func isDeferrableSubmitEvent(_ event: KnotFlowEvent) -> Bool {
        switch event {
        case .submitToAI, .saveRaw, .confirmSave:
            return true
        default:
            return false
        }
    }

    func send(_ event: KnotFlowEvent) {
        if case .discard = event {
            if case .saving = state {
                // Ignored while saving (matches KnotFlowReducer).
            } else {
                deferredSubmitEvent = nil
                draftSessionGeneration &+= 1
            }
        }

        if Self.isDeferrableSubmitEvent(event) {
            if pendingAttachmentTaskCount > 0 {
                deferredSubmitEvent = event
                showToast(settingsStore.t(.statusAttachmentsCopying), isError: false)
                return
            }
            if let targetRoot = settingsStore.rootDirectoryURL,
               startAttachmentMigrationIfNeeded(to: targetRoot) {
                deferredSubmitEvent = event
                showToast(settingsStore.t(.statusAttachmentsCopying), isError: false)
                return
            }
        }

        if !validatePreconditions(for: event) {
            return
        }

        let policy = makePolicy()
        let (nextState, effects) = KnotFlowReducer.reduce(
            state: state,
            event: event,
            policy: policy
        )
        state = nextState

        if case .saveSucceeded = event {
            draftSessionGeneration &+= 1
        }

        let debouncePersist = Self.shouldDebouncePersistence(for: event)
        for effect in effects {
            execute(effect, debouncePersist: debouncePersist)
        }

        if state.currentAttachments.isEmpty {
            attachmentLibraryURL = settingsStore.rootDirectoryURL
        }
    }

    /// Immediately writes any pending debounced draft state to disk.
    func flushPersistence() {
        guard hasPendingPersistence else { return }
        cancelScheduledPersist()
        persistState()
    }

    // MARK: - Semantic User Actions

    /// Primary shortcut (⌘↩): Organize with AI / Submit answers / Confirm save.
    func handlePrimarySubmit() {
        switch state {
        case .composing:
            send(.submitToAI)
        case .grilling:
            send(.submitAnswers)
        case .preview:
            send(.confirmSave)
        case .thinking, .saving:
            break
        }
    }

    /// Secondary shortcut (⌘⇧↩): Save raw immediately (cancelling active AI request if thinking).
    func handleSecondarySubmit() {
        switch state {
        case .composing:
            send(.saveRaw)
        case .thinking:
            send(.cancelAndSaveRaw)
        case .grilling:
            send(.saveRaw)
        case .preview:
            send(.confirmSave)
        case .saving:
            break
        }
    }

    /// Discard current draft / request (long-press Esc).
    func handleDiscard() {
        send(.discard)
        onSyncTextToAppState?("")
        clearToast()
    }

    /// ⌘K in grilling state: skip remaining questions and draft immediately.
    func handleCommandK() {
        if case .grilling = state {
            send(.skipGrilling)
        }
    }

    /// ⌘R in preview state: regenerate draft.
    func handleCommandR() {
        if case .preview = state {
            send(.regenerate)
        }
    }

    /// ⌘L in preview state: open the category picker menu.
    func handleCommandL() {
        if case .preview = state {
            previewCategoryMenuSignal &+= 1
        }
    }

    /// ⌘T in preview state: focus the inline add-tag field.
    func handleCommandT() {
        if case .preview = state {
            previewAddTagSignal &+= 1
        }
    }

    /// Advances to the next grilling question (or submits on the last question).
    func triggerNextGrillingQuestion() {
        if case .grilling = state {
            grillingAdvanceSignal &+= 1
        }
    }

    /// Computes the relative path where `draft` would currently be saved (including ` (2)` suffixes).
    func plannedRelativePath(for draft: MemoryDraft) -> String {
        let rootURL = settingsStore.rootDirectoryURL
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("knot-unconfigured-preview", isDirectory: true)
        let store = MemoryStore(rootDirectory: rootURL)
        return store.plannedRelativePath(
            for: draft,
            taxonomy: settingsStore.taxonomy,
            language: settingsStore.resolvedLanguage
        )
    }

    /// Sets panel state directly for offscreen debug gallery rendering without side effects.
    func applyDebugGalleryState(
        _ newState: KnotFlowState,
        toastMessage: String? = nil,
        toastIsError: Bool = false,
        showOpenSettingsHint: Bool = false,
        lastSavedRelativePath: String? = nil,
        grillingFocusedIndex: Int = 0
    ) {
        toastTimer?.invalidate()
        toastTimer = nil
        cancelScheduledPersist()
        state = newState
        self.toastMessage = toastMessage
        self.toastIsError = toastIsError
        self.showOpenSettingsHint = showOpenSettingsHint
        self.lastSavedRelativePath = lastSavedRelativePath
        self.grillingFocusedIndex = grillingFocusedIndex
    }

    /// Updates composing text from speech dictation without triggering loops.
    func syncDictatedText(_ text: String) {
        guard case .composing(let ctx) = state, ctx.rawInput != text else { return }
        send(.updateInput(text))
    }

    /// Copies dropped files into `<root>/assets/YYYY-MM/` and attaches them to the composing draft.
    func importAttachments(from urls: [URL]) {
        guard canAcceptAttachments else { return }
        guard let rootURL = resolveExistingRootDirectoryURL() else { return }

        var fileURLs: [URL] = []
        var skippedFolder = false
        for url in urls {
            let resolvedURL = url.resolvingSymlinksInPath()
            let values = try? resolvedURL.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            if values?.isDirectory == true && values?.isPackage != true {
                skippedFolder = true
                continue
            }
            fileURLs.append(url)
        }

        if skippedFolder {
            showToast(settingsStore.t(.errorFolderAttachmentUnsupported), isError: true)
        }
        guard !fileURLs.isEmpty else { return }

        let session = draftSessionGeneration
        pendingAttachmentTaskCount += 1

        Task { [weak self] in
            let outcomes: [Result<AttachmentRef, Error>] = await Task.detached(priority: .userInitiated) {
                let store = MemoryStore(rootDirectory: rootURL)
                return fileURLs.map { url in
                    Result { try store.importAttachment(from: url) }
                }
            }.value

            guard let self else {
                let orphanRefs = outcomes.compactMap { try? $0.get() }
                if !orphanRefs.isEmpty {
                    Task.detached(priority: .utility) {
                        let store = MemoryStore(rootDirectory: rootURL)
                        _ = try? store.deleteUnreferencedAttachments(orphanRefs)
                    }
                }
                return
            }

            defer {
                self.finishAttachmentTask()
            }

            guard self.draftSessionGeneration == session, self.canAcceptAttachments else {
                let orphanRefs = outcomes.compactMap { try? $0.get() }
                if !orphanRefs.isEmpty {
                    self.deleteUnreferencedAttachments(orphanRefs, in: rootURL)
                }
                return
            }

            var hadSuccess = false
            var hadFailure = false
            for outcome in outcomes {
                switch outcome {
                case .success(let ref):
                    hadSuccess = true
                    if !self.isMigratingAttachments {
                        self.attachmentLibraryURL = rootURL
                    }
                    self.send(.addAttachment(ref))
                case .failure(let error):
                    hadFailure = true
                    self.showToast(
                        self.settingsStore.tf(.errorAttachmentImportFailed, error.localizedDescription),
                        isError: true
                    )
                }
            }

            if hadFailure {
                self.deferredSubmitEvent = nil
            }
            if hadSuccess,
               self.pendingAttachmentTaskCount == 1,
               let currentRoot = self.settingsStore.rootDirectoryURL,
               currentRoot.standardizedFileURL != rootURL.standardizedFileURL {
                self.startAttachmentMigrationIfNeeded(to: currentRoot)
            }
        }
    }

    /// Writes pasted PNG image data into `<root>/assets/YYYY-MM/` and attaches it to the composing draft.
    func importPastedImage(data: Data) {
        guard canAcceptAttachments else { return }
        guard let rootURL = resolveExistingRootDirectoryURL() else { return }

        let session = draftSessionGeneration
        pendingAttachmentTaskCount += 1

        Task { [weak self] in
            let outcome: Result<AttachmentRef, Error> = await Task.detached(priority: .userInitiated) {
                let store = MemoryStore(rootDirectory: rootURL)
                return Result { try store.importAttachment(data: data, fileExtension: "png") }
            }.value

            guard let self else {
                if case .success(let ref) = outcome {
                    Task.detached(priority: .utility) {
                        let store = MemoryStore(rootDirectory: rootURL)
                        _ = try? store.deleteUnreferencedAttachments([ref])
                    }
                }
                return
            }

            defer {
                self.finishAttachmentTask()
            }

            guard self.draftSessionGeneration == session, self.canAcceptAttachments else {
                if case .success(let ref) = outcome {
                    self.deleteUnreferencedAttachments([ref], in: rootURL)
                }
                return
            }

            switch outcome {
            case .success(let ref):
                if !self.isMigratingAttachments {
                    self.attachmentLibraryURL = rootURL
                }
                self.send(.addAttachment(ref))
                if self.pendingAttachmentTaskCount == 1,
                   let currentRoot = self.settingsStore.rootDirectoryURL,
                   currentRoot.standardizedFileURL != rootURL.standardizedFileURL {
                    self.startAttachmentMigrationIfNeeded(to: currentRoot)
                }
            case .failure(let error):
                self.deferredSubmitEvent = nil
                self.showToast(
                    self.settingsStore.tf(.errorAttachmentImportFailed, error.localizedDescription),
                    isError: true
                )
            }
        }
    }

    // MARK: - Finder & Index Helpers

    func revealLastSavedInFinder() {
        guard let relativePath = lastSavedRelativePath,
              let rootURL = settingsStore.rootDirectoryURL else { return }
        let fileURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }

    func openRootFolderInFinder() {
        guard let rootURL = settingsStore.rootDirectoryURL else {
            showToast(
                settingsStore.t(.errorMissingRootDirectory),
                isError: true,
                showSettingsAction: true
            )
            onOpenSettings?()
            return
        }
        if settingsStore.refreshLibraryStatus() {
            showToast(
                settingsStore.t(.errorLibraryMissing),
                isError: true,
                showSettingsAction: true
            )
            return
        }
        NSWorkspace.shared.open(rootURL)
    }

    func rebuildIndex() async -> Result<Int, Error> {
        if let existingTask = activeRebuildTask {
            return await existingTask.value
        }

        guard let rootURL = settingsStore.rootDirectoryURL else {
            let error = NSError(
                domain: "KnotFlowController",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: settingsStore.t(.errorMissingRootDirectory)]
            )
            return .failure(error)
        }

        settingsStore.reloadTaxonomy()
        if settingsStore.isLibraryMissing {
            let error = NSError(
                domain: "KnotFlowController",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: settingsStore.t(.errorLibraryMissing)]
            )
            return .failure(error)
        }

        let taxonomySnapshot = settingsStore.taxonomy
        let languageSnapshot = settingsStore.resolvedLanguage
        let task = Task.detached(priority: .userInitiated) { () -> Result<Int, Error> in
            let store = MemoryStore(rootDirectory: rootURL)
            return Result {
                try store.rebuildIndex(
                    taxonomy: taxonomySnapshot,
                    language: languageSnapshot
                )
            }
        }
        activeRebuildTask = task
        isRebuildingIndex = true
        defer {
            isRebuildingIndex = false
            activeRebuildTask = nil
        }
        return await task.value
    }

    func rebuildIndexWithToast() {
        guard !isRebuildingIndex else { return }
        Task { [weak self] in
            guard let self else { return }
            let result = await self.rebuildIndex()
            switch result {
            case .success(let count):
                self.showToast(self.settingsStore.tf(.settingsIndexRebuilt, count), isError: false)
            case .failure(let error):
                let showSettings = self.settingsStore.rootDirectoryURL == nil || self.settingsStore.isLibraryMissing
                self.showToast(
                    self.settingsStore.tf(.settingsIndexRebuildFailed, error.localizedDescription),
                    isError: true,
                    showSettingsAction: showSettings
                )
            }
        }
    }

    // MARK: - Fallback Banner Localization

    func fallbackBannerText(for reason: String?) -> String {
        guard let reason, !reason.isEmpty else {
            return settingsStore.t(.fallbackBanner)
        }

        let detail: String
        if reason == "timeout" {
            detail = settingsStore.t(.errorNetworkTimeout)
        } else if reason.hasPrefix("http_"), let code = Int(reason.dropFirst("http_".count)) {
            detail = settingsStore.tf(.errorHTTPStatus, code)
        } else if reason == "invalid_json" || reason == "empty_response" {
            detail = settingsStore.t(.errorInvalidModelResponse)
        } else if reason == "output_truncated" {
            detail = settingsStore.t(.errorModelOutputTruncated)
        } else if reason == "network_error" || reason == "cancelled" {
            detail = settingsStore.t(.errorModelUnavailable)
        } else if reason == "invalid_base_url" {
            detail = settingsStore.t(.fallbackReasonInvalidBaseURL)
        } else if reason == "missing_model" {
            detail = settingsStore.t(.fallbackReasonMissingModel)
        } else if reason == "force_draft_returned_ask" {
            detail = settingsStore.t(.fallbackReasonForceDraftAsk)
        } else {
            return settingsStore.t(.fallbackBanner)
        }

        return settingsStore.tf(.fallbackBannerWithReason, detail)
    }

    // MARK: - Toast Management

    func clearToast() {
        toastTimer?.invalidate()
        toastTimer = nil
        toastMessage = nil
        toastIsError = false
        lastSavedRelativePath = nil
        showOpenSettingsHint = false
    }

    func showToast(
        _ message: String,
        isError: Bool,
        savedRelativePath: String? = nil,
        showSettingsAction: Bool = false
    ) {
        toastMessage = message
        toastIsError = isError
        lastSavedRelativePath = savedRelativePath
        showOpenSettingsHint = showSettingsAction

        toastTimer?.invalidate()
        let duration: TimeInterval = (savedRelativePath != nil || isError) ? 6.0 : 3.0
        toastTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.clearToast()
            }
        }
    }

    // MARK: - Preconditions & Policy

    private func validatePreconditions(for event: KnotFlowEvent) -> Bool {
        switch event {
        case .submitToAI:
            if case .composing(let ctx) = state {
                let hasContent = !ctx.rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !ctx.attachments.isEmpty
                if !hasContent {
                    showToast(settingsStore.t(.errorEmptyInput), isError: true)
                    return false
                }
            }
            return validateLLMConfiguration()

        case .submitAnswers, .skipGrilling, .regenerate:
            return validateLLMConfiguration()

        case .saveRaw:
            if case .composing(let ctx) = state {
                let hasContent = !ctx.rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !ctx.attachments.isEmpty
                if !hasContent {
                    showToast(settingsStore.t(.errorEmptyInput), isError: true)
                    return false
                }
            }
            return validateRootDirectoryConfigured()

        case .cancelAndSaveRaw, .confirmSave:
            return validateRootDirectoryConfigured()

        default:
            return true
        }
    }

    private func validateLLMConfiguration() -> Bool {
        if settingsStore.config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            showToast(
                settingsStore.t(.errorMissingBaseURL),
                isError: true,
                showSettingsAction: true
            )
            return false
        }
        if settingsStore.config.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            showToast(
                settingsStore.t(.errorMissingModelName),
                isError: true,
                showSettingsAction: true
            )
            return false
        }
        return true
    }

    private func validateRootDirectoryConfigured() -> Bool {
        resolveExistingRootDirectoryURL() != nil
    }

    private func resolveExistingRootDirectoryURL() -> URL? {
        guard let rootURL = settingsStore.rootDirectoryURL else {
            showToast(
                settingsStore.t(.errorMissingRootDirectory),
                isError: true,
                showSettingsAction: true
            )
            return nil
        }
        if settingsStore.refreshLibraryStatus() {
            showToast(
                settingsStore.t(.errorLibraryMissing),
                isError: true,
                showSettingsAction: true
            )
            return nil
        }
        return rootURL
    }

    private func makePolicy() -> KnotFlowPolicy {
        KnotFlowPolicy(
            maxGrillRounds: settingsStore.config.clampedMaxGrillRounds,
            maxQuestionsPerRound: 3,
            taxonomy: settingsStore.taxonomy,
            modelName: settingsStore.config.modelName.trimmingCharacters(in: .whitespacesAndNewlines),
            defaultUntitledTitle: settingsStore.t(.untitledNote),
            language: settingsStore.resolvedLanguage,
            allowTemporary: settingsStore.config.allowAITemporary
        )
    }

    // MARK: - Effect Execution

    private static func shouldDebouncePersistence(for event: KnotFlowEvent) -> Bool {
        switch event {
        case .updateInput, .updateAnswer, .updateDraft:
            return true
        default:
            return false
        }
    }

    private func execute(_ effect: KnotEffect, debouncePersist: Bool) {
        switch effect {
        case .callLLM(let request):
            startLLMRequest(request)

        case .cancelRequest(let requestID):
            if activeLLMRequestID == nil || activeLLMRequestID == requestID {
                activeLLMTask?.cancel()
                activeLLMTask = nil
                activeLLMRequestID = nil
            }

        case .save(let draft):
            saveDraft(draft)

        case .createCategory(let name):
            do {
                try settingsStore.createCategoryIfNeeded(name: name)
            } catch {
                let reason = describeTaxonomyError(error)
                showToast(
                    settingsStore.tf(.errorSuggestedCategoryFailed, name, reason),
                    isError: true
                )
            }

        case .deleteAttachments(let attachments):
            deleteUnreferencedAttachments(
                attachments,
                in: attachmentLibraryURL ?? settingsStore.rootDirectoryURL
            )

        case .persist:
            if debouncePersist {
                scheduleDebouncedPersist()
            } else {
                cancelScheduledPersist()
                persistState()
            }

        case .notifySaved(let relativePath):
            onSyncTextToAppState?("")
            onMemorySaved?(relativePath)
            showToast(
                settingsStore.tf(.savedToast, relativePath),
                isError: false,
                savedRelativePath: relativePath
            )
        }
    }

    private func describeTaxonomyError(_ error: Error) -> String {
        if let taxonomyError = error as? TaxonomyError {
            switch taxonomyError {
            case .invalidName:
                return settingsStore.t(.settingsCategoryInvalidName)
            case .duplicateCategory:
                return settingsStore.t(.settingsCategoryDuplicate)
            case .limitExceeded(let maxCount):
                return settingsStore.tf(.errorCategoryLimitReached, maxCount)
            case .cannotRemoveInbox:
                return settingsStore.t(.settingsCategoryInboxTag)
            case .categoryNotFound(let name):
                return name
            case .unreadable:
                return settingsStore.t(.errorTaxonomyUnreadable)
            }
        }
        return error.localizedDescription
    }

    private func startLLMRequest(_ request: KnotLLMRequest) {
        activeLLMTask?.cancel()
        activeLLMRequestID = request.requestID

        settingsStore.reloadTaxonomyIfChanged()

        let configSnapshot = settingsStore.config
        let apiKeySnapshot = settingsStore.apiKey
        let taxonomySnapshot = settingsStore.taxonomy
        let rootURL = settingsStore.rootDirectoryURL
        let client = llmClient

        // Intentionally detached from any view lifecycle so closing the panel lets the request finish.
        activeLLMTask = Task { [weak self] in
            let frequentTags: [String]
            if let rootURL {
                frequentTags = await Task.detached(priority: .userInitiated) {
                    let store = MemoryStore(rootDirectory: rootURL)
                    return (try? store.topTags(limit: 30)) ?? []
                }.value
            } else {
                frequentTags = []
            }

            guard !Task.isCancelled else { return }
            guard self?.activeLLMRequestID == request.requestID else { return }

            let context = request.makePromptContext(
                taxonomy: taxonomySnapshot,
                frequentTags: frequentTags,
                currentDate: Date(),
                timeZone: .current,
                maxQuestions: 3
            )

            do {
                let action = try await client.complete(
                    context: context,
                    config: configSnapshot,
                    apiKey: apiKeySnapshot.isEmpty ? nil : apiKeySnapshot
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    if self.activeLLMRequestID == request.requestID {
                        self.activeLLMTask = nil
                        self.activeLLMRequestID = nil
                    }
                    self.send(.llmSucceeded(requestID: request.requestID, action: action))
                }
            } catch is CancellationError {
                return
            } catch let llmError as LLMError {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    if self.activeLLMRequestID == request.requestID {
                        self.activeLLMTask = nil
                        self.activeLLMRequestID = nil
                    }
                    self.send(.llmFailed(requestID: request.requestID, error: llmError))
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    if self.activeLLMRequestID == request.requestID {
                        self.activeLLMTask = nil
                        self.activeLLMRequestID = nil
                    }
                    self.send(.llmFailed(
                        requestID: request.requestID,
                        error: .networkError(error.localizedDescription)
                    ))
                }
            }
        }
    }

    private func saveDraft(_ draft: MemoryDraft) {
        guard let rootURL = settingsStore.rootDirectoryURL else {
            send(.saveFailed(message: settingsStore.t(.errorMissingRootDirectory)))
            return
        }

        let taxonomySnapshot = settingsStore.taxonomy
        let languageSnapshot = settingsStore.resolvedLanguage
        let retentionDays = settingsStore.config.clampedTemporaryRetentionDays

        Task { [weak self] in
            let saveOutcome: Result<SaveAndReindexResult, Error> = await Task.detached(priority: .userInitiated) {
                let store = MemoryStore(rootDirectory: rootURL)
                return Result {
                    try store.saveAndRebuildIndex(
                        draft: draft,
                        taxonomy: taxonomySnapshot,
                        language: languageSnapshot,
                        retentionDays: retentionDays
                    )
                }
            }.value

            guard let self else { return }
            switch saveOutcome {
            case .success(let outcome):
                self.send(.saveSucceeded(relativePath: outcome.saved.relativePath))
                if let indexError = outcome.indexError {
                    self.showToast(
                        self.settingsStore.tf(.settingsIndexRebuildFailed, indexError.localizedDescription),
                        isError: true,
                        savedRelativePath: outcome.saved.relativePath
                    )
                }
            case .failure(let error):
                self.send(.saveFailed(message: error.localizedDescription))
            }
        }
    }

    private func deleteUnreferencedAttachments(_ attachments: [AttachmentRef], in rootURL: URL?) {
        guard !attachments.isEmpty, let rootURL else { return }
        Task.detached(priority: .userInitiated) {
            let store = MemoryStore(rootDirectory: rootURL)
            _ = try? store.deleteUnreferencedAttachments(attachments)
        }
    }

    private func finishAttachmentTask() {
        pendingAttachmentTaskCount = max(0, pendingAttachmentTaskCount - 1)
        guard pendingAttachmentTaskCount == 0, let deferred = deferredSubmitEvent else {
            return
        }
        deferredSubmitEvent = nil
        send(deferred)
    }

    private func handleRootDirectoryChanged() {
        let newRootURL = settingsStore.rootDirectoryURL
        if state.currentAttachments.isEmpty {
            attachmentLibraryURL = newRootURL
            return
        }
        guard let targetRoot = newRootURL else { return }
        startAttachmentMigrationIfNeeded(to: targetRoot)
    }

    @discardableResult
    private func startAttachmentMigrationIfNeeded(to targetRoot: URL) -> Bool {
        if case .saving = state {
            return false
        }
        guard !isMigratingAttachments else {
            return false
        }
        let attachments = state.currentAttachments
        guard !attachments.isEmpty else {
            attachmentLibraryURL = targetRoot
            return false
        }
        guard let sourceRoot = attachmentLibraryURL,
              sourceRoot.standardizedFileURL != targetRoot.standardizedFileURL else {
            return false
        }
        guard MemoryStore(rootDirectory: targetRoot).libraryExists else {
            return false
        }
        startAttachmentMigration(from: sourceRoot, to: targetRoot, attachments: attachments)
        return true
    }

    private func startAttachmentMigration(
        from sourceRoot: URL,
        to targetRoot: URL,
        attachments: [AttachmentRef]
    ) {
        let session = draftSessionGeneration
        isMigratingAttachments = true
        pendingAttachmentTaskCount += 1

        Task { [weak self] in
            let results: [(oldRef: AttachmentRef, outcome: Result<AttachmentRef, Error>)] = await Task.detached(
                priority: .userInitiated
            ) { () -> [(oldRef: AttachmentRef, outcome: Result<AttachmentRef, Error>)] in
                let canonicalOld = sourceRoot.standardizedFileURL.path
                let targetStore = MemoryStore(rootDirectory: targetRoot)
                return attachments.map { ref -> (oldRef: AttachmentRef, outcome: Result<AttachmentRef, Error>) in
                    let rel = ref.relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !rel.isEmpty,
                          rel.hasPrefix("assets/"),
                          !rel.contains(".."),
                          !rel.hasPrefix("/") else {
                        let error = NSError(
                            domain: NSCocoaErrorDomain,
                            code: CocoaError.fileReadInvalidFileName.rawValue,
                            userInfo: [NSLocalizedDescriptionKey: ref.originalFilename]
                        )
                        return (oldRef: ref, outcome: .failure(error))
                    }
                    let srcURL = sourceRoot
                        .appendingPathComponent(rel, isDirectory: false)
                        .standardizedFileURL
                    guard srcURL.path.hasPrefix(canonicalOld + "/assets/") else {
                        let error = NSError(
                            domain: NSCocoaErrorDomain,
                            code: CocoaError.fileReadInvalidFileName.rawValue,
                            userInfo: [NSLocalizedDescriptionKey: ref.originalFilename]
                        )
                        return (oldRef: ref, outcome: .failure(error))
                    }
                    let outcome: Result<AttachmentRef, Error> = Result {
                        let imported = try targetStore.importAttachment(from: srcURL)
                        return AttachmentRef(
                            relativePath: imported.relativePath,
                            originalFilename: ref.originalFilename
                        )
                    }
                    return (oldRef: ref, outcome: outcome)
                }
            }.value

            guard let self else {
                let copiedNewRefs = results.compactMap { try? $0.outcome.get() }
                if !copiedNewRefs.isEmpty {
                    Task.detached(priority: .utility) {
                        let targetStore = MemoryStore(rootDirectory: targetRoot)
                        _ = try? targetStore.deleteUnreferencedAttachments(copiedNewRefs)
                    }
                }
                return
            }

            defer {
                self.finishAttachmentTask()
            }

            self.isMigratingAttachments = false

            let isSavingState: Bool
            if case .saving = self.state {
                isSavingState = true
            } else {
                isSavingState = false
            }

            guard self.draftSessionGeneration == session, !isSavingState else {
                let copiedNewRefs = results.compactMap { try? $0.outcome.get() }
                if !copiedNewRefs.isEmpty {
                    self.deleteUnreferencedAttachments(copiedNewRefs, in: targetRoot)
                }
                return
            }

            let currentList = self.state.currentAttachments
            let currentSet = Set(currentList)
            var migratedByOldRef: [AttachmentRef: AttachmentRef] = [:]
            var failedOldRefs: Set<AttachmentRef> = []
            var firstActiveFailureError: Error? = nil

            for item in results {
                switch item.outcome {
                case .success(let newRef):
                    migratedByOldRef[item.oldRef] = newRef
                case .failure(let error):
                    failedOldRefs.insert(item.oldRef)
                    if currentSet.contains(item.oldRef), firstActiveFailureError == nil {
                        firstActiveFailureError = error
                    }
                }
            }

            var updatedList: [AttachmentRef] = []
            updatedList.reserveCapacity(currentList.count)
            for ref in currentList {
                if let migratedRef = migratedByOldRef[ref] {
                    updatedList.append(migratedRef)
                } else if failedOldRefs.contains(ref) {
                    continue
                } else {
                    updatedList.append(ref)
                }
            }

            let removedDuringMigrationNewRefs: [AttachmentRef] = results.compactMap { item in
                guard case .success(let newRef) = item.outcome,
                      !currentSet.contains(item.oldRef) else {
                    return nil
                }
                return newRef
            }
            if !removedDuringMigrationNewRefs.isEmpty {
                self.deleteUnreferencedAttachments(removedDuringMigrationNewRefs, in: targetRoot)
            }

            self.attachmentLibraryURL = targetRoot
            self.send(.setAttachments(updatedList))

            let succeededOldRefs: [AttachmentRef] = results.compactMap { item in
                if case .success = item.outcome {
                    return item.oldRef
                }
                return nil
            }
            if !succeededOldRefs.isEmpty {
                self.deleteUnreferencedAttachments(succeededOldRefs, in: sourceRoot)
            }

            if let firstActiveFailureError {
                self.deferredSubmitEvent = nil
                self.showToast(
                    self.settingsStore.tf(.errorAttachmentImportFailed, firstActiveFailureError.localizedDescription),
                    isError: true
                )
            }

            if let currentRoot = self.settingsStore.rootDirectoryURL,
               currentRoot.standardizedFileURL != targetRoot.standardizedFileURL {
                self.startAttachmentMigrationIfNeeded(to: currentRoot)
            }
        }
    }

    private func scheduleDebouncedPersist() {
        hasPendingPersistence = true
        persistTimer?.invalidate()
        persistTimer = Timer.scheduledTimer(withTimeInterval: Self.persistDebounceSeconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.persistTimer = nil
                guard self.hasPendingPersistence else { return }
                self.hasPendingPersistence = false
                self.persistState()
            }
        }
    }

    private func cancelScheduledPersist() {
        persistTimer?.invalidate()
        persistTimer = nil
        hasPendingPersistence = false
    }

    private func persistState() {
        if case .composing(let ctx) = state,
           ctx.rawInput.isEmpty,
           ctx.attachments.isEmpty
        {
            if FileManager.default.fileExists(atPath: persistenceURL.path) {
                try? FileManager.default.removeItem(at: persistenceURL)
            }
            return
        }

        let dir = persistenceURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: persistenceURL, options: .atomic)
        }
    }

    private static func preserveCorruptPersistenceFile(at url: URL, fileManager: FileManager) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let dir = url.deletingLastPathComponent()
        let baseName = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension

        func makeCandidate(suffix: Int?) -> URL {
            let tag = suffix.map { "\(stamp)-\($0)" } ?? stamp
            let filename = ext.isEmpty ? "\(baseName).corrupt-\(tag)" : "\(baseName).corrupt-\(tag).\(ext)"
            return dir.appendingPathComponent(filename, isDirectory: false)
        }

        var candidate = makeCandidate(suffix: nil)
        var suffix = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = makeCandidate(suffix: suffix)
            suffix += 1
        }
        try? fileManager.moveItem(at: url, to: candidate)
        NSLog(
            "[KnotFlow] Failed to decode %@; preserved corrupt file as %@",
            url.lastPathComponent,
            candidate.lastPathComponent
        )
    }
}
