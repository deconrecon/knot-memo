// Flytrap/AppState.swift
import SwiftUI
import Combine

enum CaptureMode: Equatable {
    case vault
    case agent
}

@MainActor
final class AppState: ObservableObject {
    @Published var currentSession = CaptureSession()
    @Published var captureMode: CaptureMode = .vault {
        didSet {
            if captureMode != .agent {
                pauseIdle()
            }
        }
    }
    @Published var activeAgentDispatches = 0
    @Published var isDictating = false
    @Published var isFinalizingDictation = false
    @Published var audioLevel: Float = 0
    /// Text that existed before the current dictation session started (or after a mid-dictation manual edit)
    private var textBeforeDictation: String?
    /// Last full text written into the session by `updateTranscription(_:)`, used to detect manual edits
    private var lastDictationWrittenFullText: String?
    /// Last raw transcript string received from speech recognition
    private var lastDictationRawTranscript: String = ""
    /// Prefix of raw transcript already baked into `textBeforeDictation` when the user edited manually
    private var committedDictationTranscriptPrefix: String = ""
    /// If the user submits while dictation is still finalizing, defer until final transcript arrives.
    private var pendingSubmitAfterDictation: CaptureMode?
    private var pendingDictationFlushTimer: Timer?
    // KNOT-HOOK: Knot flow controller, find controller, cleanup controller, pin state, and deferred secondary-submit flag
    static let panelPinnedDefaultsKey = "KnotPanelPinned"
    let knotController = KnotFlowController(settingsStore: .shared)
    let knotFindController: KnotFindController
    let knotCleanupController: KnotCleanupController
    @Published var isPanelPinned: Bool {
        didSet {
            if oldValue != isPanelPinned {
                UserDefaults.standard.set(isPanelPinned, forKey: Self.panelPinnedDefaultsKey)
            }
        }
    }
    private var pendingKnotSecondarySubmit = false
    @Published var isDragOver = false
    @Published var toastMessage: String?
    @Published var toastIsError = false
    @Published var openCount = 0
    @Published var isIdle = false
    @Published var isCleaning = false
    @Published var isAutoClosing = false
    @Published var isDiscardHolding = false

    /// Called when the panel should close (after save, discard, etc.)
    var onDismiss: (() -> Void)?
    /// Called to stop any active dictation
    var onStopDictation: (() -> Void)?
    @Published var settingsRequested = false

    private var idleTimer: Timer?
    private var autoCloseTimer: Timer?
    private let idleDelay: TimeInterval = 1.5
    private let hintDuration: TimeInterval = 2.5
    private var autoCloseDelay: TimeInterval { AppSettings.autoCloseSeconds }

    private var toastTimer: Timer?

    private let appSupportDir: String = {
        // KNOT-HOOK: store app support data under Knot (isolated under KNOT_DEBUG_ROOT when set)
        let dir = KnotSettingsStore.appSupportDirectoryURL.path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }()

    private var persistencePath: String { appSupportDir + "/pending-session.json" }
    private var failedQueuePath: String { appSupportDir + "/failed-agent-drafts.json" }
    private var inflightRunsPath: String { appSupportDir + "/inflight-agent-runs.json" }

    init() {
        let findController = KnotFindController(settingsStore: .shared)
        self.knotFindController = findController
        let cleanup = KnotCleanupController(
            settingsStore: .shared,
            findController: findController
        )
        self.knotCleanupController = cleanup
        self.isPanelPinned = UserDefaults.standard.bool(forKey: Self.panelPinnedDefaultsKey) // KNOT-HOOK
        loadPersistedSession()
        recoverInterruptedAgentRuns()
        restoreNextFailedDraftIfEmpty()
        // KNOT-HOOK: keep session text in sync when Knot resets or discards, and refresh Find snapshot on save
        knotController.onSyncTextToAppState = { [weak self] text in
            self?.syncTextFromKnot(text)
        }
        knotController.onMemorySaved = { [weak self] _ in
            self?.knotFindController.reloadSnapshot()
        }
        knotFindController.onCreateNoteFromQuery = { [weak self] query in
            self?.appendFindQueryToDraft(query)
        }
        knotFindController.onDidArchive = { [weak cleanup] run, rootURL in
            cleanup?.presentManualArchive(run, rootURL: rootURL)
        }
        knotCleanupController.onShowToast = { [weak self] message, isError in
            guard let self else { return }
            if self.knotFindController.isActive {
                self.knotFindController.showToast(message, isError: isError)
            } else {
                self.knotController.showToast(message, isError: isError)
            }
        }
    }

    var hasContent: Bool { !currentSession.isEmpty }

