import AppKit
import KnotCore
import SwiftUI
import UniformTypeIdentifiers

private struct KnotPanelSizePreferenceKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next.width > 0 && next.height > 0 {
            value = next
        }
    }
}

private struct KnotOrganizeButtonAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// Lightweight in-memory image cache for attachment thumbnails so typing doesn't re-decode disk files
/// while still resolving synchronously on the first frame (including offscreen debug gallery renders).
enum KnotAttachmentImageCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 64
        return c
    }()

    static func image(at url: URL) -> NSImage? {
        let path = url.path
        guard FileManager.default.fileExists(atPath: path) else {
            cache.removeObject(forKey: path as NSString)
            return nil
        }
        if let cached = cache.object(forKey: path as NSString) {
            return cached
        }
        guard let loaded = NSImage(contentsOf: url) else {
            return nil
        }
        cache.setObject(loaded, forKey: path as NSString)
        return loaded
    }
}

/// Main floating panel for Knot covering Capture (440pt) and Find (680pt) modes.
struct KnotPanelView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var controller: KnotFlowController
    @ObservedObject var findController: KnotFindController
    @ObservedObject var cleanupController: KnotCleanupController
    @ObservedObject var settings: KnotSettingsStore

    var onToggleDictation: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenLibrarySettings: (() -> Void)?
    var onCommitMarkedText: (() -> String?)? = nil
    var onContentSizeChange: ((CGSize) -> Void)?

    @State private var textInput: String = ""

    private var isLegacyAgentActive: Bool {
        settings.config.enableLegacyAgentMode && appState.captureMode == .agent
    }

    private var isComposingState: Bool {
        if case .composing = controller.state { return true }
        return false
    }

    var body: some View {
        KnotPanelShellView(
            controller: controller,
            findController: findController,
            cleanupController: cleanupController,
            settings: settings,
            textInput: $textInput,
            isLegacyAgentActive: isLegacyAgentActive,
            isDictating: appState.isDictating,
            isFinalizingDictation: appState.isFinalizingDictation,
            audioLevel: appState.audioLevel,
            isDragOver: appState.isDragOver,
            isDiscardHolding: appState.isDiscardHolding,
            fallbackToastMessage: appState.toastMessage,
            fallbackToastIsError: appState.toastIsError,
            isPanelPinned: appState.isPanelPinned, // KNOT-HOOK
            onToggleDictation: onToggleDictation,
            onOpenSettings: onOpenSettings,
            onOpenLibrarySettings: onOpenLibrarySettings,
            onDismissPanel: { appState.onDismiss?() },
            onTogglePin: { appState.isPanelPinned.toggle() }, // KNOT-HOOK
            onSwitchToAgentMode: {
                findController.leave()
                appState.captureMode = .agent
            },
            onSwitchToKnotMode: { appState.captureMode = .vault },
            onSubmitAgentPrimary: { appState.submitPrimary() },
            onSubmitPrimary: { appState.submitPrimary() },
            onSubmitSecondary: { appState.submitSecondary() },
            onCommitPendingInput: { commitPendingInput() },
            onContentSizeChange: onContentSizeChange
        )
        .onDrop(of: [.fileURL, .url], isTargeted: $appState.isDragOver) { providers in
            guard !findController.isActive else { return false }
            return handleDrop(providers)
        }
        .onAppear {
            syncInitialInput()
        }
        .onChange(of: textInput) { _, newValue in
            if currentAppStateText() != newValue {
                appState.updateText(newValue)
            }
            if !isLegacyAgentActive, case .composing(let ctx) = controller.state, ctx.rawInput != newValue {
                controller.send(.updateInput(newValue))
            }
        }
        .onChange(of: appState.currentSession.items) { _, _ in
            let latest = currentAppStateText()
            if latest != textInput {
                textInput = latest
            }
            if !isLegacyAgentActive, case .composing(let ctx) = controller.state, ctx.rawInput != latest {
                controller.send(.updateInput(latest))
            }
        }
        .onChange(of: controller.state) { _, newState in
            switch newState {
            case .composing(let ctx):
                if ctx.rawInput != textInput {
                    textInput = ctx.rawInput
                }
            case .thinking, .grilling, .preview, .saving:
                appState.pauseIdle()
            }
        }
        .onChange(of: findController.isActive) { _, active in
            if active {
                appState.pauseIdle()
            } else {
                appState.resetIdle()
            }
        }
        .onChange(of: appState.isDragOver) { _, isDragging in
            if isDragging {
                appState.pauseIdle()
            } else if !findController.isActive {
                appState.resetIdle()
            }
        }
    }

    private func syncInitialInput() {
        if case .composing(let ctx) = controller.state {
            if !ctx.rawInput.isEmpty {
                textInput = ctx.rawInput
                if currentAppStateText() != ctx.rawInput {
                    appState.updateText(ctx.rawInput)
                }
            } else {
                let existing = currentAppStateText()
                if !existing.isEmpty {
                    textInput = existing
                    controller.send(.updateInput(existing))
                }
            }
        }
    }

    private func commitPendingInput() {
        let committed = onCommitMarkedText?()
        guard !findController.isActive else { return }
        if isLegacyAgentActive {
            if let committed {
                if textInput != committed {
                    textInput = committed
                }
                appState.updateText(committed)
            }
        } else if case .composing = controller.state, let committed {
            if textInput != committed {
                textInput = committed
            }
            appState.updateText(committed)
            controller.send(.updateInput(committed))
        }
    }

    private func currentAppStateText() -> String {
        for item in appState.currentSession.items {
            if case .text(let content) = item { return content }
        }
        return ""
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !findController.isActive else { return false }
        let canAcceptFiles = !isLegacyAgentActive && controller.canAcceptAttachments
        let canAcceptLinks = isLegacyAgentActive || isComposingState
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                guard canAcceptFiles else { continue }
                accepted = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, url.isFileURL else { return }
                    Task { @MainActor in
                        guard !findController.isActive,
                              !isLegacyAgentActive,
                              controller.canAcceptAttachments else { return }
                        controller.importAttachments(from: [url])
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                guard canAcceptLinks else { continue }
                accepted = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url,
                          url.scheme == "http" || url.scheme == "https" else { return }
                    Task { @MainActor in
                        guard !findController.isActive,
                              (isLegacyAgentActive || isComposingState) else { return }
                        let linkString = url.absoluteString
                        if textInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            textInput = linkString
                        } else {
                            textInput += "\n" + linkString
                        }
                    }
                }
            }
        }
        return accepted
    }
}

