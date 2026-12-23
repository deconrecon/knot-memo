import Foundation

/// Encodes and decodes Knot Markdown notes with a safe YAML frontmatter subset.
/// Supports strings, string arrays (flow and block), and ISO 8601 timestamps,
/// while tolerating manually edited files.
public enum FrontMatterCodec {
    private static let knownKeys: Set<String> = [
        "id", "title", "category", "tags", "summary",
        "created", "updated", "status", "model", "source"
    ]

    public static func encode(_ note: MemoryNote, timeZone: TimeZone = .current) -> String {
        var lines: [String] = ["---"]
        lines.append("id: \(encodeScalar(note.id, inFlow: false))")
        lines.append("title: \(encodeScalar(note.title, inFlow: false))")
        lines.append("category: \(encodeScalar(note.category, inFlow: false))")
        lines.append("tags: \(encodeFlowArray(note.tags))")
        lines.append("summary: \(encodeScalar(note.summary, inFlow: false))")
        lines.append("created: \(formatISO8601(note.created, timeZone: timeZone))")
        lines.append("updated: \(formatISO8601(note.updated, timeZone: timeZone))")
        lines.append("status: \(note.status.rawValue)")
        if let model = note.model, !model.isEmpty {
            lines.append("model: \(encodeScalar(model, inFlow: false))")
        }
        lines.append("source: \(encodeScalar(note.source, inFlow: false))")

        for key in note.extraFields.keys.sorted() where !knownKeys.contains(key) {
            if let value = note.extraFields[key] {
                lines.append("\(key): \(encodeScalar(value, inFlow: false))")
            }
        }

        lines.append("---")

        if note.body.isEmpty {
            return lines.joined(separator: "\n") + "\n"
        }
        return lines.joined(separator: "\n") + "\n\n" + note.body
    }

    /// Applies `updated` to the original file text, touching only what changed: front-matter lines of
    /// fields whose value differs, and the body when it differs. Unknown fields, nested values, comments,
    /// field order, quoting and line endings stay exactly as the user wrote them.
    public static func applying(
        _ updated: MemoryNote,
        to originalText: String,
        fallbackDate: Date = Date(timeIntervalSince1970: 0),
        timeZone: TimeZone = .current
    ) -> String {
        let hasBOM = originalText.hasPrefix("\u{FEFF}")
        let withoutBOM = hasBOM ? String(originalText.dropFirst()) : originalText
        let usesCRLF = withoutBOM.contains("\r\n")
        let normalizedOriginal = normalizeNewlines(withoutBOM)

        let original = decode(originalText, fallbackDate: fallbackDate)
        let normalizedUpdatedBody = normalizeNewlines(updated.body)

        let origModel = original.model.flatMap { $0.isEmpty ? nil : $0 }
        let updModel = updated.model.flatMap { $0.isEmpty ? nil : $0 }

        var changes: [String: FieldChange] = [:]
        if original.id != updated.id {
            changes["id"] = .set("id: \(encodeScalar(updated.id, inFlow: false))")
        }
        if original.title != updated.title {
            changes["title"] = .set("title: \(encodeScalar(updated.title, inFlow: false))")
        }
        if original.category != updated.category {
            changes["category"] = .set("category: \(encodeScalar(updated.category, inFlow: false))")
        }
        if original.tags != updated.tags {
            changes["tags"] = .set("tags: \(encodeFlowArray(updated.tags))")
        }
        if original.summary != updated.summary {
            changes["summary"] = .set("summary: \(encodeScalar(updated.summary, inFlow: false))")
        }
        if original.created != updated.created {
            changes["created"] = .set("created: \(formatISO8601(updated.created, timeZone: timeZone))")
        }
        if original.updated != updated.updated {
            changes["updated"] = .set("updated: \(formatISO8601(updated.updated, timeZone: timeZone))")
        }
        if original.status != updated.status {
            changes["status"] = .set("status: \(updated.status.rawValue)")
        }
        if origModel != updModel {
            if let model = updModel {
                changes["model"] = .set("model: \(encodeScalar(model, inFlow: false))")
            } else {
                changes["model"] = .remove
            }
        }
        if original.source != updated.source {
            changes["source"] = .set("source: \(encodeScalar(updated.source, inFlow: false))")
        }

        let allExtraKeys = Set(original.extraFields.keys).union(updated.extraFields.keys)
        for key in allExtraKeys where !knownKeys.contains(key) {
            let origVal = original.extraFields[key]
            let updVal = updated.extraFields[key]
            if origVal != updVal {
                if let val = updVal {
                    changes[key] = .set("\(key): \(encodeScalar(val, inFlow: false))")
                } else {
                    changes[key] = .remove
                }
            }
        }

        var result: String
        if let split = splitFrontMatterPreservingStructure(normalizedOriginal) {
            var segments = segmentFrontMatter(split.fmLines)

            var lastIndexByKey: [String: Int] = [:]
            for (idx, seg) in segments.enumerated() {
                if case .field(let key, _) = seg {
                    lastIndexByKey[key] = idx
                }
            }

            var removedKeys: Set<String> = []
            var toInsert: [String: String] = [:]

            for (key, change) in changes {
                switch change {
                case .remove:
                    removedKeys.insert(key)
                case .set(let encodedLine):
                    if let lastIdx = lastIndexByKey[key] {
                        segments[lastIdx] = .field(key: key, lines: [encodedLine])
                    } else {
                        toInsert[key] = encodedLine
                    }
                }
            }

            if !removedKeys.isEmpty {
                segments.removeAll { seg in
                    if case .field(let key, _) = seg {
                        return removedKeys.contains(key)
                    }
                    return false
                }
            }

            let canonicalKnownOrder = [
                "id", "title", "category", "tags", "summary",
                "created", "updated", "status", "model", "source"
            ]
            for key in canonicalKnownOrder {
                if let line = toInsert.removeValue(forKey: key) {
                    segments.append(.field(key: key, lines: [line]))
                }
            }

            let expiresLine = toInsert.removeValue(forKey: "expires")
            for key in toInsert.keys.sorted() {
                if let line = toInsert[key] {
                    segments.append(.field(key: key, lines: [line]))
                }
            }
            if let expiresLine {
                if let lastImportanceIdx = segments.lastIndex(where: { seg in
                    if case .field(let key, _) = seg {
                        return key == "importance"
                    }
                    return false
                }) {
                    segments.insert(.field(key: "expires", lines: [expiresLine]), at: lastImportanceIdx + 1)
                } else {
                    segments.append(.field(key: "expires", lines: [expiresLine]))
                }
            }

            var headerLines: [String] = [split.openLine]
            for seg in segments {
                switch seg {
                case .field(_, let lines):
                    headerLines.append(contentsOf: lines)
                case .raw(let line):
                    headerLines.append(line)
                }
            }
            headerLines.append(split.closeLine)
            let header = headerLines.joined(separator: "\n")

            if normalizedUpdatedBody == split.body {
                if let rawAfterClose = split.rawAfterClose {
                    result = header + "\n" + rawAfterClose
                } else {
                    result = header
                }
            } else if normalizedUpdatedBody.isEmpty {
                result = header + "\n"
            } else if split.hadBlankSeparator {
                result = header + "\n\n" + normalizedUpdatedBody
            } else {
                result = header + "\n" + normalizedUpdatedBody
            }
        } else {
            // No frontmatter in original file.
            let nonUpdatedLines = buildMinimalFrontMatterLines(
                updated: updated,
                changes: changes,
                updModel: updModel,
                timeZone: timeZone
            )
            if nonUpdatedLines.isEmpty {
                result = normalizedUpdatedBody == original.body
                    ? normalizedOriginal
                    : normalizedUpdatedBody
            } else {
                var headerLines: [String] = ["---"]
                headerLines.append(contentsOf: nonUpdatedLines)
                headerLines.append("---")
                let header = headerLines.joined(separator: "\n")
                if normalizedUpdatedBody.isEmpty {
                    result = header + "\n"
                } else {
                    result = header + "\n\n" + normalizedUpdatedBody
                }
            }
        }

        if !result.hasSuffix("\n") {
            result += "\n"
        }
        if usesCRLF {
            result = result.replacingOccurrences(of: "\n", with: "\r\n")
        }
        if hasBOM {
            result = "\u{FEFF}" + result
        }
        return result
    }

