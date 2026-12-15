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

    let settingsStore: KnotSettingsStore

    var onOpenSettings: (() -> Void)?
    var onSyncTextToAppState: ((String) -> Void)?

    private let llmClient: OpenAICompatibleClient
    private let persistenceURL: URL
    private var activeLLMTask: Task<Void, Never>?
    private var activeLLMRequestID: Int?
    private var toastTimer: Timer?

    init(
        settingsStore: KnotSettingsStore = .shared,
        llmClient: OpenAICompatibleClient = OpenAICompatibleClient(),
        persistenceURL: URL? = nil
    ) {
        self.settingsStore = settingsStore
        self.llmClient = llmClient

        let defaultDir = URL(
            fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Knot",
            isDirectory: true
        )
        try? FileManager.default.createDirectory(at: defaultDir, withIntermediateDirectories: true)
        self.persistenceURL = persistenceURL ?? defaultDir.appendingPathComponent("pending-knot.json", isDirectory: false)

        if let data = try? Data(contentsOf: self.persistenceURL),
           let decoded = try? JSONDecoder().decode(KnotFlowState.self, from: data)
        {
            self.state = decoded.recoveredAfterRelaunch()
        } else {
            self.state = .initial
        }
    }

    // MARK: - Event Dispatch

    func send(_ event: KnotFlowEvent) {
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

        for effect in effects {
            execute(effect)
        }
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

    /// Updates composing text from speech dictation without triggering loops.
    func syncDictatedText(_ text: String) {
        guard case .composing(let ctx) = state, ctx.rawInput != text else { return }
        send(.updateInput(text))
    }

    /// Copies dropped files into `<root>/assets/YYYY-MM/` and attaches them to the composing draft.
    func importAttachments(from urls: [URL]) {
        guard let rootURL = settingsStore.rootDirectoryURL else {
            showToast(
                settingsStore.t(.errorMissingRootDirectory),
                isError: true,
                showSettingsAction: true
            )
            return
        }

        let store = MemoryStore(rootDirectory: rootURL)
        for url in urls {
            do {
                let ref = try store.importAttachment(from: url)
                send(.addAttachment(ref))
            } catch {
                showToast(
                    settingsStore.tf(.errorAttachmentImportFailed, error.localizedDescription),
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
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(rootURL)
    }

    func rebuildIndex() -> Result<Int, Error> {
        guard let rootURL = settingsStore.rootDirectoryURL else {
            let error = NSError(
                domain: "KnotFlowController",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: settingsStore.t(.errorMissingRootDirectory)]
            )
            return .failure(error)
        }
        do {
            settingsStore.reloadTaxonomy()
            let store = MemoryStore(rootDirectory: rootURL)
            let entries = try store.loadAllMemories()
            let builder = IndexBuilder(rootDirectory: rootURL)
            try builder.rebuildAll(
                store: store,
                taxonomy: settingsStore.taxonomy,
                language: settingsStore.resolvedLanguage
            )
            return .success(entries.count)
        } catch {
            return .failure(error)
        }
    }

    func rebuildIndexWithToast() {
        switch rebuildIndex() {
        case .success(let count):
            showToast(settingsStore.tf(.settingsIndexRebuilt, count), isError: false)
        case .failure(let error):
            showToast(
                settingsStore.tf(.settingsIndexRebuildFailed, error.localizedDescription),
                isError: true,
                showSettingsAction: settingsStore.rootDirectoryURL == nil
            )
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
        } else if reason == "network_error" {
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

    private func showToast(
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
        if !settingsStore.config.isRootDirectoryConfigured {
            showToast(
                settingsStore.t(.errorMissingRootDirectory),
                isError: true,
                showSettingsAction: true
            )
            return false
        }
        return true
    }

    private func makePolicy() -> KnotFlowPolicy {
        KnotFlowPolicy(
            maxGrillRounds: settingsStore.config.clampedMaxGrillRounds,
            maxQuestionsPerRound: 3,
            taxonomy: settingsStore.taxonomy,
            modelName: settingsStore.config.modelName.trimmingCharacters(in: .whitespacesAndNewlines),
            defaultUntitledTitle: settingsStore.t(.untitledNote),
            language: settingsStore.resolvedLanguage
        )
    }

    // MARK: - Effect Execution

    private func execute(_ effect: KnotEffect) {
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
            settingsStore.createCategoryIfNeeded(name: name)

        case .deleteAttachments(let attachments):
            deleteUnreferencedAttachments(attachments)

        case .persist:
            persistState()

        case .notifySaved(let relativePath):
            onSyncTextToAppState?("")
            showToast(
                settingsStore.tf(.savedToast, relativePath),
                isError: false,
                savedRelativePath: relativePath
            )
        }
    }

    private func startLLMRequest(_ request: KnotLLMRequest) {
        activeLLMTask?.cancel()
        activeLLMRequestID = request.requestID

        let configSnapshot = settingsStore.config
        let apiKeySnapshot = settingsStore.apiKey
        let taxonomySnapshot = settingsStore.taxonomy
        let rootURL = settingsStore.rootDirectoryURL
        let client = llmClient

        // Intentionally detached from any view lifecycle so closing the panel lets the request finish.
        activeLLMTask = Task { [weak self] in
            let frequentTags: [String]
            if let rootURL {
                let store = MemoryStore(rootDirectory: rootURL)
                frequentTags = (try? store.topTags(limit: 30)) ?? []
            } else {
                frequentTags = []
            }

            let context = PromptContext(
                rawInput: request.rawInput,
                qaHistory: request.qaHistory,
                taxonomy: taxonomySnapshot,
                frequentTags: frequentTags,
                currentDate: Date(),
                timeZone: .current,
                forceDraft: request.forceDraft,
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

        Task { [weak self] in
            do {
                let store = MemoryStore(rootDirectory: rootURL)
                let saved = try store.save(
                    draft: draft,
                    taxonomy: taxonomySnapshot,
                    language: languageSnapshot
                )
                // The note is on disk at this point: an index failure must not be
                // reported as a failed save, or the user saves again and gets a "-2" duplicate.
                var indexError: Error?
                do {
                    try IndexBuilder(rootDirectory: rootURL).rebuildAll(
                        store: store,
                        taxonomy: taxonomySnapshot,
                        language: languageSnapshot
                    )
                } catch {
                    indexError = error
                }
                await MainActor.run {
                    guard let self else { return }
                    self.send(.saveSucceeded(relativePath: saved.relativePath))
                    if let indexError {
                        self.showToast(
                            self.settingsStore.tf(.settingsIndexRebuildFailed, indexError.localizedDescription),
                            isError: true,
                            savedRelativePath: saved.relativePath
                        )
                    }
                }
            } catch {
                await MainActor.run {
                    self?.send(.saveFailed(message: error.localizedDescription))
                }
            }
        }
    }

    private func deleteUnreferencedAttachments(_ attachments: [AttachmentRef]) {
        guard !attachments.isEmpty, let rootURL = settingsStore.rootDirectoryURL else { return }
        Task {
            let store = MemoryStore(rootDirectory: rootURL)
            _ = try? store.deleteUnreferencedAttachments(attachments)
        }
    }

    private func persistState() {
        if case .composing(let ctx) = state,
           ctx.rawInput.isEmpty,
           ctx.attachments.isEmpty
        {
            try? FileManager.default.removeItem(at: persistenceURL)
            return
        }

        let dir = persistenceURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: persistenceURL, options: .atomic)
        }
    }
}
