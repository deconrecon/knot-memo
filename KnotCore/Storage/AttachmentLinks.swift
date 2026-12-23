import Foundation

public struct AttachmentImageLink: Equatable, Sendable {
    public let range: Range<String.Index>
    public let path: String

    public init(range: Range<String.Index>, path: String) {
        self.range = range
        self.path = path
    }
}

/// Encodes, decodes and finds links to files inside the library.
public enum AttachmentLinks {
    private static let hexDigits: [Character] = [
        "0", "1", "2", "3", "4", "5", "6", "7",
        "8", "9", "A", "B", "C", "D", "E", "F",
    ]

    /// Characters that break Markdown link destinations (plus all control characters).
    private static let encodedASCIIBytes: Set<UInt8> = [
        UInt8(ascii: "%"),
        UInt8(ascii: " "),
        UInt8(ascii: "("),
        UInt8(ascii: ")"),
        UInt8(ascii: "<"),
        UInt8(ascii: ">"),
        UInt8(ascii: "["),
        UInt8(ascii: "]"),
        UInt8(ascii: "{"),
        UInt8(ascii: "}"),
        UInt8(ascii: "#"),
        UInt8(ascii: "?"),
        UInt8(ascii: "\""),
        UInt8(ascii: "\\"),
        UInt8(ascii: "^"),
        UInt8(ascii: "`"),
        UInt8(ascii: "|"),
    ]

    /// Matches `](assets/...)`, `](./assets/...)`, `](../assets/...)`, `](../../assets/...)`,
    /// and angle-bracketed `](<../assets/...>)`, allowing one level of balanced parentheses.
    private static let assetLinkRegex = try! NSRegularExpression(
        pattern: #"\]\((?:<(?:\.\./|\./)*(assets/[^>\r\n]+)>(?:[ \t]+[^)\r\n]*)?|(?:\.\./|\./)*(assets/(?:[^()<>\r\n]|\([^()\r\n]*\))+))\)"#,
        options: []
    )

    /// Matches `![alt](assets/...)`, `![alt](./assets/...)`, `![alt](../assets/...)`,
    /// and angle-bracketed `![alt](<../assets/...>)` in a line, supporting escaped brackets
    /// in alt text and one level of balanced parentheses in the path.
    private static let assetImageLinkRegex = try! NSRegularExpression(
        pattern: #"!\[(?:\\.|[^\]\\\r\n])*\]\((?:<(?:\.\./|\./)*(assets/[^>\r\n]+)>(?:[ \t]+[^)\r\n]*)?|(?:\.\./|\./)*(assets/(?:[^()<>\r\n]|\([^()\r\n]*\))+))\)"#,
        options: []
    )

    /// Matches any Markdown link destination: `](<target>)` or `](target)` (with one level of balanced parens).
    private static let anyMarkdownLinkRegex = try! NSRegularExpression(
        pattern: #"\]\((?:<([^>\r\n]+)>(?:[ \t]+[^)\r\n]*)?|((?:[^()<>\r\n]|\([^()\r\n]*\))+))\)"#,
        options: []
    )

    /// Matches both `[[target]]` and `![[target]]`.
    private static let wikiLinkRegex = try! NSRegularExpression(
        pattern: #"!?\[\[([^\[\]\r\n]+)\]\]"#,
        options: []
    )

    /// Matches `![[target]]` embeds only.
    private static let wikiEmbedRegex = try! NSRegularExpression(
        pattern: #"!\[\[([^\[\]\r\n]+)\]\]"#,
        options: []
    )

