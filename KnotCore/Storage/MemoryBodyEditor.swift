import Foundation

/// One exact find-and-replace in a memory body.
public struct MemoryTextEdit: Equatable, Sendable {
    public let oldText: String
    public let newText: String

    public init(oldText: String, newText: String) {
        self.oldText = oldText
        self.newText = newText
    }
}

public enum MemoryBodyEditError: Error, LocalizedError, Equatable, Sendable {
    case emptyOldText(Int)              // edit number, 1-based
    case notFound(Int)
    case onlyInRawRecord(Int)
    case ambiguous(Int, count: Int)
    case overlapping(Int, Int)
    case rawRecordChanged
    case unclosedCodeBlock
    case emptyBody
    case containsFrontMatter
    case containsRawRecord
    case sectionsAfterRawRecord
    case droppedAttachments([String])

    public var errorDescription: String? {
        let reason: String
        switch self {
        case .emptyOldText(let number):
            reason = "edits[\(number)].old_text is empty. Give the exact text to replace, or use append to add text."
        case .notFound(let number):
            reason = "edits[\(number)].old_text was not found in the body. Copy it exactly from read_memory. Front matter is not part of the body; use title, tags, summary or importance for that."
        case .onlyInRawRecord(let number):
            reason = "edits[\(number)].old_text only appears in the original record, which keeps the user's own words and cannot be edited. Choose text outside that section."
        case .ambiguous(let number, let count):
            reason = "edits[\(number)].old_text appears \(count) times in the body. Include more of the surrounding text so it matches exactly once."
        case .overlapping(let first, let second):
            reason = "edits[\(first)] and edits[\(second)] touch the same text. Merge them into one edit."
        case .rawRecordChanged:
            reason = "This change would alter the original record, for example by adding such a heading, leaving a code block open, or changing the level of the heading that follows it. Leave that section as it is."
        case .unclosedCodeBlock:
            reason = "The body ends inside an unclosed code block, so the original wording cannot be kept below it. Close the code block in the same call."
        case .emptyBody:
            reason = "The body would be empty. Keep some text outside the original record."
        case .containsFrontMatter:
            reason = "content starts with front matter. Send only the body; use title, tags, summary or importance for those fields."
        case .containsRawRecord:
            reason = "content contains an original record heading. That section is kept automatically; leave it out of content."
        case .sectionsAfterRawRecord:
            reason = "This memory has other sections after the original record, so the body cannot be replaced as a whole. Use edits instead."
        case .droppedAttachments(let paths):
            reason = "content drops these attachment links: \(paths.joined(separator: ", ")). Keep them; to really remove one, use edits."
        }
        return reason + " Nothing was changed."
    }
}

/// Pure functions that change a memory body without ever rewriting its original record.
/// All positions are UTF-16 offsets and all searches are literal, so Unicode-equivalent spellings never match.
public enum MemoryBodyEditor {
    private static let frontMatterKeys = [
        "id", "title", "category", "tags", "summary", "created", "updated", "status", "source",
    ]

    /// Each range runs from an original record heading up to the next heading of equal or higher level.
    static func rawRecordRanges(in body: String) -> [NSRange] {
        var tracker = MarkdownFenceTracker()
        var ranges: [NSRange] = []
        var sectionStart: Int?
        var sectionLevel = 0
        var offset = 0

        for units in body.utf16.split(separator: 10, omittingEmptySubsequences: false) {
            let lineStart = offset
            offset += units.count + 1
            let line = String(decoding: units, as: UTF16.self)
            guard tracker.consume(line) == .text else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let level = MemoryTasks.headingLevel(trimmed) else { continue }
            if let start = sectionStart {
                guard level <= sectionLevel else { continue }
                ranges.append(NSRange(location: start, length: lineStart - start))
                sectionStart = nil
            }
            if MemoryTasks.isRawRecordHeading(trimmed) {
                sectionStart = lineStart
                sectionLevel = level
            }
        }
        if let start = sectionStart {
            ranges.append(NSRange(location: start, length: body.utf16.count - start))
        }
        return ranges
    }

