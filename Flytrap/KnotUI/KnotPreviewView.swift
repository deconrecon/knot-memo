import AppKit
import KnotCore
import SwiftUI

/// Borderless inline-editable preview view (`preview` state) with live relative path preview,
/// category menu (clickable and ⌘L), tag chips (removable + ⌘T inline add), and theme-aware layout.
struct KnotPreviewView: View {
    let context: KnotCore.PreviewContext
    @ObservedObject var controller: KnotFlowController
    @ObservedObject var settings: KnotSettingsStore

    @Environment(\.knotTheme) private var theme
    @Environment(\.knotCommitPendingInput) private var commitPendingInput

    private enum FieldFocus: Hashable {
        case title
        case summary
        case newTag
    }

    private struct PlannedPathKey: Equatable {
        let title: String
        let category: String
        let rootDirectoryPath: String
        let categoryNames: [String]
        let inboxName: String
        let language: ResolvedLanguage
    }

    @FocusState private var focusedField: FieldFocus?
    @State private var isBodyFocused: Bool = false
    @State private var bodyLayoutRevision: Int = 0 // KNOT-HOOK: bumps while an input method composes
    @State private var isAddingTag: Bool = false
    @State private var newTagText: String = ""
    @State private var categoryMenuTriggerCount: Int = 0
    @State private var importanceMenuTriggerCount: Int = 0
    @State private var cachedPlannedPath: String? = nil

    private var plannedPathKey: PlannedPathKey {
        PlannedPathKey(
            title: context.draft.title,
            category: context.draft.category,
            rootDirectoryPath: settings.config.rootDirectoryPath,
            categoryNames: settings.taxonomy.categoryNames,
            inboxName: settings.taxonomy.inboxName,
            language: settings.resolvedLanguage
        )
    }

    var body: some View {
        Group {
            if theme.usesCardShell {
                VStack(alignment: .leading, spacing: 0) {
                    editorContent
                        .padding(.top, 14)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                                .fill(theme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                                .strokeBorder(theme.line, lineWidth: 0.5)
                        )
                        .padding(.top, 6)
                        .padding(.horizontal, 6)

                    metaAndActionRow
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    editorContent
                    metaAndActionRow
                }
                .padding(.top, 17)
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
        }
        .onAppear {
            cachedPlannedPath = controller.plannedRelativePath(for: context.draft)
        }
        .onChange(of: plannedPathKey) { _, _ in
            cachedPlannedPath = controller.plannedRelativePath(for: context.draft)
        }
        .onChange(of: controller.previewCategoryMenuSignal) { _, _ in
            categoryMenuTriggerCount &+= 1
        }
        .onChange(of: controller.previewAddTagSignal) { _, _ in
            isAddingTag = true
            DispatchQueue.main.async {
                focusedField = .newTag
            }
        }
        .onChange(of: focusedField) { _, newValue in
            if newValue != .newTag && isAddingTag && newTagText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                isAddingTag = false
            }
        }
    }

    // MARK: - Inline Borderless Editor Content