    /// Percent-encodes characters that break a Markdown link destination, keeping CJK readable.
    public static func encodePath(_ path: String) -> String {
        var out = ""
        out.reserveCapacity(path.utf8.count)

        for scalar in path.unicodeScalars {
            let value = scalar.value
            let shouldEncode: Bool
            if value < 0x80 {
                let byte = UInt8(value)
                shouldEncode = byte < 0x20 || byte == 0x7F || encodedASCIIBytes.contains(byte)
            } else {
                // Keep CJK and other readable non-ASCII characters unencoded; encode C1 controls.
                shouldEncode = (value >= 0x80 && value <= 0x9F)
            }

            if shouldEncode {
                for byte in String(scalar).utf8 {
                    out.append("%")
                    out.append(hexDigits[Int(byte >> 4)])
                    out.append(hexDigits[Int(byte & 0x0F)])
                }
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    public static func decodePath(_ raw: String) -> String {
        raw.removingPercentEncoding ?? raw.replacingOccurrences(of: "%20", with: " ")
    }

    /// `![name](../assets/…)` for images, `[name](../assets/…)` for other files.
    public static func markdownLink(to ref: AttachmentRef) -> String {
        "\(ref.isImage ? "!" : "")[\(escapeLinkText(ref.originalFilename))](../\(encodePath(ref.relativePath)))"
    }

    /// `text` followed by the names of its attachments in brackets, for places that only record what was said.
    public static func naming(_ attachments: [AttachmentRef], after text: String, language: ResolvedLanguage) -> String {
        guard !attachments.isEmpty else { return text }
        let names = attachments.map(\.originalFilename).joined(separator: language == .zhHans ? "、" : ", ")
        return (text.trimmingCharacters(in: .whitespacesAndNewlines) + L10n.noteAttachedFiles.formatted(language, names))
            .trimmingCharacters(in: .whitespaces)
    }

    /// Decoded `assets/…` paths linked from `markdown`, in order, without duplicates.
    public static func referencedPaths(in markdown: String) -> [String] {
        let range = NSRange(markdown.startIndex..<markdown.endIndex, in: markdown)
        var seen: Set<String> = []
        var paths: [String] = []

        for match in assetLinkRegex.matches(in: markdown, options: [], range: range) {
            guard let raw = firstCapturedGroup(in: markdown, match: match, groups: [1, 2]) else {
                continue
            }
            let decoded = decodePath(splitDestination(raw).path)
            guard isSafeAssetPath(decoded), seen.insert(decoded).inserted else {
                continue
            }
            paths.append(decoded)
        }
        return paths
    }

    /// Image links to library assets in one line, with the range of the whole `![…](…)`.
    public static func imageLinks(in line: String) -> [AttachmentImageLink] {
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        var results: [AttachmentImageLink] = []

        for match in assetImageLinkRegex.matches(in: line, options: [], range: range) {
            guard let fullRange = Range(match.range, in: line),
                  let raw = firstCapturedGroup(in: line, match: match, groups: [1, 2]) else {
                continue
            }
            let decoded = decodePath(splitDestination(raw).path)
            guard isSafeAssetPath(decoded) else {
                continue
            }
            results.append(AttachmentImageLink(range: fullRange, path: decoded))
        }
        return results
    }

    /// Targets of `[[…]]` and `![[…]]` (alias and heading/block suffix removed).
    public static func wikiLinkTargets(in markdown: String) -> [String] {
        extractWikiTargets(in: markdown, regex: wikiLinkRegex)
    }

    /// Targets of `![[…]]` only.
    public static func wikiEmbedTargets(in markdown: String) -> [String] {
        extractWikiTargets(in: markdown, regex: wikiEmbedRegex)
    }

    // MARK: - Internal Helpers

    /// Normalized local link targets extracted from `](target)`, `](<target>)`, `[[target]]`, and `![[target]]`.
    /// Strips `#…`, `|…` (and `^…` on wiki links), percent-decodes, and drops all leading `./` and `../`.
    static func allNormalizedLinkTargets(in text: String) -> [String] {
        var seen: Set<String> = []
        var results: [String] = []

        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)

        for match in anyMarkdownLinkRegex.matches(in: text, options: [], range: fullRange) {
            guard let raw = firstCapturedGroup(in: text, match: match, groups: [1, 2]),
                  let normalized = normalizeLinkTarget(raw, stripBlockCaret: false) else {
                continue
            }
            let key = normalized.lowercased()
            if seen.insert(key).inserted {
                results.append(normalized)
            }
        }

        for target in wikiLinkTargets(in: text) {
            guard let normalized = normalizeLinkTarget(target, stripBlockCaret: true) else {
                continue
            }
            let key = normalized.lowercased()
            if seen.insert(key).inserted {
                results.append(normalized)
            }
        }

        return results
    }

    /// Replaces `assets/…` link destinations in `markdown` according to `renames` (decoded old path -> new path),
    /// encoding the new destination with `encodePath` and preserving any `./` / `../` prefix.
    static func rewritingAssetLinks(in markdown: String, renames: [String: String]) -> String {
        guard !renames.isEmpty else { return markdown }

        let fullRange = NSRange(markdown.startIndex..<markdown.endIndex, in: markdown)
        let matches = assetLinkRegex.matches(in: markdown, options: [], range: fullRange)
        guard !matches.isEmpty else { return markdown }

        var output = markdown
        for match in matches.reversed() {
            let groupIndex: Int
            if match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound {
                groupIndex = 1
            } else if match.numberOfRanges > 2, match.range(at: 2).location != NSNotFound {
                groupIndex = 2
            } else {
                continue
            }

            guard let pathRange = Range(match.range(at: groupIndex), in: output) else {
                continue
            }
            let raw = String(output[pathRange])
            let (basePart, suffixPart) = splitDestination(raw)
            let decoded = decodePath(basePart)
            guard let newPath = renames[decoded] else {
                continue
            }
            let replacement = encodePath(newPath) + suffixPart
            output.replaceSubrange(pathRange, with: replacement)
        }
        return output
    }

    /// Returns `true` when two normalized local targets refer to the same library file (case-insensitive).
    static func targetsReferToSameFile(_ a: String, _ b: String) -> Bool {
        let la = a.lowercased()
        let lb = b.lowercased()
        guard !la.isEmpty && !lb.isEmpty else { return false }
        return la == lb || la.hasSuffix("/" + lb) || lb.hasSuffix("/" + la)
    }

    static func normalizeLinkTarget(_ raw: String, stripBlockCaret: Bool) -> String? {
        // `stripBlockCaret` marks wiki links, where `#`, `^` and `|` always end the target.
        let stripped = (stripBlockCaret ? stripFragmentAndAlias(raw, stripBlockCaret: true) : splitDestination(raw).path)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return nil }

        let decoded = decodePath(stripped).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decoded.isEmpty else { return nil }

        let lower = decoded.lowercased()
        if lower.contains("://") || lower.hasPrefix("mailto:") {
            return nil
        }

        var path = decoded
        while true {
            if path.hasPrefix("../") {
                path.removeFirst(3)
            } else if path.hasPrefix("./") {
                path.removeFirst(2)
            } else {
                break
            }
        }
        path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, !path.contains("..") else { return nil }
        return path
    }

    /// Escapes `[`, `]`, and `\` so Markdown link text or image alt text stays structurally valid.
    static func escapeLinkText(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text {
            switch ch {
            case "\\", "[", "]":
                out.append("\\")
                out.append(ch)
            default:
                out.append(ch)
            }
        }
        return out
    }

    private static func extractWikiTargets(in markdown: String, regex: NSRegularExpression) -> [String] {
        let range = NSRange(markdown.startIndex..<markdown.endIndex, in: markdown)
        var seen: Set<String> = []
        var targets: [String] = []

        for match in regex.matches(in: markdown, options: [], range: range) {
            guard match.numberOfRanges >= 2,
                  let r = Range(match.range(at: 1), in: markdown) else {
                continue
            }
            let raw = String(markdown[r])
            let cleaned = stripFragmentAndAlias(raw, stripBlockCaret: true)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, seen.insert(cleaned).inserted else {
                continue
            }
            targets.append(cleaned)
        }
        return targets
    }

    private static func stripFragmentAndAlias(_ raw: String, stripBlockCaret: Bool) -> String {
        var s = raw
        if let pipe = s.firstIndex(of: "|") {
            s = String(s[..<pipe])
        }
        if let hash = s.firstIndex(of: "#") {
            s = String(s[..<hash])
        }
        if stripBlockCaret, let caret = s.firstIndex(of: "^") {
            s = String(s[..<caret])
        }
        return s
    }

    /// Splits a Markdown link destination into its path and what follows it: a quoted title
    /// (`a.png "title"`) or a fragment (`a.pdf#page=3`). Links written by earlier versions left `#`
    /// in file names unencoded (`issue#12.png`), so `#` only starts a fragment after a file extension.
    private static func splitDestination(_ raw: String) -> (path: String, suffix: String) {
        var path = raw[...]
        if let title = path.range(of: #"[ \t]+("[^"]*"|'[^']*')[ \t]*$"#, options: .regularExpression) {
            path = path[..<title.lowerBound]
        }
        if let hash = path.firstIndex(of: "#"),
           path[..<hash].range(of: #"\.[A-Za-z][A-Za-z0-9]{0,7}$"#, options: .regularExpression) != nil {
            path = path[..<hash]
        }
        return (String(path), String(raw[path.endIndex...]))
    }

    private static func firstCapturedGroup(
        in text: String,
        match: NSTextCheckingResult,
        groups: [Int]
    ) -> String? {
        for idx in groups {
            if match.numberOfRanges > idx {
                let nsRange = match.range(at: idx)
                if nsRange.location != NSNotFound, let r = Range(nsRange, in: text) {
                    return String(text[r])
                }
            }
        }
        return nil
    }

    private static func isSafeAssetPath(_ decoded: String) -> Bool {
        guard decoded.hasPrefix("assets/"),
              !decoded.contains(".."),
              !decoded.hasPrefix("/"),
              !decoded.contains("\\"),
              !decoded.contains("\0") else {
            return false
        }
        return true
    }
}
