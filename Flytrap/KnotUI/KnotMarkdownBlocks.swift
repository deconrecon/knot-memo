import Foundation
import KnotCore

/// Splits a Knot note's Markdown body into the blocks `KnotReadingView` shows:
/// - body paragraphs with inline formatting (bold, italic, code, links)
/// - `#` headings (`原始记录` / `Original Record` marked as a secondary heading)
/// - task checkboxes, ordered/unordered lists and continuation lines preserving indentation
/// - `![](assets/...)` / `![](../assets/...)` links stripped from prose and collected for thumbnails
@MainActor
enum KnotMarkdownBlocks {
    struct Table: Equatable {
        /// Raw values are how the delimiter row writes them.
        enum Alignment: String { case standard = "---", left = ":---", center = ":---:", right = "---:" }

        let alignments: [Alignment]
        let header: [String]
        /// Every row has as many cells as the header.
        let rows: [[String]]
    }

    enum Block: Identifiable {
        case heading(id: Int, text: AttributedString)
        case rawRecordHeading(id: Int, text: String)
        case paragraph(id: Int, text: AttributedString)
        case taskItem(id: Int, task: MemoryTask, attributedText: AttributedString, indentLevel: Int) // KNOT-HOOK
        case listItem(id: Int, marker: String, text: AttributedString, indentLevel: Int)
        case indentedLine(id: Int, text: AttributedString, indentLevel: Int)
        case blockquote(id: Int, text: AttributedString)
        case codeBlock(id: Int, code: String)
        case table(id: Int, table: Table)

        var id: Int {
            switch self {
            case .heading(let id, _),
                 .rawRecordHeading(let id, _),
                 .paragraph(let id, _),
                 .taskItem(let id, _, _, _),
                 .listItem(let id, _, _, _),
                 .indentedLine(let id, _, _),
                 .blockquote(let id, _),
                 .codeBlock(let id, _),
                 .table(let id, _):
                return id
            }
        }
    }

    struct ParsedDocument {
        let mainBlocks: [Block]
        let imageRelativePaths: [String]
        let rawRecordBlocks: [Block]
        let postRawRecordBlocks: [Block]
        /// Ids of blocks that follow an empty line in the source; copied text keeps that line.
        let blankBefore: Set<Int>
    }

    private static var parseCache: [(markdown: String, document: ParsedDocument)] = []
    private static let parseCacheLimit = 8