    private var editorContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Fallback notice or save error above title
            if let saveError = context.lastSaveError, !saveError.isEmpty {
                Text(settings.tf(.errorSaveFailed, saveError))
                    .font(.system(size: 12))
                    .foregroundColor(theme.accent)
                    .fixedSize(horizontal: false, vertical: true)
            } else if context.isFallback {
                Text(controller.fallbackBannerText(for: context.fallbackReason))
                    .font(.system(size: 12))
                    .foregroundColor(theme.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Title (18pt semibold, borderless)
            TextField(settings.t(.titlePlaceholder), text: titleBinding)
                .textFieldStyle(.plain)
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(theme.text)
                .tint(theme.accent)
                .focused($focusedField, equals: .title)
                .onSubmit {
                    controller.send(.confirmSave)
                }
                .padding(.bottom, 2)
                .overlay(alignment: .bottom) {
                    if focusedField == .title {
                        Rectangle()
                            .fill(theme.line)
                            .frame(height: 1)
                    }
                }

            // Summary (13pt secondary, borderless single-line)
            TextField(settings.t(.summaryPlaceholder), text: summaryBinding)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundColor(theme.text2)
                .tint(theme.accent)
                .focused($focusedField, equals: .summary)
                .onSubmit {
                    controller.send(.confirmSave)
                }
                .padding(.bottom, 2)
                .overlay(alignment: .bottom) {
                    if focusedField == .summary {
                        Rectangle()
                            .fill(theme.line)
                            .frame(height: 1)
                    }
                }

            // Body (14pt, 1.65 line height, borderless transparent multiline editor)
            // KNOT-HOOK: in-view placeholder and input-method relayout, as in the composing field
            CapturePanelTextView(
                text: bodyBinding,
                fontSize: 14,
                lineHeightMultiple: 1.65,
                minLines: 2,
                maxLines: 12,
                textColor: theme.textNS,
                insertionPointColor: theme.accentNS,
                onFocusChange: { isBodyFocused = $0 },
                placeholder: settings.t(.bodyPlaceholder),
                placeholderColor: theme.text2NS,
                layoutRevision: bodyLayoutRevision,
                onLayoutInvalidated: { bodyLayoutRevision &+= 1 }
            )
            .frame(maxWidth: .infinity)
            .padding(.top, 2)
            .padding(.bottom, 2)
            .overlay(alignment: .bottom) {
                if isBodyFocused {
                    Rectangle()
                        .fill(theme.line)
                        .frame(height: 1)
                }
            }

            if !context.attachments.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "paperclip")
                        .font(.system(size: 10.5))
                        .foregroundColor(theme.text2)
                    Text(context.attachments.map(\.originalFilename).joined(separator: ", "))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(theme.text2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            // Live target relative path
            let displayPath = cachedPlannedPath ?? controller.plannedRelativePath(for: context.draft)
            Text(verbatim: "→ \(displayPath)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(theme.text2)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.top, 2)
        }
    }

    // MARK: - Chips & Primary Save Button

    private var metaAndActionRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            KnotFlowChipsLayout(spacing: 6, lineSpacing: 6) {
                categoryChip

                importanceChip

                ForEach(context.draft.tags, id: \.self) { tag in
                    tagChip(tag)
                }

                if isAddingTag {
                    addTagField
                }

                if let suggested = context.draft.suggestedNewCategory, !suggested.isEmpty {
                    suggestedCategoryChip(suggested)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: {
                commitPendingInput()
                controller.send(.confirmSave)
            }) {
                HStack(spacing: 4) {
                    Text(settings.t(.actionRecordNote))
                        .font(.system(size: 12.5, weight: .medium))
                    Text(verbatim: "↩")
                        .font(.system(size: 11, design: .monospaced))
                        .opacity(0.85)
                }
                .foregroundColor(theme.primaryButtonFg)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                        .fill(theme.primaryButtonBg)
                )
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
    }

    private var categoryChip: some View {
        let displayCategory = settings.taxonomy.resolveCategory(context.draft.category)
        return Button(action: { categoryMenuTriggerCount &+= 1 }) {
            HStack(spacing: 4) {
                Text(displayCategory)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(theme.text)
                Text(verbatim: "▾")
                    .font(.system(size: 10))
                    .foregroundColor(theme.text2)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .knotChipStyle(useSystemPopUpStyle: theme.usesCardShell)
        }
        .buttonStyle(.plain)
        .background(
            KnotCategoryMenuAnchor(
                categories: availableCategoryNames,
                selected: displayCategory,
                triggerCount: categoryMenuTriggerCount,
                onSelect: { picked in
                    var updated = context.draft
                    updated.category = picked
                    controller.send(.updateDraft(updated))
                }
            )
        )
    }

    private var importanceChip: some View {
        let options: [(MemoryImportance, String)] = [
            (.high, settings.t(.importanceHigh)),
            (.normal, settings.t(.importanceNormal)),
            (.low, settings.t(.importanceLow)),
        ]
        let selectedTitle = options.first(where: { $0.0 == context.draft.importance })?.1
            ?? settings.t(.importanceNormal)

        return Button(action: { importanceMenuTriggerCount &+= 1 }) {
            HStack(spacing: 4) {
                Text(importanceChipLabel(for: context.draft.importance))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(context.draft.importance == .high ? theme.accent : theme.text)
                Text(verbatim: "▾")
                    .font(.system(size: 10))
                    .foregroundColor(theme.text2)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .knotChipStyle(useSystemPopUpStyle: theme.usesCardShell)
        }
        .buttonStyle(.plain)
        .background(
            KnotCategoryMenuAnchor(
                categories: options.map(\.1),
                selected: selectedTitle,
                triggerCount: importanceMenuTriggerCount,
                onSelect: { picked in
                    guard let chosen = options.first(where: { $0.1 == picked })?.0 else { return }
                    var updated = context.draft
                    updated.importance = chosen
                    controller.send(.updateDraft(updated))
                }
            )
        )
    }

    private func importanceChipLabel(for importance: MemoryImportance) -> String {
        switch importance {
        case .high:
            return settings.t(.importanceHighChip)
        case .normal:
            return settings.t(.importanceNormal)
        case .low:
            return settings.tf(.importanceLowArchiveChip, settings.config.clampedTemporaryRetentionDays)
        }
    }

    private func tagChip(_ tag: String) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: "#\(tag)")
                .font(.system(size: 12))
                .foregroundColor(theme.text)
                .lineLimit(1)

            Button(action: { removeTag(tag) }) {
                Text(verbatim: "×")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(theme.text2)
            }
            .buttonStyle(.plain)
            .help(settings.t(.removeTagHelp))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .knotChipStyle()
    }

    private var addTagField: some View {
        TextField(settings.t(.addTagPlaceholder), text: $newTagText)
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundColor(theme.text)
            .tint(theme.accent)
            .frame(width: 86)
            .focused($focusedField, equals: .newTag)
            .onSubmit {
                commitNewTag()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: theme.chipIsCapsule ? 999 : theme.innerRadius, style: .continuous)
                    .fill(theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.chipIsCapsule ? 999 : theme.innerRadius, style: .continuous)
                    .strokeBorder(theme.accent, lineWidth: 1)
            )
    }

