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
    let appState = AppState()
    private let knotSettings = KnotSettingsStore.shared // KNOT-HOOK
    private var appearanceObserver: AnyCancellable? // KNOT-HOOK
    private let hotkeyManager = HotkeyManager()
    private let transcriptionService = MacOSDictationService()
    private let escapeMonitor = EscapeKeyMonitor()
    private var editKeyMonitor: Any?

    private var isPanelVisible: Bool { panel?.isVisible ?? false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppSettings.migrateLegacyDefaultsIfNeeded()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            // KNOT-HOOK: use SF Symbol "link" placeholder and localized accessibility description
            let icon = NSImage(
                systemSymbolName: "link",
                accessibilityDescription: knotSettings.t(.appName)
            )
            icon?.isTemplate = true
            icon?.accessibilityDescription = knotSettings.t(.appName)
            button.image = icon
            button.action = #selector(togglePanel)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        // KNOT-HOOK: mount KnotPanelView (420pt wide) as panel root
        let hostingController = NSHostingController(
            rootView: KnotPanelView(
                appState: appState,
                controller: appState.knotController,
                settings: knotSettings,
                onToggleDictation: { [weak self] in
                    self?.toggleDictation()
                },
                onOpenSettings: { [weak self] in
                    self?.openSettings()
                }
            )
        )

        panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 140),
            // KNOT-HOOK: non-activating panel, like Spotlight-style launchers. On recent macOS a click on
            // a menu bar item no longer lets the app activate, and a regular panel then stays hidden
            // (hidesOnDeactivate) — this one shows and takes typing without activating the app.
            styleMask: [.resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.hidesOnDeactivate = false // KNOT-HOOK
        panel.isOpaque = false
        panel.backgroundColor = .windowBackgroundColor // KNOT-HOOK: light panel appearance
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        // KNOT-HOOK: panel and settings follow the Appearance setting (system / light / dark)
        appearanceObserver = knotSettings.$config
            .map(\.appearance)
            .removeDuplicates()
            .sink { appearance in
                switch appearance {
                case .system: NSApp.appearance = nil
                case .light: NSApp.appearance = NSAppearance(named: .aqua)
                case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
                }
            }
        panel.minSize = NSSize(width: 420, height: 110)
        panel.maxSize = NSSize(width: 420, height: 760)
        panel.contentViewController = hostingController
        panel.setFrameAutosaveName("KnotPanel")

        // Round the entire window frame
        if let frameView = panel.contentView?.superview {
            frameView.wantsLayer = true
            frameView.layer?.cornerRadius = 24
            frameView.layer?.cornerCurve = .continuous
            frameView.layer?.masksToBounds = true
        }

        transcriptionService.delegate = self
        // KNOT-HOOK: bind dictation language, settings hooks, and first-launch setup
        transcriptionService.localeIdentifierProvider = { [weak self] in
            self?.knotSettings.effectiveTranscriptionLocaleIdentifier ?? "zh-CN"
        }
        appState.knotController.onOpenSettings = { [weak self] in
            self?.openSettings()
        }
        knotSettings.onLanguageChanged = { [weak self] _ in
            guard let self else { return }
            self.statusItem.button?.image?.accessibilityDescription = self.knotSettings.t(.appName)
            self.settingsWindow?.title = self.knotSettings.t(.settingsTitle)
        }
        knotSettings.onHotkeySettingsChanged = { [weak self] in
            guard let self else { return }
            self.hotkeyManager.register(
                primaryPreset: self.knotSettings.config.primaryHotkey,
                enableAgentMode: self.knotSettings.config.enableLegacyAgentMode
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

        // Add Edit menu so copy/paste/cut work in text fields
        let mainMenu = NSMenu()
        let editMenuItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        NSApp.mainMenu = mainMenu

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
            enableAgentMode: knotSettings.config.enableLegacyAgentMode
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
                self?.openSettings()
            }
        } else if !launchedAsLoginItem {
            DispatchQueue.main.async { [weak self] in
                self?.showPanel()
            }
        }

        escapeMonitor.onTap = { [weak self] in
            self?.hidePanel()
        }
        escapeMonitor.onHold = { [weak self] in
            guard let self = self else { return }
            Task { @MainActor in
                self.appState.isDiscardHolding = false
                self.appState.discardSession()
            }
        }
        escapeMonitor.onHoldStart = { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard let self = self, self.escapeMonitor.isHolding else { return }
                self.appState.isDiscardHolding = true
            }
        }
        escapeMonitor.onHoldCancel = { [weak self] in
            Task { @MainActor in
                self?.appState.isDiscardHolding = false
            }
        }
        escapeMonitor.start()

        // Local event monitor: intercept Cmd+key events at the NSApplication level
        // and route directly to the NSTextView. This fires before the view hierarchy
        // dispatch, so NSHostingView cannot swallow the events.
        editKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self,
                  self.isPanelVisible,
                  !(self.settingsWindow?.isKeyWindow ?? false) else {
                return event
            }

            let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
            guard mods.contains(.command) else {
                return event
            }

            let isReturnKey = event.keyCode == 36
                || event.keyCode == 76
                || event.charactersIgnoringModifiers == "\r"
                || event.charactersIgnoringModifiers == "\n"
                || event.charactersIgnoringModifiers == "\u{03}"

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

            // KNOT-HOOK: route Cmd+K (skip grilling) and Cmd+R (regenerate preview) to Knot
            if mods == .command {
                if chars == "k", case .grilling = self.appState.knotController.state {
                    self.appState.knotController.handleCommandK()
                    return nil
                }
                if chars == "r", case .preview = self.appState.knotController.state {
                    self.appState.knotController.handleCommandR()
                    return nil
                }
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
            case "v": textView.paste(nil); return nil
            case "x": textView.cut(nil); return nil
            case "z":
                if mods.contains(.shift) {
                    textView.undoManager?.redo()
                } else {
                    textView.undoManager?.undo()
                }
                return nil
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

    private func showPanel() {
        // KNOT-HOOK: match KnotPanel frame autosave name and 420pt default width
        if !panel.setFrameUsingName("KnotPanel") {
            guard let button = statusItem.button,
                  let buttonWindow = button.window else { return }
            let buttonRect = button.convert(button.bounds, to: nil)
            let screenRect = buttonWindow.convertToScreen(buttonRect)
            let panelWidth: CGFloat = 420
            let panelX = screenRect.midX - panelWidth / 2
            let panelY = screenRect.minY - 4
            panel.setFrameTopLeftPoint(NSPoint(x: panelX, y: panelY))
        }

        // Activate the app so macOS dictation (Fn key) targets this window.
        // KNOT-HOOK: no switch to `.regular` here — it put a blank icon in the Dock on every open,
        // and the non-activating panel no longer needs the app to be active to show or take typing.
        NSApp.activate(ignoringOtherApps: true)

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        appState.openCount += 1
        appState.resetIdle()

        // Make the NSTextView the first responder for Fn dictation support
        DispatchQueue.main.async { [weak self] in
            guard let self = self,
                  let contentView = self.panel.contentView,
                  let textView = self.findTextView(in: contentView) else { return }
            self.panel.makeFirstResponder(textView)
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

    private func hidePanel() {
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
            NSApp.setActivationPolicy(.accessory)
        })
    }

    private func toggleDictation() {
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
        menu.addItem(NSMenuItem(title: knotSettings.t(.menuSettings), action: #selector(openSettings), keyEquivalent: ","))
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

    @objc private func openSettings() {
        if let settingsWindow = settingsWindow {
            settingsWindow.title = knotSettings.t(.settingsTitle) // KNOT-HOOK
            settingsWindow.makeKeyAndOrderFront(nil)
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        // KNOT-HOOK: mount KnotSettingsView with localized window title
        let window = NSWindow(
            contentViewController: NSHostingController(
                rootView: KnotSettingsView(
                    settings: knotSettings,
                    controller: appState.knotController
                )
            )
        )
        window.title = knotSettings.t(.settingsTitle)
        window.styleMask = [.titled, .closable, .resizable]
        window.setContentSize(NSSize(width: 540, height: 620))
        window.center()
        window.delegate = self
        settingsWindow = window

        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === settingsWindow {
            settingsWindow = nil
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
