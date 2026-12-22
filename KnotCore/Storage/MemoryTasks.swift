import Foundation

/// A Markdown task checkbox item parsed from a memory's body (excluding code fences and the raw record section).
public struct MemoryTask: Equatable, Sendable {
    /// Zero-based index among all parsed task checkboxes in the memory body.
    public let index: Int
    /// Zero-based line index within the memory body.
    public let lineIndex: Int
    /// Task description with `📅 YYYY-MM-DD` and `✅ YYYY-MM-DD` date markers stripped.
    public let text: String
    public let isDone: Bool
    /// Optional due date in `YYYY-MM-DD` format parsed from `📅 YYYY-MM-DD`.
    public let due: String?
    /// Optional completion date in `YYYY-MM-DD` format parsed from `✅ YYYY-MM-DD`.
    public let doneDate: String?

    public init(
        index: Int,
        lineIndex: Int,
        text: String,
        isDone: Bool,
        due: String? = nil,
        doneDate: String? = nil
    ) {
        self.index = index
        self.lineIndex = lineIndex
        self.text = text
        self.isDone = isDone
        self.due = due
        self.doneDate = doneDate
    }
}

public enum MemoryTaskError: Error, LocalizedError, Equatable, Sendable {
    case taskChanged

    public var errorDescription: String? {
        switch self {
        case .taskChanged:
            return "Task item no longer matches the file on disk"
        }
    }
}

/// Parses and toggles Markdown checkbox tasks inside a memory note's body.
public enum MemoryTasks {
    private static let taskLineRegex = try! NSRegularExpression(
        pattern: #"^(\s*[-*+] \[)( |x|X)(\] )(.*)$"#,
        options: []
    )
    private static let dueMarkerRegex = try! NSRegularExpression(
        pattern: #"📅[ \t]*(\d{4}-\d{2}-\d{2})"#,
        options: []
    )
    private static let doneMarkerRegex = try! NSRegularExpression(
        pattern: #"✅[ \t]*(\d{4}-\d{2}-\d{2})"#,
        options: []
    )
    private static let removableDoneMarkerRegex = try! NSRegularExpression(
        pattern: #"[ \t]*✅[ \t]*\d{4}-\d{2}-\d{2}"#,
        options: []
    )
    private static let multiSpaceRegex = try! NSRegularExpression(
        pattern: #"[ \t]{2,}"#,
        options: []
    )

    static let rawRecordHeadings: Set<String> = [
        L10n.noteRawRecordHeading.text(.zhHans),
        L10n.noteRawRecordHeading.text(.en),
    ]