    private var isLegacyAgentModeActive: Bool {
        captureMode == .agent && KnotSettingsStore.shared.config.enableLegacyAgentMode
    }

    // KNOT-HOOK: current Capture or Find step that can accept dropped or pasted attachments
    var attachmentTarget: (any KnotAttachmentTarget)? {
        guard !isLegacyAgentModeActive else { return nil }
        let target: any KnotAttachmentTarget = knotFindController.isActive
            ? knotFindController
            : knotController
        return target.canAcceptAttachments ? target : nil
    }

    /// Call whenever the user does something — resets the idle countdown
    func resetIdle(showHint: Bool = false) {
        if isIdle { isIdle = false }
        if isAutoClosing { isAutoClosing = false }
        idleTimer?.invalidate()
        idleTimer = nil
        autoCloseTimer?.invalidate()
        autoCloseTimer = nil

        // KNOT-HOOK: idle hint and auto-close only apply to legacy Agent mode,
        // never to Knot Capture or Find modes.
        guard isLegacyAgentModeActive else { return }

        // Save hint only after typing, and only if there's content.
        // Timer.scheduledTimer callbacks run on the runloop they're scheduled
        // on (here: main), so MainActor.assumeIsolated is correct and avoids
        // the @Sendable Task-capture issues that Swift 6 strict mode flags.
        if showHint && hasContent {
            idleTimer = Timer.scheduledTimer(withTimeInterval: idleDelay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self = self, self.isLegacyAgentModeActive else { return }
                    self.isIdle = true
                    self.idleTimer = Timer.scheduledTimer(withTimeInterval: self.hintDuration, repeats: false) { [weak self] _ in
                        MainActor.assumeIsolated {
                            self?.isIdle = false
                        }
                    }
                }
            }
        }