    /// Returns the raw frontmatter text between the opening `---` and closing `---`/`...`, or `nil` if absent.
    public static func frontMatterText(of text: String) -> String? {
        var normalized = text
        if normalized.hasPrefix("\u{FEFF}") {
            normalized.removeFirst()
        }
        return splitFrontMatterAndBody(normalizeNewlines(normalized)).0?.joined(separator: "\n")
    }

    /// Whether the front matter itself says `status: raw`. `decode` also reports `.raw` when there is
    /// no status at all, which is how handwritten notes read.
    static func declaresRawStatus(_ markdown: String) -> Bool {
        // Decoding with a different fallback tells a written value apart from the default.
        decode(markdown, missingStatus: .organized).status == .raw
    }

    /// Converts CRLF and CR to LF. The replacements are slow on long text and almost no memory
    /// contains a carriage return, so check first (this was half the time of reading a library).
    static func normalizeNewlines(_ text: String) -> String {
        guard text.utf8.contains(UInt8(ascii: "\r")) else { return text }
        return text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    public static func decode(
        _ markdown: String,
        fallbackDate: Date = Date(timeIntervalSince1970: 0)
    ) -> MemoryNote {
        decode(markdown, fallbackDate: fallbackDate, missingStatus: .raw)
    }

    private static func decode(
        _ markdown: String,
        fallbackDate: Date = Date(timeIntervalSince1970: 0),
        missingStatus: MemoryStatus
    ) -> MemoryNote {
        var normalized = markdown
        if normalized.hasPrefix("\u{FEFF}") {
            normalized.removeFirst()
        }
        normalized = normalizeNewlines(normalized)

        let (frontMatterLines, body) = splitFrontMatterAndBody(normalized)
        guard let fmLines = frontMatterLines else {
            return MemoryNote(
                id: "",
                title: "",
                category: "",
                tags: [],
                summary: "",
                created: fallbackDate,
                updated: fallbackDate,
                status: missingStatus,
                model: nil,
                source: "knot",
                body: normalized
            )
        }

        var scalars: [String: String] = [:]
        var arrays: [String: [String]] = [:]
        var extraFields: [String: String] = [:]

        var index = 0
        while index < fmLines.count {
            let line = fmLines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                index += 1
                continue
            }

            // Skip stray list lines not attached to a key.
            if line.hasPrefix(" ") || line.hasPrefix("\t") || trimmed.hasPrefix("- ") {
                index += 1
                continue
            }

            guard let colonIndex = line.firstIndex(of: ":") else {
                index += 1
                continue
            }

            let key = String(line[..<colonIndex]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else {
                index += 1
                continue
            }

            let rawValuePart = String(line[line.index(after: colonIndex)...])
            let trimmedValuePart = rawValuePart.trimmingCharacters(in: .whitespaces)

            if key == "tags" {
                if trimmedValuePart.hasPrefix("[") {
                    arrays[key] = parseFlowArray(trimmedValuePart)
                    index += 1
                } else if trimmedValuePart.isEmpty || trimmedValuePart.hasPrefix("#") {
                    var items: [String] = []
                    index += 1
                    while index < fmLines.count {
                        let nextLine = fmLines[index]
                        let nextTrimmed = nextLine.trimmingCharacters(in: .whitespaces)
                        if nextTrimmed.isEmpty || nextTrimmed.hasPrefix("#") {
                            index += 1
                            continue
                        }
                        if nextTrimmed.hasPrefix("- ") || nextTrimmed == "-" {
                            let itemRaw = nextTrimmed == "-"
                                ? ""
                                : String(nextTrimmed.dropFirst(2))
                            let decoded = decodeScalar(itemRaw)
                            if !decoded.isEmpty {
                                items.append(decoded)
                            }
                            index += 1
                        } else {
                            break
                        }
                    }
                    arrays[key] = items
                } else {
                    let single = decodeScalar(rawValuePart)
                    arrays[key] = single.isEmpty ? [] : [single]
                    index += 1
                }
            } else if let blockSpec = parseBlockScalarIndicator(rawValuePart) {
                let (decoded, nextIndex) = consumeBlockScalar(
                    lines: fmLines,
                    startIndex: index + 1,
                    folded: blockSpec.folded,
                    chomping: blockSpec.chomping
                )
                if knownKeys.contains(key) {
                    scalars[key] = decoded
                } else {
                    extraFields[key] = decoded
                }
                index = nextIndex
            } else {
                let decoded = decodeScalar(rawValuePart)
                if knownKeys.contains(key) {
                    scalars[key] = decoded
                } else {
                    extraFields[key] = decoded
                }
                index += 1
            }
        }

        let createdDate = scalars["created"].flatMap(parseDate) ?? fallbackDate
        let updatedDate = scalars["updated"].flatMap(parseDate) ?? createdDate
        let status = scalars["status"].flatMap { MemoryStatus(rawValue: $0.lowercased()) } ?? missingStatus
        let modelValue = scalars["model"].flatMap { $0.isEmpty ? nil : $0 }
        let sourceValue = scalars["source"].flatMap { $0.isEmpty ? nil : $0 } ?? "knot"

        return MemoryNote(
            id: scalars["id"] ?? "",
            title: scalars["title"] ?? "",
            category: scalars["category"] ?? "",
            tags: arrays["tags"] ?? [],
            summary: scalars["summary"] ?? "",
            created: createdDate,
            updated: updatedDate,
            status: status,
            model: modelValue,
            source: sourceValue,
            body: body,
            extraFields: extraFields
        )
    }

    // MARK: - Formatting & Parsing Helpers

    public static func formatISO8601(_ date: Date, timeZone: TimeZone = .current) -> String {
        let offsetSeconds = timeZone.secondsFromGMT(for: date)
        let secondsSince1970 = date.timeIntervalSince1970
        if offsetSeconds % 60 == 0,
           secondsSince1970.isFinite,
           secondsSince1970 > -62_135_596_800,
           secondsSince1970 < 253_402_300_800 {
            let totalSeconds = Int64(floor(secondsSince1970)) + Int64(offsetSeconds)
            var days = totalSeconds / 86_400
            var rem = totalSeconds % 86_400
            if rem < 0 {
                rem += 86_400
                days -= 1
            }
            let (year, month, day) = civilFromDays(days)
            if year >= 0 && year <= 9999 {
                let hour = Int(rem / 3600)
                let minute = Int((rem % 3600) / 60)
                let second = Int(rem % 60)

                var out = ""
                out.reserveCapacity(25)
                appendFourDigits(year, to: &out)
                out.append("-")
                appendTwoDigits(month, to: &out)
                out.append("-")
                appendTwoDigits(day, to: &out)
                out.append("T")
                appendTwoDigits(hour, to: &out)
                out.append(":")
                appendTwoDigits(minute, to: &out)
                out.append(":")
                appendTwoDigits(second, to: &out)
                if offsetSeconds == 0 {
                    out.append("Z")
                } else {
                    out.append(offsetSeconds > 0 ? "+" : "-")
                    let absOff = abs(offsetSeconds)
                    appendTwoDigits(absOff / 3600, to: &out)
                    out.append(":")
                    appendTwoDigits((absOff % 3600) / 60, to: &out)
                }
                return out
            }
        }

        return DateFormatterCache.shared.formatISO8601Fallback(date, timeZone: timeZone)
    }

    public static func parseDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let fast = parseISO8601FastPath(trimmed) {
            return fast
        }

        if hasInvalidYMDPrefix(trimmed) {
            return nil
        }

        return DateFormatterCache.shared.parseSlow(trimmed)
    }