    /// Formats a `Date` as `YYYY-MM-DD` in the given time zone.
    public static func formatDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        FrontMatterCodec.formatLocalDate(date, timeZone: timeZone)
    }

    /// Parses all Markdown checkboxes in `body`, skipping fenced code blocks and raw record sections
    /// (from a raw record heading until the next heading of equal or higher level).
    public static func parse(body: String) -> [MemoryTask] {
        let lines = splitLinesPreservingEndings(body)
        var tasks: [MemoryTask] = []
        var fenceTracker = MarkdownFenceTracker()
        var rawRecordLevel: Int?
        var taskIndex = 0

        for (lineIndex, entry) in lines.enumerated() {
            let line = entry.content
            let kind = fenceTracker.consume(line)
            if kind != .text {
                continue
            }

            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let level = headingLevel(trimmed) {
                if isRawRecordHeading(trimmed) {
                    rawRecordLevel = level
                    continue
                }
                if let activeLevel = rawRecordLevel, level <= activeLevel {
                    rawRecordLevel = nil
                }
            }

            if rawRecordLevel != nil {
                continue
            }

            let fullRange = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let match = taskLineRegex.firstMatch(in: line, options: [], range: fullRange),
                  match.numberOfRanges == 5,
                  let markRange = Range(match.range(at: 2), in: line),
                  let restRange = Range(match.range(at: 4), in: line) else {
                continue
            }

            let mark = line[markRange]
            let isDone = (mark == "x" || mark == "X")
            let rest = String(line[restRange])

            let due = firstCapture(in: rest, using: dueMarkerRegex)
            let doneDate = firstCapture(in: rest, using: doneMarkerRegex)
            let cleanText = stripDateMarkers(from: rest)

            tasks.append(MemoryTask(
                index: taskIndex,
                lineIndex: lineIndex,
                text: cleanText,
                isDone: isDone,
                due: due,
                doneDate: doneDate
            ))
            taskIndex += 1
        }

        return tasks
    }

    /// Toggles the checkbox at `taskIndex` if its cleaned text matches `expectedText`,
    /// preserving all other lines and line endings byte-for-byte.
    public static func toggling(
        body: String,
        taskIndex: Int,
        expectedText: String,
        done: Bool,
        today: String
    ) throws -> String {
        let tasks = parse(body: body)
        guard taskIndex >= 0, taskIndex < tasks.count else {
            throw MemoryTaskError.taskChanged
        }
        let target = tasks[taskIndex]
        guard target.text == expectedText else {
            throw MemoryTaskError.taskChanged
        }

        var lines = splitLinesPreservingEndings(body)
        guard target.lineIndex >= 0, target.lineIndex < lines.count else {
            throw MemoryTaskError.taskChanged
        }

        let line = lines[target.lineIndex].content
        let fullRange = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = taskLineRegex.firstMatch(in: line, options: [], range: fullRange),
              match.numberOfRanges == 5,
              let prefixRange = Range(match.range(at: 1), in: line),
              let midRange = Range(match.range(at: 3), in: line),
              let restRange = Range(match.range(at: 4), in: line) else {
            throw MemoryTaskError.taskChanged
        }

        let prefix = String(line[prefixRange])
        let mid = String(line[midRange])
        let rest = String(line[restRange])

        let newMark = done ? "x" : " "
        let newRest: String
        if done {
            if firstCapture(in: rest, using: doneMarkerRegex) != nil {
                newRest = rest
            } else {
                let trimmedEnd = trimTrailingHorizontalWhitespace(rest)
                if trimmedEnd.isEmpty {
                    newRest = "✅ \(today)"
                } else {
                    newRest = "\(trimmedEnd) ✅ \(today)"
                }
            }
        } else {
            let restNSRange = NSRange(rest.startIndex..<rest.endIndex, in: rest)
            let stripped = removableDoneMarkerRegex.stringByReplacingMatches(
                in: rest,
                options: [],
                range: restNSRange,
                withTemplate: ""
            )
            let hadLeadingSpace = rest.first == " " || rest.first == "\t"
            if !hadLeadingSpace {
                newRest = trimLeadingHorizontalWhitespace(stripped)
            } else {
                newRest = stripped
            }
        }

        lines[target.lineIndex].content = prefix + newMark + mid + newRest
        return lines.map { $0.content + $0.ending }.joined()
    }

    // MARK: - Private Helpers

    private struct LineEntry {
        var content: String
        var ending: String
    }

    private static func splitLinesPreservingEndings(_ text: String) -> [LineEntry] {
        if text.isEmpty {
            return []
        }

        var result: [LineEntry] = []
        var lineStart = text.startIndex
        var idx = text.startIndex

        while idx < text.endIndex {
            let ch = text[idx]
            if ch == "\r\n" {
                let content = String(text[lineStart..<idx])
                result.append(LineEntry(content: content, ending: "\r\n"))
                idx = text.index(after: idx)
                lineStart = idx
            } else if ch == "\n" || ch == "\r" {
                let content = String(text[lineStart..<idx])
                result.append(LineEntry(content: content, ending: String(ch)))
                idx = text.index(after: idx)
                lineStart = idx
            } else {
                idx = text.index(after: idx)
            }
        }

        if lineStart < text.endIndex {
            result.append(LineEntry(content: String(text[lineStart..<text.endIndex]), ending: ""))
        }

        return result
    }

    static func headingLevel(_ trimmedLine: String) -> Int? {
        var hashes = 0
        var idx = trimmedLine.startIndex
        while idx < trimmedLine.endIndex && trimmedLine[idx] == "#" && hashes < 6 {
            hashes += 1
            idx = trimmedLine.index(after: idx)
        }
        guard hashes > 0, idx < trimmedLine.endIndex, trimmedLine[idx] == " " else {
            return nil
        }
        return hashes
    }

    public static func isRawRecordHeading(_ trimmedLine: String, exactLevel: Int? = nil) -> Bool {
        guard let hashes = headingLevel(trimmedLine) else {
            return false
        }
        if let exactLevel, hashes != exactLevel {
            return false
        }
        let afterHashes = trimmedLine.index(trimmedLine.startIndex, offsetBy: hashes)
        let title = trimmedLine[afterHashes...].trimmingCharacters(in: .whitespaces)
        return rawRecordHeadings.contains(title)
    }

    private static func firstCapture(in text: String, using regex: NSRegularExpression) -> String? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let swiftRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }

    private static func stripDateMarkers(from text: String) -> String {
        var cleaned = dueMarkerRegex.stringByReplacingMatches(
            in: text,
            options: [],
            range: NSRange(text.startIndex..<text.endIndex, in: text),
            withTemplate: ""
        )
        cleaned = doneMarkerRegex.stringByReplacingMatches(
            in: cleaned,
            options: [],
            range: NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned),
            withTemplate: ""
        )
        cleaned = multiSpaceRegex.stringByReplacingMatches(
            in: cleaned,
            options: [],
            range: NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned),
            withTemplate: " "
        )
        return cleaned.trimmingCharacters(in: .whitespaces)
    }

    private static func trimTrailingHorizontalWhitespace(_ text: String) -> String {
        var end = text.endIndex
        while end > text.startIndex {
            let prev = text.index(before: end)
            if text[prev] == " " || text[prev] == "\t" {
                end = prev
            } else {
                break
            }
        }
        return String(text[..<end])
    }

    private static func trimLeadingHorizontalWhitespace(_ text: String) -> String {
        var start = text.startIndex
        while start < text.endIndex && (text[start] == " " || text[start] == "\t") {
            start = text.index(after: start)
        }
        return String(text[start...])
    }
}