        // Auto-close after configured seconds of inactivity.
        if AppSettings.autoCloseEnabled {
            autoCloseTimer = Timer.scheduledTimer(withTimeInterval: autoCloseDelay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self = self, self.isLegacyAgentModeActive else { return }
                    self.onDismiss?()
                }
            }
        }
    }

    func pauseIdle() {
        idleTimer?.invalidate()
        idleTimer = nil
        autoCloseTimer?.invalidate()
        autoCloseTimer = nil
        if isIdle { isIdle = false }
        if isAutoClosing { isAutoClosing = false }
    }

    func startDictation() {
        let initial = currentTextContent()
        textBeforeDictation = initial
        lastDictationWrittenFullText = initial
        lastDictationRawTranscript = ""
        committedDictationTranscriptPrefix = ""
        isDictating = true
        idleTimer?.invalidate()
        autoCloseTimer?.invalidate()
        if isIdle { isIdle = false }
    }

    func beginStoppingDictation() {
        isFinalizingDictation = true
        pendingDictationFlushTimer?.invalidate()
        pendingDictationFlushTimer = Timer.scheduledTimer(withTimeInterval: 1.8, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self = self, self.isDictating else { return }
                self.stopDictation()
            }
        }
    }

    func stopDictation() {
        isDictating = false
        isFinalizingDictation = false
        lastDictationWrittenFullText = nil
        lastDictationRawTranscript = ""
        committedDictationTranscriptPrefix = ""
        pendingDictationFlushTimer?.invalidate()
        pendingDictationFlushTimer = nil
        if let pendingMode = pendingSubmitAfterDictation {
            pendingSubmitAfterDictation = nil
            // KNOT-HOOK: dispatch deferred Knot primary/secondary submit after dictation finishes
            let isSecondary = pendingKnotSecondarySubmit
            pendingKnotSecondarySubmit = false
            switch pendingMode {
            case .agent:
                performSendToAgent()
            case .vault:
                if isSecondary {
                    knotController.handleSecondarySubmit()
                } else {
                    knotController.handlePrimarySubmit()
                }
            }
            return
        }
        resetIdle(showHint: true)
    }

    func addItem(_ item: CaptureItem) {
        currentSession.addItem(item)
        persistSession()
        resetIdle()
    }

    func removeItem(at item: CaptureItem) {
        currentSession.removeItem(item)
        persistSession()
    }

    /// Called with transcription text during dictation, or with user edits.
    func updateText(_ text: String) {
        var items = currentSession.items.filter {
            if case .text = $0 { return false }
            return true
        }
        if !text.isEmpty {
            items.insert(.text(text), at: 0)
        }
        currentSession = CaptureSession()
        for item in items {
            currentSession.addItem(item)
        }
        persistSession()
        if !isDictating {
            resetIdle(showHint: true)
        }
    }

    /// Called by the transcription service — appends new speech after existing text,
    /// preserving any manual edits the user made while dictation was active.
    func updateTranscription(_ transcribedText: String) {
        guard isDictating || pendingSubmitAfterDictation != nil else { return }
        let currentText = currentTextContent()
        if let lastWritten = lastDictationWrittenFullText, currentText != lastWritten {
            textBeforeDictation = currentText
            committedDictationTranscriptPrefix = lastDictationRawTranscript
        }

        let deltaTranscript: String
        if committedDictationTranscriptPrefix.isEmpty {
            deltaTranscript = transcribedText
        } else if transcribedText.hasPrefix(committedDictationTranscriptPrefix) {
            deltaTranscript = String(transcribedText.dropFirst(committedDictationTranscriptPrefix.count))
        } else {
            deltaTranscript = String(transcribedText.dropFirst(min(committedDictationTranscriptPrefix.count, transcribedText.count)))
        }

        let base = textBeforeDictation ?? ""
        let combined: String
        if base.isEmpty {
            combined = deltaTranscript
        } else if deltaTranscript.isEmpty {
            combined = base
        } else if committedDictationTranscriptPrefix.isEmpty {
            combined = base + "\n" + deltaTranscript
        } else {
            combined = base + deltaTranscript
        }

        lastDictationRawTranscript = transcribedText
        lastDictationWrittenFullText = combined
        updateText(combined)
        // KNOT-HOOK: immediately mirror dictation output into Knot composing state
        knotController.syncDictatedText(combined)
    }

    // KNOT-HOOK: update session text from Knot without re-triggering idle timers
    private func syncTextFromKnot(_ text: String) {
        var items = currentSession.items.filter {
            if case .text = $0 { return false }
            return true
        }
        if !text.isEmpty {
            items.insert(.text(text), at: 0)
        }
        currentSession = CaptureSession()
        for item in items {
            currentSession.addItem(item)
        }
        persistSession()
    }

    // KNOT-HOOK: append Find query onto a new line when composing already has text
    private func appendFindQueryToDraft(_ query: String) {
        let existing: String
        if case .composing(let ctx) = knotController.state {
            existing = ctx.rawInput
        } else {
            existing = currentTextContent()
        }
        let combined: String
        if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            combined = query
        } else if existing.hasSuffix("\n") {
            combined = existing + query
        } else {
            combined = existing + "\n" + query
        }
        syncTextFromKnot(combined)
        if case .composing = knotController.state {
            knotController.send(.updateInput(combined))
        }
    }

    private func currentTextContent() -> String {
        for item in currentSession.items {
            if case .text(let content) = item { return content }
        }
        return ""
    }

    func cleanupWithClaude() {
        let text = currentTextContent()
        guard !text.isEmpty, !isCleaning, AppSettings.hasClaudeApiKey else { return }

        isCleaning = true
        pauseIdle()
        let claude = ClaudeService(apiKey: AppSettings.claudeApiKey)

        Task {
            if let cleaned = await claude.cleanup(text: text) {
                await MainActor.run {
                    updateText(cleaned)
                    isCleaning = false
                    resetIdle(showHint: true)
                }
            } else {
                await MainActor.run {
                    isCleaning = false
                    showToast("Cleanup failed", isError: true)
                    resetIdle()
                }
            }
        }
    }

    func toggleCaptureMode() {
        captureMode = (captureMode == .vault) ? .agent : .vault
        resetIdle(showHint: hasContent)
    }

    // KNOT-HOOK: delegate primary/secondary submits to KnotFlowController while preserving dictation flush
    func submitPrimary() {
        if captureMode == .agent && KnotSettingsStore.shared.config.enableLegacyAgentMode {
            sendToAgent()
            return
        }
        submitKnot(isSecondary: false)
    }

    func submitSecondary() {
        submitKnot(isSecondary: true)
    }

    private func submitKnot(isSecondary: Bool) {
        if isDictating {
            pendingSubmitAfterDictation = .vault
            pendingKnotSecondarySubmit = isSecondary
            isFinalizingDictation = true
            onStopDictation?()
            pendingDictationFlushTimer?.invalidate()
            pendingDictationFlushTimer = Timer.scheduledTimer(withTimeInterval: 1.8, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self = self, self.pendingSubmitAfterDictation == .vault else { return }
                    self.stopDictation()
                }
            }
            return
        }
        if isSecondary {
            knotController.handleSecondarySubmit()
        } else {
            knotController.handlePrimarySubmit()
        }
    }

    func sendToAgent() {
        if isDictating {
            pendingSubmitAfterDictation = .agent
            isFinalizingDictation = true
            onStopDictation?()
            pendingDictationFlushTimer?.invalidate()
            pendingDictationFlushTimer = Timer.scheduledTimer(withTimeInterval: 1.8, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self = self, self.pendingSubmitAfterDictation == .agent else { return }
                    self.stopDictation()
                }
            }
            return
        }
        performSendToAgent()
    }

    private func performSendToAgent() {
        let hasMediaAttachments = currentSession.items.contains { item in
            switch item {
            case .image, .video: return true
            case .text, .link: return false
            }
        }
        if hasMediaAttachments {
            showToast("Images/videos not supported in Agent mode — use Vault", isError: true)
            return
        }

        let text = currentTextContent().trimmingCharacters(in: .whitespacesAndNewlines)
        let links: [URL] = currentSession.items.compactMap { item in
            if case .link(let url) = item { return url }
            return nil
        }

        guard !text.isEmpty || !links.isEmpty else {
            showToast("Nothing to send", isError: true)
            return
        }

        guard AgentDispatchService.resolveBinaryPath() != nil else {
            showToast("agy not found — check Settings", isError: true)
            return
        }

        let snapshotSession = currentSession
        guard let runDir = AgentDispatchService.shared.prepareRunDirectory(draft: snapshotSession) else {
            showToast("Failed to save draft backup", isError: true)
            return
        }

        let runId = runDir.lastPathComponent
        recordInflightRun(id: runId, session: snapshotSession)

        activeAgentDispatches += 1
        AgentDispatchService.shared.dispatch(jot: text, links: links, runDirectory: runDir) { [weak self] result in
            Task { @MainActor in
                guard let self = self else { return }
                self.activeAgentDispatches = max(0, self.activeAgentDispatches - 1)
                self.removeInflightRun(id: runId)
                if !result.success {
                    let retrySession: CaptureSession
                    if result.createdItems.isEmpty {
                        retrySession = snapshotSession
                    } else if !result.failedItems.isEmpty {
                        var partial = CaptureSession()
                        partial.addItem(.text(AgentDispatchService.formatRetryDraft(for: result.failedItems)))
                        retrySession = partial
                    } else {
                        var partial = CaptureSession()
                        let retryText = "Retry failed items:\n" + result.failures.map { "- \($0)" }.joined(separator: "\n")
                        partial.addItem(.text(retryText))
                        retrySession = partial
                    }

                    if self.currentSession.isEmpty {
                        self.currentSession = retrySession
                        self.persistSession()
                    } else {
                        self.enqueueFailedDraft(retrySession)
                    }
                }
            }
        }

        showToast("Sent to Antigravity", isError: false)
        clearSession()
        restoreNextFailedDraftIfEmpty()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.onDismiss?()
        }
    }

    func save() {
        if isDictating {
            pendingSubmitAfterDictation = .vault
            isFinalizingDictation = true
            onStopDictation?()
            pendingDictationFlushTimer?.invalidate()
            pendingDictationFlushTimer = Timer.scheduledTimer(withTimeInterval: 1.8, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self = self, self.pendingSubmitAfterDictation == .vault else { return }
                    self.stopDictation()
                }
            }
            return
        }

        let vaultPath = AppSettings.vaultPath
        let writer = VaultWriter(vaultPath: vaultPath)

        do {
            let _ = try writer.save(session: currentSession, title: nil, folder: nil)
            showToast("Saved to vault", isError: false)
            clearSession()
            restoreNextFailedDraftIfEmpty()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.onDismiss?()
            }
        } catch {
            showToast("Failed to save — check vault path in settings", isError: true)
        }
    }

    func discardSession() {
        pendingSubmitAfterDictation = nil
        pendingKnotSecondarySubmit = false // KNOT-HOOK
        pendingDictationFlushTimer?.invalidate()
        pendingDictationFlushTimer = nil
        isDictating = false
        isFinalizingDictation = false
        onStopDictation?()
        clearSession()
        deletePersistence()
        knotController.handleDiscard() // KNOT-HOOK
        restoreNextFailedDraftIfEmpty()
    }

    private func showToast(_ message: String, isError: Bool) {
        toastMessage = message
        toastIsError = isError
        toastTimer?.invalidate()
        toastTimer = Timer.scheduledTimer(withTimeInterval: isError ? 3 : 1.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.toastMessage = nil
            }
        }
    }

    private func persistSession() {
        guard !currentSession.isEmpty else {
            deletePersistence()
            return
        }
        // KNOT-HOOK: text-only drafts in Knot mode are already persisted by pending-knot.json
        if !KnotSettingsStore.shared.config.enableLegacyAgentMode {
            let hasOnlyText = currentSession.items.allSatisfy { item in
                if case .text = item { return true }
                return false
            }
            if hasOnlyText {
                deletePersistence()
                return
            }
        }
        if let data = try? JSONEncoder().encode(currentSession) {
            try? data.write(to: URL(fileURLWithPath: persistencePath))
        }
    }

    private func loadPersistedSession() {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: persistencePath)),
              let session = try? JSONDecoder().decode(CaptureSession.self, from: data) else {
            return
        }
        currentSession = session
    }

    private func clearSession() {
        currentSession = CaptureSession()
        textBeforeDictation = nil
        lastDictationWrittenFullText = nil
        lastDictationRawTranscript = ""
        committedDictationTranscriptPrefix = ""
        deletePersistence()
    }

    private func deletePersistence() {
        if FileManager.default.fileExists(atPath: persistencePath) {
            try? FileManager.default.removeItem(atPath: persistencePath)
        }
    }

    private func loadInflightRuns() -> [String: CaptureSession] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: inflightRunsPath)),
              let map = try? JSONDecoder().decode([String: CaptureSession].self, from: data) else {
            return [:]
        }
        return map
    }

    private func saveInflightRuns(_ map: [String: CaptureSession]) {
        if map.isEmpty {
            try? FileManager.default.removeItem(atPath: inflightRunsPath)
        } else if let data = try? JSONEncoder().encode(map) {
            try? data.write(to: URL(fileURLWithPath: inflightRunsPath), options: .atomic)
        }
    }

    private func recordInflightRun(id: String, session: CaptureSession) {
        var map = loadInflightRuns()
        map[id] = session
        saveInflightRuns(map)
    }

    private func removeInflightRun(id: String) {
        var map = loadInflightRuns()
        map.removeValue(forKey: id)
        saveInflightRuns(map)
    }

    private func loadFailedQueue() -> [CaptureSession] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: failedQueuePath)),
              let queue = try? JSONDecoder().decode([CaptureSession].self, from: data) else {
            return []
        }
        return queue
    }

    private func saveFailedQueue(_ queue: [CaptureSession]) {
        if queue.isEmpty {
            try? FileManager.default.removeItem(atPath: failedQueuePath)
        } else if let data = try? JSONEncoder().encode(queue) {
            try? data.write(to: URL(fileURLWithPath: failedQueuePath), options: .atomic)
        }
    }

    private func enqueueFailedDraft(_ session: CaptureSession) {
        var queue = loadFailedQueue()
        queue.append(session)
        saveFailedQueue(queue)
    }

    private func recoverInterruptedAgentRuns() {
        let interrupted = loadInflightRuns()
        guard !interrupted.isEmpty else { return }
        var queue = loadFailedQueue()
        let runsRoot = URL(fileURLWithPath: appSupportDir, isDirectory: true)
            .appendingPathComponent("agent-runs", isDirectory: true)
        for key in interrupted.keys.sorted() {
            guard let session = interrupted[key] else { continue }
            let runDir = runsRoot.appendingPathComponent(key, isDirectory: true)
            let metaURL = runDir.appendingPathComponent("meta.json")
            if let data = try? Data(contentsOf: metaURL),
               let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let exitCode = meta["exitCode"] as? Int ?? -1
                let created = meta["created"] as? [String] ?? []
                if exitCode == 0 {
                    continue
                }
                if !created.isEmpty {
                    if let rawFailed = meta["failedItems"],
                       let failedData = try? JSONSerialization.data(withJSONObject: rawFailed),
                       let failedItems = try? JSONDecoder().decode([AgentCaptureItem].self, from: failedData),
                       !failedItems.isEmpty {
                        var partial = CaptureSession()
                        partial.addItem(.text(AgentDispatchService.formatRetryDraft(for: failedItems)))
                        queue.append(partial)
                    }
                    continue
                }
            }
            let progressURL = runDir.appendingPathComponent("progress.json")
            if let pData = try? Data(contentsOf: progressURL),
               let progress = try? JSONSerialization.jsonObject(with: pData) as? [String: Any],
               let created = progress["created"] as? [String],
               !created.isEmpty {
                // At least one item was already committed before interruption; do not blindly replay the whole draft.
                continue
            }
            queue.append(session)
        }
        saveFailedQueue(queue)
        saveInflightRuns([:])
    }

    private func restoreNextFailedDraftIfEmpty() {
        guard currentSession.isEmpty else { return }
        var queue = loadFailedQueue()
        guard !queue.isEmpty else { return }
        let restored = queue.removeFirst()
        saveFailedQueue(queue)
        currentSession = restored
        persistSession()
    }
}