/// Shared panel shell used by both the live app (`KnotPanelView`) and offscreen `KnotDebugGallery`.
struct KnotPanelShellView: View {
    static let panelWidth: CGFloat = 440
    static let findPanelWidth: CGFloat = 680
    static let maxPanelHeight: CGFloat = 760

    @ObservedObject var controller: KnotFlowController
    @ObservedObject var findController: KnotFindController
    @ObservedObject var cleanupController: KnotCleanupController
    @ObservedObject var settings: KnotSettingsStore
    @Binding var textInput: String

    var isLegacyAgentActive: Bool = false
    var isDictating: Bool = false
    var isFinalizingDictation: Bool = false
    var audioLevel: Float = 0
    var isDragOver: Bool = false
    var isDiscardHolding: Bool = false
    var fallbackToastMessage: String? = nil
    var fallbackToastIsError: Bool = false
    var isPanelPinned: Bool = false // KNOT-HOOK

    // Static overrides for deterministic offscreen gallery captures
    var fixedThinkingElapsed: Double? = nil
    var forcedGrillingFocusIndex: Int? = nil
    var forceShowModelTooltip: Bool = false

    var onToggleDictation: (() -> Void)? = nil
    var onOpenSettings: (() -> Void)? = nil
    var onOpenLibrarySettings: (() -> Void)? = nil
    var onDismissPanel: (() -> Void)? = nil
    var onTogglePin: (() -> Void)? = nil // KNOT-HOOK
    var onSwitchToAgentMode: (() -> Void)? = nil
    var onSwitchToKnotMode: (() -> Void)? = nil
    var onSubmitAgentPrimary: (() -> Void)? = nil
    var onSubmitPrimary: (() -> Void)? = nil
    var onSubmitSecondary: (() -> Void)? = nil
    var onCommitPendingInput: (() -> Void)? = nil
    var onContentSizeChange: ((CGSize) -> Void)? = nil

    @Environment(\.knotSolidGlassFallback) private var solidGlassFallback

    @State private var micHover: Bool = false
    @State private var composingLayoutRevision: Int = 0 // KNOT-HOOK: bumps while an input method composes
    @State private var isModelTooltipVisible: Bool = false
    @State private var modelTooltipHoverTask: Task<Void, Never>? = nil
    @State private var thinkingStartedAt: Date = Date()

    private var theme: KnotTheme {
        KnotTheme.resolve(settings.config.theme)
    }

    private var isFindActive: Bool {
        !isLegacyAgentActive && findController.isActive
    }

    private var activePanelWidth: CGFloat {
        isFindActive ? Self.findPanelWidth : Self.panelWidth
    }

    private var isThinkingOrSaving: Bool {
        guard !isLegacyAgentActive && !isFindActive else { return false }
        switch controller.state {
        case .thinking, .saving: return true
        default: return false
        }
    }

    private var isComposingState: Bool {
        if case .composing = controller.state { return true }
        return false
    }