    private func suggestedCategoryChip(_ suggested: String) -> some View {
        Button(action: { controller.send(.acceptSuggestedCategory) }) {
            Text(settings.tf(.suggestedCategoryChip, suggested))
                .font(.system(size: 12))
                .foregroundColor(theme.text2)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .knotChipStyle(dashedBorder: true)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers & Bindings

    private var availableCategoryNames: [String] {
        var names = settings.taxonomy.categoryNames
        let resolved = settings.taxonomy.resolveCategory(context.draft.category)
        if !resolved.isEmpty && !names.contains(resolved) {
            names.insert(resolved, at: 0)
        }
        return names
    }

    private func removeTag(_ tag: String) {
        var updated = context.draft
        updated.tags.removeAll { $0 == tag }
        controller.send(.updateDraft(updated))
    }

    private func commitNewTag() {
        var cleaned = newTagText.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
            var updated = context.draft
            let exists = updated.tags.contains { $0.lowercased() == cleaned.lowercased() }
            if !exists {
                updated.tags.append(cleaned)
                controller.send(.updateDraft(updated))
            }
        }
        newTagText = ""
        isAddingTag = false
        focusedField = nil
    }

    private var titleBinding: Binding<String> {
        Binding(
            get: { context.draft.title },
            set: { newValue in
                var updated = context.draft
                updated.title = newValue
                controller.send(.updateDraft(updated))
            }
        )
    }

    private var summaryBinding: Binding<String> {
        Binding(
            get: { context.draft.summary },
            set: { newValue in
                var updated = context.draft
                updated.summary = newValue
                controller.send(.updateDraft(updated))
            }
        )
    }

    private var bodyBinding: Binding<String> {
        Binding(
            get: { context.draft.body },
            set: { newValue in
                var updated = context.draft
                updated.body = newValue
                controller.send(.updateDraft(updated))
            }
        )
    }
}

/// Invisible NSView anchor that pops up an AppKit NSMenu directly beneath the category chip
/// on click or ⌘L shortcut.
private struct KnotCategoryMenuAnchor: NSViewRepresentable {
    let categories: [String]
    let selected: String
    let triggerCount: Int
    let onSelect: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelect: onSelect)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.lastTriggerCount = triggerCount
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onSelect = onSelect
        guard triggerCount != context.coordinator.lastTriggerCount else { return }
        context.coordinator.lastTriggerCount = triggerCount

        let menu = NSMenu()
        for name in categories {
            let item = NSMenuItem(
                title: name,
                action: #selector(Coordinator.pickCategory(_:)),
                keyEquivalent: ""
            )
            item.target = context.coordinator
            item.representedObject = name
            item.state = (name == selected) ? .on : .off
            menu.addItem(item)
        }

        let origin = NSPoint(x: 0, y: nsView.bounds.height + 4)
        DispatchQueue.main.async {
            menu.popUp(positioning: nil, at: origin, in: nsView)
        }
    }

    final class Coordinator: NSObject {
        var onSelect: (String) -> Void
        var lastTriggerCount: Int = 0

        init(onSelect: @escaping (String) -> Void) {
            self.onSelect = onSelect
        }

        @objc func pickCategory(_ sender: NSMenuItem) {
            if let name = sender.representedObject as? String {
                onSelect(name)
            }
        }
    }
}
