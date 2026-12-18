import AppKit
import Combine
import Foundation
import KnotCore

/// Schedules and executes automatic archiving of expired temporary (`low`) memories,
/// manages the batch confirmation and post-archive undo banners, and exposes debug hooks.
@MainActor
final class KnotCleanupController: ObservableObject {
    private static let initialDelaySeconds: TimeInterval = 30
    private static let debugInitialDelaySeconds: TimeInterval = 2
    private static let repeatIntervalSeconds: TimeInterval = 24 * 60 * 60

    @Published private(set) var pendingConfirmation: [StoredMemoryEntry] = []
    @Published private(set) var lastRun: ArchiveRunResult? = nil
    @Published private(set) var showUndoNotice: Bool = false
    @Published private(set) var isRunning: Bool = false

    let settingsStore: KnotSettingsStore
    private let findController: KnotFindController

    /// Routed by `AppState` to display toasts via the active panel mode's existing toast bar.
    var onShowToast: ((String, Bool) -> Void)?
    /// Invoked when a cleanup banner appears while `KNOT_DEBUG_SNAPSHOT_DIR` is active.
    var onDebugBannerShown: (() -> Void)?

    private var initialTimer: Timer?
    private var dailyTimer: Timer?

    init(
        settingsStore: KnotSettingsStore = .shared,
        findController: KnotFindController
    ) {
        self.settingsStore = settingsStore
        self.findController = findController
    }

    private var isDebugCleanupNow: Bool {
        ProcessInfo.processInfo.environment["KNOT_DEBUG_CLEANUP_NOW"] == "1"
    }

    private var isDebugCleanupUndo: Bool {
        ProcessInfo.processInfo.environment["KNOT_DEBUG_CLEANUP_UNDO"] == "1"
    }

    // MARK: - Scheduling