    static func cachedParse(_ rawMarkdown: String) -> ParsedDocument {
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

    static func inlineMarkdown(_ text: String) -> AttributedString {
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
        var blankBefore: Set<Int> = []
        var pendingBlank = false
        var openBlockHadBlank = false // the paragraph or code block still being collected
        var tableEnd = 0 // lines before it belong to a table that is already added

        func collectImages(_ paths: [String]) {
            for path in paths where seenImages.insert(path).inserted {
                imagePaths.append(path)
            }
        }

        func appendBlock(_ block: Block, afterBlank: Bool? = nil) {
            if afterBlank ?? pendingBlank {
                blankBefore.insert(block.id)
            }
            if afterBlank == nil {
                pendingBlank = false
            }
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
            appendBlock(.paragraph(id: nextID, text: inlineMarkdown(joined)), afterBlank: openBlockHadBlank)
            nextID += 1
        }

        for (lineIndex, rawLine) in lines.enumerated() {
            switch fenceTracker.consume(rawLine) {
            case .fenceDelimiter:
                flushParagraph()
                if inCodeFence {
                    appendBlock(.codeBlock(id: nextID, code: codeLines.joined(separator: "\n")), afterBlank: openBlockHadBlank)
                    nextID += 1
                    codeLines.removeAll()
                    inCodeFence = false
                } else {
                    inCodeFence = true
                    openBlockHadBlank = pendingBlank
                    pendingBlank = false
                }
                continue
            case .code:
                codeLines.append(rawLine)
                continue
            case .text:
                break
            }

            if lineIndex < tableEnd {
                continue
            }

            // Extract `![](assets/...)` or `![](../assets/...)` image links
            let (lineWithoutImages, extractedPaths) = extractAssetImages(from: rawLine)
            collectImages(extractedPaths)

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
                // A line holding only an image is not an empty line.
                pendingBlank = pendingBlank || rawLine.trimmingCharacters(in: .whitespaces).isEmpty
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

            // Tables (a header row, then a delimiter row)
            if let found = parseTable(lines, from: lineIndex, isTask: { region != .rawRecord && tasksByLine[$0] != nil }) {
                flushParagraph()
                appendBlock(.table(id: nextID, table: found.table))
                nextID += 1
                collectImages(found.images)
                tableEnd = found.end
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

            if paragraphBuffer.isEmpty {
                openBlockHadBlank = pendingBlank
                pendingBlank = false
            }
            paragraphBuffer.append(lineWithoutImages)
        }

        flushParagraph()
        if inCodeFence && !codeLines.isEmpty {
            appendBlock(.codeBlock(id: nextID, code: codeLines.joined(separator: "\n")), afterBlank: openBlockHadBlank)
        }

        return ParsedDocument(
            mainBlocks: mainBlocks,
            imageRelativePaths: imagePaths,
            rawRecordBlocks: rawRecordBlocks,
            postRawRecordBlocks: postRawRecordBlocks,
            blankBefore: blankBefore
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

    /// The table whose header is line `start`; `end` is the first line after it.
    private static func parseTable(
        _ lines: [String],
        from start: Int,
        isTask: (Int) -> Bool
    ) -> (table: Table, images: [String], end: Int)? {
        var images: [String] = []
        func cells(at index: Int) -> [String]? {
            let (line, paths) = extractAssetImages(from: lines[index])
            images += paths
            return tableCells(line)
        }
        guard start + 1 < lines.count, let alignments = parseDelimiterRow(lines[start + 1]),
              let header = cells(at: start), header.count == alignments.count else { return nil }

        var rows: [[String]] = []
        var end = start + 2
        while end < lines.count, !isTask(end), !startsOtherBlock(lines[end]), let row = cells(at: end) {
            rows.append(Array((row + Array(repeating: "", count: header.count)).prefix(header.count)))
            end += 1
        }
        return (Table(alignments: alignments, header: header, rows: rows), images, end)
    }

    private static func startsOtherBlock(_ line: String) -> Bool {
        var fence = MarkdownFenceTracker()
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return fence.consume(line) == .fenceDelimiter || trimmed.hasPrefix(">") || parseHeading(trimmed) != nil
            || parseUnorderedList(line) != nil || parseOrderedList(line) != nil
    }

    /// The cells of a table row, or nil when the line has no unescaped `|`.
    private static func tableCells(_ line: String) -> [String]? {
        var cells = [""]
        var isEscaped = false
        for character in line.trimmingCharacters(in: .whitespaces) {
            if isEscaped {
                // Only `\|` is the table's own; other escapes are left to the inline parser.
                cells[cells.count - 1] += character == "|" ? "|" : "\\\(character)"
                isEscaped = false
            } else if character == "\\" {
                isEscaped = true
            } else if character == "|" {
                cells.append("")
            } else {
                cells[cells.count - 1].append(character)
            }
        }
        if isEscaped {
            cells[cells.count - 1] += "\\"
        }
        guard cells.count > 1 else { return nil }
        // An outer `|` leaves an empty string at its end of the line.
        if cells.first == "" { cells.removeFirst() }
        if cells.last == "" { cells.removeLast() }
        return cells.isEmpty ? nil : cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func parseDelimiterRow(_ line: String) -> [Table.Alignment]? {
        guard let cells = tableCells(line),
              cells.allSatisfy({ $0.range(of: "^:?-+:?$", options: .regularExpression) != nil }) else { return nil }
        return cells.map { cell in
            switch (cell.hasPrefix(":"), cell.hasSuffix(":")) {
            case (true, true): return .center
            case (true, false): return .left
            case (false, true): return .right
            case (false, false): return .standard
            }
        }
    }
}