    // MARK: - Applying & Segment Helpers

    private enum FieldChange {
        case set(String)
        case remove
    }

    private enum FrontMatterSegment {
        case field(key: String, lines: [String])
        case raw(line: String)
    }

    private struct FrontMatterSplit {
        let openLine: String
        let fmLines: [String]
        let closeLine: String
        let hadBlankSeparator: Bool
        let body: String
        let rawAfterClose: String?
    }

    private enum BlockChomping {
        case clip
        case strip
        case keep
    }

    private static func splitFrontMatterPreservingStructure(_ text: String) -> FrontMatterSplit? {
        let lines = text.components(separatedBy: "\n")
        guard let first = lines.first,
              first.trimmingCharacters(in: .whitespaces) == "---" else {
            return nil
        }

        var closingIndex: Int?
        if lines.count > 1 {
            for i in 1..<lines.count {
                let candidate = lines[i].trimmingCharacters(in: .whitespaces)
                if candidate == "---" || candidate == "..." {
                    closingIndex = i
                    break
                }
            }
        }

        guard let endIdx = closingIndex else {
            return nil
        }

        let fmLines = Array(lines[1..<endIdx])
        let closeLine = lines[endIdx]
        let bodyStart = endIdx + 1

        if bodyStart >= lines.count {
            return FrontMatterSplit(
                openLine: first,
                fmLines: fmLines,
                closeLine: closeLine,
                hadBlankSeparator: true,
                body: "",
                rawAfterClose: nil
            )
        }

        let afterLines = Array(lines[bodyStart...])
        let rawAfterClose = afterLines.joined(separator: "\n")

        if afterLines.count == 1 && afterLines[0].isEmpty {
            return FrontMatterSplit(
                openLine: first,
                fmLines: fmLines,
                closeLine: closeLine,
                hadBlankSeparator: true,
                body: "",
                rawAfterClose: rawAfterClose
            )
        }

        var bodyLines = afterLines
        let hadBlankSeparator: Bool
        if bodyLines.first == "" {
            bodyLines.removeFirst()
            hadBlankSeparator = true
        } else {
            hadBlankSeparator = false
        }

        return FrontMatterSplit(
            openLine: first,
            fmLines: fmLines,
            closeLine: closeLine,
            hadBlankSeparator: hadBlankSeparator,
            body: bodyLines.joined(separator: "\n"),
            rawAfterClose: rawAfterClose
        )
    }