    func start() {
        initialTimer?.invalidate()
        dailyTimer?.invalidate()

        let delay = isDebugCleanupNow ? Self.debugInitialDelaySeconds : Self.initialDelaySeconds
        initialTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.initialTimer = nil
                self.runIfNeeded()
            }
        }

        dailyTimer = Timer.scheduledTimer(withTimeInterval: Self.repeatIntervalSeconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.runIfNeeded()
            }
        }
    }

    func runIfNeeded() {
        guard settingsStore.config.autoArchiveTemporary,
              let rootURL = settingsStore.rootDirectoryURL,
              !isRunning else {
            return
        }

        isRunning = true
        let today = MemoryTasks.formatDate(Date())
        let excludedPaths: Set<String> = findController.busyRelativePath.map { [$0] } ?? []
        let taxonomySnapshot = settingsStore.taxonomy
        let languageSnapshot = settingsStore.resolvedLanguage
        let debugNow = isDebugCleanupNow

        Task { [weak self] in
            let planOutcome: Result<TemporaryMemoryCleanup.CleanupPlan, Error> = await Task.detached(priority: .utility) {
                let store = MemoryStore(rootDirectory: rootURL)
                return Result {
                    let entries = try store.loadAllMemories()
                    return TemporaryMemoryCleanup.plan(
                        entries: entries,
                        today: today,
                        excludedPaths: excludedPaths
                    )
                }
            }.value

            guard let self else { return }

            switch planOutcome {
            case .failure(let error):
                self.isRunning = false
                NSLog("[KnotCleanup] Failed to scan memories for temporary cleanup: %@", error.localizedDescription)
                self.presentToast(
                    self.settingsStore.tf(.cleanupFailedToast, error.localizedDescription),
                    isError: true
                )

            case .success(let plan):
                if debugNow {
                    for entry in plan.due {
                        self.writeDebugLine("[KNOT-CLEANUP-DEBUG] due=\(entry.relativePath)")
                    }
                    for item in plan.protected {
                        self.writeDebugLine(
                            "[KNOT-CLEANUP-DEBUG] protected=\(item.entry.relativePath) reason=\(item.reason.rawValue)"
                        )
                    }
                }

                guard !plan.due.isEmpty else {
                    self.isRunning = false
                    return
                }

                if plan.requiresConfirmation {
                    self.isRunning = false
                    self.pendingConfirmation = plan.due
                    NSLog(
                        "[KnotCleanup] %@",
                        "\(plan.due.count) expired temporary memories require confirmation before archiving"
                    )
                    if debugNow {
                        self.writeDebugLine("[KNOT-CLEANUP-DEBUG] needsConfirmation=\(plan.due.count)")
                    }
                    self.scheduleDebugBannerSnapshotIfNeeded()
                    return
                }

                self.performArchive(
                    entries: plan.due,
                    rootURL: rootURL,
                    taxonomy: taxonomySnapshot,
                    language: languageSnapshot,
                    debugNow: debugNow
                )
            }
        }
    }

    // MARK: - User Actions

    func confirmPendingArchive() {
        guard !isRunning, !pendingConfirmation.isEmpty else { return }
        guard let rootURL = settingsStore.rootDirectoryURL else {
            presentToast(settingsStore.t(.errorMissingRootDirectory), isError: true)
            return
        }

        let entries = pendingConfirmation
        pendingConfirmation = []
        isRunning = true

        performArchive(
            entries: entries,
            rootURL: rootURL,
            taxonomy: settingsStore.taxonomy,
            language: settingsStore.resolvedLanguage,
            debugNow: isDebugCleanupNow
        )
    }

    func postponePendingArchive() {
        pendingConfirmation = []
    }

    func undoLastRun() {
        guard !isRunning, let run = lastRun else { return }
        guard let rootURL = settingsStore.rootDirectoryURL else {
            presentToast(settingsStore.t(.errorMissingRootDirectory), isError: true)
            return
        }

        let taxonomySnapshot = settingsStore.taxonomy
        let languageSnapshot = settingsStore.resolvedLanguage
        let retentionDays = settingsStore.config.clampedTemporaryRetentionDays
        let shouldLogDebugRestore = isDebugCleanupNow || isDebugCleanupUndo
        isRunning = true

        Task { [weak self] in
            let outcome: Result<RestoreResult, Error> = await Task.detached(priority: .userInitiated) {
                let store = MemoryStore(rootDirectory: rootURL)
                return Result {
                    try store.restoreArchivedRun(
                        run,
                        taxonomy: taxonomySnapshot,
                        language: languageSnapshot,
                        retentionDays: retentionDays
                    )
                }
            }.value

            guard let self else { return }
            self.isRunning = false

            switch outcome {
            case .success(let restoreResult):
                NSLog(
                    "[KnotCleanup] %@",
                    "Restored \(restoreResult.items.count) archived memories (\(restoreResult.failures.count) failures)"
                )
                if shouldLogDebugRestore {
                    self.writeDebugLine("[KNOT-CLEANUP-DEBUG] restored=\(restoreResult.items.count)")
                }
                self.lastRun = nil
                self.showUndoNotice = false
                self.findController.reloadSnapshot()

                if let indexError = restoreResult.indexError {
                    NSLog("[KnotCleanup] Index rebuild failed after restore: %@", indexError.localizedDescription)
                    self.presentToast(
                        self.settingsStore.tf(.settingsIndexRebuildFailed, indexError.localizedDescription),
                        isError: true
                    )
                } else if restoreResult.items.isEmpty, let firstFailure = restoreResult.failures.first {
                    NSLog("[KnotCleanup] Restore failed for %@: %@", firstFailure.path, firstFailure.reason)
                    self.presentToast(
                        self.settingsStore.tf(.cleanupRestoreFailedToast, firstFailure.reason),
                        isError: true
                    )
                } else {
                    self.presentToast(
                        self.settingsStore.tf(.cleanupRestoredToast, restoreResult.items.count),
                        isError: false
                    )
                }

            case .failure(let error):
                NSLog("[KnotCleanup] Restore failed: %@", error.localizedDescription)
                self.presentToast(
                    self.settingsStore.tf(.cleanupRestoreFailedToast, error.localizedDescription),
                    isError: true
                )
            }
        }
    }

    func presentManualArchive(_ run: ArchiveRunResult) {
        guard !run.items.isEmpty else { return }
        lastRun = run
        showUndoNotice = true
    }

    func dismissUndoNotice() {
        showUndoNotice = false
    }

    // MARK: - Debug Gallery Support

    func applyDebugGalleryState(
        pendingConfirmation: [StoredMemoryEntry] = [],
        lastRun: ArchiveRunResult? = nil,
        showUndoNotice: Bool = false
    ) {
        initialTimer?.invalidate()
        initialTimer = nil
        dailyTimer?.invalidate()
        dailyTimer = nil
        self.isRunning = false
        self.pendingConfirmation = pendingConfirmation
        self.lastRun = lastRun
        self.showUndoNotice = showUndoNotice
    }

    // MARK: - Private Helpers

    private func performArchive(
        entries: [StoredMemoryEntry],
        rootURL: URL,
        taxonomy: Taxonomy,
        language: ResolvedLanguage,
        debugNow: Bool
    ) {
        let paths = entries.map(\.relativePath)

        Task { [weak self] in
            let outcome: Result<ArchiveRunResult, Error> = await Task.detached(priority: .utility) {
                let store = MemoryStore(rootDirectory: rootURL)
                return Result {
                    try store.archiveMemoriesAndRebuildIndex(
                        relativePaths: paths,
                        taxonomy: taxonomy,
                        language: language
                    )
                }
            }.value

            guard let self else { return }
            self.isRunning = false

            switch outcome {
            case .success(let result):
                NSLog(
                    "[KnotCleanup] %@",
                    "Archived \(result.items.count) temporary memories (\(result.failures.count) failures)"
                )
                if debugNow {
                    self.writeDebugLine(
                        "[KNOT-CLEANUP-DEBUG] archived=\(result.items.count) failures=\(result.failures.count)"
                    )
                }

                if !result.items.isEmpty {
                    self.lastRun = result
                    self.showUndoNotice = true
                    self.findController.reloadSnapshot()
                    self.scheduleDebugBannerSnapshotIfNeeded()

                    if debugNow && self.isDebugCleanupUndo {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                            MainActor.assumeIsolated {
                                self?.undoLastRun()
                            }
                        }
                    }
                }

                if let indexError = result.indexError {
                    NSLog("[KnotCleanup] Index rebuild failed after archive: %@", indexError.localizedDescription)
                    self.presentToast(
                        self.settingsStore.tf(.settingsIndexRebuildFailed, indexError.localizedDescription),
                        isError: true
                    )
                } else if !result.failures.isEmpty {
                    let firstReason = result.failures.first?.reason ?? ""
                    NSLog(
                        "[KnotCleanup] %@",
                        "\(result.failures.count) temporary memories failed to archive (first: \(firstReason))"
                    )
                    self.presentToast(
                        self.settingsStore.tf(.cleanupArchivePartialFailedToast, result.failures.count),
                        isError: true
                    )
                }

            case .failure(let error):
                NSLog("[KnotCleanup] Archive failed: %@", error.localizedDescription)
                self.presentToast(
                    self.settingsStore.tf(.cleanupFailedToast, error.localizedDescription),
                    isError: true
                )
            }
        }
    }

    private func presentToast(_ message: String, isError: Bool) {
        if let onShowToast {
            onShowToast(message, isError)
        } else {
            findController.showToast(message, isError: isError)
        }
    }

    private func scheduleDebugBannerSnapshotIfNeeded() {
        guard KnotDebugSnapshot.directory != nil else { return }
        onDebugBannerShown?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            MainActor.assumeIsolated {
                KnotDebugSnapshot.captureVisibleWindows(label: "cleanup-banner")
            }
        }
    }

    private func writeDebugLine(_ line: String) {
        try? FileHandle.standardError.write(contentsOf: Data((line + "\n").utf8))
    }
}
