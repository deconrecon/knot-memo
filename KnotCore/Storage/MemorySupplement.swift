import Foundation

/// Pure functions for splitting a memory's body from its raw record section and merging
/// AI-integrated or verbatim supplements back into the Markdown body.
public enum MemorySupplement {
    /// Splits `body` into `(main, rawRecord)` extracting any `## 原始记录` / `## Original Record`
    /// section (up to the next level-1 or level-2 heading outside fenced code blocks).
    /// Sections appended by the user after the raw record remain in `main`.
    public static func split(body: String) -> (main: String, rawRecord: String?) {
        let sections = splitSections(body: body)
        let main = joinSections([sections.beforeRaw, sections.afterRaw])
        return (main: main, rawRecord: sections.rawRecord)
    }

    /// A supplement as the model and the note see it: the text, then one link per attachment.
    public static func text(_ supplement: String, attachments: [AttachmentRef]) -> String {
        let trimmed = normalizeNewlines(supplement).trimmingCharacters(in: .whitespacesAndNewlines)
        return joinSections([trimmed, attachments.map(AttachmentLinks.markdownLink).joined(separator: "\n")])
    }

    /// Formats one supplement entry for the raw record section:
    /// ```
    /// **补充 · 2026-12-17 10:30**
    /// > 第一行
    /// > 第二行
    /// ```
    public static func supplementEntry(
        text: String,
        date: Date,
        timeZone: TimeZone = .current,
        language: ResolvedLanguage = .zhHans
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let timestamp = formatter.string(from: date)

        let label = L10n.noteSupplementLabel.text(language)
        let header = "**\(label) · \(timestamp)**"

        let trimmedText = normalizeNewlines(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            return header
        }
        return "\(header)\n\(quoteLines(trimmedText))"
    }

    /// Merges an AI-generated main body back with any attachment links missing from the AI output
    /// and an updated raw record section containing the new supplement entry.
    public static func mergeAI(
        originalBody: String,
        aiMainBody: String,
        supplement: String,
        attachments: [AttachmentRef] = [],
        date: Date,
        timeZone: TimeZone = .current,
        language: ResolvedLanguage = .zhHans,
        originalStatus: MemoryStatus
    ) -> String {
        let (originalMain, existingRawRecord) = split(body: originalBody)
        // Drop any raw record section the model emitted despite the prompt, so it is never duplicated.
        var mainSection = split(body: aiMainBody).main

        // Preserve any local attachment lines (`](../assets/…`, `](./assets/…`, `](assets/…`, `![[…]]`)
        // from the original main body, and links to the new attachments, whose file is missing from the AI result.
        var knownTargets = localAttachmentTargets(in: mainSection)
        var missingAttachmentLines: [String] = []
        for line in originalMain.components(separatedBy: "\n") + attachments.map(AttachmentLinks.markdownLink) {
            let lineTargets = localAttachmentTargets(in: line)
            guard !lineTargets.isEmpty else { continue }
            let hasMissing = lineTargets.contains { target in
                !knownTargets.contains { AttachmentLinks.targetsReferToSameFile($0, target) }
            }
            if hasMissing {
                missingAttachmentLines.append(line)
                knownTargets.append(contentsOf: lineTargets)
            }
        }

        if !missingAttachmentLines.isEmpty {
            let restoredBlock = missingAttachmentLines.joined(separator: "\n")
            if mainSection.isEmpty {
                mainSection = restoredBlock
            } else {
                mainSection += "\n\n" + restoredBlock
            }
        }

        let rawRecordSection = buildRawRecordSection(
            existingRawRecord: existingRawRecord,
            originalMain: originalMain,
            supplement: AttachmentLinks.naming(attachments, after: supplement, language: language),
            date: date,
            timeZone: timeZone,
            language: language,
            originalStatus: originalStatus
        )

        return joinSections([mainSection, rawRecordSection])
    }