    /// Applies every edit against the body as it was before any of them, then `append`. All or nothing.
    public static func applying(edits: [MemoryTextEdit], append: String?, to body: String) throws -> String {
        let source = body as NSString
        let rawRanges = rawRecordRanges(in: body)
        var replacements: [(number: Int, range: NSRange, text: String)] = []

        for (index, edit) in edits.enumerated() {
            let number = index + 1
            let oldText = FrontMatterCodec.normalizeNewlines(edit.oldText)
            guard !oldText.isEmpty else { throw MemoryBodyEditError.emptyOldText(number) }

            var outside: [NSRange] = []
            var insideCount = 0
            var searchStart = 0
            while searchStart < source.length {
                let found = source.range(
                    of: oldText,
                    options: .literal,
                    range: NSRange(location: searchStart, length: source.length - searchStart)
                )
                guard found.location != NSNotFound else { break }
                if rawRanges.contains(where: { NSIntersectionRange($0, found).length > 0 }) {
                    insideCount += 1
                } else {
                    outside.append(found)
                }
                searchStart = found.location + 1
            }

            guard let range = outside.first else {
                throw insideCount > 0
                    ? MemoryBodyEditError.onlyInRawRecord(number)
                    : MemoryBodyEditError.notFound(number)
            }
            guard outside.count == 1 else {
                throw MemoryBodyEditError.ambiguous(number, count: outside.count)
            }
            if let other = replacements.first(where: { NSIntersectionRange($0.range, range).length > 0 }) {
                throw MemoryBodyEditError.overlapping(other.number, number)
            }
            replacements.append((number, range, FrontMatterCodec.normalizeNewlines(edit.newText)))
        }

        let edited = NSMutableString(string: body)
        for replacement in replacements.sorted(by: { $0.range.location > $1.range.location }) {
            edited.replaceCharacters(in: replacement.range, with: replacement.text)
        }
        var result = edited as String

        if let append {
            let addition = FrontMatterCodec.normalizeNewlines(append)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
            if !isBlank(addition) {
                result = inserting(addition, into: result)
            }
        }

        try requireSameRawRecords(body, result)
        guard !isBlank(textOutsideRawRecords(result)) else { throw MemoryBodyEditError.emptyBody }
        return result
    }

    /// Replaces everything before the original record with `content`; the record itself is kept verbatim.
    public static func replacingMain(of body: String, with content: String) throws -> String {
        var main = FrontMatterCodec.normalizeNewlines(content)
        while main.hasPrefix("\n") {
            main.removeFirst()
        }
        main = trimmingTrailingWhitespace(main)
        guard !isBlank(main) else { throw MemoryBodyEditError.emptyBody }

        if let frontMatter = FrontMatterCodec.frontMatterText(of: main),
           frontMatter.components(separatedBy: "\n").contains(where: { line in
               frontMatterKeys.contains { line.hasPrefix($0 + ":") }
           }) {
            throw MemoryBodyEditError.containsFrontMatter
        }
        guard rawRecordRanges(in: main).isEmpty else { throw MemoryBodyEditError.containsRawRecord }

        let source = body as NSString
        let rawRanges = rawRecordRanges(in: body)
        let mainEnd = rawRanges.first?.location ?? source.length
        let originalMain = source.substring(to: mainEnd)

        if let first = rawRanges.first {
            var covered = NSMaxRange(first)
            for range in rawRanges.dropFirst() {
                let gap = source.substring(with: NSRange(location: covered, length: range.location - covered))
                guard isBlank(gap) else { throw MemoryBodyEditError.sectionsAfterRawRecord }
                covered = NSMaxRange(range)
            }
            guard isBlank(source.substring(from: covered)) else {
                throw MemoryBodyEditError.sectionsAfterRawRecord
            }
        }

        let kept = MemorySupplement.localAttachmentTargets(in: main)
        var dropped: [String] = []
        for target in MemorySupplement.localAttachmentTargets(in: originalMain)
        where !dropped.contains(target)
            && !kept.contains(where: { AttachmentLinks.targetsReferToSameFile($0, target) }) {
            dropped.append(target)
        }
        guard dropped.isEmpty else { throw MemoryBodyEditError.droppedAttachments(dropped) }

        // The same text must not count as a change just because blank lines would be laid out differently.
        var originalTrimmed = originalMain
        while originalTrimmed.hasPrefix("\n") {
            originalTrimmed.removeFirst()
        }
        if trimmingTrailingWhitespace(originalTrimmed) == main {
            return body
        }

        let result: String
        if rawRanges.isEmpty {
            result = body.hasSuffix("\n") ? main + "\n" : main
        } else {
            result = main + "\n\n" + source.substring(from: mainEnd)
        }
        try requireSameRawRecords(body, result)
        return result
    }

