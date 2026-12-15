import AppKit
import KnotCore
import SwiftUI
import UniformTypeIdentifiers

/// Main 420pt floating capture panel for Knot covering composing, thinking, grilling, preview, and saving states.
struct KnotPanelView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var controller: KnotFlowController
    @ObservedObject var settings: KnotSettingsStore

    var onToggleDictation: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    @State private var textInput: String = ""
    @State private var micHover: Bool = false

    private var isLegacyAgentActive: Bool {
        settings.config.enableLegacyAgentMode && appState.captureMode == .agent
    }

    var body: some View {
        VStack(spacing: 0) {
            if isLegacyAgentActive {
                legacyAgentHeader
            }

            toastBanner

            if isLegacyAgentActive {
                composingArea(attachments: [])
            } else {
                stateContent
            }

            Divider()
                .background(Color(nsColor: .separatorColor))

            footerBar
        }
        .frame(width: 420)
        .frame(minHeight: 110)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(
                    appState.isDragOver
                        ? Color.blue.opacity(0.85)
                        : (isLegacyAgentActive ? KnotPanelColors.cyan.opacity(0.75) : Color(nsColor: .separatorColor)),
                    lineWidth: appState.isDragOver ? 2 : 1
                )
        )
        .shadow(color: .black.opacity(0.18), radius: 24, y: 10)
        .onDrop(of: [.fileURL, .url], isTargeted: $appState.isDragOver) { providers in
            handleDrop(providers)
        }
        .onAppear {
            syncInitialInput()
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
        .onChange(of: appState.isDragOver) { _, isDragging in
            if isDragging {
                appState.pauseIdle()
            } else {
                appState.resetIdle()
            }
        }
    }

    // MARK: - State Switcher

    @ViewBuilder
    private var stateContent: some View {
        switch controller.state {
        case .composing(let ctx):
            composingArea(attachments: ctx.attachments)

        case .thinking(let ctx):
            thinkingArea(context: ctx)

        case .grilling(let ctx):
            KnotQuestionsView(
                context: ctx,
                controller: controller,
                settings: settings
            )

        case .preview(let ctx):
            KnotPreviewView(
                context: ctx,
                controller: controller,
                settings: settings
            )

        case .saving(let ctx):
            savingArea(context: ctx)
        }
    }

    // MARK: - Composing View

    private func composingArea(attachments: [AttachmentRef]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if textInput.isEmpty {
                    Text(settings.t(.inputPlaceholder))
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundColor(.secondary)
                        .padding(.top, 1)
                        .allowsHitTesting(false)
                }

                CapturePanelTextView(text: $textInput)
                    .frame(minHeight: 58, maxHeight: 240)
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: textInput) { _, newValue in
                        if currentAppStateText() != newValue {
                            appState.updateText(newValue)
                        }
                        if !isLegacyAgentActive, case .composing(let ctx) = controller.state, ctx.rawInput != newValue {
                            controller.send(.updateInput(newValue))
                        }
                    }
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)

            if !attachments.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text(settings.t(.attachmentsSectionTitle))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.secondary)

                    ForEach(attachments, id: \.relativePath) { ref in
                        HStack(spacing: 8) {
                            Image(systemName: ref.isImage ? "photo" : "doc")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            Text(ref.originalFilename)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button(action: { controller.send(.removeAttachment(ref)) }) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundColor(.secondary)
                                    .frame(width: 20, height: 20)
                                    .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                            }
                            .buttonStyle(.plain)
                            .help(settings.t(.removeAttachmentHelp))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                        )
                    }
                }
                .padding(.horizontal, 18)
            }

            if !isLegacyAgentActive {
                HStack(spacing: 8) {
                    Spacer()

                    Button(action: { controller.send(.saveRaw) }) {
                        HStack(spacing: 4) {
                            Text(settings.t(.saveRaw))
                                .font(.system(size: 11.5, weight: .medium))
                            Text(verbatim: "⌘⇧↩")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        .foregroundColor(.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)

                    Button(action: { controller.send(.submitToAI) }) {
                        HStack(spacing: 4) {
                            Text(settings.t(.submitToAI))
                                .font(.system(size: 12, weight: .semibold))
                            Text(verbatim: "⌘↩")
                                .font(.system(size: 10, design: .monospaced))
                                .opacity(0.85)
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.purple)
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 10)
            } else {
                Spacer().frame(height: 6)
            }
        }
    }

    // MARK: - Thinking & Saving Views

    private func thinkingArea(context: ThinkingContext) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !context.rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ScrollView {
                    Text(context.rawInput)
                        .font(.system(size: 12.5))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxHeight: 110)
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                )
            }

            HStack(spacing: 10) {
                ProgressView()
                    .scaleEffect(0.7)
                    .frame(width: 16, height: 16)
                Text(
                    context.round > 1
                        ? settings.tf(.thinkingRoundStatus, context.round)
                        : settings.t(.thinkingStatus)
                )
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.purple)
                Spacer()
            }

            HStack(spacing: 8) {
                Button(action: { controller.send(.cancelThinking) }) {
                    Text(settings.t(.cancel))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)

                Spacer()

                Button(action: { controller.send(.cancelAndSaveRaw) }) {
                    HStack(spacing: 4) {
                        Text(settings.t(.cancelAndSaveRaw))
                            .font(.system(size: 11.5, weight: .medium))
                        Text(verbatim: "⌘⇧↩")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    .foregroundColor(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    private func savingArea(context: SavingContext) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                .scaleEffect(0.75)
                .frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(settings.t(.statusSaving))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.primary)
                if !context.draft.title.isEmpty {
                    Text(context.draft.title)
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 20)
    }

    // MARK: - Banners & Footer

    @ViewBuilder
    private var legacyAgentHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "bell.badge.fill")
                .font(.system(size: 12))
                .foregroundColor(KnotPanelColors.cyan)
            Text(settings.t(.agentModeBanner))
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(KnotPanelColors.cyan)
            Spacer()
            Button(action: { appState.captureMode = .vault }) {
                Text(settings.t(.switchToKnotMode))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color(nsColor: .controlBackgroundColor)))
                    .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
    }

    @ViewBuilder
    private var toastBanner: some View {
        if let message = activeToastMessage {
            let isSavedNotice = !activeToastIsError && controller.lastSavedRelativePath != nil
            HStack(spacing: 8) {
                Image(systemName: activeToastIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundColor(activeToastIsError ? KnotPanelColors.red : KnotPanelColors.green)

                if isSavedNotice {
                    Button(action: { controller.revealLastSavedInFinder() }) {
                        HStack(spacing: 5) {
                            Text(message)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(KnotPanelColors.green)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Image(systemName: "folder")
                                .font(.system(size: 11))
                                .foregroundColor(KnotPanelColors.green)
                        }
                    }
                    .buttonStyle(.plain)
                    .help(settings.t(.hintClickToRevealInFinder))
                } else {
                    Text(message)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(activeToastIsError ? KnotPanelColors.red : KnotPanelColors.green)
                        .lineLimit(2)
                }

                Spacer(minLength: 4)

                if controller.showOpenSettingsHint {
                    Button(action: { onOpenSettings?() }) {
                        Text(settings.t(.actionOpenSettings))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color(nsColor: .controlBackgroundColor)))
                            .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                (activeToastIsError ? Color.red : Color.green).opacity(0.1)
            )
        }
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            // Current model indicator (hidden when model name is empty)
            modelBadge

            if let status = transientStatusText {
                Text(status)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(transientStatusColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if let shortcutHint = stateShortcutHint {
                Text(shortcutHint)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 4)

            if appState.isDictating {
                AudioWaveView(level: appState.audioLevel)
            }

            if settings.config.enableLegacyAgentMode && !isLegacyAgentActive {
                Button(action: { appState.captureMode = .agent }) {
                    Text(settings.t(.switchToAgentMode))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(KnotPanelColors.cyan)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(KnotPanelColors.cyan.opacity(0.12)))
                }
                .buttonStyle(.plain)
            }

            if isComposingOrAgent {
                Button(action: { onToggleDictation?() }) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(
                            appState.isDictating
                                ? KnotPanelColors.red
                                : (micHover ? .primary : .secondary)
                        )
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(micHover && !appState.isDictating ? Color(nsColor: .controlBackgroundColor) : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(settings.t(.dictationHelp))
                .onHover { micHover = $0 }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var modelBadge: some View {
        let modelName = settings.config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !modelName.isEmpty {
            HStack(spacing: 4) {
                Image(systemName: "cpu")
                    .font(.system(size: 10, weight: .medium))
                Text(modelName)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // Limit the text, not the whole badge: clipping after the capsule cut its border off.
                    .frame(maxWidth: 150, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundColor(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            )
            .help(modelName)
        }
    }

    // MARK: - Helpers

    private var isComposingOrAgent: Bool {
        if isLegacyAgentActive { return true }
        if case .composing = controller.state { return true }
        return false
    }

    private var activeToastMessage: String? {
        controller.toastMessage ?? appState.toastMessage
    }

    private var activeToastIsError: Bool {
        if controller.toastMessage != nil {
            return controller.toastIsError
        }
        return appState.toastIsError
    }

    private var transientStatusText: String? {
        if appState.isDiscardHolding {
            return settings.t(.statusHoldEscToDiscard)
        }
        if appState.isDragOver {
            return settings.t(.statusDropFilesHere)
        }
        if appState.isFinalizingDictation {
            return settings.t(.statusFinalizingDictation)
        }
        if appState.isDictating {
            return settings.t(.statusListening)
        }
        return nil
    }

    private var transientStatusColor: Color {
        if appState.isDiscardHolding { return KnotPanelColors.red }
        if appState.isDragOver { return .blue }
        if appState.isDictating || appState.isFinalizingDictation { return KnotPanelColors.red }
        return .secondary
    }

    private var stateShortcutHint: String? {
        if isLegacyAgentActive { return nil }
        switch controller.state {
        case .composing:
            return settings.config.isConfiguredForLLM
                ? settings.t(.hintComposingShortcuts)
                : settings.t(.hintComposingNoLLM)
        case .grilling:
            return settings.t(.hintGrillingShortcuts)
        case .preview:
            return settings.t(.hintPreviewShortcuts)
        case .thinking, .saving:
            return nil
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

    private func currentAppStateText() -> String {
        for item in appState.currentSession.items {
            if case .text(let content) = item { return content }
        }
        return ""
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, url.isFileURL else { return }
                    Task { @MainActor in
                        controller.importAttachments(from: [url])
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url,
                          url.scheme == "http" || url.scheme == "https" else { return }
                    Task { @MainActor in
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
        return true
    }
}

/// Appearance-aware accent colors tuned for legibility on light surfaces while preserving
/// vibrant system hues if the panel later adopts dark appearance.
enum KnotPanelColors {
    private static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    static let green = dynamic(
        light: NSColor(srgbRed: 0.12, green: 0.54, blue: 0.24, alpha: 1),
        dark: .systemGreen
    )

    static let orange = dynamic(
        light: NSColor(srgbRed: 0.72, green: 0.36, blue: 0.0, alpha: 1),
        dark: .systemOrange
    )

    static let red = dynamic(
        light: NSColor(srgbRed: 0.78, green: 0.14, blue: 0.14, alpha: 1),
        dark: .systemRed
    )

    static let cyan = dynamic(
        light: NSColor(srgbRed: 0.0, green: 0.48, blue: 0.62, alpha: 1),
        dark: .systemCyan
    )
}
