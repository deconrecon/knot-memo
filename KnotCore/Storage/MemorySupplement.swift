import Foundation

/// Pure functions for splitting a memory's body from its raw record section and merging
/// AI-integrated or verbatim supplements back into the Markdown body.
public enum MemorySupplement {
    /// Splits `body` into `(main, rawRecord)` at the first `## ` heading whose title matches
    /// the localized raw record heading (`原始记录` or `Original Record`), ignoring lines inside
    /// fenced code blocks (` ``` `). `rawRecord` includes the heading line itself.
    public static func split(body: String) -> (main: String, rawRecord: String?) {
        let normalized = normalizeNewlines(body)
        let lines = normalized.components(separatedBy: "\n")
        var inCodeFence = false
        var splitIndex: Int?

        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeFence.toggle()
                continue
            }
            if inCodeFence {
                continue
            }
            if MemoryTasks.isRawRecordHeading(trimmed, exactLevel: 2) {
                splitIndex = index
                break
            }
        }

        guard let splitIndex else {
            return (
                main: normalized.trimmingCharacters(in: .whitespacesAndNewlines),
                rawRecord: nil
            )
        }

        let mainText = lines[..<splitIndex]
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawRecordText = lines[splitIndex...]
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (
            main: mainText,
            rawRecord: rawRecordText.isEmpty ? nil : rawRecordText
        )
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
        date: Date,
        timeZone: TimeZone = .current,
        language: ResolvedLanguage = .zhHans,
        originalStatus: MemoryStatus
    ) -> String {
        let (originalMain, existingRawRecord) = split(body: originalBody)
        // Drop any raw record section the model emitted despite the prompt, so it is never duplicated.
        var mainSection = split(body: aiMainBody).main

        // Preserve any attachment link lines (`](../assets/...`) from the original main body
        // whose referenced path is missing from the AI result.
        var knownPaths = Set(MemoryStore.referencedAttachmentPaths(in: mainSection))
        var missingAttachmentLines: [String] = []
        for line in originalMain.components(separatedBy: "\n") {
            guard line.contains("](../assets/") else { continue }
            let linePaths = MemoryStore.referencedAttachmentPaths(in: line)
            guard !linePaths.isEmpty else { continue }
            if linePaths.contains(where: { !knownPaths.contains($0) }) {
                missingAttachmentLines.append(line)
                for path in linePaths {
                    knownPaths.insert(path)
                }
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
            supplement: supplement,
            date: date,
            timeZone: timeZone,
            language: language,
            originalStatus: originalStatus
        )

        return joinSections([mainSection, rawRecordSection])
    }

    /// Appends the supplement verbatim as a new paragraph at the end of the main body and records
    /// it in the raw record section (treating `originalStatus` as `.organized` so raw text is not duplicated).
    public static func appendVerbatim(
        originalBody: String,
        supplement: String,
        date: Date,
        timeZone: TimeZone = .current,
        language: ResolvedLanguage = .zhHans
    ) -> String {
        let (originalMain, existingRawRecord) = split(body: originalBody)
        let trimmedSupplement = normalizeNewlines(supplement).trimmingCharacters(in: .whitespacesAndNewlines)
        let mainSection = joinSections([originalMain, trimmedSupplement])

        let rawRecordSection = buildRawRecordSection(
            existingRawRecord: existingRawRecord,
            originalMain: originalMain,
            supplement: supplement,
            date: date,
            timeZone: timeZone,
            language: language,
            originalStatus: .organized
        )

        return joinSections([mainSection, rawRecordSection])
    }

    // MARK: - Private Helpers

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

        var parts: [String] = ["## \(L10n.noteRawRecordHeading.text(language))"]
        if originalStatus == .raw && !originalMain.isEmpty {
            parts.append(quoteLines(originalMain))
        }
        parts.append(entry)
        return parts.joined(separator: "\n\n")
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
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }
}
