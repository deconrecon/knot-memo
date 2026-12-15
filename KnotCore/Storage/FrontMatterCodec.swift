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

    public static func decode(
        _ markdown: String,
        fallbackDate: Date = Date(timeIntervalSince1970: 0)
    ) -> MemoryNote {
        var normalized = markdown
        if normalized.hasPrefix("\u{FEFF}") {
            normalized.removeFirst()
        }
        normalized = normalized.replacingOccurrences(of: "\r\n", with: "\n")
        normalized = normalized.replacingOccurrences(of: "\r", with: "\n")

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
                status: .raw,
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
        let status = scalars["status"].flatMap { MemoryStatus(rawValue: $0.lowercased()) } ?? .raw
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
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    public static func parseDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: trimmed) {
            return date
        }

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        if let date = standard.date(from: trimmed) {
            return date
        }

        let dateOnly = DateFormatter()
        dateOnly.locale = Locale(identifier: "en_US_POSIX")
        dateOnly.timeZone = TimeZone(secondsFromGMT: 0)
        dateOnly.dateFormat = "yyyy-MM-dd"
        return dateOnly.date(from: trimmed)
    }

    private static func splitFrontMatterAndBody(_ text: String) -> ([String]?, String) {
        let lines = text.components(separatedBy: "\n")
        guard let first = lines.first,
              first.trimmingCharacters(in: .whitespaces) == "---" else {
            return (nil, text)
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
            return (nil, text)
        }

        let fmLines = Array(lines[1..<endIdx])
        let bodyStart = endIdx + 1
        if bodyStart >= lines.count {
            return (fmLines, "")
        }

        var bodyLines = Array(lines[bodyStart...])
        // Remove the single blank separator line written after `---`.
        if bodyLines.first == "" {
            bodyLines.removeFirst()
        }
        return (fmLines, bodyLines.joined(separator: "\n"))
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
        let reserved: Set<String> = ["true", "false", "null", "~", "yes", "no"]
        if reserved.contains(lower) {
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
        return withoutComment.trimmingCharacters(in: .whitespaces)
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
                if !token.isEmpty {
                    result.append(token)
                }
            }
        }

        return result
    }
}
