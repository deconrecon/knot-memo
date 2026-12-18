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
    private var panel: KeyablePanel!
    private var settingsWindow: NSWindow?
    private var settingsWindowState: KnotSettingsWindowState? // KNOT-HOOK
    private var hasAppliedInitialSettingsHeight: Bool = false // KNOT-HOOK
    private var lastSettingsContentHeight: CGFloat = 0 // KNOT-HOOK: latest SwiftUI settings height
    let appState = AppState()
    private let knotSettings = KnotSettingsStore.shared // KNOT-HOOK
    private var appearanceObserver: AnyCancellable? // KNOT-HOOK
    private var themeObserver: AnyCancellable? // KNOT-HOOK
    private var stateObserver: AnyCancellable? // KNOT-HOOK
    private var isPanelShownForStatusIcon: Bool = false // KNOT-HOOK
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

    private var isPanelVisible: Bool { panel?.isVisible ?? false }
    // KNOT-HOOK: true when the panel's active text view has uncommitted IME marked text
    private var panelHasMarkedText: Bool {
        (panel?.firstResponder as? NSTextView)?.hasMarkedText() ?? false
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
                onToggleDictation: { [weak self] in
                    self?.toggleDictation()
                },
                onOpenSettings: { [weak self] in
                    self?.openSettings()
                },
                onOpenLibrarySettings: { [weak self] in
                    self?.openSettings(tab: .library)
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
        // KNOT-HOOK: update menu bar icon pending-confirmation dot when flow state changes
        // @Published emits before the property changes, so pass the new value instead of re-reading it.
        stateObserver = appState.knotController.$state
            .sink { [weak self] newState in
                self?.updateStatusItemIcon(for: newState)
            }
        panel.minSize = NSSize(width: 440, height: 76) // KNOT-HOOK
        panel.maxSize = NSSize(width: 680, height: 760) // KNOT-HOOK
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
            }
            self.hidePanel()
        }
        escapeMonitor.onHold = { [weak self] in
            guard let self = self else { return }
            Task { @MainActor in
                self.appState.isDiscardHolding = false
                // KNOT-HOOK: long-press Esc only discards draft in Capture mode, not in Find mode
                guard !self.appState.knotFindController.isActive else { return }
                self.appState.discardSession()
            }
        }
        escapeMonitor.onHoldStart = { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard let self = self,
                      self.escapeMonitor.isHolding,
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

        // KNOT-HOOK: developer aid — show the panel, enter Find with a query, go back, capturing each step
        // (only when both KNOT_DEBUG_SNAPSHOT_DIR and KNOT_DEBUG_FIND_QUERY are set)
        if KnotDebugSnapshot.directory != nil,
           let findQuery = ProcessInfo.processInfo.environment["KNOT_DEBUG_FIND_QUERY"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                if !self.isPanelVisible { self.showPanel() }
                let find = self.appState.knotFindController
                let steps: [(TimeInterval, String, () -> Void)] = [
                    (1.0, "find-0-capture", {}),
                    (2.5, "find-1-recent", { find.enter() }),
                    (4.0, "find-2-query", { find.query = findQuery }),
                    (5.5, "find-3-important", { find.query = ""; find.selectImportant() }), // KNOT-HOOK (debug)
                    (7.0, "find-4-back", { find.leave() }),
                ]
                for (delay, label, action) in steps {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        action()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                            KnotDebugSnapshot.captureVisibleWindows(label: label)
                        }
                    }
                }
            }
        }

        // KNOT-HOOK: developer aid — show the panel, compose IME marked text, and capture empty / marked / committed
        // (only when both KNOT_DEBUG_SNAPSHOT_DIR and KNOT_DEBUG_MARKED_TEXT are set)
        if KnotDebugSnapshot.directory != nil,
           let markedText = ProcessInfo.processInfo.environment["KNOT_DEBUG_MARKED_TEXT"],
           !markedText.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                if !self.isPanelVisible { self.showPanel() }
                let focusEditor: () -> EditableTextView? = { [weak self] in
                    guard let self,
                          let contentView = self.panel.contentView,
                          let textView = self.findEditableTextView(in: contentView) else {
                        return nil
                    }
                    if self.panel.firstResponder !== textView {
                        self.panel.makeFirstResponder(textView)
                    }
                    return textView
                }
                _ = focusEditor()
                let utf16Length = (markedText as NSString).length
                let steps: [(TimeInterval, String, () -> Void)] = [
                    (0.4, "ime-0-empty", {
                        _ = focusEditor()
                    }),
                    (1.6, "ime-1-marked", {
                        guard let textView = focusEditor() else { return }
                        textView.setMarkedText(
                            markedText,
                            selectedRange: NSRange(location: utf16Length, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0)
                        )
                    }),
                    (2.8, "ime-2-committed", {
                        guard let textView = focusEditor() else { return }
                        textView.unmarkText()
                        textView.didChangeText()
                    }),
                ]
                for (delay, label, action) in steps {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        action()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                            KnotDebugSnapshot.captureVisibleWindows(label: label)
                        }
                    }
                }
            }
        }

        // KNOT-HOOK: developer aid — simulate IME compose + commit rounds in the composing input and log
        // clip origin / text width after each commit (KNOT_DEBUG_IME_COMMIT=1 with KNOT_DEBUG_SNAPSHOT_DIR)
        if KnotDebugSnapshot.directory != nil,
           let imeTarget = ProcessInfo.processInfo.environment["KNOT_DEBUG_IME_COMMIT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                if !self.isPanelVisible { self.showPanel() }
                // KNOT_DEBUG_IME_COMMIT=supplement types into the Find supplement input instead of composing
                let startDelay: TimeInterval
                if imeTarget == "supplement" {
                    self.appState.knotFindController.enter()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                        guard let find = self?.appState.knotFindController else { return }
                        find.select(index: 0)
                        find.beginSupplementSelected()
                    }
                    startDelay = 2.5
                } else {
                    startDelay = 0.5
                }
                for round in 0..<30 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + startDelay + Double(round) * 0.6) { [weak self] in
                        guard let self,
                              let contentView = self.panel.contentView,
                              let textView = self.findEditableTextView(in: contentView) else { return }
                        if self.panel.firstResponder !== textView { self.panel.makeFirstResponder(textView) }
                        textView.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0),
                                               replacementRange: NSRange(location: NSNotFound, length: 0))
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                            guard let self else { return }
                            textView.insertText("中文输入测试第\(round)段，", replacementRange: NSRange(location: NSNotFound, length: 0))
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                                guard let self, let scrollView = textView.enclosingScrollView else { return }
                                let line = "[KNOT-IME-DEBUG] round=\(round) clipOrigin=\(NSStringFromPoint(scrollView.contentView.bounds.origin)) clipWidth=\(String(format: "%.1f", scrollView.contentView.bounds.width)) textFrame=\(NSStringFromRect(textView.frame)) container=\(textView.textContainer.map { NSStringFromSize($0.containerSize) } ?? "nil") scroller=\(scrollView.hasVerticalScroller)\n"
                                try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
                                if round >= 4 && round % 2 == 0 { KnotDebugSnapshot.captureVisibleWindows(label: "imecommit-\(round)") }
                                _ = self
                            }
                        }
                    }
                }
            }
        }

        // KNOT-HOOK: developer aid — open Settings and capture every tab (mid-animation and settled)
        // (only when both KNOT_DEBUG_SNAPSHOT_DIR and KNOT_DEBUG_OPEN_SETTINGS=1 are set)
        if KnotDebugSnapshot.directory != nil,
           ProcessInfo.processInfo.environment["KNOT_DEBUG_OPEN_SETTINGS"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                self.openSettings(tab: .general)
                // KNOT-HOOK (debug): dump the main menu structure so it can be checked without UI scripting
                if let mainMenu = NSApp.mainMenu {
                    var lines: [String] = []
                    for top in mainMenu.items {
                        let items = top.submenu?.items.map { item -> String in
                            if item.isSeparatorItem { return "—" }
                            let mods = item.keyEquivalentModifierMask
                            let key = item.keyEquivalent.isEmpty ? "" : " [\(mods.contains(.option) ? "⌥" : "")\(mods.contains(.shift) ? "⇧" : "")⌘\(item.keyEquivalent)]"
                            return item.title + key
                        } ?? []
                        lines.append("[KNOT-MENU-DEBUG] \(top.submenu?.title ?? top.title): " + items.joined(separator: " | "))
                    }
                    try? FileHandle.standardError.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
                }
                // KNOT-HOOK (debug): KNOT_DEBUG_SETTINGS_ORDER=reverse walks the tabs right to left
                let debugTabs = ProcessInfo.processInfo.environment["KNOT_DEBUG_SETTINGS_ORDER"] == "reverse"
                    ? Array(KnotSettingsTab.allCases.reversed())
                    : Array(KnotSettingsTab.allCases)
                for (index, tab) in debugTabs.enumerated() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5 * Double(index + 1)) {
                        self.settingsWindowState?.selectedTab = tab
                        // KNOT-HOOK (debug): KNOT_DEBUG_SETTINGS_BURST=1 captures the first frames after the switch
                        if ProcessInfo.processInfo.environment["KNOT_DEBUG_SETTINGS_BURST"] == "1" {
                            for (i, delay) in [0.0, 0.016, 0.033, 0.05, 0.1, 0.15, 0.25].enumerated() {
                                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                                    KnotDebugSnapshot.captureVisibleWindows(label: "settings-\(tab.rawValue)-b\(i)")
                                }
                            }
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                            KnotDebugSnapshot.captureVisibleWindows(label: "settings-\(tab.rawValue)-mid")
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                            KnotDebugSnapshot.captureVisibleWindows(label: "settings-\(tab.rawValue)")
                        }
                    }
                }
            }
        }

        // KNOT-HOOK: developer aid — Find inline edit flow (open -> type -> type -> cancel -> Cmd+Z) with stderr diagnostics
        // (only when both KNOT_DEBUG_SNAPSHOT_DIR and KNOT_DEBUG_EDIT_FLOW=1 are set)
        if KnotDebugSnapshot.directory != nil,
           ProcessInfo.processInfo.environment["KNOT_DEBUG_EDIT_FLOW"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.runDebugEditFlow()
            }
        }

        // KNOT-HOOK: developer aid — Find supplement flow (select first result -> enter supplement -> submit to AI -> log merged -> cancel without saving)
        if ProcessInfo.processInfo.environment["KNOT_DEBUG_SUPPLEMENT_FLOW"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.runDebugSupplementFlow()
            }
        }

        // KNOT-HOOK: developer aid — rebuild INDEX.md / AGENTS.md 1s after launch and log outcome to stderr
        if ProcessInfo.processInfo.environment["KNOT_DEBUG_REBUILD_INDEX"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self else { return }
                switch self.appState.knotController.rebuildIndex() {
                case .success(let count):
                    let line = "[KNOT-INDEX-DEBUG] rebuilt=\(count)\n"
                    try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
                case .failure(let error):
                    let line = "[KNOT-INDEX-DEBUG] error=\(error.localizedDescription)\n"
                    try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
                }
            }
        }

        // KNOT-HOOK: developer aid — enter Find, archive the first result, capture banner, then undo after 3s
        if ProcessInfo.processInfo.environment["KNOT_DEBUG_ARCHIVE_FIRST"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.runDebugArchiveFirstFlow()
            }
        }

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

            guard self.isPanelVisible else {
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

                if self.appState.knotFindController.isEditing {
                    if mods == .command, chars == "s", !hasIME {
                        self.appState.knotFindController.saveEditing()
                        return nil
                    }
                    // KNOT-HOOK: dispatch Cmd+Z / Cmd+Shift+Z exclusively to the current first responder's undoManager
                    if chars == "z", (mods == .command || mods == [.command, .shift]) {
                        self.performFirstResponderUndo(redo: mods.contains(.shift))
                        return nil
                    }
                    if mods.contains(.command), let chars, let textView = activeTextView {
                        switch chars {
                        case "a": textView.selectAll(nil); return nil
                        case "c": textView.copy(nil); return nil
                        case "v": textView.paste(nil); return nil
                        case "x": textView.cut(nil); return nil
                        default:
                            break
                        }
                    }
                    return event
                }

                // KNOT-HOOK: Find supplement mode key bindings (Cmd+Return AI merge, Cmd+Shift+Return direct append, standard text editing)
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
                    if chars == "z", (mods == .command || mods == [.command, .shift]) {
                        self.performFirstResponderUndo(redo: mods.contains(.shift))
                        return nil
                    }
                    if mods.contains(.command), let chars, let textView = activeTextView {
                        switch chars {
                        case "a": textView.selectAll(nil); return nil
                        case "c": textView.copy(nil); return nil
                        case "v": textView.paste(nil); return nil
                        case "x": textView.cut(nil); return nil
                        default:
                            break
                        }
                    }
                    return event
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
                            if self.appState.knotFindController.canCreateNoteFromEmptySearch {
                                self.appState.knotFindController.createNoteFromQuery()
                            } else {
                                self.appState.knotFindController.openSelected()
                            }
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

                // KNOT-HOOK: dispatch Cmd+Z / Cmd+Shift+Z exclusively to the current first responder's undoManager
                if chars == "z", (mods == .command || mods == [.command, .shift]) {
                    self.performFirstResponderUndo(redo: mods.contains(.shift))
                    return nil
                }

                if mods.contains(.command), let chars, let textView = activeTextView {
                    switch chars {
                    case "a": textView.selectAll(nil); return nil
                    case "v": textView.paste(nil); return nil
                    case "x": textView.cut(nil); return nil
                    default:
                        break
                    }
                }
                return event
            }

            // KNOT-HOOK: Backspace in empty first grilling field returns to composing; Return outside text editor in preview saves
            if mods.isEmpty {
                let activeTextView = self.panel.firstResponder as? NSTextView
                let hasIME = activeTextView?.hasMarkedText() ?? false
                if !hasIME {
                    if event.keyCode == 51,
                       case .grilling(let ctx) = self.appState.knotController.state,
                       self.appState.knotController.grillingFocusedIndex == 0,
                       (ctx.answers.first ?? "").isEmpty {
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

            if isReturnKey {
                if mods == [.command, .shift] {
                    self.appState.submitSecondary()
                    return nil
                }
                if mods == .command {
                    self.appState.submitPrimary()
                    return nil
                }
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

            // KNOT-HOOK: dispatch Cmd+Z / Cmd+Shift+Z strictly to the current first responder without fallback lookup
            if chars == "z", (mods == .command || mods == [.command, .shift]) {
                self.performFirstResponderUndo(redo: mods.contains(.shift))
                return nil
            }

            // KNOT-HOOK: prefer panel.firstResponder (NSTextView / field editor) so multi-field preview edits the active field
            let targetTextView: NSTextView? = (self.panel.firstResponder as? NSTextView)
                ?? self.panel.contentView.flatMap { self.findTextView(in: $0) }
            guard let textView = targetTextView else {
                return event
            }

            switch chars {
            case "a": textView.selectAll(nil); return nil
            case "c": textView.copy(nil); return nil
            case "v":
                // KNOT-HOOK: paste file URLs or images as attachments when composing in Knot mode
                let isLegacyAgentActive = self.knotSettings.config.enableLegacyAgentMode
                    && self.appState.captureMode == .agent
                if mods == .command, !isLegacyAgentActive, case .composing = self.appState.knotController.state {
                    self.handleComposingPaste(into: textView)
                    return nil
                }
                textView.paste(nil)
                return nil
            case "x": textView.cut(nil); return nil
            default: return event
            }
        }
    }

    // KNOT-HOOK: opening the app again (Finder, Spotlight, `open`) while it runs shows the panel;
    // a menu bar app otherwise gives no way back in when its icon is hidden or hard to find.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !isPanelVisible {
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
        appState.captureMode = .agent
        if !isPanelVisible {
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
        }
        if isPanelVisible {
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

    // KNOT-HOOK: current panel width (440 Capture / 680 Find) and entry guard for Find mode
    private var currentPanelWidth: CGFloat {
        appState.knotFindController.isActive
            ? KnotPanelShellView.findPanelWidth
            : KnotPanelShellView.panelWidth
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

    private func updatePanelSize(_ contentSize: CGSize) {
        // The SwiftUI size preference can arrive before the panel exists and is not re-sent
        // while unchanged, so remember it for showPanel().
        if contentSize.width > 0 && contentSize.height > 0 {
            lastContentSize = contentSize
        }
        guard let panel else { return }
        let rawWidth = contentSize.width > 0 ? contentSize.width : currentPanelWidth
        let targetWidth = min(max(ceil(rawWidth), 440), 680)
        let targetHeight = min(max(ceil(contentSize.height), 76), 760)
        var frame = panel.frame
        guard abs(frame.height - targetHeight) > 0.5 || abs(frame.width - targetWidth) > 0.5 else { return }

        let centerX = frame.midX
        let topY = frame.maxY
        frame.size.width = targetWidth
        frame.size.height = targetHeight
        frame.origin.x = round(centerX - targetWidth / 2)
        frame.origin.y = topY - targetHeight

        let screen = panel.screen
            ?? NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: centerX, y: topY)) })
            ?? NSScreen.main
        if let visibleFrame = screen?.visibleFrame {
            if frame.minX < visibleFrame.minX {
                frame.origin.x = visibleFrame.minX
            }
            if frame.maxX > visibleFrame.maxX {
                frame.origin.x = max(visibleFrame.minX, visibleFrame.maxX - frame.width)
            }
            if frame.minY < visibleFrame.minY {
                frame.origin.y = visibleFrame.minY
            }
            if frame.maxY > visibleFrame.maxY {
                frame.origin.y = visibleFrame.maxY - frame.height
            }
        }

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

    private func updateStatusItemIcon(for state: KnotFlowState? = nil) {
        guard let button = statusItem?.button else { return }
        let isPendingState: Bool
        switch state ?? appState.knotController.state {
        case .grilling, .preview:
            isPendingState = true
        case .composing, .thinking, .saving:
            isPendingState = false
        }
        let showPendingDot = !isPanelShownForStatusIcon && isPendingState
        button.image = KnotMark.menuBarImage(
            pending: showPendingDot,
            accessibilityDescription: knotSettings.t(.appName)
        )
    }

    private func showPanel() {
        // KNOT-HOOK: match KnotPanel frame autosave name and active mode width (440 Capture / 680 Find)
        let panelWidth = currentPanelWidth
        if !panel.setFrameUsingName("KnotPanel") {
            guard let button = statusItem.button,
                  let buttonWindow = button.window else { return }
            let buttonRect = button.convert(button.bounds, to: nil)
            let screenRect = buttonWindow.convertToScreen(buttonRect)
            let panelX = screenRect.midX - panelWidth / 2
            let panelY = screenRect.minY - 4
            panel.setFrameTopLeftPoint(NSPoint(x: panelX, y: panelY))
        }
        if lastContentSize.height > 0 {
            updatePanelSize(CGSize(width: panelWidth, height: lastContentSize.height))
        } else if let fittingSize = panel.contentView?.fittingSize, fittingSize.height > 0 {
            updatePanelSize(CGSize(width: panelWidth, height: fittingSize.height))
        } else {
            updatePanelSize(CGSize(width: panelWidth, height: panel.frame.height))
        }
        applyWindowCornerRadius(for: knotSettings.config.theme)

        isPanelShownForStatusIcon = true // KNOT-HOOK
        updateStatusItemIcon() // KNOT-HOOK

        // Activate the app so macOS dictation (Fn key) targets this window.
        // KNOT-HOOK: no switch to `.regular` here — it put a blank icon in the Dock on every open,
        // and the non-activating panel no longer needs the app to be active to show or take typing.
        NSApp.activate(ignoringOtherApps: true)

        panel.alphaValue = 0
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

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            panel.animator().alphaValue = 1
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
        stopOutsideDismissal() // KNOT-HOOK
        guard isPanelVisible else { return } // KNOT-HOOK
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
            self?.panel.orderOut(nil)
            self?.panel.alphaValue = 1
            // Revert to accessory so the dock icon disappears
            if self?.settingsWindow == nil { // KNOT-HOOK: keep .regular while settings window is open
                NSApp.setActivationPolicy(.accessory)
            }
        })
    }

    private func toggleDictation() {
        guard knotSettings.config.enableDictation else { return } // KNOT-HOOK: voice input off in settings
        if appState.knotFindController.isActive {
            appState.knotFindController.leave() // KNOT-HOOK: return to Capture mode before dictating
        }
        if !isPanelVisible {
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
    }

    @objc private func rebuildMemoryIndex() {
        appState.knotController.rebuildIndexWithToast()
        if !isPanelVisible {
            showPanel()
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

        let urlString = "https://github.com/deconrecon/knot-memo"
        var linkAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .paragraphStyle: paragraphStyle,
        ]
        if let url = URL(string: urlString) {
            linkAttributes[.link] = url
        }
        credits.append(NSAttributedString(string: urlString, attributes: linkAttributes))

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
        installMainMenu() // KNOT-HOOK: refresh menu titles if interface language changed
        let resolvedTab = resolveSettingsTab(explicitTab: tab)

        if let settingsWindow = settingsWindow {
            settingsWindow.title = knotSettings.t(.settingsTitle)
            updateSettingsWindowAppearance()
            if let tab, settingsWindowState?.selectedTab != tab {
                settingsWindowState?.selectedTab = tab
            }
            settingsWindow.makeKeyAndOrderFront(nil)
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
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

        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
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

    // KNOT-HOOK: handle Cmd+V in Knot composing mode (file URLs -> attachments, images -> PNG attachment, preserving text when both exist)
    private func handleComposingPaste(into textView: NSTextView) {
        let pasteboard = NSPasteboard.general

        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty {
            appState.knotController.importAttachments(from: urls)
            return
        }

        // Office apps and Numbers put a preview image next to copied text, so real text wins:
        // the image is kept only when there is no text, or the text is just a link
        // (browsers' "Copy Image" often adds the image URL).
        let text = (pasteboard.string(forType: .string) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let textIsOnlyLink = !text.contains(where: \.isWhitespace)
            && (text.hasPrefix("http://") || text.hasPrefix("https://"))
        if text.isEmpty || textIsOnlyLink, let pngData = extractPNGImageData(from: pasteboard) {
            appState.knotController.importPastedImage(data: pngData)
            return
        }

        textView.paste(nil)
    }

    // KNOT-HOOK: read PNG or convert TIFF image data from pasteboard to PNG
    private func extractPNGImageData(from pasteboard: NSPasteboard) -> Data? {
        if let png = pasteboard.data(forType: .png), !png.isEmpty {
            return png
        }
        if let tiff = pasteboard.data(forType: .tiff), !tiff.isEmpty {
            if let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                return png
            }
            if let image = NSImage(data: tiff),
               let fallbackTiff = image.tiffRepresentation,
               let rep = NSBitmapImageRep(data: fallbackTiff),
               let png = rep.representation(using: .png, properties: [:]) {
                return png
            }
        }
        return nil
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
    private func performFirstResponderUndo(redo: Bool) {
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

    // KNOT-HOOK: automated Find inline-edit debug flow (KNOT_DEBUG_SNAPSHOT_DIR + KNOT_DEBUG_EDIT_FLOW=1)
    private func runDebugEditFlow() {
        if !isPanelVisible {
            showPanel()
        }
        appState.knotFindController.enter()
        waitForDebugFindResultsAndStartEditFlow(attempt: 0)
    }

    private func waitForDebugFindResultsAndStartEditFlow(attempt: Int) {
        let find = appState.knotFindController
        let ready = find.hasLoadedSnapshot && !find.isLoading && !find.results.isEmpty
        if !ready && attempt < 30 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.waitForDebugFindResultsAndStartEditFlow(attempt: attempt + 1)
            }
            return
        }

        if !find.results.isEmpty {
            // KNOT-HOOK (debug): KNOT_DEBUG_EDIT_PICK=shortest edits the shortest note instead
            let pickShortest = ProcessInfo.processInfo.environment["KNOT_DEBUG_EDIT_PICK"] == "shortest"
            let longestIndex = find.results.enumerated().max { lhs, rhs in
                let lhsLen = find.entry(for: lhs.element.relativePath)?.note.body.utf16.count ?? 0
                let rhsLen = find.entry(for: rhs.element.relativePath)?.note.body.utf16.count ?? 0
                if lhsLen != rhsLen {
                    return pickShortest ? lhsLen > rhsLen : lhsLen < rhsLen
                }
                return lhs.offset > rhs.offset
            }?.offset ?? 0
            find.select(index: longestIndex)
            find.beginEditingSelected()
        }

        let insertRange = NSRange(location: NSNotFound, length: 0)
        let steps: [(TimeInterval, String, () -> Void)] = [
            (0.0, "edit-0-open", {}),
            (1.2, "edit-1-typed", { [weak self] in
                guard let self,
                      let contentView = self.panel.contentView,
                      let textView = self.findEditableTextView(in: contentView) else {
                    return
                }
                if self.panel.firstResponder !== textView {
                    self.panel.makeFirstResponder(textView)
                }
                let utf16Location = String(textView.string.prefix(10)).utf16.count
                textView.setSelectedRange(NSRange(location: utf16Location, length: 0))
                textView.insertText("【测试】", replacementRange: insertRange)
            }),
            (2.4, "edit-2-typed2", { [weak self] in
                guard let self,
                      let contentView = self.panel.contentView,
                      let textView = self.findEditableTextView(in: contentView) else {
                    return
                }
                if self.panel.firstResponder !== textView {
                    self.panel.makeFirstResponder(textView)
                }
                textView.insertText("【测试】", replacementRange: insertRange)
            }),
            (3.6, "edit-3-cancelled", { [weak self] in
                // Discard directly without two-Esc confirmation; never save.
                self?.appState.knotFindController.cancelEditing()
            }),
            (4.8, "edit-4-after-undo", { [weak self] in
                self?.performFirstResponderUndo(redo: false)
            }),
        ]

        for (delay, label, action) in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                action()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    self?.logDebugEditStep(label)
                    KnotDebugSnapshot.captureVisibleWindows(label: label)
                }
            }
        }
    }

    // KNOT-HOOK: automated Find supplement debug flow (KNOT_DEBUG_SUPPLEMENT_FLOW=1)
    private func runDebugSupplementFlow() {
        if !isPanelVisible {
            showPanel()
        }
        appState.knotFindController.enter()
        waitForDebugFindResultsAndStartSupplementFlow(attempt: 0)
    }

    private func waitForDebugFindResultsAndStartSupplementFlow(attempt: Int) {
        let find = appState.knotFindController
        let ready = find.hasLoadedSnapshot && !find.isLoading && !find.results.isEmpty
        if !ready && attempt < 30 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.waitForDebugFindResultsAndStartSupplementFlow(attempt: attempt + 1)
            }
            return
        }

        guard !find.results.isEmpty else {
            let line = "[KNOT-SUPPLEMENT-DEBUG] error=no find results\n"
            try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
            return
        }

        find.select(index: 0)
        find.beginSupplementSelected()
        find.updateSupplementInput("补充测试：明天下午三点和小王确认方案，地点改到二楼会议室")

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            KnotDebugSnapshot.captureVisibleWindows(label: "supplement-0-input")
            let find = self.appState.knotFindController
            find.onDebugSupplementAIOutcome = { [weak self] outcome in
                guard let self else { return }
                self.appState.knotFindController.onDebugSupplementAIOutcome = nil
                switch outcome {
                case .merged(let mergedBody):
                    let line = "[KNOT-SUPPLEMENT-DEBUG] merged=\(mergedBody)\n"
                    try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                        guard let self else { return }
                        KnotDebugSnapshot.captureVisibleWindows(label: "supplement-1-merged")
                        // Cancel editing without saving.
                        self.appState.knotFindController.cancelEditing()
                    }
                case .failed(let errorMessage):
                    let line = "[KNOT-SUPPLEMENT-DEBUG] error=\(errorMessage)\n"
                    try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
                }
            }
            find.submitSupplementToAI()
        }
    }

    // KNOT-HOOK: automated Find manual-archive + undo debug flow (KNOT_DEBUG_ARCHIVE_FIRST=1)
    private func runDebugArchiveFirstFlow() {
        if !isPanelVisible {
            showPanel()
        }
        appState.knotFindController.enter()
        waitForDebugFindResultsAndArchiveFirst(attempt: 0)
    }

    private func waitForDebugFindResultsAndArchiveFirst(attempt: Int) {
        let find = appState.knotFindController
        let ready = find.hasLoadedSnapshot && !find.isLoading && !find.results.isEmpty
        if !ready && attempt < 30 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.waitForDebugFindResultsAndArchiveFirst(attempt: attempt + 1)
            }
            return
        }

        guard let firstResult = find.results.first else {
            let line = "[KNOT-ARCHIVE-DEBUG] error=no find results\n"
            try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
            return
        }

        let targetPath = firstResult.relativePath
        find.select(index: 0)
        find.archive(relativePath: targetPath)
        let archivedLine = "[KNOT-ARCHIVE-DEBUG] archived=\(targetPath)\n"
        try? FileHandle.standardError.write(contentsOf: Data(archivedLine.utf8))

        if KnotDebugSnapshot.directory != nil {
            waitForManualArchiveBannerAndCapture(attempt: 0)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self else { return }
            self.appState.knotCleanupController.undoLastRun()
            let undoLine = "[KNOT-ARCHIVE-DEBUG] undo-called\n"
            try? FileHandle.standardError.write(contentsOf: Data(undoLine.utf8))
        }
    }

    private func waitForManualArchiveBannerAndCapture(attempt: Int) {
        let cleanup = appState.knotCleanupController
        if cleanup.showUndoNotice, cleanup.lastRun?.reason == .manual {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                KnotDebugSnapshot.captureVisibleWindows(label: "manual-archive-banner")
            }
            return
        }
        guard attempt < 25 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.waitForManualArchiveBannerAndCapture(attempt: attempt + 1)
        }
    }

    // KNOT-HOOK: write one stderr diagnostic line per step of the Find inline-edit debug flow
    private func logDebugEditStep(_ step: String) {
        let textView = panel?.contentView.flatMap { findEditableTextView(in: $0) }
        let selectedRangeStr = textView.map { NSStringFromRange($0.selectedRange()) } ?? "nil"
        let scrollView = textView?.enclosingScrollView
        let clipOriginYStr = scrollView.map { String(format: "%.1f", $0.contentView.bounds.origin.y) } ?? "nil"
        let textFrameHeightStr = textView.map { String(format: "%.1f", $0.frame.height) } ?? "nil"
        let scrollFrameHeightStr = scrollView.map { String(format: "%.1f", $0.frame.height) } ?? "nil"
        let bodyLengthStr = textView.map { "\($0.string.count)" } ?? "nil"
        let makeCount = CapturePanelTextView.makeNSViewCount
        let line = "[KNOT-EDIT-DEBUG] step=\(step) selectedRange=\(selectedRangeStr) clipOriginY=\(clipOriginYStr) textHeight=\(textFrameHeightStr) scrollHeight=\(scrollFrameHeightStr) bodyLength=\(bodyLengthStr) makeNSViewCount=\(makeCount) textFrame=\(textView.map { NSStringFromRect($0.frame) } ?? "nil") clipFlipped=\(scrollView?.contentView.isFlipped ?? false) usedRect=\(textView.flatMap { tv in tv.layoutManager.map { NSStringFromRect($0.usedRect(for: tv.textContainer!)) } } ?? "nil") containerSize=\(textView.flatMap { $0.textContainer.map { NSStringFromSize($0.containerSize) } } ?? "nil") inset=\(textView.map { NSStringFromSize($0.textContainerInset) } ?? "nil")"
        try? FileHandle.standardError.write(contentsOf: Data((line + "\n").utf8))
    }

    // KNOT-HOOK: find composing EditableTextView specifically (ignoring NSTextField field editors)
    private func findEditableTextView(in view: NSView) -> EditableTextView? {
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