    private static func segmentFrontMatter(_ fmLines: [String]) -> [FrontMatterSegment] {
        var segments: [FrontMatterSegment] = []
        var i = 0
        while i < fmLines.count {
            let line = fmLines[i]
            if let key = topLevelKeyName(in: line) {
                var fieldLines = [line]
                i += 1
                while i < fmLines.count {
                    let next = fmLines[i]
                    if isContinuationLine(next) {
                        fieldLines.append(next)
                        i += 1
                    } else if next.trimmingCharacters(in: .whitespaces).isEmpty {
                        var look = i + 1
                        while look < fmLines.count && fmLines[look].trimmingCharacters(in: .whitespaces).isEmpty {
                            look += 1
                        }
                        if look < fmLines.count && isContinuationLine(fmLines[look]) {
                            while i < look {
                                fieldLines.append(fmLines[i])
                                i += 1
                            }
                        } else {
                            break
                        }
                    } else {
                        break
                    }
                }
                segments.append(.field(key: key, lines: fieldLines))
            } else {
                segments.append(.raw(line: line))
                i += 1
            }
        }
        return segments
    }

    private static func topLevelKeyName(in line: String) -> String? {
        if line.isEmpty
            || line.hasPrefix(" ")
            || line.hasPrefix("\t")
            || line.hasPrefix("#")
            || line.hasPrefix("- ")
            || line == "-" {
            return nil
        }
        guard let colonIdx = line.firstIndex(of: ":") else {
            return nil
        }
        let key = String(line[..<colonIdx]).trimmingCharacters(in: .whitespaces)
        return key.isEmpty ? nil : key
    }

    private static func isContinuationLine(_ line: String) -> Bool {
        if line.trimmingCharacters(in: .whitespaces).isEmpty {
            return false
        }
        return line.hasPrefix(" ") || line.hasPrefix("\t") || line.hasPrefix("- ") || line == "-"
    }

    private static func buildMinimalFrontMatterLines(
        updated: MemoryNote,
        changes: [String: FieldChange],
        updModel: String?,
        timeZone: TimeZone
    ) -> [String] {
        var changedNonUpdated: [String] = []

        if case .set(let line) = changes["id"], !updated.id.isEmpty {
            changedNonUpdated.append(line)
        }
        if case .set(let line) = changes["title"], !updated.title.isEmpty {
            changedNonUpdated.append(line)
        }
        if case .set(let line) = changes["category"], !updated.category.isEmpty {
            changedNonUpdated.append(line)
        }
        if case .set(let line) = changes["tags"], !updated.tags.isEmpty {
            changedNonUpdated.append(line)
        }
        if case .set(let line) = changes["summary"], !updated.summary.isEmpty {
            changedNonUpdated.append(line)
        }
        if case .set(let line) = changes["created"] {
            changedNonUpdated.append(line)
        }
        if case .set(let line) = changes["status"] {
            changedNonUpdated.append(line)
        }
        if case .set(let line) = changes["model"], updModel != nil {
            changedNonUpdated.append(line)
        }
        if case .set(let line) = changes["source"], !updated.source.isEmpty {
            changedNonUpdated.append(line)
        }

        let extraKeys = changes.keys
            .filter { !knownKeys.contains($0) && $0 != "expires" }
            .sorted()
        var extraLines: [String] = []
        for key in extraKeys {
            if case .set(let line) = changes[key],
               let value = updated.extraFields[key],
               !value.isEmpty {
                extraLines.append(line)
                if key == "importance",
                   case .set(let expLine) = changes["expires"],
                   let expVal = updated.extraFields["expires"],
                   !expVal.isEmpty {
                    extraLines.append(expLine)
                }
            }
        }
        if !extraKeys.contains("importance"),
           case .set(let expLine) = changes["expires"],
           let expVal = updated.extraFields["expires"],
           !expVal.isEmpty {
            extraLines.append(expLine)
        }

        guard !changedNonUpdated.isEmpty || !extraLines.isEmpty else {
            return []
        }

        // Build final header: changed known fields (inserting `updated` in its canonical slot) + extra fields.
        var lines: [String] = []
        if case .set(let line) = changes["id"], !updated.id.isEmpty { lines.append(line) }
        if case .set(let line) = changes["title"], !updated.title.isEmpty { lines.append(line) }
        if case .set(let line) = changes["category"], !updated.category.isEmpty { lines.append(line) }
        if case .set(let line) = changes["tags"], !updated.tags.isEmpty { lines.append(line) }
        if case .set(let line) = changes["summary"], !updated.summary.isEmpty { lines.append(line) }
        if case .set(let line) = changes["created"] { lines.append(line) }
        lines.append("updated: \(formatISO8601(updated.updated, timeZone: timeZone))")
        if case .set(let line) = changes["status"] { lines.append(line) }
        if case .set(let line) = changes["model"], updModel != nil { lines.append(line) }
        if case .set(let line) = changes["source"], !updated.source.isEmpty { lines.append(line) }
        lines.append(contentsOf: extraLines)
        return lines
    }

