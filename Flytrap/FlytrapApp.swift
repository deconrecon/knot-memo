import SwiftUI
import KnotCore // KNOT-HOOK
import Combine // KNOT-HOOK

// KNOT-HOOK: plain AppKit entry point instead of a SwiftUI `App` with an empty `Settings` scene.
// On recent macOS that empty scene opens a blank "Settings" window whenever the app becomes a
// regular app (which `showPanel()` does for dictation), covering the capture panel.
@main
enum FlytrapMain {
    @MainActor private static var delegate: AppDelegate?

    static func main() {
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            // KNOT-HOOK: offscreen debug gallery mode renders all theme/appearance/state PNGs and exits immediately
            if let galleryDir = KnotDebugGallery.outputDirectory {
                app.setActivationPolicy(.prohibited)
                KnotDebugGallery.runAndExit(to: galleryDir)
            }
            let delegate = AppDelegate()
            Self.delegate = delegate // NSApplication.delegate is weak
            app.delegate = delegate
            app.run()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    var panel: KeyablePanel!
    private var settingsWindow: NSWindow?
    var settingsWindowState: KnotSettingsWindowState? // KNOT-HOOK
    private var hasAppliedInitialSettingsHeight: Bool = false // KNOT-HOOK
    private var lastSettingsContentHeight: CGFloat = 0 // KNOT-HOOK: latest SwiftUI settings height
    private var takesFocusBack: Bool = false // KNOT-HOOK: the Dock has the focus only until the menu bar can change
    let appState = AppState()
    let panelSize = KnotPanelSize(defaults: .standard) // KNOT-HOOK
    private let knotSettings = KnotSettingsStore.shared // KNOT-HOOK
    private var appearanceObserver: AnyCancellable? // KNOT-HOOK
    private var themeObserver: AnyCancellable? // KNOT-HOOK
    private var stateObserver: AnyCancellable? // KNOT-HOOK
    private var findEditObserver: AnyCancellable? // KNOT-HOOK
    private var lastObservedFlowState: KnotFlowState? // KNOT-HOOK
    private var isPanelShownForStatusIcon: Bool = false // KNOT-HOOK
    private var panelVisibilityGeneration: Int = 0 // KNOT-HOOK
    private var isPanelLiveResizing: Bool = false // KNOT-HOOK
    private var lastContentSize: CGSize = .zero // KNOT-HOOK: latest SwiftUI content size (width & height)
    private let hotkeyManager = HotkeyManager()
    private let transcriptionService = MacOSDictationService()
    private let escapeMonitor = EscapeKeyMonitor()
    private var editKeyMonitor: Any?
    private var outsideClickMonitor: Any? // KNOT-HOOK
    private var localOutsideClickMonitor: Any? // KNOT-HOOK
    private var appActivateObserver: NSObjectProtocol? // KNOT-HOOK
    private var outsideLeftMouseDownLocation: NSPoint? // KNOT-HOOK
    private var outsideLeftMouseDownHadIME: Bool = false // KNOT-HOOK
    private var terminateWaitTimer: Timer? // KNOT-HOOK

    var isPanelVisible: Bool { panel?.isVisible ?? false }
    private var isAnyBackgroundSaveInFlight: Bool {
        if case .saving = appState.knotController.state {
            return true
        }
        return appState.knotFindController.isWritingToDisk
    }
    // KNOT-HOOK: true when the panel's active text view has uncommitted IME marked text
    private var panelHasMarkedText: Bool {
        (panel?.firstResponder as? NSTextView)?.hasMarkedText() ?? false
    }
    // KNOT-HOOK: Escape should only be intercepted when the capture/find panel is visible, key, and not composing IME text
    private var canInterceptPanelEscape: Bool {
        isPanelVisible && (panel?.isKeyWindow ?? false) && !panelHasMarkedText
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppSettings.migrateLegacyDefaultsIfNeeded()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            // KNOT-HOOK: use vector KnotMark menu bar icon with pending confirmation indicator
            button.action = #selector(togglePanel)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        updateStatusItemIcon() // KNOT-HOOK

        // KNOT-HOOK: mount KnotPanelView (440pt Capture / 680pt Find) as panel root with center-X / top-Y pinned size updates
        let hostingController = NSHostingController(
            rootView: KnotPanelView(
                appState: appState,
                controller: appState.knotController,
                findController: appState.knotFindController,
                cleanupController: appState.knotCleanupController,
                settings: knotSettings,
                panelSize: panelSize, // KNOT-HOOK
                onToggleDictation: { [weak self] in
                    self?.toggleDictation()
                },
                onOpenSettings: { [weak self] in
                    self?.openSettings()
                },
                onOpenLibrarySettings: { [weak self] in
                    self?.openSettings(tab: .library)
                },
                onCommitMarkedText: { [weak self] in
                    EditableTextView.commitMarkedText(in: self?.panel)
                },
                onContentSizeChange: { [weak self] size in
                    self?.updatePanelSize(size)
                }
            )
        )
        hostingController.sizingOptions = [] // KNOT-HOOK: we manage width/height updates with midX and maxY pinned

        panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 90),
            // KNOT-HOOK: non-activating panel, like Spotlight-style launchers. On recent macOS a click on
            // a menu bar item no longer lets the app activate, and a regular panel then stays hidden
            // (hidesOnDeactivate) — this one shows and takes typing without activating the app.
            styleMask: [.resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.hidesOnDeactivate = false // KNOT-HOOK
        panel.isOpaque = false
        panel.backgroundColor = .clear // KNOT-HOOK: theme root view paints backdrop, corners, and border
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        // KNOT-HOOK: a pinned panel stays open, so also re-read the library when it becomes key again
        // (e.g. after another app wrote memories through knot-mcp)
        NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPanelVisible, self.appState.knotFindController.isActive else { return }
                self.appState.knotFindController.refreshSnapshotFromDisk()
            }
        }
        // KNOT-HOOK: cancel any in-progress long-press Esc discard when the panel loses key focus
        NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.escapeMonitor.cancelHold()
            }
        }
        // KNOT-HOOK: panel and settings follow the Appearance setting (system / light / dark)
        appearanceObserver = knotSettings.$config
            .map(\.appearance)
            .removeDuplicates()
            .sink { [weak self] appearance in
                switch appearance {
                case .system: NSApp.appearance = nil
                case .light: NSApp.appearance = NSAppearance(named: .aqua)
                case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
                }
                self?.panel.invalidateShadow()
                self?.updateSettingsWindowAppearance() // KNOT-HOOK
            }
        // KNOT-HOOK: keep window frame corner radius and shadow in sync with the active theme
        themeObserver = knotSettings.$config
            .map(\.theme)
            .removeDuplicates()
            .sink { [weak self] theme in
                self?.applyWindowCornerRadius(for: theme)
                self?.updateSettingsWindowAppearance() // KNOT-HOOK
            }
        // KNOT-HOOK: update menu bar icon pending-confirmation dot and refocus composing input when returning to .composing
        // @Published emits before the property changes, so track the previous value and pass the new value explicitly.
        stateObserver = appState.knotController.$state
            .sink { [weak self] newState in
                guard let self else { return }
                let previousState = self.lastObservedFlowState
                self.lastObservedFlowState = newState
                self.updateStatusItemIcon(for: newState)
                if let previousState,
                   Self.isComposingState(newState),
                   !Self.isComposingState(previousState),
                   self.isPanelVisible,
                   self.isPanelShownForStatusIcon,
                   !self.appState.knotFindController.isActive
                {
                    self.focusComposingTextView(moveCursorToEnd: true)
                }
            }
        // KNOT-HOOK: show pending-confirmation dot when background AI supplement completes into Find edit mode while hidden
        findEditObserver = appState.knotFindController.$editState
            .sink { [weak self] newEditState in
                self?.updateStatusItemIcon(findEditState: .some(newEditState))
            }
        panel.minSize = NSSize(width: 440, height: 76) // KNOT-HOOK
        panel.maxSize = NSSize(width: 10_000, height: 10_000) // KNOT-HOOK
        panel.delegate = self // KNOT-HOOK
        panel.contentViewController = hostingController
        panel.setFrameAutosaveName("KnotPanel")

        // Round the entire window frame using current theme's outer corner radius
        applyWindowCornerRadius(for: knotSettings.config.theme) // KNOT-HOOK

        transcriptionService.delegate = self
        // KNOT-HOOK: bind dictation language, settings hooks, and first-launch setup
        transcriptionService.localeIdentifierProvider = { [weak self] in
            self?.knotSettings.effectiveTranscriptionLocaleIdentifier ?? "zh-CN"
        }
        appState.knotController.onOpenSettings = { [weak self] in
            self?.openSettings()
        }
        // KNOT-HOOK: clear panel undo history and refocus composing text view when leaving Find mode
        appState.knotFindController.onDidLeave = { [weak self] moveCursorToEnd in
            self?.clearPanelUndoHistory()
            self?.focusComposingTextView(moveCursorToEnd: moveCursorToEnd)
        }
        // KNOT-HOOK: clear panel undo history on save/cancel/discard so title field-editor actions cannot outlive the editor
        appState.knotFindController.onDidEndEditing = { [weak self] in
            self?.clearPanelUndoHistory()
        }
        knotSettings.onLanguageChanged = { [weak self] _ in
            guard let self else { return }
            self.updateStatusItemIcon()
            self.settingsWindow?.title = self.knotSettings.t(.settingsTitle)
            self.installMainMenu()
        }
        knotSettings.onHotkeySettingsChanged = { [weak self] in
            guard let self else { return }
            self.hotkeyManager.register(
                primaryPreset: self.knotSettings.config.primaryHotkey,
                enableAgentMode: self.knotSettings.config.enableLegacyAgentMode,
                enableDictation: self.knotSettings.config.enableDictation
            )
            if self.knotSettings.config.enableLegacyAgentMode {
                AgentDispatchService.requestNotificationPermissionIfBundled()
            }
            if !self.knotSettings.config.enableLegacyAgentMode && self.appState.captureMode == .agent {
                self.appState.captureMode = .vault
            }
        }
        appState.onDismiss = { [weak self] in
            self?.hidePanel()
        }
        appState.onStopDictation = { [weak self] in
            guard let self = self, self.transcriptionService.isListening else { return }
            self.transcriptionService.stopListening()
        }

        // KNOT-HOOK: install localized App, Edit, and Window menus
        installMainMenu()

        hotkeyManager.onTogglePanel = { [weak self] in
            self?.togglePanelInMode(.vault)
        }
        hotkeyManager.onToggleDictation = { [weak self] in
            self?.toggleDictation()
        }
        hotkeyManager.onToggleAgentPanel = { [weak self] in
            self?.togglePanelInMode(.agent)
        }
        // KNOT-HOOK: register configured primary shortcut and guard Agent shortcut
        hotkeyManager.register(
            primaryPreset: knotSettings.config.primaryHotkey,
            enableAgentMode: knotSettings.config.enableLegacyAgentMode,
            enableDictation: knotSettings.config.enableDictation
        )
        // KNOT-HOOK: notifications are only used by the legacy Agent mode; don't ask for them otherwise
        if knotSettings.config.enableLegacyAgentMode {
            AgentDispatchService.requestNotificationPermissionIfBundled()
        }

        // KNOT-HOOK: open settings on first launch when root directory or API base URL is unset;
        // otherwise show the panel when the user opened the app by hand (not as a login item),
        // so a manual launch gives visible feedback instead of only a menu bar icon.
        let launchedAsLoginItem = NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if knotSettings.needsInitialSetup {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let initialTab: KnotSettingsTab = !self.knotSettings.config.isRootDirectoryConfigured ? .library : .ai
                self.openSettings(tab: initialTab)
            }
        } else if !launchedAsLoginItem {
            DispatchQueue.main.async { [weak self] in
                self?.showPanel()
            }
        }

        // KNOT-HOOK: start scheduled temporary memory cleanup and ensure panel is visible for debug cleanup snapshots
        appState.knotCleanupController.onDebugBannerShown = { [weak self] in
            guard let self else { return }
            if !self.isPanelVisible {
                self.showPanel()
            }
        }
        appState.knotCleanupController.start()

        escapeMonitor.shouldIntercept = { [weak self] in
            MainActor.assumeIsolated {
                self?.canInterceptPanelEscape ?? false
            }
        }
        escapeMonitor.onTap = { [weak self] in
            guard let self else { return }
            // KNOT-HOOK: in Find mode, Esc handles editing/supplement cancel or delete confirmation without hiding the panel
            if self.isPanelVisible, self.appState.knotFindController.isActive {
                if self.appState.knotFindController.isEditing {
                    self.appState.knotFindController.handleEditEscape()
                    return
                }
                if self.appState.knotFindController.isSupplementing {
                    self.appState.knotFindController.handleSupplementEscape()
                    return
                }
                if self.appState.knotFindController.pendingDeletePath != nil {
                    self.appState.knotFindController.cancelPendingDelete()
                    return
                }
                if self.appState.knotFindController.historyState != nil {
                    self.appState.knotFindController.closeHistory()
                    return
                }
            }
            self.hidePanel()
        }
        escapeMonitor.onHold = { [weak self] in
            guard let self = self else { return }
            Task { @MainActor in
                self.appState.isDiscardHolding = false
                // KNOT-HOOK: re-check intercept conditions and only discard draft in Capture mode, not in Find mode
                guard self.canInterceptPanelEscape,
                      !self.appState.knotFindController.isActive else { return }
                self.appState.discardSession()
            }
        }
        escapeMonitor.onHoldStart = { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard let self = self,
                      self.escapeMonitor.isHolding,
                      self.canInterceptPanelEscape,
                      !self.appState.knotFindController.isActive else { return } // KNOT-HOOK
                self.appState.isDiscardHolding = true
            }
        }
        escapeMonitor.onHoldCancel = { [weak self] in
            Task { @MainActor in
                self?.appState.isDiscardHolding = false
            }
        }
        escapeMonitor.start()

        startDebugFlowsIfRequested() // KNOT-HOOK

        // Local event monitor: intercept Cmd+key events at the NSApplication level
        // and route directly to the NSTextView. This fires before the view hierarchy
        // dispatch, so NSHostingView cannot swallow the events.
        editKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else {
                return event
            }

            // KNOT-HOOK: Cmd+1..4 switch settings tabs and Cmd+W closes the settings window
            if let settingsWindow = self.settingsWindow, settingsWindow.isKeyWindow {
                let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
                if mods == .command, let chars = event.charactersIgnoringModifiers?.lowercased() {
                    switch chars {
                    case "1":
                        self.settingsWindowState?.selectedTab = .general
                        return nil
                    case "2":
                        self.settingsWindowState?.selectedTab = .library
                        return nil
                    case "3":
                        self.settingsWindowState?.selectedTab = .ai
                        return nil
                    case "4":
                        self.settingsWindowState?.selectedTab = .advanced
                        return nil
                    case "w":
                        settingsWindow.performClose(nil)
                        return nil
                    default:
                        break
                    }
                }
                return event
            }

            guard self.isPanelVisible, self.panel.isKeyWindow else {
                return event
            }

            let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])

            let isReturnKey = event.keyCode == 36
                || event.keyCode == 76
                || event.charactersIgnoringModifiers == "\r"
                || event.charactersIgnoringModifiers == "\n"
                || event.charactersIgnoringModifiers == "\u{03}"

            // KNOT-HOOK: Find mode key bindings; paused while inline editing (except Cmd+S and standard text editing)
            if self.appState.knotFindController.isActive {
                let chars = event.charactersIgnoringModifiers?.lowercased()
                let activeTextView = self.panel.firstResponder as? NSTextView
                let hasIME = activeTextView?.hasMarkedText() ?? false

                // KNOT-HOOK: text selected in the right column takes Cmd+C and Cmd+A
                if self.appState.knotFindController.hasReadingSelection, mods == .command {
                    if chars == "c" {
                        self.appState.knotFindController.copyReadingSelection()
                        return nil
                    }
                    if chars == "a" {
                        self.appState.knotFindController.readingTextView?.selectAll(nil)
                        return nil
                    }
                }

                if self.appState.knotFindController.isEditing {
                    if mods == .command, chars == "s", !hasIME {
                        self.appState.knotFindController.saveEditing()
                        return nil
                    }
                    if self.handleStandardTextEditShortcut(
                        chars: chars,
                        mods: mods,
                        targetTextView: activeTextView
                    ) {
                        return nil
                    }
                    return event
                }

                // KNOT-HOOK: Find supplement mode key bindings (Cmd+Return AI merge, Cmd+Shift+Return direct append, Cmd+V attachments, standard text editing)
                if self.appState.knotFindController.isSupplementing {
                    if isReturnKey, !hasIME {
                        if mods == .command {
                            self.appState.knotFindController.submitSupplementToAI()
                            return nil
                        }
                        if mods == [.command, .shift] {
                            self.appState.knotFindController.appendSupplementVerbatim()
                            return nil
                        }
                    }
                    if mods == .command, chars == "v", self.tryPasteAttachments() {
                        return nil
                    }
                    if self.handleStandardTextEditShortcut(
                        chars: chars,
                        mods: mods,
                        targetTextView: activeTextView
                    ) {
                        return nil
                    }
                    return event
                }

                // KNOT-HOOK: history view key bindings (Cmd+Return restore, arrows pick a version, plain Return does nothing)
                if self.appState.knotFindController.historyState != nil, !hasIME {
                    if isReturnKey {
                        if mods == .command {
                            self.appState.knotFindController.restoreSelectedVersion()
                        }
                        return nil
                    }
                    if mods.isEmpty, event.keyCode == 126 || event.keyCode == 125 {
                        self.appState.knotFindController.moveHistorySelection(delta: event.keyCode == 126 ? -1 : 1)
                        return nil
                    }
                }

                if mods.isEmpty {
                    if !hasIME {
                        if event.keyCode == 126 {
                            self.appState.knotFindController.moveSelection(delta: -1)
                            return nil
                        }
                        if event.keyCode == 125 {
                            self.appState.knotFindController.moveSelection(delta: 1)
                            return nil
                        }
                        if isReturnKey {
                            self.appState.knotFindController.handleReturnKey()
                            return nil
                        }
                    }
                    return event
                }

                if mods == .command, let chars {
                    if chars == "n" {
                        self.appState.knotFindController.leave()
                        return nil
                    }
                    if chars == "f" {
                        self.appState.knotFindController.requestSearchFocus(selectAll: true)
                        return nil
                    }
                    if chars == "e", !hasIME {
                        self.appState.knotFindController.beginEditingSelected()
                        return nil
                    }
                    if chars == "c" {
                        if let textView = activeTextView, textView.selectedRange().length > 0 {
                            textView.copy(nil)
                        } else {
                            self.appState.knotFindController.copySelectedBody()
                        }
                        return nil
                    }
                }

                if mods == [.command, .shift], chars == "c" {
                    self.appState.knotFindController.copySelectedPath()
                    return nil
                }

                if self.handleStandardTextEditShortcut(
                    chars: chars,
                    mods: mods,
                    targetTextView: activeTextView,
                    allowCopy: false
                ) {
                    return nil
                }
                return event
            }

            // KNOT-HOOK: Backspace in empty first grilling field returns to composing; Return outside text editor in preview saves
            if mods.isEmpty {
                let activeTextView = self.panel.firstResponder as? NSTextView
                let hasIME = activeTextView?.hasMarkedText() ?? false
                if !hasIME {
                    if event.keyCode == 51,
                       !event.isARepeat,
                       case .grilling(let ctx) = self.appState.knotController.state,
                       self.appState.knotController.grillingFocusedIndex == 0,
                       ctx.answers.allSatisfy(\.isEmpty),
                       !ctx.attachments.contains(where: { file in ctx.questions.contains { $0.id == file.questionID } }) {
                        self.appState.knotController.send(.backToInput)
                        return nil
                    }
                    if isReturnKey,
                       case .preview = self.appState.knotController.state,
                       activeTextView == nil {
                        self.appState.submitPrimary()
                        return nil
                    }
                }
                return event
            }

            guard mods.contains(.command) else {
                return event
            }

            if isReturnKey, (mods == .command || mods == [.command, .shift]) {
                // KNOT-HOOK: pass through to IME while marked text is active so uncommitted characters aren't lost
                if self.panelHasMarkedText {
                    return event
                }
                if mods == [.command, .shift] {
                    self.appState.submitSecondary()
                    return nil
                }
                self.appState.submitPrimary()
                return nil
            }

            guard let chars = event.charactersIgnoringModifiers?.lowercased() else {
                return event
            }

            // KNOT-HOOK: route Cmd+F/Cmd+2 (Find mode), Cmd+K (skip grilling), Cmd+R (regenerate), Cmd+L (category menu), Cmd+T (add tag) to Knot
            if mods == .command {
                if (chars == "f" || chars == "2"), self.canEnterFindMode {
                    self.appState.knotFindController.enter()
                    return nil
                }
                if chars == "k", case .grilling = self.appState.knotController.state {
                    self.appState.knotController.handleCommandK()
                    return nil
                }
                if chars == "r", case .preview = self.appState.knotController.state {
                    self.appState.knotController.handleCommandR()
                    return nil
                }
                if chars == "l", case .preview = self.appState.knotController.state {
                    self.appState.knotController.handleCommandL()
                    return nil
                }
                if chars == "t", case .preview = self.appState.knotController.state {
                    self.appState.knotController.handleCommandT()
                    return nil
                }
            }

            if mods == .command, chars == "v", self.tryPasteAttachments() {
                return nil
            }

            let isLegacyAgentActive = self.knotSettings.config.enableLegacyAgentMode
                && self.appState.captureMode == .agent
            let isCaptureComposing: Bool
            if isLegacyAgentActive {
                isCaptureComposing = true
            } else if case .composing = self.appState.knotController.state {
                isCaptureComposing = true
            } else {
                isCaptureComposing = false
            }
            // KNOT-HOOK: prefer panel.firstResponder (NSTextView / field editor); only fall back to searching the view tree in Capture composing
            let targetTextView: NSTextView? = (self.panel.firstResponder as? NSTextView)
                ?? (isCaptureComposing ? self.panel.contentView.flatMap { self.findTextView(in: $0) } : nil)
            if self.handleStandardTextEditShortcut(
                chars: chars,
                mods: mods,
                targetTextView: targetTextView
            ) {
                return nil
            }
            return event
        }
    }

    // KNOT-HOOK: shared Cmd+A/C/V/X/Z dispatch across Capture, Find browse, Find editing, and Find supplement
    private func handleStandardTextEditShortcut(
        chars: String?,
        mods: NSEvent.ModifierFlags,
        targetTextView: NSTextView?,
        allowCopy: Bool = true
    ) -> Bool {
        guard let chars else { return false }

        // Dispatch Cmd+Z / Cmd+Shift+Z strictly to the current first responder without fallback lookup
        if chars == "z", (mods == .command || mods == [.command, .shift]) {
            performFirstResponderUndo(redo: mods.contains(.shift))
            return true
        }

        guard mods == .command, let textView = targetTextView else {
            return false
        }

        switch chars {
        case "a":
            textView.selectAll(nil)
            return true
        case "c":
            guard allowCopy else { return false }
            textView.copy(nil)
            return true
        case "v":
            textView.paste(nil)
            return true
        case "x":
            textView.cut(nil)
            return true
        default:
            return false
        }
    }

    // KNOT-HOOK: route pasted files/images to the current Capture or Find attachment target
    private func tryPasteAttachments() -> Bool {
        guard let target = appState.attachmentTarget else { return false }
        let sources = KnotAttachmentSource.read(from: .general)
        guard !sources.isEmpty else { return false }
        target.importAttachments(sources)
        return true
    }

    // KNOT-HOOK: prompt before quitting with unsaved Find edits or supplement input; returns true to quit anyway
    private func confirmQuitWithUnsavedFindContent() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = knotSettings.t(.quitUnsavedTitle)
        alert.informativeText = knotSettings.t(.quitUnsavedMessage)
        alert.addButton(withTitle: knotSettings.t(.quitUnsavedReview))
        alert.addButton(withTitle: knotSettings.t(.quitUnsavedDiscard))

        let response = alert.runModal()
        if response == .alertSecondButtonReturn {
            appState.knotFindController.discardUnsavedAttachments()
            return true
        }
        if !isPanelShownForStatusIcon {
            showPanel()
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
        return false
    }

    // KNOT-HOOK: ask before quitting when Find has unsaved edits/supplement; otherwise wait for in-flight background writes
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let find = appState.knotFindController
        let hasUnsavedEdit = find.hasUnsavedEdits && !(find.editState?.isSaving ?? false)
        let hasUnsavedSupplement = (find.supplementState?.hasInput ?? false) && !find.isSaving
        if hasUnsavedEdit || hasUnsavedSupplement {
            return confirmQuitWithUnsavedFindContent() ? .terminateNow : .terminateCancel
        }

        if isAnyBackgroundSaveInFlight {
            appState.knotController.flushPersistence()
            terminateWaitTimer?.invalidate()
            let deadline = Date().addingTimeInterval(5.0)
            let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self else {
                        timer.invalidate()
                        NSApp.reply(toApplicationShouldTerminate: true)
                        return
                    }
                    if !self.isAnyBackgroundSaveInFlight || Date() >= deadline {
                        timer.invalidate()
                        self.terminateWaitTimer = nil
                        let find = self.appState.knotFindController
                        let hasRemainingUnsaved = find.hasUnsavedEdits
                            || (find.supplementState?.hasInput ?? false)
                        if hasRemainingUnsaved {
                            let shouldQuit = self.confirmQuitWithUnsavedFindContent()
                            NSApp.reply(toApplicationShouldTerminate: shouldQuit)
                        } else {
                            NSApp.reply(toApplicationShouldTerminate: true)
                        }
                    }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            terminateWaitTimer = timer
            return .terminateLater
        }

        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        terminateWaitTimer?.invalidate()
        terminateWaitTimer = nil
        appState.knotController.flushPersistence()
    }

    // KNOT-HOOK: opening the app again (Finder, Spotlight, `open`) while it runs shows the panel;
    // a menu bar app otherwise gives no way back in when its icon is hidden or hard to find.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !isPanelShownForStatusIcon {
            showPanel()
        }
        return false
    }

    @objc private func togglePanel() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp {
            showContextMenu()
            return
        }

        togglePanelInMode(.vault)
    }

    @objc private func openAgentPanelFromMenu() {
        appState.knotFindController.leave() // KNOT-HOOK: leave Find mode when switching to legacy Agent mode
        guard !appState.knotFindController.isActive else { return } // KNOT-HOOK
        appState.captureMode = .agent
        if !isPanelShownForStatusIcon {
            showPanel()
        } else {
            appState.resetIdle(showHint: appState.hasContent)
        }
    }

    private func togglePanelInMode(_ mode: CaptureMode) {
        // KNOT-HOOK: disallow Agent mode when disabled in Knot settings
        let effectiveMode: CaptureMode = (mode == .agent && !knotSettings.config.enableLegacyAgentMode) ? .vault : mode
        if effectiveMode == .agent {
            appState.knotFindController.leave() // KNOT-HOOK
            guard !appState.knotFindController.isActive else { return } // KNOT-HOOK
        }
        if isPanelShownForStatusIcon {
            if appState.captureMode != effectiveMode {
                appState.captureMode = effectiveMode
                appState.resetIdle(showHint: appState.hasContent)
            } else {
                hidePanel()
            }
        } else {
            appState.captureMode = effectiveMode
            showPanel()
        }
    }

    // KNOT-HOOK: current panel width and entry guard for Find mode
    private var currentPanelWidth: CGFloat {
        panelSize.width(isFind: appState.knotFindController.isActive)
    }

    private func syncPanelScreenSize() {
        if let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first {
            panelSize.screen = screen.visibleFrame.size
        }
    }

    private var canEnterFindMode: Bool {
        let isLegacyAgentActive = knotSettings.config.enableLegacyAgentMode && appState.captureMode == .agent
        guard !isLegacyAgentActive, !appState.knotFindController.isActive else { return false }
        if case .composing = appState.knotController.state {
            return true
        }
        return false
    }

    // KNOT-HOOK: update theme corner radius, midX/maxY-pinned width+height, and menu bar pending dot
    private func applyWindowCornerRadius(for theme: AppTheme) {
        guard let panel else { return }
        if let frameView = panel.contentView?.superview {
            frameView.wantsLayer = true
            frameView.layer?.cornerRadius = KnotTheme.resolve(theme).outerRadius
            frameView.layer?.cornerCurve = .continuous
            frameView.layer?.masksToBounds = true
        }
        panel.invalidateShadow()
    }

    // KNOT-HOOK: clamp a window frame into an active visible screen so unplugged monitors never leave the panel off-screen
    private func clampFrameToVisibleScreen(_ frame: NSRect, preferredScreen: NSScreen?) -> NSRect {
        let screens = NSScreen.screens
        let anchorPoint = NSPoint(x: frame.midX, y: frame.maxY)
        let screen: NSScreen?
        if let preferredScreen, screens.contains(preferredScreen), preferredScreen.visibleFrame.intersects(frame) {
            screen = preferredScreen
        } else if let containing = screens.first(where: { $0.frame.contains(anchorPoint) }) {
            screen = containing
        } else if let intersecting = screens.first(where: { $0.visibleFrame.intersects(frame) }) {
            screen = intersecting
        } else {
            screen = NSScreen.main ?? screens.first
        }

        guard let visibleFrame = screen?.visibleFrame else { return frame }
        var clamped = frame
        if clamped.minX < visibleFrame.minX {
            clamped.origin.x = visibleFrame.minX
        }
        if clamped.maxX > visibleFrame.maxX {
            clamped.origin.x = max(visibleFrame.minX, visibleFrame.maxX - clamped.width)
        }
        if clamped.minY < visibleFrame.minY {
            clamped.origin.y = visibleFrame.minY
        }
        if clamped.maxY > visibleFrame.maxY {
            clamped.origin.y = visibleFrame.maxY - clamped.height
        }
        return clamped
    }

    private func ensurePanelOnVisibleScreen() {
        guard let panel else { return }
        let currentFrame = panel.frame
        let clampedFrame = clampFrameToVisibleScreen(currentFrame, preferredScreen: panel.screen)
        guard abs(clampedFrame.origin.x - currentFrame.origin.x) > 0.5
                || abs(clampedFrame.origin.y - currentFrame.origin.y) > 0.5 else {
            return
        }
        panel.setFrame(clampedFrame, display: true, animate: false)
        panel.invalidateShadow()
    }

    // KNOT-HOOK: live edge drag drives KnotPanelSize so content and panel stay in lockstep
    func windowWillStartLiveResize(_ notification: Notification) {
        guard (notification.object as? NSWindow) === panel else { return }
        isPanelLiveResizing = true
        syncPanelScreenSize()
        let marker = panel.contentView.flatMap { KnotResizableRegion.find(in: $0) }
        panelSize.beginDrag(
            isFind: appState.knotFindController.isActive,
            panel: panel.frame.size,
            region: marker?.region,
            regionHeight: marker?.height ?? 0
        )
        appState.pauseIdle()
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard sender === panel, isPanelLiveResizing else { return frameSize }
        panelSize.drag(to: frameSize)
        panel.contentView?.layOutPendingChanges()
        guard lastContentSize.width > 0 && lastContentSize.height > 0 else { return frameSize }
        return NSSize(width: ceil(lastContentSize.width), height: ceil(lastContentSize.height))
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard (notification.object as? NSWindow) === panel else { return }
        isPanelLiveResizing = false
        let marker = panel.contentView.flatMap { KnotResizableRegion.find(in: $0) }
        panelSize.endDrag(regionHeight: marker?.height)
        updatePanelSize(lastContentSize)
        panel.invalidateShadow()
        if !appState.knotFindController.isActive {
            appState.resetIdle()
        }
    }

    private func updatePanelSize(_ contentSize: CGSize) {
        // The SwiftUI size preference can arrive before the panel exists and is not re-sent
        // while unchanged, so remember it for showPanel().
        if contentSize.width > 0 && contentSize.height > 0 {
            lastContentSize = contentSize
        }
        guard let panel, !isPanelLiveResizing else { return } // KNOT-HOOK
        let rawWidth = contentSize.width > 0 ? contentSize.width : currentPanelWidth
        let targetWidth = min(max(ceil(rawWidth), 440), panelSize.screen.width) // KNOT-HOOK
        let targetHeight = min(max(ceil(contentSize.height), 76), panelSize.maxHeight) // KNOT-HOOK
        var frame = panel.frame
        guard abs(frame.height - targetHeight) > 0.5 || abs(frame.width - targetWidth) > 0.5 else { return }

        let centerX = frame.midX
        let topY = frame.maxY
        frame.size.width = targetWidth
        frame.size.height = targetHeight
        frame.origin.x = round(centerX - targetWidth / 2)
        frame.origin.y = topY - targetHeight

        frame = clampFrameToVisibleScreen(frame, preferredScreen: panel.screen)

        panel.setFrame(frame, display: true, animate: false)
        panel.invalidateShadow()
    }

    // KNOT-HOOK: focus composing EditableTextView after leaving Find mode or showing panel
    private func focusComposingTextView(moveCursorToEnd: Bool, attempt: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 0.0 : 0.05)) { [weak self] in
            guard let self, self.isPanelVisible, !self.appState.knotFindController.isActive else { return }
            let shouldFocusComposingTextView: Bool
            if self.knotSettings.config.enableLegacyAgentMode && self.appState.captureMode == .agent {
                shouldFocusComposingTextView = true
            } else if case .composing = self.appState.knotController.state {
                shouldFocusComposingTextView = true
            } else {
                shouldFocusComposingTextView = false
            }
            guard shouldFocusComposingTextView, let contentView = self.panel.contentView else { return }
            guard let textView = self.findEditableTextView(in: contentView) else {
                if attempt < 3 {
                    self.focusComposingTextView(moveCursorToEnd: moveCursorToEnd, attempt: attempt + 1)
                }
                return
            }
            self.panel.makeFirstResponder(textView)
            if moveCursorToEnd {
                let end = (textView.string as NSString).length
                textView.setSelectedRange(NSRange(location: end, length: 0))
            }
        }
    }

    private static func isComposingState(_ state: KnotFlowState) -> Bool {
        if case .composing = state { return true }
        return false
    }

    private func updateStatusItemIcon(
        for state: KnotFlowState? = nil,
        findEditState: KnotFindController.EditState?? = nil
    ) {
        guard let button = statusItem?.button else { return }
        let isFlowPending: Bool
        switch state ?? appState.knotController.state {
        case .grilling, .preview:
            isFlowPending = true
        case .composing, .thinking, .saving:
            isFlowPending = false
        }
        let currentFindEdit: KnotFindController.EditState?
        if let findEditState {
            currentFindEdit = findEditState
        } else {
            currentFindEdit = appState.knotFindController.editState
        }
        let isPendingState = isFlowPending || currentFindEdit != nil
        let showPendingDot = !isPanelShownForStatusIcon && isPendingState
        button.image = KnotMark.menuBarImage(
            pending: showPendingDot,
            accessibilityDescription: knotSettings.t(.appName)
        )
    }

    func showPanel() {
        panelVisibilityGeneration &+= 1 // KNOT-HOOK: invalidate any in-flight hidePanel completion
        let wasPanelVisible = panel.isVisible

        // KNOT-HOOK: refresh cached missing-library state and reload taxonomy if changed on disk
        let wasLibraryMissing = knotSettings.isLibraryMissing
        let isNowLibraryMissing = knotSettings.refreshLibraryStatus()
        if wasLibraryMissing && !isNowLibraryMissing {
            knotSettings.reloadTaxonomy()
        } else {
            knotSettings.reloadTaxonomyIfChanged()
        }

        // KNOT-HOOK: match KnotPanel frame autosave name and active mode width
        if !panel.setFrameUsingName("KnotPanel") {
            if let button = statusItem.button, let buttonWindow = button.window {
                let buttonRect = button.convert(button.bounds, to: nil)
                let screenRect = buttonWindow.convertToScreen(buttonRect)
                let panelX = screenRect.midX - currentPanelWidth / 2
                let panelY = screenRect.minY - 4
                panel.setFrameTopLeftPoint(NSPoint(x: panelX, y: panelY))
            } else if let visibleFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
                let panelX = round(visibleFrame.midX - panel.frame.width / 2)
                let panelY = visibleFrame.maxY - 24
                panel.setFrameTopLeftPoint(NSPoint(x: panelX, y: panelY))
            }
        }
        syncPanelScreenSize()
        let panelWidth = currentPanelWidth
        if lastContentSize.height > 0 {
            updatePanelSize(CGSize(width: panelWidth, height: lastContentSize.height))
        } else if let fittingSize = panel.contentView?.fittingSize, fittingSize.height > 0 {
            updatePanelSize(CGSize(width: panelWidth, height: fittingSize.height))
        } else {
            updatePanelSize(CGSize(width: panelWidth, height: panel.frame.height))
        }
        ensurePanelOnVisibleScreen()
        applyWindowCornerRadius(for: knotSettings.config.theme)

        isPanelShownForStatusIcon = true // KNOT-HOOK
        updateStatusItemIcon() // KNOT-HOOK

        // Activate the app so macOS dictation (Fn key) targets this window.
        // KNOT-HOOK: no switch to `.regular` here — it put a blank icon in the Dock on every open,
        // and the non-activating panel no longer needs the app to be active to show or take typing.
        NSApp.activate(ignoringOtherApps: true)

        if wasPanelVisible {
            // Stop any in-flight fade-out animation and restore full opacity immediately.
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                panel.animator().alphaValue = 1
            }
            panel.alphaValue = 1
        } else {
            panel.alphaValue = 0
        }
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        startOutsideDismissal() // KNOT-HOOK
        appState.openCount += 1

        // Make the active input the first responder for typing / Fn dictation support
        // KNOT-HOOK: stay in Find mode when reopening in Find; otherwise focus composing input
        if appState.knotFindController.isActive {
            appState.pauseIdle()
            appState.knotFindController.refreshSnapshotFromDisk() // KNOT-HOOK: pick up memories written by MCP / Obsidian
            if appState.knotFindController.isEditing {
                appState.knotFindController.requestEditFocus()
            } else if appState.knotFindController.isSupplementing {
                appState.knotFindController.requestSupplementFocus()
            } else {
                appState.knotFindController.requestSearchFocus(selectAll: false)
            }
        } else {
            appState.resetIdle()
            focusComposingTextView(moveCursorToEnd: false)
        }

        if !wasPanelVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
                panel.animator().alphaValue = 1
            }
        }

        // KNOT-HOOK: developer snapshot of the shown panel (only when KNOT_DEBUG_SNAPSHOT_DIR is set)
        if KnotDebugSnapshot.directory != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                KnotDebugSnapshot.captureVisibleWindows(label: "panel")
            }
        }
    }

    // KNOT-HOOK: dismiss the panel on outside click or app switch while tolerating drags and IME clicks
    private func startOutsideDismissal() {
        outsideLeftMouseDownLocation = nil
        outsideLeftMouseDownHadIME = false

        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown]
            ) { [weak self] event in
                MainActor.assumeIsolated {
                    self?.handleOutsideMouseEvent(event)
                }
            }
        }

        // KNOT-HOOK: dismiss when clicking another window of this app (e.g. Settings)
        if localOutsideClickMonitor == nil {
            localOutsideClickMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] event in
                MainActor.assumeIsolated {
                    self?.handleLocalMouseEvent(event)
                }
                return event
            }
        }

        if appActivateObserver == nil {
            appActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                MainActor.assumeIsolated {
                    self?.handleWorkspaceDidActivate(notification)
                }
            }
        }
    }

    // KNOT-HOOK: remove outside-click and app-activation observers (safe to call repeatedly)
    private func stopOutsideDismissal() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        if let monitor = localOutsideClickMonitor { // KNOT-HOOK
            NSEvent.removeMonitor(monitor)
            localOutsideClickMonitor = nil
        }
        if let observer = appActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appActivateObserver = nil
        }
        outsideLeftMouseDownLocation = nil
        outsideLeftMouseDownHadIME = false
    }

    // KNOT-HOOK: distinguish outside clicks (< 6pt) from drags and ignore clicks while IME has marked text or panel is pinned
    private func handleOutsideMouseEvent(_ event: NSEvent) {
        guard isPanelVisible, !appState.isPanelPinned else { return }
        switch event.type {
        case .leftMouseDown:
            outsideLeftMouseDownLocation = NSEvent.mouseLocation
            outsideLeftMouseDownHadIME = panelHasMarkedText
        case .leftMouseUp:
            defer {
                outsideLeftMouseDownLocation = nil
                outsideLeftMouseDownHadIME = false
            }
            guard let downLocation = outsideLeftMouseDownLocation,
                  !outsideLeftMouseDownHadIME else {
                return
            }
            let upLocation = NSEvent.mouseLocation
            let dx = upLocation.x - downLocation.x
            let dy = upLocation.y - downLocation.y
            let distance = (dx * dx + dy * dy).squareRoot()
            if distance < 6 {
                hidePanel()
            }
        case .rightMouseDown, .otherMouseDown:
            if !panelHasMarkedText {
                hidePanel()
            }
        default:
            break
        }
    }

    // KNOT-HOOK: dismiss panel on clicks in other windows of this app, ignoring pinned state, status bar, child windows, and transient popups
    private func handleLocalMouseEvent(_ event: NSEvent) {
        guard isPanelVisible, !appState.isPanelPinned, !panelHasMarkedText else { return }
        guard let window = event.window, window !== panel else { return }

        var ancestor = window.parent
        while let current = ancestor {
            if current === panel {
                return
            }
            ancestor = current.parent
        }

        let windowClassName = String(describing: type(of: window))
        if windowClassName.contains("NSStatusBarWindow")
            || windowClassName.contains("Popover")
            || windowClassName.contains("Menu")
            || windowClassName.contains("ToolTip") {
            return
        }

        hidePanel()
    }

    // KNOT-HOOK: dismiss when switching to another app (Cmd+Tab / Dock), deferring if pinned or left mouse button is down
    private func handleWorkspaceDidActivate(_ notification: Notification) {
        guard isPanelVisible, !appState.isPanelPinned else { return }
        guard let activatedApp = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              activatedApp != NSRunningApplication.current else {
            return
        }
        if (NSEvent.pressedMouseButtons & 1) != 0 {
            return
        }
        hidePanel()
    }

    private func hidePanel() {
        appState.knotController.flushPersistence() // KNOT-HOOK: flush debounced draft edits immediately
        stopOutsideDismissal() // KNOT-HOOK
        guard isPanelVisible || isPanelShownForStatusIcon else { return } // KNOT-HOOK
        panelVisibilityGeneration &+= 1
        let generation = panelVisibilityGeneration
        isPanelShownForStatusIcon = false // KNOT-HOOK
        updateStatusItemIcon() // KNOT-HOOK
        if transcriptionService.isListening {
            transcriptionService.stopListening()
            appState.beginStoppingDictation()
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.panelVisibilityGeneration == generation else { return }
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
                // Revert to accessory so the dock icon disappears
                if self.settingsWindow == nil { // KNOT-HOOK: keep .regular while settings window is open
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        })
    }

    private func toggleDictation() {
        guard knotSettings.config.enableDictation else { return } // KNOT-HOOK: voice input off in settings
        if appState.knotFindController.isActive {
            appState.knotFindController.leave() // KNOT-HOOK: return to Capture mode before dictating
            guard !appState.knotFindController.isActive else { return } // KNOT-HOOK
        }
        let isLegacyAgentActive = knotSettings.config.enableLegacyAgentMode && appState.captureMode == .agent
        if !isLegacyAgentActive {
            guard case .composing = appState.knotController.state else { return }
        }
        if !isPanelShownForStatusIcon {
            showPanel()
        }

        if transcriptionService.isListening {
            transcriptionService.stopListening()
            Task { @MainActor in
                appState.beginStoppingDictation()
            }
        } else {
            Task { @MainActor in
                if Permissions.checkSpeechRecognition() == .notDetermined {
                    let _ = await Permissions.requestSpeechRecognition()
                }
                guard Permissions.checkSpeechRecognition() == .granted else {
                    Permissions.openSystemSettings(for: "Privacy_SpeechRecognition")
                    return
                }
                guard !appState.knotFindController.isActive else { return }
                let legacyAgentNow = knotSettings.config.enableLegacyAgentMode && appState.captureMode == .agent
                if !legacyAgentNow {
                    guard case .composing = appState.knotController.state else { return }
                }
                do {
                    try transcriptionService.startListening()
                    appState.startDictation()
                } catch {
                    print("Dictation error: \(error)")
                    appState.stopDictation()
                }
            }
        }
    }

    private func showContextMenu() {
        // KNOT-HOOK: Knot localized context menu (legacy Agent item only when enabled)
        let menu = NSMenu()
        if knotSettings.config.enableLegacyAgentMode {
            menu.addItem(NSMenuItem(title: knotSettings.t(.menuAgentCapture), action: #selector(openAgentPanelFromMenu), keyEquivalent: ""))
            menu.addItem(.separator())
        }
        menu.addItem(NSMenuItem(title: knotSettings.t(.menuSettings), action: #selector(openSettingsFromMenu), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: knotSettings.t(.menuOpenFolder), action: #selector(openMemoryFolder), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: knotSettings.t(.menuRebuildIndex), action: #selector(rebuildMemoryIndex), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: knotSettings.t(.menuQuit), action: #selector(quit), keyEquivalent: "q"))
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    // KNOT-HOOK: context menu actions for opening memory folder and rebuilding index
    @objc private func openMemoryFolder() {
        appState.knotController.openRootFolderInFinder()
        if knotSettings.isLibraryMissing {
            if appState.knotFindController.isActive {
                appState.knotFindController.showToast(
                    knotSettings.t(.errorLibraryMissing),
                    isError: true,
                    showSettingsAction: true
                )
            }
            if !isPanelShownForStatusIcon {
                showPanel()
            }
        }
    }

    @objc private func rebuildMemoryIndex() {
        guard !appState.knotController.isRebuildingIndex else { return }
        if !isPanelShownForStatusIcon {
            showPanel()
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.appState.knotController.rebuildIndex()
            switch result {
            case .success(let count):
                let message = self.knotSettings.tf(.settingsIndexRebuilt, count)
                if self.appState.knotFindController.isActive {
                    self.appState.knotFindController.reloadSnapshot()
                    self.appState.knotFindController.showToast(message, isError: false)
                } else {
                    self.appState.knotController.showToast(message, isError: false)
                }
            case .failure(let error):
                let message = self.knotSettings.tf(.settingsIndexRebuildFailed, error.localizedDescription)
                if self.appState.knotFindController.isActive {
                    self.appState.knotFindController.showToast(message, isError: true)
                } else {
                    let showSettings = self.knotSettings.rootDirectoryURL == nil || self.knotSettings.isLibraryMissing
                    self.appState.knotController.showToast(
                        message,
                        isError: true,
                        showSettingsAction: showSettings
                    )
                }
            }
        }
    }

    // KNOT-HOOK: build localized main menu (App, Edit, Window) for settings and standard macOS actions
    private func installMainMenu() {
        let mainMenu = NSMenu()

        // 1. Application menu (macOS replaces the first menu bar item title with the app name)
        let appMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        let appMenu = NSMenu(title: knotSettings.t(.appName))

        let aboutItem = NSMenuItem(
            title: knotSettings.t(.menuAbout),
            action: #selector(showAboutPanel),
            keyEquivalent: ""
        )
        aboutItem.target = self
        appMenu.addItem(aboutItem)
        appMenu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: knotSettings.t(.menuSettings),
            action: #selector(openSettingsFromMenu),
            keyEquivalent: ","
        )
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())

        let hideItem = NSMenuItem(
            title: knotSettings.t(.menuHide),
            action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h"
        )
        hideItem.target = NSApp
        appMenu.addItem(hideItem)

        let hideOthersItem = NSMenuItem(
            title: knotSettings.t(.menuHideOthers),
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthersItem.keyEquivalentModifierMask = [.command, .option]
        hideOthersItem.target = NSApp
        appMenu.addItem(hideOthersItem)

        let showAllItem = NSMenuItem(
            title: knotSettings.t(.menuShowAll),
            action: #selector(NSApplication.unhideAllApplications(_:)),
            keyEquivalent: ""
        )
        showAllItem.target = NSApp
        appMenu.addItem(showAllItem)
        appMenu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: knotSettings.t(.menuQuit),
            action: #selector(quit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        appMenu.addItem(quitItem)

        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // 2. Edit menu
        let editTitle = knotSettings.t(.findActionEdit)
        let editMenuItem = NSMenuItem(title: editTitle, action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: editTitle)
        editMenu.addItem(NSMenuItem(
            title: knotSettings.t(.menuUndo),
            action: Selector(("undo:")),
            keyEquivalent: "z"
        ))
        let redoItem = NSMenuItem(
            title: knotSettings.t(.menuRedo),
            action: Selector(("redo:")),
            keyEquivalent: "z"
        )
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(
            title: knotSettings.t(.menuCut),
            action: #selector(NSText.cut(_:)),
            keyEquivalent: "x"
        ))
        editMenu.addItem(NSMenuItem(
            title: knotSettings.t(.menuCopy),
            action: #selector(NSText.copy(_:)),
            keyEquivalent: "c"
        ))
        editMenu.addItem(NSMenuItem(
            title: knotSettings.t(.menuPaste),
            action: #selector(NSText.paste(_:)),
            keyEquivalent: "v"
        ))
        editMenu.addItem(NSMenuItem(
            title: knotSettings.t(.menuSelectAll),
            action: #selector(NSText.selectAll(_:)),
            keyEquivalent: "a"
        ))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // 3. Window menu
        let windowTitle = knotSettings.t(.menuWindow)
        let windowMenuItem = NSMenuItem(title: windowTitle, action: nil, keyEquivalent: "")
        let windowMenu = NSMenu(title: windowTitle)
        windowMenu.addItem(NSMenuItem(
            title: knotSettings.t(.menuMinimize),
            action: #selector(NSWindow.performMiniaturize(_:)),
            keyEquivalent: "m"
        ))
        windowMenu.addItem(NSMenuItem(
            title: knotSettings.t(.menuClose),
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        ))
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    @objc private func showAboutPanel() {
        NSApp.activate(ignoringOtherApps: true)
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center

        let credits = NSMutableAttributedString(
            string: knotSettings.t(.aboutCredits) + "\n",
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraphStyle,
            ]
        )

        let url = AppInfo.repositoryURL
        let linkAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .paragraphStyle: paragraphStyle,
            .link: url,
        ]
        credits.append(NSAttributedString(string: url.absoluteString, attributes: linkAttributes))

        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    // KNOT-HOOK: ObjC selector bridge for menu item -> openSettings(tab:)
    @objc private func openSettingsFromMenu() {
        openSettings(tab: nil)
    }

    // KNOT-HOOK: open themed settings window (width 600, top-edge-pinned animated height, transparent titlebar)
    func openSettings(tab: KnotSettingsTab? = nil) {
        if isPanelVisible && !appState.isPanelPinned { // KNOT-HOOK: dismiss panel before opening or activating Settings unless pinned
            hidePanel()
        }
        knotSettings.reloadTaxonomyIfChanged() // KNOT-HOOK: refresh missing-library state and external taxonomy edits
        installMainMenu() // KNOT-HOOK: refresh menu titles if interface language changed
        let resolvedTab = resolveSettingsTab(explicitTab: tab)

        if let settingsWindow = settingsWindow {
            settingsWindow.title = knotSettings.t(.settingsTitle)
            updateSettingsWindowAppearance()
            if let tab, settingsWindowState?.selectedTab != tab {
                settingsWindowState?.selectedTab = tab
            }
            bringSettingsForward(settingsWindow)
            return
        }

        lastSettingsContentHeight = 0
        let windowState = KnotSettingsWindowState(selectedTab: resolvedTab)
        settingsWindowState = windowState
        hasAppliedInitialSettingsHeight = false

        let hostingController = NSHostingController(
            rootView: KnotSettingsView(
                settings: knotSettings,
                controller: appState.knotController,
                windowState: windowState,
                onContentHeightChange: { [weak self] height in
                    self?.updateSettingsWindowHeight(height)
                }
            )
        )
        hostingController.sizingOptions = []

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: KnotSettingsView.windowWidth, height: 480),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        // KNOT-HOOK: we keep our own strong reference (settingsWindow). A window built with
        // init(contentRect:…) is released on close by default, so closing it released it twice
        // and crashed in -[_NSWindowTransformAnimation dealloc] after the close animation.
        window.isReleasedWhenClosed = false
        window.title = knotSettings.t(.settingsTitle)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = KnotTheme.resolve(knotSettings.config.theme).settingsWindowBgNS
        window.isMovableByWindowBackground = true
        window.contentViewController = hostingController
        window.delegate = self

        // Assigning contentViewController shrinks the window to the hosting view's initial
        // (zero) frame, so always set a real size: the reported SwiftUI height, else the
        // fitting size, else a default.
        window.contentView?.layoutSubtreeIfNeeded()
        let fittedHeight = window.contentView?.fittingSize.height ?? 0
        let initialHeight: CGFloat = lastSettingsContentHeight > 0
            ? lastSettingsContentHeight
            : (fittedHeight > 0 ? fittedHeight : 480)
        window.setContentSize(NSSize(
            width: KnotSettingsView.windowWidth,
            height: min(ceil(initialHeight), KnotSettingsView.maxWindowHeight)
        ))
        window.center()
        settingsWindow = window

        bringSettingsForward(window)
    }

    // KNOT-HOOK: show Settings together with Knot's own menu bar.
    // macOS hands over the menu bar only when an App becomes active. Opened from the panel, Knot already
    // is active, so the menus of the previous App would stay: give the focus to the Dock for an instant
    // and take it back in applicationDidResignActive.
    private func bringSettingsForward(_ window: NSWindow) {
        let isActiveWithoutMenuBar = NSApp.isActive && NSApp.activationPolicy() != .regular
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        if isActiveWithoutMenuBar,
           let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first {
            takesFocusBack = true
            if dock.activate() {
                // If the focus never leaves, a later switch to another App must not be undone.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.takesFocusBack = false
                }
                return
            }
            takesFocusBack = false
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationDidResignActive(_ notification: Notification) {
        guard takesFocusBack else { return }
        takesFocusBack = false
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    // KNOT-HOOK: resolve settings tab from explicit argument, lastTab UserDefaults, or default .general
    private func resolveSettingsTab(explicitTab: KnotSettingsTab?) -> KnotSettingsTab {
        if let explicitTab {
            return explicitTab
        }
        if let saved = UserDefaults.standard.string(forKey: KnotSettingsTab.lastTabDefaultsKey),
           let parsed = KnotSettingsTab(rawValue: saved) {
            return parsed
        }
        return .general
    }

    // KNOT-HOOK: sync settings window background with active theme and light/dark appearance
    private func updateSettingsWindowAppearance() {
        guard let settingsWindow else { return }
        settingsWindow.backgroundColor = KnotTheme.resolve(knotSettings.config.theme).settingsWindowBgNS
        settingsWindow.invalidateShadow()
    }

    // KNOT-HOOK: update settings window height keeping top edge pinned (0.2s animation after initial open)
    private func updateSettingsWindowHeight(_ contentHeight: CGFloat) {
        // The SwiftUI height can arrive while the window is still being built (before
        // `settingsWindow` is set) and is not re-sent while unchanged, so remember it.
        guard contentHeight.isFinite, contentHeight > 0 else { return }
        lastSettingsContentHeight = contentHeight
        guard let settingsWindow else { return }
        let clamped = min(
            max(ceil(contentHeight), KnotSettingsView.tabBarHeight + 80),
            KnotSettingsView.maxWindowHeight
        )
        let targetSize = settingsWindow.frameRect(
            forContentRect: NSRect(
                origin: .zero,
                size: NSSize(width: KnotSettingsView.windowWidth, height: clamped)
            )
        ).size
        var frame = settingsWindow.frame
        guard abs(frame.height - targetSize.height) > 0.5 || abs(frame.width - targetSize.width) > 0.5 else {
            hasAppliedInitialSettingsHeight = true
            return
        }

        let topY = frame.maxY
        frame.size = targetSize
        frame.origin.y = topY - targetSize.height

        if let visibleFrame = (settingsWindow.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            if frame.minY < visibleFrame.minY {
                frame.origin.y = visibleFrame.minY
            }
            if frame.maxY > visibleFrame.maxY {
                frame.origin.y = visibleFrame.maxY - frame.height
            }
        }

        let shouldAnimate = hasAppliedInitialSettingsHeight && settingsWindow.isVisible
        hasAppliedInitialSettingsHeight = true

        if shouldAnimate {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                settingsWindow.animator().setFrame(frame, display: true)
            }
        } else {
            settingsWindow.setFrame(frame, display: true, animate: false)
        }
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === settingsWindow {
            settingsWindow = nil
            settingsWindowState = nil // KNOT-HOOK
            hasAppliedInitialSettingsHeight = false // KNOT-HOOK
            // Hide dock icon again
            NSApp.setActivationPolicy(.accessory)
        }
    }

    /// Recursively find the NSTextView inside the view hierarchy.
    private func findTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView {
            return textView
        }
        for subview in view.subviews {
            if let found = findTextView(in: subview) {
                return found
            }
        }
        return nil
    }

    // KNOT-HOOK: clear panel's shared undo manager (and active field editor if any) when leaving inline edit or Find mode
    private func clearPanelUndoHistory() {
        if let activeTextView = panel?.firstResponder as? NSTextView, activeTextView.isFieldEditor {
            activeTextView.undoManager?.removeAllActions()
        }
        panel?.undoManager?.removeAllActions()
    }

    // KNOT-HOOK: shared Cmd+Z / Cmd+Shift+Z dispatch used by both the key monitor and the debug edit flow
    func performFirstResponderUndo(redo: Bool) {
        guard let textView = panel?.firstResponder as? NSTextView,
              let undoManager = textView.undoManager else {
            return
        }
        if redo {
            if undoManager.canRedo {
                undoManager.redo()
            }
        } else {
            if undoManager.canUndo {
                undoManager.undo()
            }
        }
    }

    // KNOT-HOOK: find composing EditableTextView specifically (ignoring NSTextField field editors)
    func findEditableTextView(in view: NSView) -> EditableTextView? {
        if let textView = view as? EditableTextView {
            return textView
        }
        for subview in view.subviews {
            if let found = findEditableTextView(in: subview) {
                return found
            }
        }
        return nil
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }
}

/// NSPanel subclass that accepts key status.
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override var acceptsFirstResponder: Bool { true }
}

extension AppDelegate: TranscriptionDelegate {
    func transcriptionDidUpdate(text: String) {
        Task { @MainActor in
            appState.updateTranscription(text)
        }
    }

    func transcriptionDidFinish(finalText: String) {
        Task { @MainActor in
            appState.updateTranscription(finalText)
            appState.stopDictation()
        }
    }

    func transcriptionDidFail(error: Error) {
        print("Transcription failed: \(error)")
        Task { @MainActor in
            appState.stopDictation()
        }
    }

    nonisolated func transcriptionAudioLevel(_ level: Float) {
        DispatchQueue.main.async { [weak self] in
            self?.appState.audioLevel = level
        }
    }
}
