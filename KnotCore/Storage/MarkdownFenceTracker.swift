import Foundation

/// CommonMark fence tracking shared by task parsing, supplement splitting and the preview.
public struct MarkdownFenceTracker: Sendable {
    public enum LineKind: Equatable, Sendable {
        case text
        case fenceDelimiter
        case code
    }

    private var openFenceChar: Character?
    private var openFenceLength: Int = 0

    public init() {}

    public mutating func consume(_ line: String) -> LineKind {
        var idx = line.startIndex
        while idx < line.endIndex && (line[idx] == " " || line[idx] == "\t") {
            idx = line.index(after: idx)
        }

        var end = line.endIndex
        if end > idx {
            let prev = line.index(before: end)
            if line[prev] == "\r" {
                end = prev
            }
        }

        let content = line[idx..<end]

        if let fenceChar = openFenceChar {
            if let first = content.first, first == fenceChar {
                var runEnd = content.startIndex
                var runLength = 0
                while runEnd < content.endIndex && content[runEnd] == fenceChar {
                    runEnd = content.index(after: runEnd)
                    runLength += 1
                }
                let rest = content[runEnd...]
                if runLength >= openFenceLength
                    && rest.allSatisfy({ $0 == " " || $0 == "\t" }) {
                    openFenceChar = nil
                    openFenceLength = 0
                    return .fenceDelimiter
                }
            }
            return .code
        }

        if let first = content.first, first == "`" || first == "~" {
            var runEnd = content.startIndex
            var runLength = 0
            while runEnd < content.endIndex && content[runEnd] == first {
                runEnd = content.index(after: runEnd)
                runLength += 1
            }
            if runLength >= 3 {
                let rest = content[runEnd...]
                // Per CommonMark, a backtick fence info string cannot contain backticks.
                if first == "`" && rest.contains("`") {
                    return .text
                }
                openFenceChar = first
                openFenceLength = runLength
                return .fenceDelimiter
            }
        }

        return .text
    }
}
