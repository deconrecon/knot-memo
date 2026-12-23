// KNOT-HOOK: developer-only flows, started at launch by KNOT_DEBUG_* environment variables.
// They drive the real panel and settings window, so behavior can be checked without UI scripting.

import AppKit
import KnotCore

extension AppDelegate {
    func startDebugFlowsIfRequested() {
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

        // KNOT-HOOK: developer aid — Find history flow (preview -> history -> Down -> Return -> Cmd+Return -> history again -> Esc)
        // (only when both KNOT_DEBUG_SNAPSHOT_DIR and KNOT_DEBUG_HISTORY_FLOW=1 are set; restores for real)
        if KnotDebugSnapshot.directory != nil,
           ProcessInfo.processInfo.environment["KNOT_DEBUG_HISTORY_FLOW"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.runDebugHistoryFlow()
            }
        }

        // KNOT-HOOK: developer aid — rebuild INDEX.md / AGENTS.md 1s after launch and log outcome to stderr
        if ProcessInfo.processInfo.environment["KNOT_DEBUG_REBUILD_INDEX"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self else { return }
                Task { @MainActor in
                    switch await self.appState.knotController.rebuildIndex() {
                    case .success(let count):
                        let line = "[KNOT-INDEX-DEBUG] rebuilt=\(count)\n"
                        try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
                    case .failure(let error):
                        let line = "[KNOT-INDEX-DEBUG] error=\(error.localizedDescription)\n"
                        try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
                    }
                }
            }
        }

        // KNOT-HOOK: developer aid — enter Find, archive the first result, capture banner, then undo after 3s
        if ProcessInfo.processInfo.environment["KNOT_DEBUG_ARCHIVE_FIRST"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.runDebugArchiveFirstFlow()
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

    // KNOT-HOOK: automated Find history debug flow (KNOT_DEBUG_SNAPSHOT_DIR + KNOT_DEBUG_HISTORY_FLOW=1)
    private func runDebugHistoryFlow() {
        if !isPanelVisible {
            showPanel()
        }
        appState.knotFindController.enter()
        waitForDebugFindResultsAndStartHistoryFlow(attempt: 0)
    }

    private func waitForDebugFindResultsAndStartHistoryFlow(attempt: Int) {
        let find = appState.knotFindController
        let ready = find.hasLoadedSnapshot && !find.isLoading && !find.results.isEmpty
        if !ready && attempt < 30 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.waitForDebugFindResultsAndStartHistoryFlow(attempt: attempt + 1)
            }
            return
        }

        guard let index = find.results.firstIndex(where: { find.lastChangedDate(for: $0.relativePath) != nil }) else {
            try? FileHandle.standardError.write(contentsOf: Data("[KNOT-HISTORY-DEBUG] error=no memory with history\n".utf8))
            return
        }
        find.select(index: index)

        // Keys go through NSApp so AppDelegate's key monitor and EscapeKeyMonitor are exercised too.
        let steps: [(String, () -> Void)] = [
            ("history-0-preview", {}),
            ("history-1-open", { find.beginHistorySelected() }), // the link has no key
            ("history-2-second", { [weak self] in self?.sendDebugKey(125, "\u{F701}", [.numericPad, .function]) }),
            ("history-3-return", { [weak self] in self?.sendDebugKey(36, "\r") }),
            ("history-4-restored", { [weak self] in self?.sendDebugKey(36, "\r", .command) }),
            ("history-5-reopened", { find.beginHistorySelected() }),
            ("history-6-closed", { [weak self] in self?.sendDebugKey(53, "\u{1b}") }),
        ]
        for (step, (label, action)) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(step) * 1.2) { [weak self] in
                if step > 0, self?.panel.isKeyWindow == false {
                    self?.panel.makeKey()
                }
                action()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    self?.logDebugHistoryStep(step)
                    KnotDebugSnapshot.captureVisibleWindows(label: label)
                }
            }
        }
    }

    private func sendDebugKey(_ keyCode: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) {
        func send(_ type: NSEvent.EventType) {
            guard let event = NSEvent.keyEvent(
                with: type,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: keyCode
            ) else {
                return
            }
            NSApp.sendEvent(event)
        }
        send(.keyDown)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            send(.keyUp)
        }
    }

    private func logDebugHistoryStep(_ step: Int) {
        let find = appState.knotFindController
        let history = find.historyState
        let toast = find.toastMessage == nil ? "-" : (find.toastIsError ? "error" : "ok")
        let line = "[KNOT-HISTORY-DEBUG] step=\(step) key=\(panel.isKeyWindow) visible=\(isPanelVisible) "
            + "open=\(history != nil) selected=\(history.map { String($0.selectedIndex) } ?? "-") "
            + "versions=\(history?.versions.count ?? 0) canRestore=\(find.canRestoreSelectedVersion) toast=\(toast)\n"
        try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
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
        // Entering the supplement view reloads the memory from disk first, so type a moment later.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            find.updateSupplementInput("补充测试：明天下午三点和小王确认方案，地点改到二楼会议室")
        }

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
}