    /// Appends the supplement verbatim as a new paragraph at the end of the pre-raw-record body,
    /// records it in the raw record section, and preserves any user-appended sections after raw record.
    public static func appendVerbatim(
        originalBody: String,
        supplement: String,
        attachments: [AttachmentRef] = [],
        date: Date,
        timeZone: TimeZone = .current,
        language: ResolvedLanguage = .zhHans
    ) -> String {
        let sections = splitSections(body: originalBody)
        let beforeWithSupplement = joinSections([sections.beforeRaw, text(supplement, attachments: attachments)])

        let rawRecordSection = buildRawRecordSection(
            existingRawRecord: sections.rawRecord,
            originalMain: joinSections([sections.beforeRaw, sections.afterRaw]),
            supplement: AttachmentLinks.naming(attachments, after: supplement, language: language),
            date: date,
            timeZone: timeZone,
            language: language,
            originalStatus: .organized
        )

        return joinSections([beforeWithSupplement, rawRecordSection, sections.afterRaw])
    }

    // MARK: - Private Helpers

    private struct SplitSections {
        let beforeRaw: String
        let rawRecord: String?
        let afterRaw: String
    }

    private static func splitSections(body: String) -> SplitSections {
        let normalized = normalizeNewlines(body)
        let lines = normalized.components(separatedBy: "\n")

        var fenceTracker = MarkdownFenceTracker()
        var inRawRecord = false
        var seenAnyRaw = false
        var beforeLines: [String] = []
        var rawBlocks: [[String]] = []
        var afterLines: [String] = []

        for line in lines {
            let kind = fenceTracker.consume(line)
            if kind == .text {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if MemoryTasks.isRawRecordHeading(trimmed, exactLevel: 2) {
                    inRawRecord = true
                    seenAnyRaw = true
                    rawBlocks.append([line])
                    continue
                }
                if inRawRecord, let level = MemoryTasks.headingLevel(trimmed), level <= 2 {
                    inRawRecord = false
                }
            }

            if inRawRecord {
                rawBlocks[rawBlocks.count - 1].append(line)
            } else if seenAnyRaw {
                afterLines.append(line)
            } else {
                beforeLines.append(line)
            }
        }

        let beforeText = beforeLines
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let afterText = afterLines
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawText = rawBlocks
            .map { $0.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")

        return SplitSections(
            beforeRaw: beforeText,
            rawRecord: rawText.isEmpty ? nil : rawText,
            afterRaw: afterText
        )
    }

    static func localAttachmentTargets(in text: String) -> [String] {
        var targets = AttachmentLinks.referencedPaths(in: text)
        for embed in AttachmentLinks.wikiEmbedTargets(in: text) {
            if let normalized = AttachmentLinks.normalizeLinkTarget(embed, stripBlockCaret: true) {
                targets.append(normalized)
            }
        }
        return targets
    }

    private static func buildRawRecordSection(
        existingRawRecord: String?,
        originalMain: String,
        supplement: String,
        date: Date,
        timeZone: TimeZone,
        language: ResolvedLanguage,
        originalStatus: MemoryStatus
    ) -> String {
        let entry = supplementEntry(
            text: supplement,
            date: date,
            timeZone: timeZone,
            language: language
        )

        if let existing = existingRawRecord, !existing.isEmpty {
            return existing + "\n\n" + entry
        }

        let section = originalStatus == .raw && !originalMain.isEmpty
            ? quotedOriginalSection(originalMain, language: language)
            : "## \(L10n.noteRawRecordHeading.text(language))"
        return section + "\n\n" + entry
    }

    /// The original record heading followed by `original` quoted line by line.
    static func quotedOriginalSection(_ original: String, language: ResolvedLanguage) -> String {
        "## \(L10n.noteRawRecordHeading.text(language))\n\n\(quoteLines(original))"
    }

    private static func quoteLines(_ text: String) -> String {
        normalizeNewlines(text)
            .components(separatedBy: "\n")
            .map { "> \($0)" }
            .joined(separator: "\n")
    }

    private static func joinSections(_ sections: [String]) -> String {
        sections
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    private static func normalizeNewlines(_ text: String) -> String {
        FrontMatterCodec.normalizeNewlines(text)
    }
}
