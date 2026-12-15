import AppKit
import KnotCore
import SwiftUI

/// Editable preview view (`preview` state) for title, category, tags, summary, and body,
/// including fallback reason banner and AI-suggested new category creation.
struct KnotPreviewView: View {
    let context: KnotCore.PreviewContext
    @ObservedObject var controller: KnotFlowController
    @ObservedObject var settings: KnotSettingsStore

    @State private var tagsText: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if context.isFallback {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(KnotPanelColors.orange)
                    Text(controller.fallbackBannerText(for: context.fallbackReason))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(KnotPanelColors.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.orange.opacity(0.12))
                )
            }

            if let saveError = context.lastSaveError, !saveError.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "xmark.octagon.fill")
                        .font(.system(size: 12))
                        .foregroundColor(KnotPanelColors.red)
                    Text(settings.tf(.errorSaveFailed, saveError))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(KnotPanelColors.red)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.red.opacity(0.1))
                )
            }

            // Title
            fieldRow(label: settings.t(.previewTitleLabel)) {
                TextField(settings.t(.titlePlaceholder), text: titleBinding)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.primary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(fieldBackground)
            }

            // Category + optional suggested new category button
            fieldRow(label: settings.t(.previewCategoryLabel)) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Picker(settings.t(.previewCategoryLabel), selection: categoryBinding) {
                            ForEach(availableCategoryNames, id: \.self) { name in
                                Text(name).tag(name)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)

                        if let suggested = context.draft.suggestedNewCategory, !suggested.isEmpty {
                            Button(action: { controller.send(.acceptSuggestedCategory) }) {
                                Text(settings.tf(.createSuggestedCategory, suggested))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(KnotPanelColors.cyan)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(
                                        Capsule()
                                            .fill(KnotPanelColors.cyan.opacity(0.12))
                                    )
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer(minLength: 0)
                    }
                }
            }

            // Tags (comma-separated)
            fieldRow(label: settings.t(.previewTagsLabel)) {
                TextField(settings.t(.tagsPlaceholder), text: $tagsText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundColor(.primary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(fieldBackground)
                    .onChange(of: tagsText) { _, newValue in
                        let parsed = parseTags(newValue)
                        if parsed != context.draft.tags {
                            var updated = context.draft
                            updated.tags = parsed
                            controller.send(.updateDraft(updated))
                        }
                    }
            }

            // Summary
            fieldRow(label: settings.t(.previewSummaryLabel)) {
                TextField(settings.t(.summaryPlaceholder), text: summaryBinding)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundColor(.primary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(fieldBackground)
            }

            // Body (multi-line editable)
            VStack(alignment: .leading, spacing: 4) {
                Text(settings.t(.previewBodyLabel))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)

                TextEditor(text: bodyBinding)
                    .font(.system(size: 12.5))
                    .foregroundColor(.primary)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(minHeight: 110, maxHeight: 200)
                    .background(fieldBackground)
            }

            if !context.attachments.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "paperclip")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    Text(context.attachments.map(\.originalFilename).joined(separator: ", "))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            actionRow
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 10)
        .onAppear {
            tagsText = context.draft.tags.joined(separator: ", ")
        }
        .onChange(of: context.lastRequestID) { _, _ in
            tagsText = context.draft.tags.joined(separator: ", ")
        }
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            Button(action: { controller.send(.backToInput) }) {
                Text(settings.t(.backToInput))
                    .font(.system(size: 12, weight: .medium))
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

            Spacer()

            Button(action: { controller.send(.regenerate) }) {
                HStack(spacing: 4) {
                    Text(settings.t(.regenerate))
                        .font(.system(size: 11.5, weight: .medium))
                    Text(verbatim: "⌘R")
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

            Button(action: { controller.send(.confirmSave) }) {
                HStack(spacing: 4) {
                    Text(settings.t(.saveNote))
                        .font(.system(size: 12, weight: .semibold))
                    Text(verbatim: "⌘↩")
                        .font(.system(size: 10, design: .monospaced))
                        .opacity(0.85)
                }
                .foregroundColor(.white)
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(KnotPanelColors.green)
                )
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 2)
    }

    private var availableCategoryNames: [String] {
        var names = settings.taxonomy.categoryNames
        if !context.draft.category.isEmpty && !names.contains(context.draft.category) {
            names.insert(context.draft.category, at: 0)
        }
        return names
    }

    private var fieldBackground: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color(nsColor: .textBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            )
    }

    private func fieldRow<Content: View>(
        label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 48, alignment: .trailing)
            content()
        }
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

    private var categoryBinding: Binding<String> {
        Binding(
            get: { context.draft.category },
            set: { newValue in
                var updated = context.draft
                updated.category = newValue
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

    private func parseTags(_ raw: String) -> [String] {
        let normalized = raw
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "、", with: ",")
        return normalized
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .map { item -> String in
                var stripped = item
                while stripped.hasPrefix("#") {
                    stripped.removeFirst()
                }
                return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
    }
}
