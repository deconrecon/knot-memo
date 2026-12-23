import AppKit
import Foundation
import KnotCore
import SwiftUI

private final class KnotFindHoverTracker {
    var relativePath: String?
}

/// Main view for Knot's "Find" mode (680pt wide): search input row, category filter row,
/// and either a two-column list/preview split or a compact empty/action state.
struct KnotFindView: View {
    static let listWidth: CGFloat = 260
    static let bodyHeight: CGFloat = 400
    static let searchRowHeight: CGFloat = 52
    static let categoryRowHeight: CGFloat = 36

    @ObservedObject var findController: KnotFindController
    @ObservedObject var settings: KnotSettingsStore

    var onOpenLibrarySettings: (() -> Void)? = nil

    @Environment(\.knotTheme) private var theme
    @State private var isComposingSearchIME: Bool = false
    @State private var showSlowLoadingHint: Bool = false
    @State private var hoverTracker = KnotFindHoverTracker() // KNOT-HOOK
    @State private var editBodyLayoutRevision: Int = 0 // KNOT-HOOK
    @State private var supplementInputLayoutRevision: Int = 0 // KNOT-HOOK

    private static let fullDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let listImageRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"!\[[^\]]*\]\([^)]*\)"#,
        options: []
    )

    private static let listLinkRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\[([^\]]*)\]\([^)]*\)"#,
        options: []
    )

    private static let listWhitespaceRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\s+"#,
        options: []
    )

    var body: some View {
        VStack(spacing: 0) {
            searchRow
                .opacity(findController.isBusyWithNote ? 0.45 : 1.0)
                .disabled(findController.isBusyWithNote)
                .allowsHitTesting(!findController.isBusyWithNote)

            categoryRow
                .opacity(findController.isBusyWithNote ? 0.45 : 1.0)
                .disabled(findController.isBusyWithNote)
                .allowsHitTesting(!findController.isBusyWithNote)

            if theme.usesCardShell {
                bodyContent
                    .background(
                        RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                            .fill(theme.surface)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                            .strokeBorder(theme.line, lineWidth: 0.5)
                    )
                    .padding(.horizontal, 6)
                    .padding(.bottom, 2)
            } else {
                Rectangle()
                    .fill(theme.line)
                    .frame(height: 1)

                bodyContent
            }
        }
    }

    // MARK: - Search Row (52pt)

    private var searchRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .regular))
                .foregroundColor(theme.text2)

            ZStack(alignment: .leading) {
                if findController.query.isEmpty && !isComposingSearchIME {
                    Text(settings.t(.findSearchPlaceholder))
                        .font(.system(size: 17))
                        .foregroundColor(theme.text2)
                        .lineLimit(1)
                        .padding(.leading, 2)
                        .allowsHitTesting(false)
                }

                KnotSearchTextField(
                    text: $findController.query,
                    fontSize: 17,
                    textColor: theme.textNS,
                    insertionPointColor: theme.accentNS,
                    focusSignal: findController.searchFocusSignal,
                    selectAllOnFocus: findController.shouldSelectAllOnFocus,
                    onMarkedTextChange: { isComposingSearchIME = $0 }
                )
            }
            .frame(maxWidth: .infinity)

            if let countLabel = resultCountLabel {
                Text(countLabel)
                    .font(.system(size: 12))
                    .foregroundColor(theme.text2)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 20)
        .frame(height: Self.searchRowHeight)
    }

    private var resultCountLabel: String? {
        guard findController.isRootDirectoryConfigured else { return nil }
        // While the snapshot is still loading, an empty list does not mean "0 results".
        if findController.isLoading && findController.results.isEmpty { return nil }
        // KNOT-HOOK: To-Do view count header
        if findController.showsTodosOnly {
            guard !findController.results.isEmpty || findController.hasQuery else { return nil }
            return settings.tf(.findTodoCount, findController.results.count)
        }
        // KNOT-HOOK: Important view count header
        if findController.showsImportantOnly {
            guard !findController.results.isEmpty || findController.hasQuery else { return nil }
            return settings.tf(.findResultCount, findController.results.count)
        }
        if findController.hasQuery {
            return settings.tf(.findResultCount, findController.results.count)
        }
        guard !findController.results.isEmpty else { return nil }
        return settings.tf(.findRecentCount, findController.results.count)
    }

    // MARK: - Category Row (36pt)

    private var categoryRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                categoryButton(title: settings.t(.findCategoryAll), category: nil)

                ForEach(settings.taxonomy.categoryNames, id: \.self) { categoryName in
                    categoryButton(title: categoryName, category: categoryName)
                }

                // KNOT-HOOK: separator + To-Do and Important filter items
                Rectangle()
                    .fill(theme.line)
                    .frame(width: 1, height: 14)

                todoFilterButton

                importantFilterButton
            }
            .padding(.horizontal, 20)
        }
        .frame(height: Self.categoryRowHeight)
    }

    private func categoryButton(title: String, category: String?) -> some View {
        let isSelected = !findController.showsTodosOnly
            && !findController.showsImportantOnly
            && (findController.selectedCategory == category)
        return Button(action: {
            findController.selectCategory(category)
        }) {
            Text(title)
                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                .foregroundColor(isSelected ? theme.text : theme.text2)
                .lineLimit(1)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // KNOT-HOOK: "☐ 待办" filter button matching category tab styling
    private var todoFilterButton: some View {
        let isSelected = findController.showsTodosOnly
        return Button(action: {
            findController.selectTodos()
        }) {
            HStack(spacing: 4) {
                Image(systemName: "square")
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                Text(settings.t(.findCategoryTodos))
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .foregroundColor(isSelected ? theme.text : theme.text2)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // KNOT-HOOK: "★ 重要" filter button matching To-Do filter styling
    private var importantFilterButton: some View {
        let isSelected = findController.showsImportantOnly
        return Button(action: {
            findController.selectImportant()
        }) {
            HStack(spacing: 3) {
                Text(verbatim: "★")
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                Text(settings.t(.importanceHigh))
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .foregroundColor(isSelected ? theme.text : theme.text2)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Body Content

    @ViewBuilder
    private var bodyContent: some View {
        if !findController.isRootDirectoryConfigured {
            unconfiguredRootBody
        } else if !findController.results.isEmpty || findController.isBusyWithNote {
            splitResultsBody
        } else if findController.isLoading {
            loadingBody
        } else if findController.hasQuery {
            noResultsActionBarBody
        } else if findController.snapshot.isEmpty {
            compactMessageBody(settings.t(.findEmptyVaultMessage))
        } else if findController.showsTodosOnly {
            compactMessageBody(settings.t(.findEmptyTodosMessage))
        } else if findController.showsImportantOnly {
            compactMessageBody(settings.t(.findEmptyImportantMessage))
        } else {
            compactMessageBody(settings.t(.findEmptyCategoryMessage))
        }
    }

    private var splitResultsBody: some View {
        HStack(spacing: 0) {
            resultsListColumn
                .frame(width: Self.listWidth)
                .frame(maxHeight: .infinity)
                .background(theme.usesCardShell ? Color.clear : theme.panel)
                .opacity(findController.isBusyWithNote ? 0.45 : 1.0)
                .disabled(findController.isBusyWithNote)
                .allowsHitTesting(!findController.isBusyWithNote)

            Rectangle()
                .fill(theme.line)
                .frame(width: 1)

            rightDetailColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.surface)
        }
        .frame(height: Self.bodyHeight)
    }

    // MARK: - Left Column: Results List (260pt)

    private var resultsListColumn: some View {
        let terms = findController.queryTerms
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(findController.results.enumerated()), id: \.element.relativePath) { index, result in
                        resultRow(
                            result: result,
                            index: index,
                            isSelected: index == findController.selectedIndex,
                            terms: terms
                        )
                        .id(result.relativePath)
                    }
                }
                .padding(.vertical, 6)
            }
            .onChange(of: findController.selectedIndex) { _, newIndex in
                guard findController.results.indices.contains(newIndex) else { return }
                let targetID = findController.results[newIndex].relativePath
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo(targetID)
                }
            }
        }
        // KNOT-HOOK: select the hovered row immediately when right-clicking to open its context menu
        .background(
            KnotRightClickMonitor(isEnabled: !findController.isBusyWithNote) {
                if let hoveredPath = hoverTracker.relativePath {
                    findController.select(relativePath: hoveredPath)
                }
            }
        )
    }

    private func resultRow(
        result: MemorySearchResult,
        index: Int,
        isSelected: Bool,
        terms: [String]
    ) -> some View {
        let isClearSelected = isSelected && theme.usesCardShell
        let titleBaseColor: Color = isClearSelected ? .white : theme.text
        let titleHighlightColor: Color = isClearSelected ? .white : theme.accent
        let titleHighlightWeight: Font.Weight = isClearSelected ? .bold : .semibold

        let snippetBaseColor: Color = isClearSelected ? Color.white.opacity(0.88) : theme.text2
        let snippetHighlightColor: Color = isClearSelected ? .white : theme.accent
        let snippetHighlightWeight: Font.Weight = isClearSelected ? .bold : .regular

        let dateColor: Color = isClearSelected ? Color.white.opacity(0.85) : theme.text2
        let dateText: String = {
            if result.importance == .low,
               let remainingDays = findController.remainingDaysUntilExpiry(for: result.expires),
               remainingDays <= 7 {
                if remainingDays < 0 {
                    // KNOT-HOOK: overdue but protected (open to-dos, references) — not "today"
                    return settings.t(.findExpiredLabel)
                }
                if remainingDays == 0 {
                    return settings.t(.findExpiresToday)
                }
                return settings.tf(.findExpiresInDays, remainingDays)
            }
            return formattedMemoryDate(result.created)
        }()

        let titleAttributed: AttributedString = {
            let bodyTitle = highlightedAttributedString(
                result.title,
                terms: terms,
                baseColor: titleBaseColor,
                highlightColor: titleHighlightColor,
                fontSize: 13.5,
                baseWeight: .semibold,
                highlightWeight: titleHighlightWeight
            )
            switch result.importance {
            case .high:
                var prefix = AttributedString("★ ")
                prefix.foregroundColor = isClearSelected ? .white : theme.accent
                prefix.font = .system(size: 13.5, weight: .semibold)
                return prefix + bodyTitle
            case .low:
                var prefix = AttributedString("⏳ ")
                prefix.foregroundColor = titleBaseColor
                prefix.font = .system(size: 13.5, weight: .semibold)
                return prefix + bodyTitle
            case .normal:
                return bodyTitle
            }
        }()

        let rowFill: Color = {
            guard isSelected else { return .clear }
            return theme.usesCardShell ? theme.accent : theme.chipBg
        }()

        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(titleAttributed)
                .lineLimit(1)
                .truncationMode(.tail)

                Spacer(minLength: 4)

                Text(verbatim: dateText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(dateColor)
                    .fixedSize()
            }

            if findController.showsTodosOnly {
                todoRowSubtitle(
                    for: result.relativePath,
                    isClearSelected: isClearSelected,
                    fallbackColor: snippetBaseColor
                )
            } else {
                let listSnippet = Self.listSnippet(for: result, terms: terms)
                if !listSnippet.isEmpty {
                    Text(
                        highlightedAttributedString(
                            listSnippet,
                            terms: terms,
                            baseColor: snippetBaseColor,
                            highlightColor: snippetHighlightColor,
                            fontSize: 12,
                            baseWeight: .regular,
                            highlightWeight: snippetHighlightWeight
                        )
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
                }
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                .fill(rowFill)
        )
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoverTracker.relativePath = result.relativePath
            } else if hoverTracker.relativePath == result.relativePath {
                hoverTracker.relativePath = nil
            }
        }
        .onTapGesture {
            findController.select(relativePath: result.relativePath)
            if (NSApp.currentEvent?.clickCount ?? 1) >= 2 {
                findController.open(relativePath: result.relativePath)
            }
        }
        // KNOT-HOOK: row context menu (Open, Reveal in Finder, Edit, Supplement, Importance, Copy body, Copy path, Archive, Move to Trash...)
        .contextMenu {
            Button(settings.t(.findActionOpen)) {
                findController.open(relativePath: result.relativePath)
            }
            Button(settings.t(.actionRevealInFinder)) {
                findController.revealInFinder(relativePath: result.relativePath)
            }
            .disabled(findController.isBusyWithNote)
            Button(settings.t(.findActionEdit)) {
                findController.beginEditing(relativePath: result.relativePath)
            }
            Button(settings.t(.findActionSupplementEllipsis)) {
                findController.beginSupplement(relativePath: result.relativePath)
            }
            if findController.lastChangedDate(for: result.relativePath) != nil {
                Button(settings.t(.findHistory)) {
                    findController.beginHistory(relativePath: result.relativePath)
                }
            }
            Menu(settings.t(.findActionImportance)) {
                let currentImportance = findController.entry(for: result.relativePath)?.note.importance ?? result.importance
                ForEach([MemoryImportance.high, .normal, .low], id: \.self) { level in
                    Toggle(
                        importanceMenuTitle(for: level),
                        isOn: Binding(
                            get: { currentImportance == level },
                            set: { isOn in
                                guard isOn || currentImportance != level else { return }
                                findController.select(relativePath: result.relativePath)
                                findController.setImportance(level, for: result.relativePath)
                            }
                        )
                    )
                }
            }
            .disabled(findController.isBusyWithNote)
            Button(settings.t(.findActionCopyBody)) {
                findController.copyBody(relativePath: result.relativePath)
            }
            Button(settings.t(.findActionCopyPath)) {
                findController.copyPath(relativePath: result.relativePath)
            }
            Divider()
            Button(settings.t(.findActionArchive)) {
                findController.archive(relativePath: result.relativePath)
            }
            .disabled(findController.isBusyWithNote)
            Button(role: .destructive) {
                findController.beginDeleteConfirmation(for: result.relativePath)
            } label: {
                Text(settings.t(.findActionMoveToTrashEllipsis))
            }
        }
    }

    // KNOT-HOOK: To-Do view row second line (overdue / due today / count + future due / count only)
    @ViewBuilder
    private func todoRowSubtitle(
        for relativePath: String,
        isClearSelected: Bool,
        fallbackColor: Color
    ) -> some View {
        if let summary = findController.todoSummary(for: relativePath) {
            let today = findController.effectiveTodayString
            let labelAndStyle: (text: String, color: Color, weight: Font.Weight) = {
                if summary.openCount == 0 {
                    return (settings.t(.findTodoRowAllDone), fallbackColor, .regular)
                }
                guard let due = summary.earliestDue else {
                    return (settings.tf(.findTodoRowCount, summary.openCount), fallbackColor, .regular)
                }
                let shortDue = due.count == 10 ? String(due.dropFirst(5)) : due
                if due < today {
                    return (
                        settings.tf(.findTodoRowOverdue, shortDue),
                        isClearSelected ? .white : Color(nsColor: .systemRed),
                        isClearSelected ? .semibold : .medium
                    )
                }
                if due == today {
                    return (
                        settings.t(.findTodoRowDueToday),
                        isClearSelected ? .white : theme.accent,
                        isClearSelected ? .semibold : .medium
                    )
                }
                return (
                    settings.tf(.findTodoRowDueFuture, summary.openCount, shortDue),
                    fallbackColor,
                    .regular
                )
            }()

            Text(labelAndStyle.text)
                .font(.system(size: 12, weight: labelAndStyle.weight))
                .foregroundColor(labelAndStyle.color)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    // MARK: - Right Column: Preview or Inline Editor

    @ViewBuilder
    private var rightDetailColumn: some View {
        if let editState = findController.editState {
            editorColumn(editState: editState)
        } else if let supplementState = findController.supplementState {
            supplementColumn(supplementState: supplementState)
        } else if let historyState = findController.historyState {
            historyColumn(historyState)
        } else {
            previewColumn
        }
    }

    // KNOT-HOOK: inline Markdown editor replacing preview pane when editing
    private func editorColumn(editState: KnotFindController.EditState) -> some View {
        let isSaving = editState.isSaving
        let titleBinding = Binding<String>(
            get: { findController.editState?.title ?? editState.title },
            set: { findController.updateEditTitle($0) }
        )
        let bodyBinding = Binding<String>(
            get: { findController.editState?.body ?? editState.body },
            set: { findController.updateEditBody($0) }
        )

        return VStack(alignment: .leading, spacing: 0) {
            TextField(settings.t(.titlePlaceholder), text: titleBinding)
                .textFieldStyle(.plain)
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(theme.text)
                .tint(theme.accent)
                .disabled(isSaving)
                .opacity(isSaving ? 0.55 : 1.0)

            Rectangle()
                .fill(theme.line)
                .frame(height: 1)
                .padding(.top, 8)
                .padding(.bottom, 10)

            CapturePanelTextView(
                text: bodyBinding,
                fontSize: 14,
                lineHeightMultiple: 1.45, // KNOT-HOOK: raw Markdown reads denser than the rendered preview
                minLines: 12,
                maxLines: 12,
                textColor: theme.textNS,
                insertionPointColor: theme.accentNS,
                placeholder: settings.t(.bodyPlaceholder),
                placeholderColor: theme.text2NS,
                layoutRevision: editBodyLayoutRevision,
                onLayoutInvalidated: { editBodyLayoutRevision &+= 1 },
                startsAtTop: true,
                isEditable: !isSaving
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .opacity(isSaving ? 0.55 : 1.0)
            .disabled(isSaving)
            .allowsHitTesting(!isSaving)
        }
        .padding(.top, 18)
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(KnotEditFocusAnchor(focusSignal: findController.editFocusSignal))
        .id("editor-\(editState.relativePath)")
    }

    @ViewBuilder
    private var previewColumn: some View {
        if let entry = findController.selectedEntry {
            let note = entry.note
            let dateStr = formattedMemoryDate(note.created)
            let metaLine = buildMetadataLine(note: note, formattedDate: dateStr)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(note.title)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(theme.text)
                        .fixedSize(horizontal: false, vertical: true)

                    let changed = findController.lastChangedDate(for: entry.relativePath)
                    if !metaLine.isEmpty || changed != nil {
                        Text(previewMetadata(metaLine, changed: changed))
                            .font(.system(size: 12.5))
                            .foregroundColor(theme.text2)
                            .tint(theme.accent)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 6)
                            .environment(\.openURL, OpenURLAction { _ in
                                findController.beginHistorySelected()
                                return .handled
                            })
                    }

                    KnotMarkdownPreviewView(
                        markdown: note.body,
                        rootDirectoryURL: settings.rootDirectoryURL,
                        todayString: findController.effectiveTodayString,
                        onToggleTask: { task in
                            findController.toggleTask(task, in: entry.relativePath)
                        }
                    )
                    .padding(.top, 16)

                    // KNOT-HOOK: subtle entry button at the end of preview to supplement this memory
                    Button(action: {
                        findController.beginSupplementSelected()
                    }) {
                        Text(settings.t(.findActionSupplementPlus))
                            .font(.system(size: 13))
                            .foregroundColor(theme.accent)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 16)
                }
                .padding(.vertical, 20)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                // KNOT-HOOK: double-clicking preview enters inline edit mode
                .onTapGesture(count: 2) {
                    findController.beginEditingSelected()
                }
            }
            .id(entry.relativePath)
        } else {
            Color.clear
        }
    }

    // KNOT-HOOK: read-only preview above + supplement input below
    private func supplementColumn(supplementState: KnotFindController.SupplementState) -> some View {
        let inputBinding = Binding<String>(
            get: { findController.supplementState?.input ?? supplementState.input },
            set: { findController.updateSupplementInput($0) }
        )
        let entry = findController.entry(for: supplementState.relativePath)
        let previewRootURL = supplementState.rootURL ?? settings.rootDirectoryURL

        return VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let entry {
                        let note = entry.note
                        let dateStr = formattedMemoryDate(note.created)
                        let metaLine = buildMetadataLine(note: note, formattedDate: dateStr)

                        Text(note.title)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(theme.text)
                            .fixedSize(horizontal: false, vertical: true)

                        if !metaLine.isEmpty {
                            Text(metaLine)
                                .font(.system(size: 12.5))
                                .foregroundColor(theme.text2)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 6)
                        }

                        KnotMarkdownPreviewView(
                            markdown: note.body,
                            rootDirectoryURL: previewRootURL,
                            todayString: findController.effectiveTodayString,
                            onToggleTask: nil
                        )
                        .padding(.top, 16)
                    } else {
                        Text(supplementState.originalTitle)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(theme.text)
                            .fixedSize(horizontal: false, vertical: true)

                        KnotMarkdownPreviewView(
                            markdown: supplementState.originalBody,
                            rootDirectoryURL: previewRootURL,
                            todayString: findController.effectiveTodayString,
                            onToggleTask: nil
                        )
                        .padding(.top, 16)
                    }
                }
                .padding(.vertical, 20)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle()
                .fill(theme.line)
                .frame(height: 1)

            CapturePanelTextView(
                text: inputBinding,
                fontSize: 14,
                lineHeightMultiple: 1.5,
                minLines: 3,
                maxLines: 6,
                textColor: theme.textNS,
                insertionPointColor: theme.accentNS,
                placeholder: settings.t(.findSupplementPlaceholder),
                placeholderColor: theme.text2NS,
                layoutRevision: supplementInputLayoutRevision,
                onLayoutInvalidated: { supplementInputLayoutRevision &+= 1 },
                isEditable: !supplementState.isWorking
            )
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .padding(.horizontal, 24)
            .opacity(supplementState.isWorking ? 0.55 : 1.0)
            .disabled(supplementState.isWorking)
            .allowsHitTesting(!supplementState.isWorking)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(KnotEditFocusAnchor(focusSignal: findController.supplementFocusSignal))
        .id("supplement-\(supplementState.relativePath)")
    }

    // KNOT-HOOK: metadata line ending in the link into history; one string so it wraps with the text
    private func previewMetadata(_ metaLine: String, changed: Date?) -> AttributedString {
        var text = AttributedString(metaLine)
        guard let changed else { return text }
        if !metaLine.isEmpty {
            text += AttributedString(" · ")
        }
        var link = AttributedString(settings.tf(.findHistoryChangedAt, findController.historyTimeString(changed)))
        link.link = URL(string: "knot-history:open")
        link.foregroundColor = theme.accent
        link.underlineStyle = .single
        return text + link
    }

    // MARK: - History (KNOT-HOOK)

    private static let historyRowHeight: CGFloat = 26
    private static let historyVisibleRows = 5

    private func historyColumn(_ history: KnotFindController.HistoryState) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(history.note.title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(theme.text)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(settings.tf(.findHistoryCount, history.versions.count))
                    .font(.system(size: 12.5))
                    .foregroundColor(theme.text2)
            }
            .padding(.top, 20)
            .padding(.horizontal, 24)
            .padding(.bottom, 8)

            historyVersionList(history)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)

            Rectangle()
                .fill(theme.line)
                .frame(height: 1)

            ScrollView {
                if let diff = history.diff {
                    historyDiffView(diff)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            // A new version starts at the top again.
            .id(history.versions[history.selectedIndex].fileName)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .id("history-\(history.relativePath)")
    }

    private func historyVersionList(_ history: KnotFindController.HistoryState) -> some View {
        let selectedName = history.versions[history.selectedIndex].fileName
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(history.versions.enumerated()), id: \.element.fileName) { index, version in
                        historyVersionRow(version, index: index, isSelected: index == history.selectedIndex)
                    }
                }
            }
            .frame(height: CGFloat(min(history.versions.count, Self.historyVisibleRows)) * Self.historyRowHeight)
            .onChange(of: selectedName) { _, name in
                proxy.scrollTo(name)
            }
        }
    }

    private func historyVersionRow(_ version: MemoryHistoryVersion, index: Int, isSelected: Bool) -> some View {
        let isClearSelected = isSelected && theme.usesCardShell
        let timeText = findController.historyTimeString(version.date)
        let time = timeText.prefix(1).uppercased() + timeText.dropFirst() // "Today" starts the row
        let label: String
        switch version.action {
        case .update: label = settings.tf(.findHistoryBeforeUpdate, version.actor)
        case .edit: label = settings.t(.findHistoryBeforeEdit)
        case .supplement: label = settings.t(.findHistoryBeforeSupplement)
        case .append: label = settings.t(.findHistoryBeforeAppend)
        case .restore: label = settings.t(.findHistoryBeforeRestore)
        }

        return Button(action: { findController.selectHistoryVersion(index: index) }) {
            HStack(spacing: 8) {
                Text(verbatim: time)
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundColor(isClearSelected ? .white : theme.text)
                    .fixedSize()
                Spacer(minLength: 4)
                Text(label)
                    .font(.system(size: 13))
                    .foregroundColor(isClearSelected ? Color.white.opacity(0.88) : (isSelected ? theme.text : theme.text2))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 10)
            .frame(height: Self.historyRowHeight)
            .background(
                RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                    .fill(isSelected ? (theme.usesCardShell ? theme.accent : theme.line) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(time), \(label)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .id(version.fileName)
    }

    @ViewBuilder
    private func historyDiffView(_ diff: MemoryHistoryDiff) -> some View {
        if diff.isEmpty {
            historyNote(settings.t(diff.onlyWhitespaceDiffers ? .findHistoryWhitespaceOnly : .findHistorySame))
        } else {
            LazyVStack(alignment: .leading, spacing: 2) {
                historyNote(
                    "\(settings.t(.findHistoryDiffHeading))    ＋ \(settings.t(.findHistoryDiffReturnsLegend))"
                        + "   − \(settings.t(.findHistoryDiffGoesLegend))"
                )
                .padding(.bottom, 6)

                ForEach(Array(historyDiffRows(diff).enumerated()), id: \.offset) { _, row in
                    switch row {
                    case .line(let kind, let text, let emphasis):
                        historyDiffLine(kind, text, emphasis: emphasis)
                    case .skip:
                        historyNote("⋯")
                            .padding(.leading, 14)
                    case .space:
                        Color.clear.frame(height: 6)
                    }
                }

                if !diff.hunks.isEmpty, diff.unchangedLineCount > 0 {
                    historyNote(settings.tf(.findHistoryUnchangedLines, diff.unchangedLineCount))
                        .padding(.top, 6)
                }
            }
        }
    }

    private enum HistoryDiffRow {
        case line(MemoryHistoryDiff.Kind, String, Range<Int>?)
        case skip, space
    }

    // One flat list: a lazy stack left rows out when hunks were nested `ForEach`es.
    private func historyDiffRows(_ diff: MemoryHistoryDiff) -> [HistoryDiffRow] {
        var rows: [HistoryDiffRow] = []
        for change in diff.fieldChanges {
            let format = historyFieldFormat(change.field)
            rows.append(.line(.returns, settings.tf(format, change.restored), nil))
            rows.append(.line(.goes, settings.tf(format, change.current), nil))
        }
        for (index, hunk) in diff.hunks.enumerated() {
            if index > 0 {
                rows.append(.skip)
            } else if !diff.fieldChanges.isEmpty {
                rows.append(.space)
            }
            rows += hunk.map { .line($0.kind, $0.text, $0.emphasis) }
        }
        return rows
    }

    private func historyFieldFormat(_ field: MemoryHistoryDiff.Field) -> L10n {
        switch field {
        case .title: return .findHistoryFieldTitle
        case .tags: return .findHistoryFieldTags
        case .summary: return .findHistoryFieldSummary
        }
    }

    private func historyNote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundColor(theme.text2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
    }

    private func historyDiffLine(
        _ kind: MemoryHistoryDiff.Kind,
        _ text: String,
        emphasis: Range<Int>? = nil
    ) -> some View {
        let returns = kind == .returns
        let color = Color(nsColor: returns ? .systemGreen : .systemRed)
        var attributed = AttributedString(text)
        if let emphasis, !emphasis.isEmpty, emphasis.upperBound <= attributed.characters.count {
            let start = attributed.characters.index(attributed.startIndex, offsetBy: emphasis.lowerBound)
            let end = attributed.characters.index(start, offsetBy: emphasis.count)
            attributed[start..<end].backgroundColor = color.opacity(0.28)
        }

        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: returns ? "＋" : "−")
                .frame(width: 14)
            Text(attributed)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .foregroundColor(theme.text)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(color.opacity(0.13))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(settings.t(returns ? .findHistoryLineReturns : .findHistoryLineGoes)) \(text)")
    }

    private func formattedMemoryDate(_ date: Date) -> String {
        let fullDate = Self.fullDateFormatter.string(from: date)
        let today = findController.effectiveTodayString
        if fullDate.prefix(4) == today.prefix(4), fullDate.count == 10 {
            return String(fullDate.dropFirst(5))
        }
        return fullDate
    }

    private func importanceMenuTitle(for importance: MemoryImportance) -> String {
        switch importance {
        case .high:
            return settings.t(.importanceHigh)
        case .normal:
            return settings.t(.importanceNormal)
        case .low:
            return settings.t(.importanceLow)
        }
    }

    private func buildMetadataLine(note: MemoryNote, formattedDate: String) -> String {
        var parts: [String] = []
        let trimmedCategory = note.category.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCategory.isEmpty {
            parts.append(trimmedCategory)
        }
        if !note.tags.isEmpty {
            parts.append(note.tags.map { "#\($0)" }.joined(separator: " "))
        }
        parts.append(settings.tf(.findMetaCreatedAt, formattedDate))
        switch note.importance {
        case .high:
            parts.append(settings.t(.importanceHighChip))
        case .low:
            if let expires = note.expires?.trimmingCharacters(in: .whitespacesAndNewlines), !expires.isEmpty {
                parts.append(settings.tf(.findMetaTemporaryExpires, expires))
            } else {
                parts.append(settings.t(.importanceLow))
            }
        case .normal:
            break
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Compact Empty / Unconfigured / No-Result States

    private var noResultsActionBarBody: some View {
        Button(action: { findController.createNoteFromQuery() }) {
            HStack(spacing: 12) {
                Text(settings.tf(.findCreateNoteAction, findController.trimmedQuery))
                    .font(.system(size: 13.5))
                    .foregroundColor(theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 8)

                if theme.usesKeycapChrome {
                    Text(verbatim: "↩")
                        .font(.system(size: 11, design: .monospaced))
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
                    Text(verbatim: "↩")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(theme.text2)
                }
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(
                RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                    .fill(theme.chipBg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                    .strokeBorder(theme.chipBorder ?? .clear, lineWidth: theme.chipBorder == nil ? 0 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func compactMessageBody(_ message: String) -> some View {
        HStack {
            Text(message)
                .font(.system(size: 13))
                .foregroundColor(theme.text2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .frame(height: 56)
    }

    private var unconfiguredRootBody: some View {
        HStack(spacing: 10) {
            Text(settings.t(.findNoRootDirectoryMessage))
                .font(.system(size: 13))
                .foregroundColor(theme.text2)

            Button(action: { onOpenLibrarySettings?() }) {
                Text(settings.t(.actionOpenSettings))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(theme.accent)
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .frame(height: 56)
    }

    private var loadingBody: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.75)
            // A first read of a protected folder (e.g. ~/Documents) blocks until the user answers
            // the macOS privacy prompt, so explain a long wait instead of spinning silently.
            if showSlowLoadingHint {
                Text(settings.t(.findSlowLoadingHint))
                    .font(.system(size: 12))
                    .foregroundColor(theme.text2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .frame(height: 56)
        .task {
            showSlowLoadingHint = false
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { showSlowLoadingHint = true }
        }
    }

    // MARK: - Highlighting Helper

    /// One-line list subtitle: the summary when it already contains a hit (or there is no query);
    /// otherwise the search snippet without Markdown markers, starting a few characters before the
    /// first hit so the highlighted word stays visible in the narrow list column.
    static func listSnippet(for result: MemorySearchResult, terms: [String]) -> String {
        let summary = plainListText(result.summary)
        if terms.isEmpty {
            return summary.isEmpty ? plainListText(result.snippet) : summary
        }
        let text: String
        if !summary.isEmpty, firstHitOffset(in: summary, terms: terms) != nil {
            text = summary
        } else {
            text = plainListText(result.snippet)
        }
        // The list column shows roughly 16 CJK characters; only shift when the hit would be cut off.
        let longestTerm = terms.map(\.count).max() ?? 0
        guard let hit = firstHitOffset(in: text, terms: terms), hit + longestTerm > 16 else { return text }
        let start = text.index(text.startIndex, offsetBy: max(0, hit - 6))
        var tail = String(text[start...])
        while tail.hasPrefix("…") || tail.hasPrefix(".") { tail.removeFirst() }
        return "…" + tail
    }

    private static func plainListText(_ raw: String) -> String {
        var lines: [String] = []
        for line in raw.components(separatedBy: .newlines) {
            var t = line.trimmingCharacters(in: .whitespaces)
            for prefix in ["#### ", "### ", "## ", "# ", "- [ ] ", "- [x] ", "- ", "* ", "+ ", "> "] where t.hasPrefix(prefix) {
                t.removeFirst(prefix.count)
                break
            }
            if !t.isEmpty { lines.append(t) }
        }
        var text = lines.joined(separator: " ")
        for marker in ["**", "__", "`", "~~"] {
            text = text.replacingOccurrences(of: marker, with: "")
        }
        text = replacingRegex(listImageRegex, in: text, withTemplate: "")
        text = replacingRegex(listLinkRegex, in: text, withTemplate: "$1")
        text = replacingRegex(listWhitespaceRegex, in: text, withTemplate: " ")
        return text.trimmingCharacters(in: .whitespaces)
    }

    private static func replacingRegex(
        _ regex: NSRegularExpression?,
        in text: String,
        withTemplate template: String
    ) -> String {
        guard let regex else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }

    private static func firstHitOffset(in text: String, terms: [String]) -> Int? {
        var best: Int?
        for term in terms where !term.isEmpty {
            if let range = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
                let offset = text.distance(from: text.startIndex, to: range.lowerBound)
                best = min(best ?? offset, offset)
            }
        }
        return best
    }

    private func highlightedAttributedString(
        _ text: String,
        terms: [String],
        baseColor: Color,
        highlightColor: Color,
        fontSize: CGFloat,
        baseWeight: Font.Weight,
        highlightWeight: Font.Weight
    ) -> AttributedString {
        var attributed = AttributedString(text)
        attributed.foregroundColor = baseColor
        attributed.font = .system(size: fontSize, weight: baseWeight)

        guard !terms.isEmpty, !text.isEmpty else { return attributed }

        var rawRanges: [Range<String.Index>] = []
        for term in terms where !term.isEmpty {
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let found = text.range(of: term, options: [.caseInsensitive], range: searchStart..<text.endIndex) {
                rawRanges.append(found)
                searchStart = found.upperBound
            }
        }
        guard !rawRanges.isEmpty else { return attributed }

        rawRanges.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = []
        for range in rawRanges {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                let extended = last.lowerBound..<max(last.upperBound, range.upperBound)
                merged[merged.count - 1] = extended
            } else {
                merged.append(range)
            }
        }

        for range in merged {
            guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
                  let upper = AttributedString.Index(range.upperBound, within: attributed) else {
                continue
            }
            attributed[lower..<upper].foregroundColor = highlightColor
            if highlightWeight != baseWeight {
                attributed[lower..<upper].font = .system(size: fontSize, weight: highlightWeight)
            }
        }
        return attributed
    }
}

// MARK: - Borderless Search Field with Accent Cursor & Select-All Focus

private final class KnotAccentCursorTextField: NSTextField {
    var insertionPointColor: NSColor = .controlAccentColor {
        didSet {
            if let editor = currentEditor() as? NSTextView {
                editor.insertionPointColor = insertionPointColor
            }
        }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted, let editor = currentEditor() as? NSTextView {
            editor.insertionPointColor = insertionPointColor
        }
        return accepted
    }
}

private struct KnotSearchTextField: NSViewRepresentable {
    @Binding var text: String
    var fontSize: CGFloat = 17
    var textColor: NSColor
    var insertionPointColor: NSColor
    var focusSignal: Int
    var selectAllOnFocus: Bool
    var onMarkedTextChange: ((Bool) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> KnotAccentCursorTextField {
        let field = KnotAccentCursorTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
        field.textColor = textColor
        field.insertionPointColor = insertionPointColor
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.stringValue = text
        context.coordinator.lastFocusSignal = -1
        return field
    }

    func updateNSView(_ nsView: KnotAccentCursorTextField, context: Context) {
        context.coordinator.parent = self

        let font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
        if nsView.font != font {
            nsView.font = font
        }
        nsView.textColor = textColor
        nsView.insertionPointColor = insertionPointColor

        let editor = nsView.currentEditor() as? NSTextView
        let isComposingIME = editor?.hasMarkedText() ?? false
        if !isComposingIME && nsView.stringValue != text {
            nsView.stringValue = text
        }

        if focusSignal != 0 && focusSignal != context.coordinator.lastFocusSignal {
            context.coordinator.lastFocusSignal = focusSignal
            let shouldSelectAll = selectAllOnFocus
            DispatchQueue.main.async {
                guard let window = nsView.window else { return }
                window.makeFirstResponder(nsView)
                if let activeEditor = nsView.currentEditor() as? NSTextView {
                    activeEditor.insertionPointColor = nsView.insertionPointColor
                    if shouldSelectAll {
                        activeEditor.selectAll(nil)
                    } else {
                        let end = (activeEditor.string as NSString).length
                        activeEditor.setSelectedRange(NSRange(location: end, length: 0))
                    }
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: KnotAccentCursorTextField, context: Context) -> CGSize? {
        let width = max(proposal.width ?? 200, 60)
        let intrinsic = nsView.intrinsicContentSize.height
        let height = intrinsic > 0 ? ceil(intrinsic) : 24
        return CGSize(width: width, height: height)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: KnotSearchTextField
        var lastFocusSignal: Int = 0

        init(_ parent: KnotSearchTextField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            if let field = obj.object as? KnotAccentCursorTextField,
               let editor = field.currentEditor() as? NSTextView {
                editor.insertionPointColor = field.insertionPointColor
            }
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let hasMarked = (field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
            parent.onMarkedTextChange?(hasMarked)
            if hasMarked {
                return
            }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            parent.onMarkedTextChange?(false)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            // Prevent Escape from reverting the search field while EscapeKeyMonitor handles dismissal.
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                return true
            }
            return false
        }
    }
}

// MARK: - Markdown Preview Renderer

/// Renders a Knot note's Markdown body into styled SwiftUI blocks:
/// - 14pt body with 1.6 line height and inline formatting (bold, italic, code, links)
/// - `#` headings as bold subheadings (`原始记录` / `Original Record` rendered as 12.5pt secondary)
/// - Ordered/unordered lists and continuation lines preserving indentation
/// - Strips `![](assets/...)` / `![](../assets/...)` links from prose and displays 64×64 thumbnails below body
private struct KnotMarkdownPreviewView: View {
    let markdown: String
    let rootDirectoryURL: URL?
    let todayString: String // KNOT-HOOK
    var onToggleTask: ((MemoryTask) -> Void)? = nil // KNOT-HOOK

    @Environment(\.knotTheme) private var theme

    private enum Block: Identifiable {
        case heading(id: Int, text: AttributedString)
        case rawRecordHeading(id: Int, text: String)
        case paragraph(id: Int, text: AttributedString)
        case taskItem(id: Int, task: MemoryTask, attributedText: AttributedString, indentLevel: Int) // KNOT-HOOK
        case listItem(id: Int, marker: String, text: AttributedString, indentLevel: Int)
        case indentedLine(id: Int, text: AttributedString, indentLevel: Int)
        case blockquote(id: Int, text: AttributedString)
        case codeBlock(id: Int, code: String)

        var id: Int {
            switch self {
            case .heading(let id, _),
                 .rawRecordHeading(let id, _),
                 .paragraph(let id, _),
                 .taskItem(let id, _, _, _),
                 .listItem(let id, _, _, _),
                 .indentedLine(let id, _, _),
                 .blockquote(let id, _),
                 .codeBlock(let id, _):
                return id
            }
        }
    }

    private struct ParsedDocument {
        let mainBlocks: [Block]
        let imageRelativePaths: [String]
        let rawRecordBlocks: [Block]
        let postRawRecordBlocks: [Block]
    }

    @MainActor
    private static var parseCache: [(markdown: String, document: ParsedDocument)] = []
    private static let parseCacheLimit = 8

    @MainActor
    private static func cachedParse(_ rawMarkdown: String) -> ParsedDocument {
        if let existingIndex = parseCache.firstIndex(where: { $0.markdown == rawMarkdown }) {
            let entry = parseCache.remove(at: existingIndex)
            parseCache.append(entry)
            return entry.document
        }
        let document = parse(rawMarkdown)
        parseCache.append((markdown: rawMarkdown, document: document))
        if parseCache.count > parseCacheLimit {
            parseCache.removeFirst(parseCache.count - parseCacheLimit)
        }
        return document
    }

    var body: some View {
        let doc = Self.cachedParse(markdown)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(doc.mainBlocks) { block in
                blockView(block)
            }

            if !doc.imageRelativePaths.isEmpty {
                imageThumbnailsRow(paths: doc.imageRelativePaths)
                    .padding(.top, doc.mainBlocks.isEmpty ? 0 : 6)
            }

            if !doc.rawRecordBlocks.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(doc.rawRecordBlocks) { block in
                        blockView(block)
                    }
                }
                .padding(.top, (doc.mainBlocks.isEmpty && doc.imageRelativePaths.isEmpty) ? 0 : 10)
            }

            if !doc.postRawRecordBlocks.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(doc.postRawRecordBlocks) { block in
                        blockView(block)
                    }
                }
                .padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in
            handleOpenURL(url)
        })
    }

    @ViewBuilder
    private func blockView(_ block: Block) -> some View {
        switch block {
        case .heading(_, let text):
            Text(text)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundColor(theme.text)
                .lineSpacing(5.5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)

        case .rawRecordHeading(_, let text):
            Text(text)
                .font(.system(size: 12.5))
                .foregroundColor(theme.text2)
                .fixedSize(horizontal: false, vertical: true)

        case .paragraph(_, let text):
            Text(text)
                .font(.system(size: 14))
                .foregroundColor(theme.text)
                .lineSpacing(5.5)
                .fixedSize(horizontal: false, vertical: true)

        // KNOT-HOOK: interactive Markdown task checkbox with optional due-date chip (done date hidden)
        case .taskItem(_, let task, let attributedText, let indentLevel):
            HStack(alignment: .top, spacing: 7) {
                Button(action: {
                    onToggleTask?(task)
                }) {
                    Image(systemName: task.isDone ? "checkmark.square.fill" : "square")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundColor(task.isDone ? theme.accent : theme.text2)
                        .frame(width: 16, height: 21, alignment: .center)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(onToggleTask == nil)

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(attributedText)
                        .font(.system(size: 14))
                        .strikethrough(task.isDone, color: theme.text2)
                        .foregroundColor(task.isDone ? theme.text2 : theme.text)
                        .lineSpacing(5.5)
                        .fixedSize(horizontal: false, vertical: true)

                    if let due = task.due {
                        HStack(spacing: 3) {
                            Image(systemName: "calendar")
                                .font(.system(size: 10))
                            Text(verbatim: due)
                                .font(.system(size: 11, design: .monospaced))
                        }
                        .foregroundColor(taskDueColor(due: due, isDone: task.isDone))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(theme.chipBg)
                        )
                        .fixedSize()
                    }
                }
            }
            .padding(.leading, CGFloat(indentLevel) * 14 + 2)

        case .listItem(_, let marker, let text, let indentLevel):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: marker)
                    .font(.system(size: 14))
                    .foregroundColor(theme.text2)
                Text(text)
                    .font(.system(size: 14))
                    .foregroundColor(theme.text)
                    .lineSpacing(5.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indentLevel) * 14 + 2)

        case .indentedLine(_, let text, let indentLevel):
            Text(text)
                .font(.system(size: 14))
                .foregroundColor(theme.text)
                .lineSpacing(5.5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, CGFloat(max(indentLevel, 1)) * 14 + 2)

        case .blockquote(_, let text):
            HStack(alignment: .top, spacing: 8) {
                Rectangle()
                    .fill(theme.line)
                    .frame(width: 2)
                Text(text)
                    .font(.system(size: 14))
                    .foregroundColor(theme.text2)
                    .lineSpacing(5.5)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .codeBlock(_, let code):
            Text(verbatim: code)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundColor(theme.text)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                        .fill(theme.chipBg)
                )
        }
    }

    private func handleOpenURL(_ url: URL) -> OpenURLAction.Result {
        guard url.scheme == nil || url.scheme?.isEmpty == true else {
            return .systemAction
        }
        guard let rootURL = rootDirectoryURL else {
            return .discarded
        }
        var relative = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        if relative.hasPrefix("../") {
            relative.removeFirst(3)
        } else if relative.hasPrefix("./") {
            relative.removeFirst(2)
        }
        let decoded = AttachmentLinks.decodePath(relative)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decoded.isEmpty, !decoded.hasPrefix("/") else {
            return .discarded
        }
        let standardizedRoot = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = standardizedRoot
            .appendingPathComponent(decoded, isDirectory: false)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let rootPath = standardizedRoot.path.hasSuffix("/")
            ? standardizedRoot.path
            : standardizedRoot.path + "/"
        guard candidate.path.hasPrefix(rootPath),
              FileManager.default.fileExists(atPath: candidate.path) else {
            return .discarded
        }
        NSWorkspace.shared.open(candidate)
        return .handled
    }

    private func imageThumbnailsRow(paths: [String]) -> some View {
        KnotFlowChipsLayout(spacing: 8, lineSpacing: 8) {
            ForEach(paths, id: \.self) { relPath in
                thumbnailItem(relativePath: relPath)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func thumbnailItem(relativePath: String) -> some View {
        let fileURL = rootDirectoryURL?.appendingPathComponent(relativePath, isDirectory: false)
        let loadedImage = fileURL.flatMap { KnotAttachmentImageCache.image(at: $0) }

        Button(action: {
            if let fileURL {
                NSWorkspace.shared.open(fileURL)
            }
        }) {
            Group {
                if let loadedImage {
                    Image(nsImage: loadedImage)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        theme.chipBg
                        Image(systemName: "photo")
                            .font(.system(size: 18))
                            .foregroundColor(theme.text2)
                    }
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                    .strokeBorder(theme.line, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func taskDueColor(due: String, isDone: Bool) -> Color {
        if isDone {
            return theme.text2
        }
        if due < todayString {
            return Color(nsColor: .systemRed)
        }
        if due == todayString {
            return theme.accent
        }
        return theme.text2
    }

    private static func inlineMarkdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let parsed = try? AttributedString(markdown: text, options: options) {
            return parsed
        }
        return AttributedString(text)
    }

    // MARK: - Markdown Block Parser

    private static let orderedListRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(\s*)(\d+\.)\s+(.*)$"#,
        options: []
    )

    private static func parse(_ rawMarkdown: String) -> ParsedDocument {
        let normalized = rawMarkdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        // KNOT-HOOK: reuse MemoryTasks.parse so checkbox indices, code-fence skipping, and raw-record cutoff stay identical
        let parsedTasks = MemoryTasks.parse(body: normalized)
        var tasksByLine: [Int: MemoryTask] = [:]
        tasksByLine.reserveCapacity(parsedTasks.count)
        for task in parsedTasks {
            tasksByLine[task.lineIndex] = task
        }

        enum SectionRegion {
            case main
            case rawRecord
            case postRawRecord
        }

        var mainBlocks: [Block] = []
        var rawRecordBlocks: [Block] = []
        var postRawRecordBlocks: [Block] = []
        var imagePaths: [String] = []
        var seenImages: Set<String> = []
        var region: SectionRegion = .main
        var fenceTracker = MarkdownFenceTracker()
        var inCodeFence = false
        var codeLines: [String] = []
        var paragraphBuffer: [String] = []
        var nextID = 0

        func appendBlock(_ block: Block) {
            switch region {
            case .main:
                mainBlocks.append(block)
            case .rawRecord:
                rawRecordBlocks.append(block)
            case .postRawRecord:
                postRawRecordBlocks.append(block)
            }
        }

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            let joined = paragraphBuffer.joined(separator: "\n")
            paragraphBuffer.removeAll()
            appendBlock(.paragraph(id: nextID, text: inlineMarkdown(joined)))
            nextID += 1
        }

        for (lineIndex, rawLine) in lines.enumerated() {
            switch fenceTracker.consume(rawLine) {
            case .fenceDelimiter:
                flushParagraph()
                if inCodeFence {
                    appendBlock(.codeBlock(id: nextID, code: codeLines.joined(separator: "\n")))
                    nextID += 1
                    codeLines.removeAll()
                    inCodeFence = false
                } else {
                    inCodeFence = true
                }
                continue
            case .code:
                codeLines.append(rawLine)
                continue
            case .text:
                break
            }

            // Extract `![](assets/...)` or `![](../assets/...)` image links
            let (lineWithoutImages, extractedPaths) = extractAssetImages(from: rawLine)
            for path in extractedPaths where !seenImages.contains(path) {
                seenImages.insert(path)
                imagePaths.append(path)
            }

            // KNOT-HOOK: interactive task items outside code blocks and raw record section
            if region != .rawRecord, let task = tasksByLine[lineIndex] {
                flushParagraph()
                let indentLevel = countLeadingSpaces(rawLine) / 2
                appendBlock(.taskItem(
                    id: nextID,
                    task: task,
                    attributedText: inlineMarkdown(task.text),
                    indentLevel: indentLevel
                ))
                nextID += 1
                continue
            }

            let trimmed = lineWithoutImages.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            // Headings (`#`..`######` followed by space)
            if let heading = parseHeading(trimmed) {
                flushParagraph()
                if MemoryTasks.isRawRecordHeading(trimmed) {
                    region = .rawRecord
                    appendBlock(.rawRecordHeading(id: nextID, text: heading.title))
                } else {
                    if region == .rawRecord && heading.level <= 2 {
                        region = .postRawRecord
                    }
                    appendBlock(.heading(id: nextID, text: inlineMarkdown(heading.title)))
                }
                nextID += 1
                continue
            }

            // Blockquotes (`> ...`)
            if trimmed.hasPrefix(">") {
                flushParagraph()
                var content = String(trimmed.dropFirst())
                if content.hasPrefix(" ") {
                    content.removeFirst()
                }
                appendBlock(.blockquote(id: nextID, text: inlineMarkdown(content)))
                nextID += 1
                continue
            }

            // Unordered lists (`- `, `* `, `+ `)
            if let (indentLevel, itemText) = parseUnorderedList(lineWithoutImages) {
                flushParagraph()
                appendBlock(.listItem(
                    id: nextID,
                    marker: "•",
                    text: inlineMarkdown(itemText),
                    indentLevel: indentLevel
                ))
                nextID += 1
                continue
            }

            // Ordered lists (`1. `, `2. `, ...)
            if let (indentLevel, marker, itemText) = parseOrderedList(lineWithoutImages) {
                flushParagraph()
                appendBlock(.listItem(
                    id: nextID,
                    marker: marker,
                    text: inlineMarkdown(itemText),
                    indentLevel: indentLevel
                ))
                nextID += 1
                continue
            }

            // Indented continuation lines (e.g. `  答：...` beneath `- 问：...`)
            let leadingSpaces = countLeadingSpaces(lineWithoutImages)
            if leadingSpaces >= 2 {
                flushParagraph()
                appendBlock(.indentedLine(
                    id: nextID,
                    text: inlineMarkdown(trimmed),
                    indentLevel: leadingSpaces / 2
                ))
                nextID += 1
                continue
            }

            paragraphBuffer.append(lineWithoutImages)
        }

        flushParagraph()
        if inCodeFence && !codeLines.isEmpty {
            appendBlock(.codeBlock(id: nextID, code: codeLines.joined(separator: "\n")))
        }

        return ParsedDocument(
            mainBlocks: mainBlocks,
            imageRelativePaths: imagePaths,
            rawRecordBlocks: rawRecordBlocks,
            postRawRecordBlocks: postRawRecordBlocks
        )
    }

    private static func extractAssetImages(from line: String) -> (String, [String]) {
        let links = AttachmentLinks.imageLinks(in: line)
        guard !links.isEmpty else { return (line, []) }

        let sortedLinks = links.sorted { $0.range.lowerBound < $1.range.lowerBound }
        let paths = sortedLinks.map(\.path).filter { $0.hasPrefix("assets/") && !$0.contains("..") }
        var kept = ""
        kept.reserveCapacity(line.count)
        var cursor = line.startIndex
        for link in sortedLinks {
            guard link.range.lowerBound >= cursor,
                  link.range.upperBound <= line.endIndex else {
                continue
            }
            kept.append(contentsOf: line[cursor..<link.range.lowerBound])
            cursor = link.range.upperBound
        }
        if cursor < line.endIndex {
            kept.append(contentsOf: line[cursor..<line.endIndex])
        }
        return (kept, paths)
    }

    private static func parseHeading(_ trimmedLine: String) -> (level: Int, title: String)? {
        var hashes = 0
        var idx = trimmedLine.startIndex
        while idx < trimmedLine.endIndex && trimmedLine[idx] == "#" && hashes < 6 {
            hashes += 1
            idx = trimmedLine.index(after: idx)
        }
        guard hashes > 0, idx < trimmedLine.endIndex, trimmedLine[idx] == " " else {
            return nil
        }
        let title = trimmedLine[idx...].trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : (hashes, title)
    }

    private static func countLeadingSpaces(_ line: String) -> Int {
        var count = 0
        for ch in line {
            if ch == " " {
                count += 1
            } else if ch == "\t" {
                count += 2
            } else {
                break
            }
        }
        return count
    }

    private static func parseUnorderedList(_ line: String) -> (Int, String)? {
        let leading = countLeadingSpaces(line)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        for prefix in ["- ", "* ", "+ "] {
            if trimmed.hasPrefix(prefix) {
                let body = String(trimmed.dropFirst(prefix.count))
                return (leading / 2, body)
            }
        }
        return nil
    }

    private static func parseOrderedList(_ line: String) -> (Int, String, String)? {
        guard let regex = orderedListRegex else { return nil }
        let nsLine = line as NSString
        let range = NSRange(location: 0, length: nsLine.length)
        guard let match = regex.firstMatch(in: line, options: [], range: range),
              match.numberOfRanges == 4 else {
            return nil
        }
        let leadingStr = nsLine.substring(with: match.range(at: 1))
        let marker = nsLine.substring(with: match.range(at: 2))
        let body = nsLine.substring(with: match.range(at: 3))
        let indent = countLeadingSpaces(leadingStr) / 2
        return (indent, marker, body)
    }
}

// MARK: - Right-Click Row Selection & Editor Focus Helpers (KNOT-HOOK)

private struct KnotRightClickMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let onRightClick: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isEnabled: isEnabled, onRightClick: onRightClick)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onRightClick = onRightClick
        context.coordinator.attach(to: nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Coordinator {
        var isEnabled: Bool
        var onRightClick: () -> Void
        private weak var hostView: NSView?
        private var monitor: Any?

        init(isEnabled: Bool, onRightClick: @escaping () -> Void) {
            self.isEnabled = isEnabled
            self.onRightClick = onRightClick
        }

        func attach(to view: NSView) {
            hostView = view
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
                MainActor.assumeIsolated {
                    self?.handleRightMouseDown(event)
                }
                return event
            }
        }

        func detach() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            hostView = nil
        }

        @MainActor
        private func handleRightMouseDown(_ event: NSEvent) {
            guard isEnabled,
                  let view = hostView,
                  let window = view.window,
                  event.window === window else {
                return
            }
            let localPoint = view.convert(event.locationInWindow, from: nil)
            if view.bounds.contains(localPoint) {
                onRightClick()
            }
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
    }
}

private struct KnotEditFocusAnchor: NSViewRepresentable {
    let focusSignal: Int

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.lastSignal = -1
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard focusSignal != 0, focusSignal != context.coordinator.lastSignal else { return }
        context.coordinator.lastSignal = focusSignal
        DispatchQueue.main.async {
            guard let window = nsView.window,
                  let contentView = window.contentView,
                  let textView = Self.findEditableTextView(in: contentView),
                  textView.isEditable else {
                return
            }
            window.makeFirstResponder(textView)
        }
    }

    private static func findEditableTextView(in view: NSView) -> EditableTextView? {
        if let tv = view as? EditableTextView {
            return tv
        }
        for subview in view.subviews {
            if let found = findEditableTextView(in: subview) {
                return found
            }
        }
        return nil
    }

    final class Coordinator {
        var lastSignal: Int = 0
    }
}