    var body: some View {
        let canAcceptDrop = !isFindActive && (isLegacyAgentActive || controller.canAcceptAttachments || isComposingState)
        let showDragHighlight = isDragOver && canAcceptDrop
        VStack(spacing: 0) {
            cleanupBanner
            toastBanner

            if isLegacyAgentActive {
                legacyAgentHeader
            }

            mainContentSection

            if !theme.usesCardShell {
                if isThinkingOrSaving {
                    KnotProgressTrack()
                } else {
                    Rectangle()
                        .fill(theme.line)
                        .frame(height: 1)
                }
            }

            footerBar
        }
        .frame(width: activePanelWidth)
        .frame(maxHeight: Self.maxPanelHeight)
        .fixedSize(horizontal: false, vertical: true)
        .overlayPreferenceValue(KnotOrganizeButtonAnchorKey.self) { anchor in
            GeometryReader { proxy in
                if shouldShowModelTooltip, let anchor {
                    KnotTooltipPositionLayout(anchorRect: proxy[anchor]) {
                        modelInfoTooltip
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
            .allowsHitTesting(false)
        }
        .background(panelBackdrop)
        .clipShape(RoundedRectangle(cornerRadius: theme.outerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: theme.outerRadius, style: .continuous)
                .strokeBorder(
                    showDragHighlight ? theme.accent : theme.line,
                    lineWidth: showDragHighlight ? 2 : 1
                )
        )
        .background(
            GeometryReader { proxy in
                Color.clear
                    .preference(key: KnotPanelSizePreferenceKey.self, value: proxy.size)
            }
        )
        .onPreferenceChange(KnotPanelSizePreferenceKey.self) { size in
            onContentSizeChange?(size)
        }
        .environment(\.knotTheme, theme)
        .environment(\.knotCommitPendingInput, onCommitPendingInput ?? {})
        .onAppear {
            if case .thinking = controller.state {
                thinkingStartedAt = Date()
            }
        }
        .onDisappear {
            cancelModelTooltipHover()
        }
        .onChange(of: controller.state) { _, newState in
            if case .thinking = newState {
                thinkingStartedAt = Date()
            }
            if case .composing = newState {
                // keep hover state as-is
            } else {
                cancelModelTooltipHover()
            }
        }
        .onChange(of: isLegacyAgentActive) { _, active in
            if active {
                cancelModelTooltipHover()
            }
        }
        .onChange(of: findController.isActive) { _, active in
            if active {
                cancelModelTooltipHover()
            }
        }
    }

    // MARK: - Backdrop & Card Shell

    @ViewBuilder
    private var panelBackdrop: some View {
        if theme.usesVisualEffectBackground && !solidGlassFallback {
            KnotVisualEffectBackground()
        } else {
            theme.panel
        }
    }

    @ViewBuilder
    private var mainContentSection: some View {
        if isLegacyAgentActive {
            wrapContentIfCardShell {
                composingArea(attachments: [])
            }
        } else if isFindActive {
            KnotFindView(
                findController: findController,
                settings: settings,
                onOpenLibrarySettings: onOpenLibrarySettings ?? onOpenSettings
            )
        } else {
            switch controller.state {
            case .composing(let ctx):
                wrapContentIfCardShell {
                    composingArea(attachments: ctx.attachments)
                }

            case .thinking(let ctx):
                wrapContentIfCardShell(includeProgressTrack: true) {
                    readonlyInputArea(text: ctx.rawInput)
                }

            case .grilling(let ctx):
                wrapContentIfCardShell {
                    KnotQuestionsView(
                        context: ctx,
                        controller: controller,
                        settings: settings,
                        forcedHighlightIndex: forcedGrillingFocusIndex
                    )
                }

            case .preview(let ctx):
                // KnotPreviewView handles its own Clear white-card vs flat padding split
                // because Clear puts chips & Save button on the outer shell beneath the card.
                KnotPreviewView(
                    context: ctx,
                    controller: controller,
                    settings: settings
                )

            case .saving(let ctx):
                wrapContentIfCardShell(includeProgressTrack: true) {
                    let displayText = ctx.draft.rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? ctx.draft.title
                        : ctx.draft.rawInput
                    readonlyInputArea(text: displayText)
                }
            }
        }
    }

    @ViewBuilder
    private func wrapContentIfCardShell<Content: View>(
        includeProgressTrack: Bool = false,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if theme.usesCardShell {
            VStack(spacing: 0) {
                content()
                    .padding(.top, 14)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if includeProgressTrack {
                    KnotProgressTrack()
                }
            }
            .background(
                RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                    .fill(theme.surface)
            )
            .clipShape(RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                    .strokeBorder(theme.line, lineWidth: 0.5)
            )
            .padding(.top, 6)
            .padding(.horizontal, 6)
        } else {
            content()
                .padding(.top, 17)
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Composing & Thinking/Saving Content

    private func composingArea(attachments: [AttachmentRef]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // KNOT-HOOK: the text view draws its own placeholder (aligned with typed text, hidden while
            // an input method composes) and re-measures its height as marked text changes.
            CapturePanelTextView(
                text: $textInput,
                fontSize: 15,
                lineHeightMultiple: 1.55,
                minLines: 1,
                maxLines: 10,
                textColor: theme.textNS,
                insertionPointColor: theme.accentNS,
                placeholder: settings.t(.inputPlaceholder),
                placeholderColor: theme.text2NS,
                layoutRevision: composingLayoutRevision,
                onLayoutInvalidated: { composingLayoutRevision &+= 1 }
            )
            .frame(maxWidth: .infinity)

            if !attachments.isEmpty {
                KnotFlowChipsLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(attachments, id: \.relativePath) { ref in
                        attachmentItemView(ref)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func attachmentItemView(_ ref: AttachmentRef) -> some View {
        if ref.isImage,
           let rootURL = settings.rootDirectoryURL,
           let image = KnotAttachmentImageCache.image(
               at: rootURL.appendingPathComponent(ref.relativePath, isDirectory: false)
           ) {
            KnotAttachmentThumbnailView(
                image: image,
                removeHelp: settings.t(.removeAttachmentHelp),
                onRemove: { controller.send(.removeAttachment(ref)) }
            )
        } else {
            attachmentChip(ref)
        }
    }

    private func attachmentChip(_ ref: AttachmentRef) -> some View {
        HStack(spacing: 5) {
            Image(systemName: ref.isImage ? "photo" : "doc")
                .font(.system(size: 11))
                .foregroundColor(theme.text2)
            Text(ref.originalFilename)
                .font(.system(size: 11.5))
                .foregroundColor(theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 160, alignment: .leading)
            Button(action: { controller.send(.removeAttachment(ref)) }) {
                Text(verbatim: "×")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(theme.text2)
            }
            .buttonStyle(.plain)
            .help(settings.t(.removeAttachmentHelp))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .knotChipStyle()
    }

    private func readonlyInputArea(text: String) -> some View {
        let display = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return ScrollView {
            Text(display.isEmpty ? settings.t(.inputPlaceholder) : display)
                .font(.system(size: 15))
                .lineSpacing(15 * 0.55)
                .foregroundColor(theme.text2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxHeight: 240)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Top Banners

    @ViewBuilder
    private var cleanupBanner: some View {
        if !isLegacyAgentActive {
            if !cleanupController.pendingConfirmation.isEmpty {
                let entries = cleanupController.pendingConfirmation
                let previewEntries = Array(entries.prefix(5))
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(settings.tf(.cleanupConfirmPrompt, entries.count))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundColor(theme.text)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Spacer(minLength: 6)

                            Button(action: { cleanupController.confirmPendingArchive() }) {
                                Text(settings.t(.cleanupActionArchiveAll))
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(theme.accent)
                            }
                            .buttonStyle(.plain)
                            .fixedSize()

                            Button(action: { cleanupController.postponePendingArchive() }) {
                                Text(settings.t(.cleanupActionLater))
                                    .font(.system(size: 12))
                                    .foregroundColor(theme.text2)
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(previewEntries, id: \.relativePath) { entry in
                                let trimmedTitle = entry.note.title.trimmingCharacters(in: .whitespacesAndNewlines)
                                let title = trimmedTitle.isEmpty ? settings.t(.untitledNote) : trimmedTitle
                                Text(verbatim: "• \(title)")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(theme.text2)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            if entries.count > 5 {
                                Text(settings.tf(.cleanupMoreItems, entries.count))
                                    .font(.system(size: 11.5))
                                    .foregroundColor(theme.text2)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.chipBg)

                    Rectangle()
                        .fill(theme.line)
                        .frame(height: 1)
                }
            } else if cleanupController.showUndoNotice,
                      let run = cleanupController.lastRun,
                      !run.items.isEmpty {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text(archiveUndoNoticeText(for: run))
                            .font(.system(size: 12.5))
                            .foregroundColor(theme.text)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 6)

                        Button(action: { cleanupController.undoLastRun() }) {
                            Text(settings.t(.menuUndo))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(theme.accent)
                        }
                        .buttonStyle(.plain)
                        .fixedSize()

                        Button(action: { cleanupController.dismissUndoNotice() }) {
                            Text(verbatim: "×")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(theme.text2)
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(settings.t(.cleanupDismissHelp))
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(theme.chipBg)

                    Rectangle()
                        .fill(theme.line)
                        .frame(height: 1)
                }
            }
        }
    }

    private func archiveUndoNoticeText(for run: ArchiveRunResult) -> String {
        switch run.reason {
        case .manual:
            if run.items.count == 1, let first = run.items.first {
                let trimmedTitle = first.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = trimmedTitle.isEmpty ? settings.t(.untitledNote) : trimmedTitle
                return settings.tf(.cleanupManualArchivedOne, title)
            }
            return settings.tf(.cleanupManualArchivedCount, run.items.count)
        case .expired:
            return settings.tf(.cleanupArchivedNotice, run.items.count)
        }
    }

    @ViewBuilder
    private var toastBanner: some View {
        if let message = activeToastMessage {
            let isSavedNotice = !isFindActive && !activeToastIsError && controller.lastSavedRelativePath != nil
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    if activeToastIsError {
                        Circle()
                            .fill(theme.accent)
                            .frame(width: 6, height: 6)
                    }

                    Text(message)
                        .font(.system(size: 12.5))
                        .foregroundColor(theme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 6)

                    if isSavedNotice {
                        Button(action: { controller.revealLastSavedInFinder() }) {
                            Text(settings.t(.actionRevealInFinder))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(theme.accent)
                        }
                        .buttonStyle(.plain)
                        .help(settings.t(.hintClickToRevealInFinder))
                    }

                    let showSettingsAction = isFindActive
                        ? findController.showOpenSettingsHint
                        : controller.showOpenSettingsHint
                    if showSettingsAction {
                        Button(action: {
                            if isFindActive {
                                (onOpenLibrarySettings ?? onOpenSettings)?()
                            } else {
                                onOpenSettings?()
                            }
                        }) {
                            Text(settings.t(.actionOpenSettings))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(theme.accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(theme.chipBg)

                Rectangle()
                    .fill(theme.line)
                    .frame(height: 1)
            }
        }
    }

    private var legacyAgentHeader: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 11.5))
                    .foregroundColor(theme.accent)
                Text(settings.t(.agentModeBanner))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(theme.text)
                Spacer()
                Button(action: { onSwitchToKnotMode?() }) {
                    Text(settings.t(.switchToKnotMode))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(theme.accent)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(theme.chipBg)

            Rectangle()
                .fill(theme.line)
                .frame(height: 1)
        }
    }

    // MARK: - Unified Footer Bar (32pt)

    private var footerBar: some View {
        HStack(spacing: 10) {
            if isLegacyAgentActive {
                legacyAgentFooter
            } else if isFindActive {
                findFooter
            } else {
                switch controller.state {
                case .composing:
                    composingFooter
                case .thinking:
                    thinkingFooter
                case .grilling(let ctx):
                    grillingFooter(context: ctx)
                case .preview:
                    previewFooter
                case .saving:
                    savingFooter
                }
            }

            pinFooterControl // KNOT-HOOK
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(theme.bar)
    }

    // KNOT-HOOK: pin toggle shown at the far right of footerBar in every panel state
    private var pinFooterControl: some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(theme.line)
                .frame(width: 1, height: 14)

            Button(action: { onTogglePin?() }) {
                Image(systemName: isPanelPinned ? "pin.fill" : "pin")
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundColor(isPanelPinned ? theme.accent : theme.text2)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(settings.t(isPanelPinned ? .panelUnpinHelp : .panelPinHelp))
        }
    }

    @ViewBuilder
    private var findFooter: some View {
        if let editState = findController.editState {
            let isSaving = editState.isSaving
            // KNOT-HOOK: Find inline editing footer (Cmd+S Save with dirty dot, Esc Cancel)
            editSaveActionButton(
                hasChanges: findController.hasUnsavedEdits,
                isSaving: isSaving,
                action: {
                    onCommitPendingInput?()
                    findController.saveEditing()
                }
            )

            KnotKeycapActionButton(
                keycap: "esc",
                label: settings.t(.cancel),
                action: { findController.handleEditEscape() }
            )
            .disabled(isSaving)
            .opacity(isSaving ? 0.45 : 1.0)

            Spacer(minLength: 4)
        } else if let supplementState = findController.supplementState {
            // KNOT-HOOK: Find supplement footer (working indicator vs AI merge / direct append / cancel)
            if supplementState.isWorking {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.65)
                    Text(settings.t(.findSupplementWorking))
                        .font(.system(size: 12))
                        .foregroundColor(theme.text)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                KnotKeycapActionButton(
                    keycap: "esc",
                    label: settings.t(.cancel),
                    action: { findController.handleSupplementEscape() }
                )
            } else {
                KnotKeycapActionButton(
                    keycap: "⌘↩",
                    label: settings.t(.findSupplementSubmitAI),
                    action: {
                        onCommitPendingInput?()
                        findController.submitSupplementToAI()
                    }
                )

                KnotKeycapActionButton(
                    keycap: "⌘⇧↩",
                    label: settings.t(.findSupplementAppendDirect),
                    action: {
                        onCommitPendingInput?()
                        findController.appendSupplementVerbatim()
                    }
                )

                KnotKeycapActionButton(
                    keycap: "esc",
                    label: settings.t(.cancel),
                    action: { findController.handleSupplementEscape() }
                )

                Spacer(minLength: 4)
            }
        } else if let history = findController.historyState {
            // KNOT-HOOK: history view footer
            let canRestore = findController.canRestoreSelectedVersion
            KnotKeycapActionButton(
                keycap: "⌘↩",
                label: settings.t(.findHistoryRestore),
                action: { findController.restoreSelectedVersion() }
            )
            .disabled(!canRestore)
            // A diff still being read is not "nothing to restore", so it must not flash grey.
            .opacity(history.isRestoring || (history.diff != nil && !canRestore) ? 0.45 : 1.0)
            .accessibilityLabel(settings.t(.findHistoryRestore))

            KnotKeycapActionButton(
                keycap: "esc",
                label: settings.t(.findHistoryBack),
                action: { findController.closeHistory() }
            )
            .disabled(history.isRestoring)
            .opacity(history.isRestoring ? 0.45 : 1.0)

            Spacer(minLength: 4)
        } else if findController.pendingDeletePath != nil {
            // KNOT-HOOK: mouse-only delete confirmation footer bar
            let displayTitle = Self.truncatedDeleteTitle(findController.pendingDeleteTitle ?? "")
            Text(settings.tf(.findDeleteConfirmPrompt, displayTitle))
                .font(.system(size: 12))
                .foregroundColor(theme.text)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            Button(action: { findController.confirmPendingDelete() }) {
                Text(settings.t(.findActionMoveToTrash))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Color(nsColor: .systemRed))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()

            Button(action: { findController.cancelPendingDelete() }) {
                Text(settings.t(.cancel))
                    .font(.system(size: 12))
                    .foregroundColor(theme.text2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
        } else {
            if findController.selectedResult != nil {
                KnotKeycapActionButton(
                    keycap: "↩",
                    label: settings.t(.findActionOpen),
                    action: { findController.openSelected() }
                )

                // KNOT-HOOK: Cmd+E Edit button
                KnotKeycapActionButton(
                    keycap: "⌘E",
                    label: settings.t(.findActionEdit),
                    action: { findController.beginEditingSelected() }
                )

                // KNOT-HOOK: with text selected, ⌘C copies just that
                KnotKeycapActionButton(
                    keycap: "⌘C",
                    label: settings.t(findController.copyActionLabel),
                    action: {
                        if findController.hasReadingSelection {
                            findController.copyReadingSelection()
                        } else {
                            findController.copySelectedBody()
                        }
                    }
                )

                KnotKeycapActionButton(
                    keycap: "⌘⇧C",
                    label: settings.t(.findActionCopyPath),
                    action: { findController.copySelectedPath() }
                )
            }

            Spacer(minLength: 4)

            KnotKeycapActionButton(
                keycap: "⌘N",
                label: settings.t(.findActionBackToCapture),
                action: { findController.leave() }
            )
        }
    }

    private func editSaveActionButton(
        hasChanges: Bool,
        isSaving: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: theme.usesKeycapChrome ? 5 : 3) {
                if theme.usesKeycapChrome {
                    Text(verbatim: "⌘S")
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundColor(theme.text2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            RoundedRectangle(cornerRadius: theme.keycapRadius, style: .continuous)
                                .fill(theme.keycapBg)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: theme.keycapRadius, style: .continuous)
                                .strokeBorder(theme.keycapBorder, lineWidth: 1)
                        )
                } else {
                    Text(verbatim: "⌘S")
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundColor(theme.text2)
                }

                if hasChanges && !isSaving {
                    Circle()
                        .fill(theme.accent)
                        .frame(width: 5, height: 5)
                }

                Text(settings.t(isSaving ? .statusSaving : .saveNote))
                    .font(.system(size: 12))
                    .foregroundColor(theme.text2)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isSaving)
        .opacity(isSaving ? 0.45 : 1.0)
    }

    private static func truncatedDeleteTitle(_ title: String, limit: Int = 20) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit)) + "…"
    }

    @ViewBuilder
    private var composingFooter: some View {
        HStack(spacing: 6) {
            KnotMarkView(variant: .menuBar, size: 16, color: theme.accent)

            HStack(spacing: 10) {
                Text(settings.t(.modeCapture))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(theme.text)

                Button(action: { findController.enter() }) {
                    Text(settings.t(.modeFind))
                        .font(.system(size: 12, weight: .regular))
                        .foregroundColor(theme.text2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if let status = transientStatusText {
                Text(status)
                    .font(.system(size: 11.5))
                    .foregroundColor(transientStatusUsesAccent ? theme.accent : theme.text2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }

        Spacer(minLength: 4)

        if isDictating {
            AudioWaveView(level: audioLevel)
                .scaleEffect(0.8)
        }

        if settings.config.enableLegacyAgentMode {
            Button(action: { onSwitchToAgentMode?() }) {
                Text(settings.t(.switchToAgentMode))
                    .font(.system(size: 11.5))
                    .foregroundColor(theme.text2)
            }
            .buttonStyle(.plain)
        }

        if settings.config.enableDictation {
            Button(action: { onToggleDictation?() }) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundColor(
                        isDictating
                            ? theme.accent
                            : (micHover ? theme.text : theme.text2)
                    )
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(settings.t(.dictationHelp))
            .onHover { micHover = $0 }
        }

        KnotKeycapActionButton(
            keycap: "⌘↩",
            label: settings.t(.actionOrganizeShort),
            action: {
                onCommitPendingInput?()
                if let onSubmitPrimary {
                    onSubmitPrimary()
                } else {
                    controller.send(.submitToAI)
                }
            },
            onHoverChanged: { handleOrganizeButtonHover($0) }
        )
        .anchorPreference(key: KnotOrganizeButtonAnchorKey.self, value: .bounds) { $0 }

        KnotKeycapActionButton(
            keycap: "⌘⇧↩",
            label: settings.t(.actionSaveRawShort),
            action: {
                onCommitPendingInput?()
                if let onSubmitSecondary {
                    onSubmitSecondary()
                } else {
                    controller.send(.saveRaw)
                }
            }
        )
    }

    @ViewBuilder
    private var legacyAgentFooter: some View {
        HStack(spacing: 6) {
            KnotMarkView(variant: .menuBar, size: 16, color: theme.accent)
            if let status = transientStatusText {
                Text(status)
                    .font(.system(size: 11.5))
                    .foregroundColor(transientStatusUsesAccent ? theme.accent : theme.text2)
                    .lineLimit(1)
            }
        }

        Spacer(minLength: 4)

        if isDictating {
            AudioWaveView(level: audioLevel)
                .scaleEffect(0.8)
        }

        if settings.config.enableDictation {
            Button(action: { onToggleDictation?() }) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundColor(isDictating ? theme.accent : (micHover ? theme.text : theme.text2))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(settings.t(.dictationHelp))
            .onHover { micHover = $0 }
        }

        KnotKeycapActionButton(
            keycap: "⌘↩",
            label: settings.t(.saveNote),
            action: {
                onCommitPendingInput?()
                onSubmitAgentPrimary?()
            }
        )
    }

    @ViewBuilder
    private var thinkingFooter: some View {
        HStack(spacing: 6) {
            Text(settings.t(.statusOrganizing))
                .font(.system(size: 12))
                .foregroundColor(theme.text)
            KnotThinkingElapsedText(
                startedAt: thinkingStartedAt,
                fixedElapsed: fixedThinkingElapsed
            )
        }

        Spacer(minLength: 4)

        KnotKeycapActionButton(
            keycap: "⌘⇧↩",
            label: settings.t(.actionSaveRawDirect),
            action: { controller.send(.cancelAndSaveRaw) }
        )

        KnotKeycapActionButton(
            keycap: "esc",
            label: settings.t(.actionHideContinue),
            action: { onDismissPanel?() }
        )
    }

    @ViewBuilder
    private func grillingFooter(context: GrillingContext) -> some View {
        let total = max(context.questions.count, 1)
        let activeIdx = forcedGrillingFocusIndex ?? controller.grillingFocusedIndex
        let currentNumber = min(max(activeIdx + 1, 1), total)

        Text(settings.tf(.grillingProgress, currentNumber, total))
            .font(.system(size: 12))
            .foregroundColor(theme.text2)

        Spacer(minLength: 4)

        KnotKeycapActionButton(
            keycap: "↩",
            label: settings.t(.actionNextQuestion),
            action: {
                onCommitPendingInput?()
                controller.triggerNextGrillingQuestion()
            }
        )

        KnotKeycapActionButton(
            keycap: "⌘↩",
            label: settings.t(.actionOrganizeNow),
            action: {
                onCommitPendingInput?()
                controller.send(.submitAnswers)
            }
        )
    }

    @ViewBuilder
    private var previewFooter: some View {
        KnotKeycapActionButton(
            keycap: "⌘L",
            label: settings.t(.previewCategoryLabel),
            action: { controller.handleCommandL() }
        )

        KnotKeycapActionButton(
            keycap: "⌘T",
            label: settings.t(.previewTagsLabel),
            action: { controller.handleCommandT() }
        )

        Spacer(minLength: 4)

        Text(settings.t(.hintInlineEdit))
            .font(.system(size: 12))
            .foregroundColor(theme.text2)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    @ViewBuilder
    private var savingFooter: some View {
        Text(settings.t(.statusSavingShort))
            .font(.system(size: 12))
            .foregroundColor(theme.text)
        Spacer(minLength: 0)
    }

    // MARK: - Helpers

    private var activeToastMessage: String? {
        if isFindActive {
            return findController.toastMessage
        }
        return controller.toastMessage ?? fallbackToastMessage
    }

    private var activeToastIsError: Bool {
        if isFindActive {
            return findController.toastIsError
        }
        if controller.toastMessage != nil {
            return controller.toastIsError
        }
        return fallbackToastIsError
    }

    private var transientStatusText: String? {
        if isDiscardHolding {
            return settings.t(.statusHoldEscToDiscard)
        }
        if isDragOver {
            return settings.t(.statusDropFilesHere)
        }
        if isFinalizingDictation {
            return settings.t(.statusFinalizingDictation)
        }
        if isDictating {
            return settings.t(.statusListening)
        }
        return nil
    }

    private var transientStatusUsesAccent: Bool {
        isDiscardHolding || isDragOver || isDictating || isFinalizingDictation
    }

    // MARK: - Model Hover Tooltip

    private var shouldShowModelTooltip: Bool {
        guard !isLegacyAgentActive, !isFindActive, case .composing = controller.state else {
            return false
        }
        return forceShowModelTooltip || isModelTooltipVisible
    }

    private func handleOrganizeButtonHover(_ hovering: Bool) {
        modelTooltipHoverTask?.cancel()
        modelTooltipHoverTask = nil
        if hovering {
            modelTooltipHoverTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled else { return }
                isModelTooltipVisible = true
            }
        } else {
            isModelTooltipVisible = false
        }
    }

    private func cancelModelTooltipHover() {
        modelTooltipHoverTask?.cancel()
        modelTooltipHoverTask = nil
        isModelTooltipVisible = false
    }

    private var modelInfoTooltip: some View {
        Group {
            if settings.config.isConfiguredForLLM {
                let modelText = settings.config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
                HStack(spacing: 4) {
                    Text(settings.t(.settingsSectionModel))
                        .font(.system(size: 12))
                        .foregroundColor(theme.text2)
                        .fixedSize()
                    Text(verbatim: modelText)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(theme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(-1)
                    Text(verbatim: "·")
                        .font(.system(size: 12))
                        .foregroundColor(theme.text2)
                        .fixedSize()
                    Text(settings.t(.settingsThinking))
                        .font(.system(size: 12))
                        .foregroundColor(theme.text2)
                        .fixedSize()
                    Text(thinkingModeLabel(settings.config.thinkingMode))
                        .font(.system(size: 12))
                        .foregroundColor(theme.text)
                        .fixedSize()
                }
            } else {
                Text(settings.t(.modelNotConfigured))
                    .font(.system(size: 12))
                    .foregroundColor(theme.text2)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                .fill(theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                .strokeBorder(theme.line, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.12), radius: 6, x: 0, y: 2)
    }

    private func thinkingModeLabel(_ mode: ThinkingMode) -> String {
        switch mode {
        case .off: return settings.t(.thinkingModeOff)
        case .auto: return settings.t(.thinkingModeAuto)
        case .low: return settings.t(.thinkingModeLow)
        case .medium: return settings.t(.thinkingModeMedium)
        case .high: return settings.t(.thinkingModeHigh)
        }
    }
}

/// Updates the elapsed thinking counter on its own schedule without redrawing the full panel.
private struct KnotThinkingElapsedText: View {
    let startedAt: Date
    let fixedElapsed: Double?

    @Environment(\.knotTheme) private var theme

    var body: some View {
        if let fixedElapsed {
            elapsedText(fixedElapsed)
        } else {
            TimelineView(.periodic(from: startedAt, by: 0.1)) { context in
                let seconds = max(0, context.date.timeIntervalSince(startedAt))
                elapsedText(seconds)
            }
        }
    }

    private func elapsedText(_ seconds: Double) -> some View {
        Text(verbatim: String(format: "%.1fs", seconds))
            .font(.system(size: 12, design: .monospaced))
            .foregroundColor(theme.text2)
    }
}

/// 40×40 image attachment thumbnail with rounded corners, 1pt line border, and hover-revealed × remove button.
private struct KnotAttachmentThumbnailView: View {
    let image: NSImage
    let removeHelp: String
    let onRemove: () -> Void

    @Environment(\.knotTheme) private var theme
    @State private var isHovered: Bool = false

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                    .strokeBorder(theme.line, lineWidth: 1)
            )
            .overlay(alignment: .topTrailing) {
                if isHovered {
                    Button(action: onRemove) {
                        Text(verbatim: "×")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 15, height: 15)
                            .background(Circle().fill(Color.black.opacity(0.68)))
                    }
                    .buttonStyle(.plain)
                    .padding(2)
                    .help(removeHelp)
                }
            }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}

/// Positions a floating tooltip directly above the target anchor while clamping horizontally within panel bounds.
private struct KnotTooltipPositionLayout: Layout {
    let anchorRect: CGRect
    var edgePadding: CGFloat = 12
    var verticalGap: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let maxTooltipWidth = max(bounds.width - edgePadding * 2, 40)
        let size = subview.sizeThatFits(ProposedViewSize(width: maxTooltipWidth, height: nil))

        let desiredX = bounds.minX + anchorRect.midX - size.width / 2
        let minX = bounds.minX + edgePadding
        let maxX = max(minX, bounds.maxX - edgePadding - size.width)
        let clampedX = min(max(desiredX, minX), maxX)

        let desiredY = bounds.minY + anchorRect.minY - verticalGap - size.height
        let clampedY = max(bounds.minY + 6, desiredY)

        subview.place(
            at: CGPoint(x: clampedX, y: clampedY),
            anchor: .topLeading,
            proposal: ProposedViewSize(size)
        )
    }
}
