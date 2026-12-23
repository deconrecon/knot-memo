import Foundation

/// What restoring a kept version would change, line by line.
public struct MemoryHistoryDiff: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case returns, goes }   // comes back / disappears when this version is restored

    public struct Line: Equatable, Sendable {
        public let kind: Kind
        public let text: String
        /// Character offsets of the part that differs from its counterpart line; nil when the whole line differs.
        public let emphasis: Range<Int>?
    }

    public enum Field: Equatable, Sendable { case title, tags, summary }

    public struct FieldChange: Equatable, Sendable {
        public let field: Field
        public let current: String
        public let restored: String
    }

    public let fieldChanges: [FieldChange]
    public let hunks: [[Line]]
    public let unchangedLineCount: Int
    /// The bodies differ only in blank lines or trailing spaces.
    public let onlyWhitespaceDiffers: Bool

    /// Nothing to list; see `onlyWhitespaceDiffers` for whether restoring would still change the file.
    public var isEmpty: Bool {
        fieldChanges.isEmpty && hunks.isEmpty
    }

    public static func make(current: MemoryNote, version: MemoryNote) -> MemoryHistoryDiff {
        // Same rules as restoring, so what is kept (the original record, a title) never shows as a change.
        let restoredBody = MemoryBodyEditor.restoring(version.body, over: current.body)
        let restoredTitle = version.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? current.title
            : version.title

        func tagText(_ tags: [String]) -> String {
            tags.map { "#\($0)" }.joined(separator: " ")
        }
        var fieldChanges: [FieldChange] = []
        for (field, old, new) in [
            (Field.title, current.title, restoredTitle),
            (.tags, tagText(current.tags), tagText(version.tags)),
            (.summary, current.summary, version.summary),
        ] where old != new {
            fieldChanges.append(FieldChange(field: field, current: old, restored: new))
        }

        let currentLines = contentLines(current.body)
        let restoredLines = contentLines(restoredBody)
        var goes: Set<Int> = []
        var returns: Set<Int> = []
        for change in restoredLines.difference(from: currentLines) {
            switch change {
            case .remove(let offset, _, _): goes.insert(offset)
            case .insert(let offset, _, _): returns.insert(offset)
            }
        }

        var hunks: [[Line]] = []
        var unchanged = 0
        var old = 0
        var new = 0
        while old < currentLines.count || new < restoredLines.count {
            var removed: [String] = []
            var added: [String] = []
            while true {
                if goes.contains(old) {
                    removed.append(currentLines[old])
                    old += 1
                } else if returns.contains(new) {
                    added.append(restoredLines[new])
                    new += 1
                } else {
                    break
                }
            }
            if removed.isEmpty, added.isEmpty {
                unchanged += 1
                old += 1
                new += 1
            } else {
                hunks.append(hunk(returning: added, going: removed))
            }
        }

        let trimmedCurrent = FrontMatterCodec.normalizeNewlines(current.body).trimmingCharacters(in: .newlines)
        let trimmedRestored = FrontMatterCodec.normalizeNewlines(restoredBody).trimmingCharacters(in: .newlines)
        return MemoryHistoryDiff(
            fieldChanges: fieldChanges,
            hunks: hunks,
            unchangedLineCount: unchanged,
            onlyWhitespaceDiffers: hunks.isEmpty && trimmedCurrent != trimmedRestored
        )
    }

    /// Non-blank lines without trailing spaces.
    private static func contentLines(_ body: String) -> [String] {
        FrontMatterCodec.normalizeNewlines(body)
            .components(separatedBy: "\n")
            .compactMap { line in
                var line = Substring(line)
                while line.last?.isWhitespace == true {
                    line.removeLast()
                }
                return line.isEmpty ? nil : String(line)
            }
    }

    /// Lines coming back first, then lines going away; the i-th of each are compared with one another.
    private static func hunk(returning: [String], going: [String]) -> [Line] {
        var returnsEmphasis = [Range<Int>?](repeating: nil, count: returning.count)
        var goesEmphasis = [Range<Int>?](repeating: nil, count: going.count)
        for index in 0..<min(returning.count, going.count) {
            let new = Array(returning[index])
            let old = Array(going[index])
            let shorter = min(new.count, old.count)
            var prefix = 0
            while prefix < shorter, new[prefix] == old[prefix] {
                prefix += 1
            }
            var suffix = 0
            while suffix < shorter - prefix, new[new.count - 1 - suffix] == old[old.count - 1 - suffix] {
                suffix += 1
            }
            // Mostly different lines read better without a highlighted middle.
            guard (prefix + suffix) * 10 >= max(new.count, old.count) * 3 else { continue }
            returnsEmphasis[index] = prefix..<(new.count - suffix)
            goesEmphasis[index] = prefix..<(old.count - suffix)
        }
        return zip(returning, returnsEmphasis).map { Line(kind: .returns, text: $0, emphasis: $1) }
            + zip(going, goesEmphasis).map { Line(kind: .goes, text: $0, emphasis: $1) }
    }
}