    // MARK: - Block Scalar Helpers

    private static func parseBlockScalarIndicator(_ rawValuePart: String) -> (folded: Bool, chomping: BlockChomping)? {
        let trimmed = stripInlineComment(dropLeadingSpaces(rawValuePart))
            .trimmingCharacters(in: .whitespaces)
        switch trimmed {
        case "|": return (false, .clip)
        case "|-": return (false, .strip)
        case "|+": return (false, .keep)
        case ">": return (true, .clip)
        case ">-": return (true, .strip)
        case ">+": return (true, .keep)
        default: return nil
        }
    }

    private static func consumeBlockScalar(
        lines: [String],
        startIndex: Int,
        folded: Bool,
        chomping: BlockChomping
    ) -> (value: String, nextIndex: Int) {
        var rawBlock: [String] = []
        var idx = startIndex
        while idx < lines.count {
            let line = lines[idx]
            if line.trimmingCharacters(in: .whitespaces).isEmpty || line.hasPrefix(" ") || line.hasPrefix("\t") {
                rawBlock.append(line)
                idx += 1
            } else {
                break
            }
        }

        guard let firstNonEmpty = rawBlock.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            return ("", idx)
        }

        let baseIndent = leadingIndentCount(firstNonEmpty)
        var trailingBlanks = 0
        var contentLines = rawBlock
        while let last = contentLines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            contentLines.removeLast()
            trailingBlanks += 1
        }

        let stripped: [String] = contentLines.map { line in
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                return ""
            }
            return dropIndent(line, count: baseIndent)
        }

        var value: String
        if !folded {
            value = stripped.joined(separator: "\n")
        } else {
            var out = ""
            var pendingEmpty = 0
            var hasContent = false
            var prevMoreIndented = false

            for line in stripped {
                if line.isEmpty {
                    if hasContent {
                        pendingEmpty += 1
                    }
                    continue
                }
                let isMoreIndented = line.hasPrefix(" ") || line.hasPrefix("\t")
                if hasContent {
                    if pendingEmpty > 0 {
                        out.append(String(repeating: "\n", count: pendingEmpty))
                        pendingEmpty = 0
                    } else if isMoreIndented || prevMoreIndented {
                        out.append("\n")
                    } else {
                        out.append(" ")
                    }
                }
                out.append(line)
                hasContent = true
                prevMoreIndented = isMoreIndented
            }
            value = out
        }

        if chomping == .keep && !value.isEmpty {
            value.append(String(repeating: "\n", count: 1 + trailingBlanks))
        }

        return (value, idx)
    }

    private static func leadingIndentCount(_ line: String) -> Int {
        var count = 0
        for ch in line {
            if ch == " " || ch == "\t" {
                count += 1
            } else {
                break
            }
        }
        return count
    }

    private static func dropIndent(_ line: String, count: Int) -> String {
        var idx = line.startIndex
        var remaining = count
        while remaining > 0 && idx < line.endIndex && (line[idx] == " " || line[idx] == "\t") {
            idx = line.index(after: idx)
            remaining -= 1
        }
        return String(line[idx...])
    }

    // MARK: - Fast Date Parsing & Formatting Helpers

    /// Formats `date` as `yyyy-MM-dd` in `timeZone` using pure Gregorian calendar arithmetic.
    static func formatLocalDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        formatLocalDateAddingDays(0, to: date, timeZone: timeZone)
    }

    /// Formats `date` shifted by `daysToAdd` calendar days in `timeZone` as `yyyy-MM-dd`.
    static func formatLocalDateAddingDays(
        _ daysToAdd: Int,
        to date: Date,
        timeZone: TimeZone = .current
    ) -> String {
        let secondsSince1970 = date.timeIntervalSince1970
        let offsetSeconds = timeZone.secondsFromGMT(for: date)
        if secondsSince1970.isFinite,
           secondsSince1970 > -62_135_596_800,
           secondsSince1970 < 253_402_300_800 {
            let totalSeconds = Int64(floor(secondsSince1970)) + Int64(offsetSeconds)
            var days = totalSeconds / 86_400
            let rem = totalSeconds % 86_400
            if rem < 0 {
                days -= 1
            }
            let (year, month, day) = civilFromDays(days + Int64(daysToAdd))
            if year >= 0 && year <= 9999 {
                var out = ""
                out.reserveCapacity(10)
                appendFourDigits(year, to: &out)
                out.append("-")
                appendTwoDigits(month, to: &out)
                out.append("-")
                appendTwoDigits(day, to: &out)
                return out
            }
        }
        return DateFormatterCache.shared.formatDateOnlyFallback(date, addingDays: daysToAdd, timeZone: timeZone)
    }

    static func isValidCalendarDate(year: Int, month: Int, day: Int) -> Bool {
        month >= 1 && month <= 12 && day >= 1 && day <= daysInMonth(year: year, month: month)
    }

    private static func parseISO8601FastPath(_ s: String) -> Date? {
        let bytes = Array(s.utf8)
        let count = bytes.count
        guard count == 20 || count == 25 else { return nil }

        guard bytes[4] == UInt8(ascii: "-"),
              bytes[7] == UInt8(ascii: "-"),
              bytes[10] == UInt8(ascii: "T"),
              bytes[13] == UInt8(ascii: ":"),
              bytes[16] == UInt8(ascii: ":") else {
            return nil
        }

        guard let year = parseDigits(bytes, start: 0, count: 4),
              let month = parseDigits(bytes, start: 5, count: 2),
              let day = parseDigits(bytes, start: 8, count: 2),
              let hour = parseDigits(bytes, start: 11, count: 2),
              let minute = parseDigits(bytes, start: 14, count: 2),
              let second = parseDigits(bytes, start: 17, count: 2) else {
            return nil
        }

        guard month >= 1 && month <= 12,
              day >= 1 && day <= daysInMonth(year: year, month: month),
              hour >= 0 && hour <= 23,
              minute >= 0 && minute <= 59,
              second >= 0 && second <= 59 else {
            return nil
        }

        let tzOffsetSeconds: Int64
        if count == 20 {
            guard bytes[19] == UInt8(ascii: "Z") || bytes[19] == UInt8(ascii: "z") else {
                return nil
            }
            tzOffsetSeconds = 0
        } else {
            let signByte = bytes[19]
            guard signByte == UInt8(ascii: "+") || signByte == UInt8(ascii: "-"),
                  bytes[22] == UInt8(ascii: ":") else {
                return nil
            }
            guard let tzHour = parseDigits(bytes, start: 20, count: 2),
                  let tzMin = parseDigits(bytes, start: 23, count: 2),
                  tzHour <= 23 && tzMin <= 59 else {
                return nil
            }
            let mag = Int64(tzHour * 3600 + tzMin * 60)
            tzOffsetSeconds = signByte == UInt8(ascii: "+") ? mag : -mag
        }

        let days = daysFromCivil(year: year, month: month, day: day)
        let unixSeconds = days * 86_400 + Int64(hour) * 3600 + Int64(minute) * 60 + Int64(second) - tzOffsetSeconds
        return Date(timeIntervalSince1970: TimeInterval(unixSeconds))
    }

    private static func hasInvalidYMDPrefix(_ s: String) -> Bool {
        let bytes = Array(s.utf8)
        guard bytes.count >= 10,
              bytes[4] == UInt8(ascii: "-"),
              bytes[7] == UInt8(ascii: "-") else {
            return false
        }
        if bytes.count > 10 {
            let sep = bytes[10]
            guard sep == UInt8(ascii: "T") || sep == UInt8(ascii: "t") || sep == UInt8(ascii: " ") else {
                return false
            }
        }
        guard let year = parseDigits(bytes, start: 0, count: 4),
              let month = parseDigits(bytes, start: 5, count: 2),
              let day = parseDigits(bytes, start: 8, count: 2) else {
            return false
        }
        guard month >= 1 && month <= 12 else { return true }
        return day < 1 || day > daysInMonth(year: year, month: month)
    }

    private static func parseDigits(_ bytes: [UInt8], start: Int, count: Int) -> Int? {
        var value = 0
        for i in start..<(start + count) {
            let b = bytes[i]
            guard b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9") else {
                return nil
            }
            value = value * 10 + Int(b - UInt8(ascii: "0"))
        }
        return value
    }

    private static func isLeapYear(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return isLeapYear(year) ? 29 : 28
        default: return 0
        }
    }

    /// Howard Hinnant's proleptic Gregorian calendar algorithm: days since 1970-01-01.
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int64 {
        let y = Int64(year) - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mAdj = Int64(month) + (month > 2 ? -3 : 9)
        let doy = (153 * mAdj + 2) / 5 + Int64(day) - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    /// Inverse of `daysFromCivil`: returns `(year, month, day)` from days since 1970-01-01.
    private static func civilFromDays(_ days: Int64) -> (year: Int, month: Int, day: Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp + (mp < 10 ? 3 : -9)
        let year = Int(y + (m <= 2 ? 1 : 0))
        return (year, Int(m), Int(d))
    }

    private static func appendTwoDigits(_ value: Int, to out: inout String) {
        out.append(Character(UnicodeScalar(48 + (value / 10) % 10)!))
        out.append(Character(UnicodeScalar(48 + value % 10)!))
    }

    private static func appendFourDigits(_ value: Int, to out: inout String) {
        out.append(Character(UnicodeScalar(48 + (value / 1000) % 10)!))
        out.append(Character(UnicodeScalar(48 + (value / 100) % 10)!))
        out.append(Character(UnicodeScalar(48 + (value / 10) % 10)!))
        out.append(Character(UnicodeScalar(48 + value % 10)!))
    }

    private final class DateFormatterCache: @unchecked Sendable {
        static let shared = DateFormatterCache()

        private let lock = NSLock()
        private let isoFractional: ISO8601DateFormatter
        private let isoStandard: ISO8601DateFormatter
        private let isoFormatOutput: ISO8601DateFormatter
        private let dateOnlyOutput: DateFormatter
        private let localFormatters: [DateFormatter]

        private init() {
            let frac = ISO8601DateFormatter()
            frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            self.isoFractional = frac

            let std = ISO8601DateFormatter()
            std.formatOptions = [.withInternetDateTime]
            self.isoStandard = std

            let out = ISO8601DateFormatter()
            out.formatOptions = [.withInternetDateTime]
            self.isoFormatOutput = out

            let dOut = DateFormatter()
            dOut.calendar = Calendar(identifier: .gregorian)
            dOut.locale = Locale(identifier: "en_US_POSIX")
            dOut.dateFormat = "yyyy-MM-dd"
            self.dateOnlyOutput = dOut

            let formats = [
                "yyyy-MM-dd'T'HH:mm:ss",
                "yyyy-MM-dd'T'HH:mm",
                "yyyy-MM-dd HH:mm:ss",
                "yyyy-MM-dd HH:mm",
                "yyyy-MM-dd",
            ]
            self.localFormatters = formats.map { fmt in
                let df = DateFormatter()
                df.calendar = Calendar(identifier: .gregorian)
                df.locale = Locale(identifier: "en_US_POSIX")
                df.dateFormat = fmt
                df.isLenient = false
                return df
            }
        }

        func formatISO8601Fallback(_ date: Date, timeZone: TimeZone) -> String {
            lock.lock()
            defer { lock.unlock() }
            isoFormatOutput.timeZone = timeZone
            return isoFormatOutput.string(from: date)
        }

        func formatDateOnlyFallback(_ date: Date, addingDays: Int, timeZone: TimeZone) -> String {
            lock.lock()
            defer { lock.unlock() }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            let target = addingDays == 0 ? date : (cal.date(byAdding: .day, value: addingDays, to: date) ?? date)
            dateOnlyOutput.timeZone = timeZone
            return dateOnlyOutput.string(from: target)
        }

        func parseSlow(_ trimmed: String) -> Date? {
            lock.lock()
            defer { lock.unlock() }

            if let date = isoFractional.date(from: trimmed) {
                return date
            }
            if let date = isoStandard.date(from: trimmed) {
                return date
            }
            let tz = TimeZone.current
            for df in localFormatters {
                df.timeZone = tz
                if let date = df.date(from: trimmed) {
                    return date
                }
            }
            return nil
        }
    }

    /// Reads header lines up to the closing `---` / `...`. Only the header is split into lines;
    /// the body is returned as it is.
    private static func splitFrontMatterAndBody(_ text: String) -> ([String]?, String) {
        let utf8 = text.utf8
        let newline = UInt8(ascii: "\n")
        var headerLines: [String]?
        var lineStart = utf8.startIndex

        while true {
            let lineEnd = utf8[lineStart...].firstIndex(of: newline) ?? utf8.endIndex
            let line = text[lineStart..<lineEnd]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if headerLines == nil {
                guard trimmed == "---" else { return (nil, text) }
                headerLines = []
            } else if trimmed == "---" || trimmed == "..." {
                guard lineEnd < utf8.endIndex else { return (headerLines, "") }
                var bodyStart = utf8.index(after: lineEnd)
                // Remove the single blank separator line written after `---`.
                if bodyStart < utf8.endIndex, utf8[bodyStart] == newline {
                    bodyStart = utf8.index(after: bodyStart)
                }
                return (headerLines, String(text[bodyStart...]))
            } else {
                headerLines?.append(String(line))
            }

            guard lineEnd < utf8.endIndex else { return (nil, text) }
            lineStart = utf8.index(after: lineEnd)
        }
    }

    private static func encodeFlowArray(_ items: [String]) -> String {
        let encoded = items.map { encodeScalar($0, inFlow: true) }
        return "[\(encoded.joined(separator: ", "))]"
    }

    private static func encodeScalar(_ value: String, inFlow: Bool) -> String {
        if needsQuoting(value, inFlow: inFlow) {
            return doubleQuote(value)
        }
        return value
    }

    private static func needsQuoting(_ value: String, inFlow: Bool) -> Bool {
        if value.isEmpty {
            return true
        }
        if value.first?.isWhitespace == true || value.last?.isWhitespace == true {
            return true
        }

        let lower = value.lowercased()
        let reserved: Set<String> = [
            "true", "false", "null", "~", "yes", "no",
            "on", "off", "y", "n",
            ".inf", "+.inf", "-.inf", ".nan",
        ]
        if reserved.contains(lower) {
            return true
        }

        if looksLikeYAMLNumber(value) {
            return true
        }

        if let first = value.first {
            let leadingForbidden: Set<Character> = [
                "-", "?", "&", "*", "!", "|", ">", "%", "@", "`", "'", "\"", "#", "[", "]", "{", "}", ","
            ]
            if leadingForbidden.contains(first) {
                return true
            }
        }

        for ch in value {
            switch ch {
            case ":", "#", "\"", "'", "\\", "\n", "\r", "\t":
                return true
            case "[", "]", "{", "}", "," where inFlow:
                return true
            default:
                continue
            }
        }

        return false
    }

    /// Matches YAML 1.1/1.2 numeric literals (e.g. `3.10`, `007`, `1e5`, `-3`, `.5`, `0x1F`)
    /// so they stay strings when edited by external YAML tools, while leaving dates like `2027-01-17` unquoted.
    private static func looksLikeYAMLNumber(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard !bytes.isEmpty else { return false }

        var idx = 0
        if bytes[idx] == UInt8(ascii: "+") || bytes[idx] == UInt8(ascii: "-") {
            idx += 1
        }
        guard idx < bytes.count else { return false }

        // Prefixed integer literals: 0x..., 0o..., 0b...
        if bytes[idx] == UInt8(ascii: "0"), idx + 2 <= bytes.count - 1 {
            let prefix = bytes[idx + 1]
            let restStart = idx + 2
            if prefix == UInt8(ascii: "x") || prefix == UInt8(ascii: "X") {
                return bytes[restStart...].allSatisfy(isHexDigit)
            }
            if prefix == UInt8(ascii: "o") || prefix == UInt8(ascii: "O") {
                return bytes[restStart...].allSatisfy { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "7") }
            }
            if prefix == UInt8(ascii: "b") || prefix == UInt8(ascii: "B") {
                return bytes[restStart...].allSatisfy { $0 == UInt8(ascii: "0") || $0 == UInt8(ascii: "1") }
            }
        }

        // Decimal integer / float / scientific notation
        var hasDigitsBeforeDot = false
        while idx < bytes.count && isASCIIDigit(bytes[idx]) {
            hasDigitsBeforeDot = true
            idx += 1
        }

        var hasDigitsAfterDot = false
        if idx < bytes.count && bytes[idx] == UInt8(ascii: ".") {
            idx += 1
            while idx < bytes.count && isASCIIDigit(bytes[idx]) {
                hasDigitsAfterDot = true
                idx += 1
            }
        }

        guard hasDigitsBeforeDot || hasDigitsAfterDot else {
            return false
        }

        if idx < bytes.count && (bytes[idx] == UInt8(ascii: "e") || bytes[idx] == UInt8(ascii: "E")) {
            idx += 1
            if idx < bytes.count && (bytes[idx] == UInt8(ascii: "+") || bytes[idx] == UInt8(ascii: "-")) {
                idx += 1
            }
            var hasExpDigits = false
            while idx < bytes.count && isASCIIDigit(bytes[idx]) {
                hasExpDigits = true
                idx += 1
            }
            guard hasExpDigits else { return false }
        }

        return idx == bytes.count
    }

    private static func isASCIIDigit(_ b: UInt8) -> Bool {
        b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9")
    }

    private static func isHexDigit(_ b: UInt8) -> Bool {
        isASCIIDigit(b)
            || (b >= UInt8(ascii: "a") && b <= UInt8(ascii: "f"))
            || (b >= UInt8(ascii: "A") && b <= UInt8(ascii: "F"))
    }

    private static func isUnquotedYAMLNull(_ value: String) -> Bool {
        value == "~" || value.lowercased() == "null"
    }

    private static func doubleQuote(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\":
                out.append("\\\\")
            case "\"":
                out.append("\\\"")
            case "\n":
                out.append("\\n")
            case "\r":
                out.append("\\r")
            case "\t":
                out.append("\\t")
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out.append("\"")
        return out
    }

    private static func decodeScalar(_ raw: String) -> String {
        let trimmedLeading = dropLeadingSpaces(raw)
        guard let first = trimmedLeading.first else {
            return ""
        }

        if first == "\"" {
            return parseDoubleQuoted(trimmedLeading).value
        }
        if first == "'" {
            return parseSingleQuoted(trimmedLeading).value
        }

        // Unquoted value: strip inline comment preceded by whitespace (e.g. `organized # comment`).
        let withoutComment = stripInlineComment(trimmedLeading)
        let cleaned = withoutComment.trimmingCharacters(in: .whitespaces)
        if isUnquotedYAMLNull(cleaned) {
            return ""
        }
        return cleaned
    }

    private static func dropLeadingSpaces(_ s: String) -> String {
        var idx = s.startIndex
        while idx < s.endIndex && (s[idx] == " " || s[idx] == "\t") {
            idx = s.index(after: idx)
        }
        return String(s[idx...])
    }

    private static func stripInlineComment(_ s: String) -> String {
        let scalars = Array(s.unicodeScalars)
        for i in 0..<scalars.count {
            if scalars[i] == "#" {
                if i == 0 || scalars[i - 1] == " " || scalars[i - 1] == "\t" {
                    return String(String.UnicodeScalarView(scalars[..<i]))
                }
            }
        }
        return s
    }

    private static func parseDoubleQuoted(_ s: String) -> (value: String, endIndex: Int) {
        let scalars = Array(s.unicodeScalars)
        guard !scalars.isEmpty, scalars[0] == "\"" else {
            return (s, scalars.count)
        }
        var out = String.UnicodeScalarView()
        var i = 1
        while i < scalars.count {
            let sc = scalars[i]
            if sc == "\\" && i + 1 < scalars.count {
                let next = scalars[i + 1]
                switch next {
                case "n": out.append("\n")
                case "r": out.append("\r")
                case "t": out.append("\t")
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                case "/": out.append("/")
                default:
                    out.append(next)
                }
                i += 2
                continue
            }
            if sc == "\"" {
                return (String(out), i + 1)
            }
            out.append(sc)
            i += 1
        }
        return (String(out), scalars.count)
    }

    private static func parseSingleQuoted(_ s: String) -> (value: String, endIndex: Int) {
        let scalars = Array(s.unicodeScalars)
        guard !scalars.isEmpty, scalars[0] == "'" else {
            return (s, scalars.count)
        }
        var out = String.UnicodeScalarView()
        var i = 1
        while i < scalars.count {
            let sc = scalars[i]
            if sc == "'" {
                if i + 1 < scalars.count && scalars[i + 1] == "'" {
                    out.append("'")
                    i += 2
                    continue
                }
                return (String(out), i + 1)
            }
            out.append(sc)
            i += 1
        }
        return (String(out), scalars.count)
    }

    private static func parseFlowArray(_ raw: String) -> [String] {
        let scalars = Array(raw.unicodeScalars)
        guard let openIdx = scalars.firstIndex(of: "[") else {
            return []
        }

        var result: [String] = []
        var i = openIdx + 1

        while i < scalars.count {
            // Skip whitespace and commas
            while i < scalars.count && (scalars[i] == " " || scalars[i] == "\t" || scalars[i] == ",") {
                i += 1
            }
            if i >= scalars.count || scalars[i] == "]" {
                break
            }

            if scalars[i] == "\"" {
                let sub = String(String.UnicodeScalarView(scalars[i...]))
                let parsed = parseDoubleQuoted(sub)
                if !parsed.value.isEmpty {
                    result.append(parsed.value)
                }
                i += parsed.endIndex
                // Advance to next comma or closing bracket
                while i < scalars.count && scalars[i] != "," && scalars[i] != "]" {
                    i += 1
                }
            } else if scalars[i] == "'" {
                let sub = String(String.UnicodeScalarView(scalars[i...]))
                let parsed = parseSingleQuoted(sub)
                if !parsed.value.isEmpty {
                    result.append(parsed.value)
                }
                i += parsed.endIndex
                while i < scalars.count && scalars[i] != "," && scalars[i] != "]" {
                    i += 1
                }
            } else {
                let start = i
                while i < scalars.count && scalars[i] != "," && scalars[i] != "]" {
                    i += 1
                }
                let token = String(String.UnicodeScalarView(scalars[start..<i]))
                    .trimmingCharacters(in: .whitespaces)
                if !token.isEmpty && !isUnquotedYAMLNull(token) {
                    result.append(token)
                }
            }
        }

        return result
    }
}
