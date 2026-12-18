import Foundation

/// Builds fallback/raw drafts and normalizes LLM draft payloads against the active taxonomy.
public enum FallbackDraftBuilder {
    /// Builds a raw draft (category = Inbox, status = raw) from raw input + Q&A.
    public static func buildRawDraft(
        rawInput: String,
        qaHistory: [QATurn] = [],
        attachments: [AttachmentRef] = [],
        inboxCategory: String,
        defaultTitle: String? = nil,
        language: ResolvedLanguage = .zhHans
    ) -> MemoryDraft {
        let fallbackTitle = defaultTitle ?? L10n.untitledNote.text(language)
        let trimmedInput = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let derivedTitle = deriveTitle(from: trimmedInput, fallback: fallbackTitle)
        let derivedSummary = deriveSummary(from: trimmedInput)

        var bodyParts: [String] = []
        if !trimmedInput.isEmpty {
            bodyParts.append(trimmedInput)
        }

        let answeredTurns = qaHistory.filter {
            !$0.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if !answeredTurns.isEmpty {
            let qPrefix = L10n.noteQuestionPrefix.text(language)
            let aPrefix = L10n.noteAnswerPrefix.text(language)
            let qaBlock = answeredTurns.map { turn in
                "- \(qPrefix)\(turn.question)\n  \(aPrefix)\(turn.answer)"
            }.joined(separator: "\n")
            bodyParts.append(qaBlock)
        }

        return MemoryDraft(
            title: derivedTitle,
            category: inboxCategory,
            suggestedNewCategory: nil,
            tags: [],
            summary: derivedSummary,
            body: bodyParts.joined(separator: "\n\n"),
            rawInput: trimmedInput,
            qaHistory: answeredTurns,
            status: .raw,
            model: nil,
            attachments: attachments,
            importance: .normal
        )
    }

    /// Converts an LLM `DraftPayload` into a validated `MemoryDraft` with taxonomy fallback.
    public static func buildOrganizedDraft(
        payload: DraftPayload,
        rawInput: String,
        qaHistory: [QATurn] = [],
        attachments: [AttachmentRef] = [],
        taxonomy: Taxonomy,
        modelName: String,
        defaultTitle: String? = nil,
        language: ResolvedLanguage = .zhHans,
        allowTemporary: Bool = true
    ) -> MemoryDraft {
        let fallbackTitle = defaultTitle ?? L10n.untitledNote.text(language)
        let trimmedInput = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedCategory = taxonomy.resolveCategory(payload.category)

        let validSuggested: String?
        if let suggested = payload.suggestedNewCategory?.trimmingCharacters(in: .whitespacesAndNewlines),
           !suggested.isEmpty,
           Taxonomy.isValidCategoryName(suggested),
           !taxonomy.contains(name: suggested) {
            validSuggested = suggested
        } else {
            validSuggested = nil
        }

        let title = payload.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? deriveTitle(from: trimmedInput, fallback: fallbackTitle)
            : payload.title.trimmingCharacters(in: .whitespacesAndNewlines)

        let body = payload.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? trimmedInput
            : payload.body.trimmingCharacters(in: .whitespacesAndNewlines)

        let summary = payload.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? deriveSummary(from: body)
            : payload.summary.trimmingCharacters(in: .whitespacesAndNewlines)

        let answeredTurns = qaHistory.filter {
            !$0.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        return MemoryDraft(
            title: title,
            category: resolvedCategory,
            suggestedNewCategory: validSuggested,
            tags: payload.tags,
            summary: summary,
            body: body,
            rawInput: trimmedInput,
            qaHistory: answeredTurns,
            status: .organized,
            model: modelName.isEmpty ? nil : modelName,
            attachments: attachments,
            importance: payload.importance.clamped(allowTemporary: allowTemporary)
        )
    }

    public static func deriveTitle(from text: String, fallback: String) -> String {
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard var first = lines.first else {
            return fallback
        }

        // Strip common leading Markdown markers (`#`, `>`, `-`, `*`).
        while let ch = first.first, ch == "#" || ch == ">" || ch == "-" || ch == "*" || ch == " " {
            first.removeFirst()
        }
        first = first.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !first.isEmpty else { return fallback }

        if first.count > 40 {
            return String(first.prefix(40))
        }
        return first
    }

    public static func deriveSummary(from text: String, maxLength: Int = 80) -> String {
        let singleLine = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if singleLine.count > maxLength {
            return String(singleLine.prefix(maxLength))
        }
        return singleLine
    }
}