    /// Copies the wording of a verbatim memory into an original record before its first rewrite.
    static func quotingOriginal(
        _ originalBody: String,
        in newBody: String,
        language: ResolvedLanguage
    ) throws -> String {
        let original = FrontMatterCodec.normalizeNewlines(originalBody)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { return newBody }

        var result = trimmingTrailingWhitespace(newBody)
            + "\n\n"
            + MemorySupplement.quotedOriginalSection(original, language: language)
        if newBody.hasSuffix("\n") {
            result += "\n"
        }
        guard rawRecordRanges(in: result).count == 1 else { throw MemoryBodyEditError.unclosedCodeBlock }
        return result
    }

    /// The old body, carrying over the original record as it is now.
    static func restoring(_ oldBody: String, over currentBody: String) -> String {
        let currentRecord = joinedRawRecords(currentBody)
        guard !currentRecord.isEmpty, currentRecord != joinedRawRecords(oldBody) else { return oldBody }

        let oldRanges = rawRecordRanges(in: oldBody)
        let newline = oldBody.hasSuffix("\n") ? "\n" : ""
        guard let first = oldRanges.first else {
            let original = oldBody.trimmingCharacters(in: .whitespacesAndNewlines)
            // A record that only quotes the old body was added automatically by the first rewrite.
            let isAutomaticQuote = [ResolvedLanguage.zhHans, .en].contains {
                currentRecord == MemorySupplement.quotedOriginalSection(original, language: $0)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if isAutomaticQuote {
                return oldBody
            }
            return closingOpenFence(trimmingTrailingWhitespace(oldBody)) + "\n\n" + currentRecord + newline
        }

        let source = oldBody as NSString
        var rest = ""
        var covered = NSMaxRange(first)
        for range in oldRanges.dropFirst() {
            rest += source.substring(with: NSRange(location: covered, length: range.location - covered))
            covered = NSMaxRange(range)
        }
        rest += source.substring(from: covered)

        var result = source.substring(to: first.location) + currentRecord
        result += isBlank(rest) ? newline : "\n\n" + rest
        return result
    }

    /// The original record sections, trimmed and joined; empty when there is none.
    static func joinedRawRecords(_ body: String) -> String {
        rawRecordTexts(body)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: "\n\n")
    }

    // MARK: - Private Helpers

    private static func rawRecordTexts(_ body: String) -> [String] {
        let source = body as NSString
        return rawRecordRanges(in: body).map { source.substring(with: $0) }
    }

    private static func requireSameRawRecords(_ before: String, _ after: String) throws {
        // Compare code units: `String ==` would treat Unicode-equivalent rewrites as unchanged.
        let old = rawRecordTexts(before)
        let new = rawRecordTexts(after)
        guard old.count == new.count,
              zip(old, new).allSatisfy({ $0.utf16.elementsEqual($1.utf16) }) else {
            throw MemoryBodyEditError.rawRecordChanged
        }
    }

    private static func textOutsideRawRecords(_ body: String) -> String {
        let text = NSMutableString(string: body)
        for range in rawRecordRanges(in: body).reversed() {
            text.deleteCharacters(in: range)
        }
        return text as String
    }

    private static func inserting(_ addition: String, into body: String) -> String {
        let source = body as NSString
        let position = rawRecordRanges(in: body).first?.location ?? source.length
        let head = source.substring(to: position)
        let tail = source.substring(from: position)

        var result = head
        if !isBlank(head) {
            let trailingNewlines = head.utf16.reversed().prefix { $0 == 10 }.count
            result += String(repeating: "\n", count: max(0, 2 - trailingNewlines))
        }
        result += addition
        if !tail.isEmpty {
            result += "\n\n" + tail
        } else if head.utf16.last == 10 {
            result += "\n"
        }
        return result
    }

    private static func closingOpenFence(_ text: String) -> String {
        var tracker = MarkdownFenceTracker()
        var openFence: String?
        for line in text.components(separatedBy: "\n") where tracker.consume(line) == .fenceDelimiter {
            if openFence == nil {
                let content = line.drop { $0 == " " || $0 == "\t" }
                openFence = String(content.prefix { $0 == content.first })
            } else {
                openFence = nil
            }
        }
        guard let openFence else { return text }
        return text + "\n" + openFence
    }

    private static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func trimmingTrailingWhitespace(_ text: String) -> String {
        var scalars = text.unicodeScalars
        while let last = scalars.last, CharacterSet.whitespacesAndNewlines.contains(last) {
            scalars.removeLast()
        }
        return String(scalars)
    }
}
